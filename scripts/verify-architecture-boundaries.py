#!/usr/bin/env python3
"""Verify first-party size and explicit Swift concurrency boundaries."""

from __future__ import annotations

import json
import re
import sys
import tempfile
from dataclasses import dataclass
from pathlib import Path


SOURCE_EXTENSIONS = {".swift", ".js", ".mjs", ".py", ".sh"}
EXCLUDED_PARTS = {".build", "Build", "Vendor", "node_modules", "dist", "generated"}
GENERATED_RENDERER = Path("Sources/OneView/Resources/DocumentRenderer")
MAXIMUM_FIRST_PARTY_LINES = 450
UNCHECKED_PATTERN = re.compile(
    r"\b(?:class|struct)\s+([A-Za-z_][A-Za-z0-9_]*)[^\n]*@unchecked Sendable"
)
TEST_FOREGROUND_ACTIVATION_PATTERNS = (
    re.compile(r"\.setActivationPolicy\s*\(\s*\.(?:regular|accessory)\s*\)"),
    re.compile(r"\b(?:NSApp|NSApplication\.shared|application)\.activate\s*\("),
)
ALLOWED_CATEGORIES = {
    "immutableCoreGraphicsValue",
    "immutableAVFoundationValue",
    "lockProtectedRegistry",
    "serialExecutorNativeEngine",
    "testSynchronizationProbe",
}


@dataclass(frozen=True, order=True)
class SendableBoundary:
    path: str
    declaration: str


class BoundaryFailure(RuntimeError):
    pass


def first_party_files(root: Path) -> list[Path]:
    files: list[Path] = []
    for base in ("Sources", "Tests", "scripts"):
        directory = root / base
        if not directory.exists():
            continue
        for path in directory.rglob("*"):
            if not path.is_file() or path.suffix not in SOURCE_EXTENSIONS:
                continue
            relative = path.relative_to(root)
            if any(part in EXCLUDED_PARTS for part in relative.parts):
                continue
            if relative.is_relative_to(GENERATED_RENDERER):
                continue
            files.append(path)
    return sorted(files)


def read_manifest(root: Path, manifest_path: Path) -> dict[SendableBoundary, dict[str, str]]:
    payload = json.loads((root / manifest_path).read_text(encoding="utf-8"))
    if payload.get("schemaVersion") != 1 or not isinstance(payload.get("boundaries"), list):
        raise BoundaryFailure("unchecked Sendable manifest must use schema version 1")
    entries: dict[SendableBoundary, dict[str, str]] = {}
    for raw in payload["boundaries"]:
        if not isinstance(raw, dict):
            raise BoundaryFailure("unchecked Sendable manifest entry is not an object")
        boundary = SendableBoundary(str(raw.get("path", "")), str(raw.get("declaration", "")))
        category = str(raw.get("category", ""))
        contract = str(raw.get("contract", "")).strip()
        evidence = str(raw.get("evidence", ""))
        if not boundary.path or not boundary.declaration or boundary in entries:
            raise BoundaryFailure(f"duplicate or incomplete unchecked boundary: {boundary}")
        if category not in ALLOWED_CATEGORIES or not contract:
            raise BoundaryFailure(f"unchecked boundary lacks a supported contract: {boundary}")
        if not (root / evidence).is_file():
            raise BoundaryFailure(f"unchecked boundary evidence is missing: {evidence}")
        if boundary.path.startswith("Tests/") != (category == "testSynchronizationProbe"):
            raise BoundaryFailure(f"test-only unchecked category mismatch: {boundary}")
        entries[boundary] = raw
    return entries


def scan_unchecked_boundaries(root: Path) -> set[SendableBoundary]:
    boundaries: set[SendableBoundary] = set()
    for base in ("Sources", "Tests", "scripts"):
        for path in sorted((root / base).rglob("*.swift")):
            text = path.read_text(encoding="utf-8")
            for line_number, line in enumerate(text.splitlines(), 1):
                if "@unchecked Sendable" not in line:
                    continue
                match = UNCHECKED_PATTERN.search(line)
                if match is None:
                    raise BoundaryFailure(
                        f"cannot identify unchecked declaration at {path.relative_to(root)}:{line_number}"
                    )
                boundaries.add(SendableBoundary(str(path.relative_to(root)), match.group(1)))
    return boundaries


def verify(root: Path, manifest_path: Path) -> None:
    failures: list[str] = []
    for path in first_party_files(root):
        relative = path.relative_to(root)
        text = path.read_text(encoding="utf-8")
        line_count = len(text.splitlines())
        if line_count > MAXIMUM_FIRST_PARTY_LINES:
            failures.append(f"{relative} has {line_count} lines; limit is {MAXIMUM_FIRST_PARTY_LINES}")
        if path.suffix == ".swift" and "nonisolated(unsafe)" in text:
            failures.append(f"{relative} contains nonisolated(unsafe)")
        if relative.parts[0] == "Tests" and path.suffix == ".swift":
            for line_number, line in enumerate(text.splitlines(), 1):
                if any(pattern.search(line) for pattern in TEST_FOREGROUND_ACTIVATION_PATTERNS):
                    failures.append(
                        f"{relative}:{line_number} can activate the test host in the foreground"
                    )

    expected = set(read_manifest(root, manifest_path))
    actual = scan_unchecked_boundaries(root)
    for boundary in sorted(actual - expected):
        failures.append(f"unclassified @unchecked Sendable: {boundary.path}:{boundary.declaration}")
    for boundary in sorted(expected - actual):
        failures.append(f"stale @unchecked Sendable manifest entry: {boundary.path}:{boundary.declaration}")

    for retired in (
        "scripts/analyze-presentation-trace.swift",
        "scripts/sample-oneview-idle-cpu.swift",
    ):
        if (root / retired).exists():
            failures.append(f"retired monolithic path still exists: {retired}")
    if failures:
        raise BoundaryFailure("\n".join(failures))


def self_test() -> None:
    with tempfile.TemporaryDirectory(prefix="oneview-architecture-boundary-") as directory:
        root = Path(directory)
        (root / "Sources").mkdir()
        (root / "Tests").mkdir()
        (root / "scripts").mkdir()
        source = root / "Sources/Registry.swift"
        evidence = root / "Tests/RegistryTests.swift"
        manifest = root / "scripts/unchecked.json"
        source.write_text("final class Registry: @unchecked Sendable {}\n", encoding="utf-8")
        evidence.write_text("struct RegistryTests {}\n", encoding="utf-8")
        manifest.write_text(json.dumps({
            "schemaVersion": 1,
            "boundaries": [{
                "path": "Sources/Registry.swift",
                "declaration": "Registry",
                "category": "lockProtectedRegistry",
                "contract": "State is accessed under the owner lock.",
                "evidence": "Tests/RegistryTests.swift",
            }],
        }), encoding="utf-8")
        verify(root, Path("scripts/unchecked.json"))

        cases = {
            "oversized source": "\n" * MAXIMUM_FIRST_PARTY_LINES + "let overflow = true\n",
            "unsafe isolation": "nonisolated(unsafe) var value = 0\n",
            "unclassified unchecked declaration": (
                "final class Registry: @unchecked Sendable {}\n"
                "final class SecondRegistry: @unchecked Sendable {}\n"
            ),
        }
        original = source.read_text(encoding="utf-8")
        for label, mutation in cases.items():
            source.write_text(mutation, encoding="utf-8")
            try:
                verify(root, Path("scripts/unchecked.json"))
            except BoundaryFailure:
                pass
            else:
                raise BoundaryFailure(f"self-test accepted {label}")
        source.write_text(original, encoding="utf-8")

        evidence_original = evidence.read_text(encoding="utf-8")
        for label, mutation in {
            "regular test application": "NSApplication.shared.setActivationPolicy(.regular)\n",
            "active test application": "NSApp.activate()\n",
        }.items():
            evidence.write_text(mutation, encoding="utf-8")
            try:
                verify(root, Path("scripts/unchecked.json"))
            except BoundaryFailure:
                pass
            else:
                raise BoundaryFailure(f"self-test accepted {label}")
        evidence.write_text(evidence_original, encoding="utf-8")
    print("Architecture boundary self-test passed")


def main() -> None:
    root = Path(__file__).resolve().parent.parent
    if sys.argv[1:] == ["--self-test"]:
        self_test()
        return
    if sys.argv[1:]:
        raise SystemExit("usage: verify-architecture-boundaries.py [--self-test]")
    try:
        verify(root, Path("scripts/unchecked-sendable-boundaries.json"))
    except BoundaryFailure as error:
        raise SystemExit(str(error)) from error
    print("First-party architecture boundaries verified")


if __name__ == "__main__":
    main()
