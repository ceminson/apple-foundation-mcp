#!/bin/sh
set -eu
cd "$(dirname "$0")"
swiftc -parse-as-library -O main.swift -o apple-foundation-mcp
echo "Built $(pwd)/apple-foundation-mcp ($(wc -c < apple-foundation-mcp | tr -d ' ') bytes)"
