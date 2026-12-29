// apple-foundation-mcp: Zero-dependency Swift MCP stdio server exposing Apple's on-device
// FoundationModels (Apple Intelligence) LLM, privacy-preserving NER pseudonymizer, and
// local Image Playground Shortcuts bridge to Claude Code, Antigravity, Cursor, and Windsurf.
//
// Build: ./build.sh
// Test:  ./test.sh
// Protocol: MCP stdio (one JSON-RPC 2.0 message per line, 2025-06-18). Zero external packages.

import Foundation
import FoundationModels

let defaultImageShortcut = ProcessInfo.processInfo.environment["APPLE_FOUNDATION_IMAGE_SHORTCUT"] ?? "Local Image Generate"

struct ServerError: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { self.description = message }
}

// MARK: - On-Device Model Helpers

func onDeviceModel() -> SystemLanguageModel {
    SystemLanguageModel(guardrails: .permissiveContentTransformations)
}

func requireModelAvailable() throws {
    if case .unavailable(let reason) = SystemLanguageModel.default.availability {
        throw ServerError("Apple Intelligence on-device model unavailable: \(reason)")
    }
}

func localGenerate(prompt: String, instructions: String?) async throws -> String {
    try requireModelAvailable()
    let session = LanguageModelSession(
        model: onDeviceModel(),
        instructions: instructions ?? "Respond clearly and concisely."
    )
    return try await session.respond(to: prompt).content
}

// MARK: - Deterministic PII + 3-Pass Greedy On-Device NER Pseudonymizer

func redactStructuredIdentifiers(_ text: String) throws -> (String, Int) {
    var result = text
    var count = 0
    let patterns = [
        #"\b[A-Z]{2}\d{2}(?:\s?[A-Z0-9]{4}){3,7}\b"#,                       // IBAN
        #"\b[1-9]\d{10}\b"#,                                               // 11-digit national ID
        #"(?:\+\d{1,3}[\s-]?)?(?:\(?\d{3}\)?[\s-]?)\d{3}[\s-]?\d{2}[\s-]?\d{2}\b"#, // Phone numbers
        #"[\w.+-]+@[\w-]+\.[\w.]+"#,                                       // Email addresses
    ]
    for pattern in patterns {
        let regex = try NSRegularExpression(pattern: pattern)
        let full = NSRange(result.startIndex..., in: result)
        count += regex.numberOfMatches(in: result, range: full)
        result = regex.stringByReplacingMatches(in: result, range: full, withTemplate: "....")
    }
    return (result, count)
}

func splitSentences(_ text: String) -> [String] {
    var sentences: [String] = []
    text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { chunk, _, _, _ in
        guard let chunk else { return }
        let trimmed = chunk.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { sentences.append(trimmed) }
    }
    return sentences
}

func replaceWholePhrase(_ text: String, target: String, replacement: String) -> (String, Int) {
    let pattern = "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: target) + "(?![\\p{L}\\p{N}])"
    let regex = try! NSRegularExpression(pattern: pattern)
    let full = NSRange(text.startIndex..., in: text)
    let matches = regex.numberOfMatches(in: text, range: full)
    let updated = regex.stringByReplacingMatches(
        in: text,
        range: full,
        withTemplate: NSRegularExpression.escapedTemplate(for: replacement)
    )
    return (updated, matches)
}

// On-device model ONLY extracts exact person names; Swift code performs exact replacement so the LLM
// can never hallucinate or rewrite surrounding legal/technical prose.
func detectPersonNames(_ text: String, onlyModified: Bool = false) async throws -> [String] {
    try requireModelAvailable()
    var names = Set<String>()
    let sentences = splitSentences(text).filter { s in
        s.contains(where: \.isUppercase) && (!onlyModified || s.contains("....") || s.contains("Person-"))
    }
    var responses: [String] = []
    let concurrency = 4
    for i in stride(from: 0, to: sentences.count, by: concurrency) {
        let batch = Array(sentences[i..<min(i + concurrency, sentences.count)])
        responses += try await withThrowingTaskGroup(of: String.self) { group in
            for sentence in batch {
                group.addTask {
                    let session = LanguageModelSession(
                        model: onDeviceModel(),
                        instructions: "Task: extract every personal name (given name and surname) appearing in the input text. Output each person exactly as spelled in the text, one per line. Do NOT output courts, organizations, cities, or institutions. Output nothing else."
                    )
                    #if compiler(>=6.4)
                    let genOpts = GenerationOptions(samplingMode: .greedy)
                    #else
                    let genOpts = GenerationOptions(sampling: .greedy)
                    #endif
                    return try await session.respond(
                        to: sentence,
                        options: genOpts
                    ).content
                }
            }
            return try await group.reduce(into: []) { $0.append($1) }
        }
    }
    let trimSet = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-•*."))
    for resp in responses {
        for line in resp.split(separator: "\n") {
            let candidate = line.trimmingCharacters(in: trimSet)
            if candidate.count >= 3,
               text.contains(candidate),
               !candidate.contains("Person-"),
               !candidate.contains("Surname-"),
               !candidate.contains("....") {
                names.insert(candidate)
            }
        }
    }
    return names.sorted { $0.count > $1.count }
}

// mode="redact": replaces names with "....".
// mode="pseudonym": maps "Ahmet Yilmaz" -> "Person-1 Surname-A" so family/party relationships remain intact!
func redactPII(_ text: String, pseudonym: Bool = false) async throws -> (String, Int) {
    var (result, count) = try redactStructuredIdentifiers(text)
    var givenMap: [String: Int] = [:]
    var surnameMap: [String: String] = [:]
    var knownSurnames = Set<String>()
    let alphabet = (65...90).map { String(UnicodeScalar($0)!) }

    func alias(for fullName: String) -> String {
        var parts = fullName.split(separator: " ").map(String.init)
        let surname = (parts.count > 1 || knownSurnames.contains(fullName)) ? parts.removeLast() : nil
        var tokens = parts.map { token -> String in
            if givenMap[token] == nil { givenMap[token] = givenMap.count + 1 }
            return "Person-\(givenMap[token]!)"
        }
        if let s = surname {
            if surnameMap[s] == nil {
                let idx = surnameMap.count
                surnameMap[s] = alphabet[idx % 26] + (idx >= 26 ? "\(idx / 26)" : "")
            }
            tokens.append("Surname-\(surnameMap[s]!)")
        }
        return tokens.joined(separator: " ")
    }

    // Safety margin: up to 3 re-scan passes until no new names emerge.
    for pass in 0..<3 {
        let detected = try await detectPersonNames(result, onlyModified: pass > 0)
        if detected.isEmpty { break }
        knownSurnames.formUnion(detected.compactMap { $0.contains(" ") ? String($0.split(separator: " ").last!) : nil })
        for name in detected {
            let (updated, replaced) = replaceWholePhrase(result, target: name, replacement: pseudonym ? alias(for: name) : "....")
            result = updated
            count += replaced
        }
    }
    return (result, count)
}

func generateLocalImage(prompt: String, outputPath: String?, shortcutName: String?) throws -> String {
    let target = outputPath ?? (NSHomeDirectory() + "/Desktop/apple_local_image_\(Int(Date().timeIntervalSince1970)).png")
    let tempInput = NSTemporaryDirectory() + "apple_foundation_img_\(UUID().uuidString).txt"
    defer { try? FileManager.default.removeItem(atPath: tempInput) }
    try prompt.write(toFile: tempInput, atomically: true, encoding: .utf8)

    let shortcut = shortcutName ?? defaultImageShortcut
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
    proc.arguments = ["run", shortcut, "-i", tempInput, "-o", target]
    let stderrPipe = Pipe()
    proc.standardError = stderrPipe
    proc.standardOutput = FileHandle.nullDevice
    try proc.run()
    proc.waitUntilExit()

    guard proc.terminationStatus == 0, FileManager.default.fileExists(atPath: target) else {
        let errText = String(data: stderrPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        throw ServerError("Image generation failed. Create a macOS Shortcut named \"\(shortcut)\" using Image Playground. \(errText)")
    }
    return target
}

// MARK: - MCP Tool Definitions (2025-06-18)

let mcpTools: [[String: Any]] = [
    [
        "name": "redact_pii",
        "description": "100% on-device PII scrubber powered by deterministic rules (IBAN, phone, email, national IDs) plus 3-pass greedy Apple Intelligence NER. Zero bytes leave your Mac. Use mode='pseudonym' to preserve family/party graph links (e.g. 'Person-1 Surname-A') without exposing real identities.",
        "inputSchema": [
            "type": "object",
            "required": ["text"],
            "properties": [
                "text": ["type": "string", "description": "Text to scrub on-device before sending to cloud LLMs or public repos"],
                "mode": [
                    "type": "string",
                    "enum": ["redact", "pseudonym"],
                    "description": "redact (default): replaces PII with '....'. pseudonym: consistent family-preserving aliases."
                ]
            ]
        ]
    ],
    [
        "name": "local_generate",
        "description": "Run Apple's on-device FoundationModels LLM locally with zero cloud egress. Best for short summaries, tagging, classification, and privacy-sensitive text formatting (~3,000 word budget).",
        "inputSchema": [
            "type": "object",
            "required": ["prompt"],
            "properties": [
                "prompt": ["type": "string", "description": "Input text or question for the on-device model"],
                "instructions": ["type": "string", "description": "Optional system instructions"]
            ]
        ]
    ],
    [
        "name": "local_image",
        "description": "Generate an on-device illustration using Apple Image Playground via a macOS Shortcut bridge. Returns the saved PNG path.",
        "inputSchema": [
            "type": "object",
            "required": ["prompt"],
            "properties": [
                "prompt": ["type": "string", "description": "Visual description"],
                "output": ["type": "string", "description": "Optional absolute PNG output path"],
                "shortcut": ["type": "string", "description": "Optional macOS Shortcut name (defaults to APPLE_FOUNDATION_IMAGE_SHORTCUT)"]
            ]
        ]
    ]
]

func dispatchTool(_ name: String, _ args: [String: Any]) async throws -> String {
    func requiredString(_ key: String) throws -> String {
        guard let value = args[key] as? String, !value.isEmpty else {
            throw ServerError("Missing required string argument '\(key)'")
        }
        return value
    }
    switch name {
    case "local_generate":
        return try await localGenerate(prompt: try requiredString("prompt"), instructions: args["instructions"] as? String)
    case "redact_pii":
        let pseudo = (args["mode"] as? String) == "pseudonym"
        let (clean, count) = try await redactPII(try requiredString("text"), pseudonym: pseudo)
        return clean + "\n\n[redacted items: \(count)]"
    case "local_image":
        let saved = try generateLocalImage(
            prompt: try requiredString("prompt"),
            outputPath: args["output"] as? String,
            shortcutName: args["shortcut"] as? String
        )
        return "Image saved: \(saved)"
    default:
        throw ServerError("Unknown tool: \(name)")
    }
}

func writeJSONLine(_ message: [String: Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: message) else { return }
    FileHandle.standardOutput.write(data + Data("\n".utf8))
}

// MARK: - Standalone CLI Mode (pipe-friendly for scripts, git hooks, and shell workflows)
//   apple-foundation-mcp names [file]       List detected personal names (one per line)
//   apple-foundation-mcp redact [file]      Scrub names & structured PII to "...."
//   apple-foundation-mcp pseudonym [file]   Consistent relationship-preserving aliases ("Person-1 Surname-A")
//   apple-foundation-mcp generate [file]    On-device Apple Intelligence completion
func runCLI(_ args: [String]) async -> Int32 {
    let cmd = args[0]
    if cmd == "--help" || cmd == "-h" {
        print("Usage: apple-foundation-mcp [names|redact|pseudonym|generate [file]]\nRun with no arguments to start the MCP stdio server.")
        return 0
    }
    guard ["names", "redact", "pseudonym", "generate"].contains(cmd) else {
        FileHandle.standardError.write(Data("Usage: apple-foundation-mcp names|redact|pseudonym|generate [file]\n".utf8))
        return 1
    }
    let input: String
    if args.count > 1 {
        guard let content = try? String(contentsOfFile: args[1], encoding: .utf8) else {
            FileHandle.standardError.write(Data("Could not read file: \(args[1])\n".utf8))
            return 1
        }
        input = content
    } else {
        input = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
    }
    do {
        let output: String
        switch cmd {
        case "names": output = try await detectPersonNames(input).joined(separator: "\n")
        case "redact": output = try await redactPII(input, pseudonym: false).0
        case "pseudonym": output = try await redactPII(input, pseudonym: true).0
        default: output = try await localGenerate(prompt: input, instructions: nil)
        }
        print(output)
        return 0
    } catch {
        FileHandle.standardError.write(Data("Error: \(error)\n".utf8))
        return error is ServerError ? 2 : 1
    }
}

@main struct AppleFoundationMCPServer {
    static func main() async {
        if CommandLine.arguments.count > 1 {
            exit(await runCLI(Array(CommandLine.arguments.dropFirst())))
        }
        while let line = readLine() {
            guard let data = line.data(using: .utf8),
                  let req = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let method = req["method"] as? String else { continue }
            guard let id = req["id"] else { continue } // Notifications require no response
            let params = req["params"] as? [String: Any] ?? [:]
            var reply: [String: Any] = ["jsonrpc": "2.0", "id": id]
            switch method {
            case "initialize":
                reply["result"] = [
                    "protocolVersion": params["protocolVersion"] as? String ?? "2025-06-18",
                    "capabilities": ["tools": [:]],
                    "serverInfo": ["name": "apple-foundation-mcp", "version": "0.1.0"]
                ]
            case "ping":
                reply["result"] = [:] as [String: Any]
            case "tools/list":
                reply["result"] = ["tools": mcpTools]
            case "tools/call":
                do {
                    let text = try await dispatchTool(
                        params["name"] as? String ?? "",
                        params["arguments"] as? [String: Any] ?? [:]
                    )
                    reply["result"] = ["content": [["type": "text", "text": text]]]
                } catch {
                    reply["result"] = ["content": [["type": "text", "text": "Error: \(error)"]], "isError": true]
                }
            default:
                reply["error"] = ["code": -32601, "message": "Method not found: \(method)"]
            }
            writeJSONLine(reply)
        }
    }
}
