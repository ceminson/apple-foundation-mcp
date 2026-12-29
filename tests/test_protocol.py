"""Cross-platform protocol, source-contract, and asset verification tests for apple-foundation-mcp."""

from __future__ import annotations

import unittest
import xml.etree.ElementTree as ET
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


class TestAppleFoundationMCP(unittest.TestCase):
    def test_swift_source_declares_all_mcp_tools_and_protocol(self) -> None:
        src = (ROOT / "main.swift").read_text(encoding="utf-8")
        for marker in (
            "import Foundation",
            "import FoundationModels",
            '"name": "redact_pii"',
            '"name": "local_generate"',
            '"name": "local_image"',
            '"2025-06-18"',
            "Person-",
            "Surname-",
        ):
            self.assertIn(marker, src)

    def test_svg_assets_are_valid_xml(self) -> None:
        svgs = list((ROOT / "assets").glob("*.svg"))
        self.assertGreaterEqual(len(svgs), 1)
        for svg in svgs:
            ET.parse(svg)

    def test_scripts_exist(self) -> None:
        self.assertTrue((ROOT / "build.sh").exists())
        self.assertTrue((ROOT / "test.sh").exists())


if __name__ == "__main__":
    unittest.main()
