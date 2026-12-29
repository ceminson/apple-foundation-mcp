# apple-foundation-mcp

> **~290 lines of pure Swift. ~166 KB native binary. Zero dependencies. Expose Apple's on-device `FoundationModels` (Apple Intelligence) LLM, relationship-preserving PII pseudonymizer, and Image Playground directly to Claude Code, Antigravity, Cursor, and any MCP client — with 0 bytes leaving your Mac.**

[![CI](https://github.com/ceminson/apple-foundation-mcp/actions/workflows/ci.yml/badge.svg)](https://github.com/ceminson/apple-foundation-mcp/actions/workflows/ci.yml)
[![Swift](https://img.shields.io/badge/Swift-pure%20stdlib%20%2B%20FoundationModels-211B16?style=flat)](main.swift)
[![macOS 26+](https://img.shields.io/badge/macOS-26%2B%20Apple%20Silicon-54473D?style=flat)](build.sh)
[![License: MIT](https://img.shields.io/badge/license-MIT-B0180E?style=flat)](LICENSE)

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/architecture-dark.svg" />
    <source media="(prefers-color-scheme: light)" srcset="assets/architecture.svg" />
    <img src="assets/architecture.svg" alt="apple-foundation-mcp On-Device Apple Silicon Architecture" width="100%" />
  </picture>
</p>

---

## Why This Exists

Before sending legal briefs, archival records, family histories, or private notes to cloud LLMs, you need to strip real identities **without breaking who is related to whom** — and without installing a 4 GB local model runner.

macOS 26+ on Apple Silicon already ships a fast on-device LLM via Apple's native **`FoundationModels`** framework. `apple-foundation-mcp` wraps it into a **single compiled Swift binary** that speaks both **MCP `stdio` (JSON-RPC 2.0, `2025-06-18`)** and **Unix pipe CLI**.

### Three Built-In Tools

1. **`redact_pii` (`mode: "redact" | "pseudonym"`)**
   - Layer 1 (Deterministic Regex): Scrubs IBANs, 11-digit national IDs, phone numbers, and email addresses instantly.
   - Layer 2 (3-Pass Greedy On-Device NER): Splits text by sentence (`4x` concurrent `TaskGroup`), asks `SystemLanguageModel` with `.greedy` sampling **only** for exact person names, and performs exact word-boundary replacement in Swift code — so the LLM can **never rewrite or hallucinate your surrounding prose**.
   - **Relationship-Preserving Pseudonyms (`mode="pseudonym"`):** Maps *"Mehmet Yilmaz"* -> `Person-1 Surname-A` and *"Ahmet Yilmaz"* -> `Person-2 Surname-A`. Shared surnames receive the same letter so kinship and party structures stay readable for downstream cloud reasoning while real names never leave your Mac.
2. **`local_generate`**
   - Runs Apple's on-device `SystemLanguageModel` for fast, zero-cost summaries, tagging, classification, and formatting (~3,000-word budget).
3. **`local_image`**
   - Bridges macOS `/usr/bin/shortcuts` to generate local illustrations via Apple Image Playground and returns the PNG path.

---

## Quickstart (30 Seconds)

**Requirements:** Apple Silicon Mac running **macOS 26+** with Apple Intelligence enabled and Xcode / Swift Command Line Tools installed.

```bash
git clone https://github.com/ceminson/apple-foundation-mcp.git
cd apple-foundation-mcp
./build.sh
./test.sh
```

### Connect to Claude Code / Antigravity / Cursor / Claude Desktop

Add this to your MCP configuration (`mcp_config.json`, `claude_desktop_config.json`, or `.mcp.json`):

```json
{
  "mcpServers": {
    "apple-foundation": {
      "command": "/absolute/path/to/apple-foundation-mcp"
    }
  }
}
```

Or register directly in Claude Code:

```bash
claude mcp add apple-foundation -- /absolute/path/to/apple-foundation-mcp
```

---

## Standalone Unix CLI Mode

Pass a subcommand to use the exact same binary in shell scripts, git pre-commit hooks, or Finder Quick Actions:

```bash
# Scrub PII from stdin or a file
cat brief.txt | ./apple-foundation-mcp redact

# Keep family / party relationships intact while stripping real identities
./apple-foundation-mcp pseudonym notes.txt

# Extract personal names (one per line)
./apple-foundation-mcp names notes.txt

# One-shot on-device generation
echo "Summarize zero-trust principles in 2 bullets" | ./apple-foundation-mcp generate
```

Exit codes: `0` success, `1` usage/IO error, `2` Apple Intelligence model unavailable.

---

## Optional: Enable `local_image` (Image Playground)

1. Open macOS **Shortcuts** and create a Shortcut named `Local Image Generate` (or set `APPLE_FOUNDATION_IMAGE_SHORTCUT`).
2. Add the **Create Image** (Image Playground) action accepting Shortcut Input and outputting the image.
3. Call `local_image` from your MCP client.

---

## Honest Scope & Limitations

- On-device NER is strong on capitalized personal names across sentence boundaries, but small local models can still miss lowercase-only names or rare transliterations. Pair `redact_pii` with deterministic guards like [kvkk-ai-guard](https://github.com/ceminson/kvkk-ai-guard) for defense in depth.
- `FoundationModels` runs strictly on Apple Silicon Macs with macOS 26+ and Apple Intelligence enabled.

---

## License

MIT License — Copyright (c) 2026 [Cagri Eminoglu](https://github.com/ceminson).
