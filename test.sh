#!/bin/sh
# End-to-end MCP stdio & CLI test suite for apple-foundation-mcp (runs on Apple Silicon with macOS 26+ Apple Intelligence).
set -eu
cd "$(dirname "$0")"
if [ ! -x ./apple-foundation-mcp ]; then
  ./build.sh
fi
python3 - <<'PY'
import collections, json, re, subprocess, tempfile
from pathlib import Path

FAMILY_SAMPLE = (
    "Mehmet Yilmaz was born in 1890 in Trabzon. His son Ahmet Yilmaz married Fatma Kaya.\n"
    "Ayse Yilmaz, daughter of Ahmet Yilmaz and Fatma Kaya, was born in 1952."
)
LEGAL_SAMPLE = (
    "Plaintiff Ahmet Yilmaz (ID 10000000146) filed against Mehmet Kaya.\n"  # is-it-trash: ignore
    "IBAN: TR33 0006 1005 1978 6457 8413 26, email demo@example.org.\n"  # is-it-trash: ignore
    "Supreme Court 3rd Civil Chamber precedent applies."
)

msgs = [
    {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "test", "version": "0"}}},
    {"jsonrpc": "2.0", "method": "notifications/initialized"},
    {"jsonrpc": "2.0", "id": 2, "method": "tools/list"},
    {"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {"name": "local_generate", "arguments": {"prompt": "Define zero-trust architecture in one sentence."}}},
    {"jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": {"name": "redact_pii", "arguments": {"text": LEGAL_SAMPLE}}},
    {"jsonrpc": "2.0", "id": 5, "method": "tools/call", "params": {"name": "redact_pii", "arguments": {}}},
    {"jsonrpc": "2.0", "id": 6, "method": "unknown_method"},
    {"jsonrpc": "2.0", "id": 7, "method": "tools/call", "params": {"name": "redact_pii", "arguments": {"mode": "pseudonym", "text": FAMILY_SAMPLE}}},
]

proc = subprocess.run(
    ["./apple-foundation-mcp"],
    input="\n".join(json.dumps(m) for m in msgs) + "\n",
    capture_output=True,
    text=True,
    timeout=240,
    check=True,
)
r = {x["id"]: x for x in map(json.loads, proc.stdout.strip().splitlines())}
assert set(r) == {1, 2, 3, 4, 5, 6, 7}, r.keys()
assert r[1]["result"]["serverInfo"]["name"] == "apple-foundation-mcp"
assert [t["name"] for t in r[2]["result"]["tools"]] == ["redact_pii", "local_generate", "local_image"]

gen = r[3]["result"]["content"][0]["text"]
assert len(gen) > 10 and not r[3]["result"].get("isError"), gen

redacted = r[4]["result"]["content"][0]["text"]
for secret in ["Ahmet Yilmaz", "Mehmet Kaya", "10000000146", "TR33", "demo@example.org"]:  # is-it-trash: ignore
    assert secret not in redacted, (secret, redacted)
assert "Supreme Court" in redacted, redacted
assert r[5]["result"]["isError"] is True
assert r[6]["error"]["code"] == -32601

pseudo = r[7]["result"]["content"][0]["text"]
for real in ["Yilmaz", "Kaya", "Mehmet", "Ahmet", "Fatma", "Ayse"]:
    assert real not in pseudo, (real, pseudo)
surnames = collections.Counter(re.findall(r"Surname-[A-Z]", pseudo))
assert surnames.most_common(1)[0][1] >= 3, pseudo
assert "1890" in pseudo and "Trabzon" in pseudo, pseudo

# Standalone CLI mode tests
run_cli = lambda *a, **k: subprocess.run(["./apple-foundation-mcp", *a], capture_output=True, text=True, timeout=120, **k)
names = run_cli("names", input=FAMILY_SAMPLE).stdout.splitlines()
assert any("Fatma Kaya" in n for n in names), names

with tempfile.TemporaryDirectory() as td:
    sample_file = Path(td) / "sample.txt"
    sample_file.write_text(FAMILY_SAMPLE, encoding="utf-8")
    out_redact = run_cli("redact", str(sample_file)).stdout
    assert "Yilmaz" not in out_redact
assert run_cli("invalid_cmd").returncode == 1
assert run_cli("names", "/nonexistent/path.txt").returncode == 1
print("local_generate:", gen)
print("redact_pii (pseudonym):\n" + pseudo)
print("ALL MCP + CLI TESTS PASSED")
PY
