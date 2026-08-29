#!/usr/bin/env python3
"""Verify portable source syntax and the immutable audit evidence."""

from __future__ import annotations

import ast
import hashlib
import json
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path


AUDIT_SHA256 = "380578966f1004299739f15fdda0c070acd366225008e962da00a8d29e27c3d2"
AUDIT_FILENAME = f"OneView-Principal-Audit-2026-08-28.sha256-{AUDIT_SHA256}.md"
AUDIT_BYTES = 113965
AUDIT_LINES = 850
MANIFEST_SHA256 = "5a5def904aaf1bbc87d7a1639d1f0c3defc7d87f0c44eb481bdd1d4293378902"
SUMS_SHA256 = "4ff4d05dd1b13bdec23c839520e663c8f6bea5b41b69503be073a512eb436701"


class ContractError(RuntimeError):
    pass


def require(condition: bool, message: str) -> None:
    if not condition:
        raise ContractError(message)


def parse_python(source: str, label: str) -> None:
    try:
        ast.parse(source, filename=label)
    except SyntaxError as error:
        raise ContractError(
            f"invalid Python in {label}:{error.lineno}: {error.msg}"
        ) from error


def parse_json(source: str, label: str) -> object:
    try:
        return json.loads(source)
    except json.JSONDecodeError as error:
        raise ContractError(
            f"invalid JSON in {label}:{error.lineno}: {error.msg}"
        ) from error


def tracked_files(root: Path) -> list[Path]:
    result = subprocess.run(
        ["git", "-C", str(root), "ls-files", "-z"],
        check=True,
        capture_output=True,
    )
    return [
        root / value.decode("utf-8") for value in result.stdout.split(b"\0") if value
    ]


def verify_source_syntax(root: Path) -> tuple[int, int]:
    files = tracked_files(root)
    python_files = sorted(
        path
        for path in (root / "scripts").rglob("*.py")
        if not {"node_modules", "__pycache__"}.intersection(path.parts)
    )
    json_files = [path for path in files if path.suffix == ".json"]
    require(python_files, "tracked scripts contain no Python sources")
    require(json_files, "repository contains no tracked JSON contracts")
    for path in python_files:
        parse_python(path.read_text(encoding="utf-8"), str(path.relative_to(root)))
    for path in json_files:
        parse_json(path.read_text(encoding="utf-8"), str(path.relative_to(root)))
    return len(python_files), len(json_files)


def verify_audit_evidence(evidence: Path) -> None:
    manifest_path = evidence / "EVIDENCE-MANIFEST.json"
    sums_path = evidence / "SHA256SUMS"
    manifest_bytes = manifest_path.read_bytes()
    sums_bytes = sums_path.read_bytes()
    require(
        hashlib.sha256(manifest_bytes).hexdigest() == MANIFEST_SHA256,
        "immutable audit manifest changed",
    )
    require(
        hashlib.sha256(sums_bytes).hexdigest() == SUMS_SHA256,
        "immutable audit checksum ledger changed",
    )
    manifest = parse_json(manifest_bytes.decode("utf-8"), manifest_path.name)
    require(isinstance(manifest, dict), "audit manifest must be an object")
    require(manifest.get("schemaVersion") == 1, "audit manifest schema changed")
    require(
        manifest.get("artifactKind") == "immutable-audit-evidence",
        "audit manifest kind changed",
    )
    source = manifest.get("source")
    snapshot = manifest.get("snapshot")
    require(isinstance(source, dict), "audit source receipt is missing")
    require(isinstance(snapshot, dict), "audit snapshot receipt is missing")
    require(source.get("sha256") == AUDIT_SHA256, "audit source identity changed")
    require(snapshot.get("path") == AUDIT_FILENAME, "audit snapshot filename changed")
    require(snapshot.get("sha256") == AUDIT_SHA256, "audit snapshot identity changed")
    require(snapshot.get("bytes") == AUDIT_BYTES, "audit snapshot byte receipt changed")
    require(snapshot.get("lines") == AUDIT_LINES, "audit snapshot line receipt changed")

    snapshot_bytes = (evidence / AUDIT_FILENAME).read_bytes()
    require(len(snapshot_bytes) == AUDIT_BYTES, "immutable audit byte count changed")
    require(
        snapshot_bytes.count(b"\n") == AUDIT_LINES, "immutable audit line count changed"
    )
    require(
        hashlib.sha256(snapshot_bytes).hexdigest() == AUDIT_SHA256,
        "immutable audit content changed",
    )
    expected_sum = f"{AUDIT_SHA256}  {AUDIT_FILENAME}\n"
    require(sums_bytes.decode("utf-8") == expected_sum, "audit checksum ledger changed")


def verify_repository(root: Path) -> tuple[int, int]:
    counts = verify_source_syntax(root)
    verify_audit_evidence(root / "docs/audits/2026-08-28-principal/evidence")
    return counts


def self_test(root: Path) -> None:
    verify_repository(root)
    failures = [
        ("malformed Python", lambda: parse_python("if True print('x')", "broken.py")),
        ("malformed JSON", lambda: parse_json('{"open": true', "broken.json")),
    ]
    for label, operation in failures:
        try:
            operation()
        except ContractError:
            continue
        raise ContractError(f"self-test accepted {label}")

    source = root / "docs/audits/2026-08-28-principal/evidence"
    mutations = [
        (AUDIT_FILENAME, "snapshot"),
        ("EVIDENCE-MANIFEST.json", "manifest"),
        ("SHA256SUMS", "checksum ledger"),
    ]
    for filename, label in mutations:
        with tempfile.TemporaryDirectory(
            prefix="oneview-audit-self-test-"
        ) as temporary:
            evidence = Path(temporary) / "evidence"
            shutil.copytree(source, evidence)
            path = evidence / filename
            path.write_bytes(path.read_bytes() + b"mutation")
            try:
                verify_audit_evidence(evidence)
            except ContractError:
                continue
            raise ContractError(f"self-test accepted a mutated audit {label}")


def main() -> int:
    root = Path(__file__).resolve().parent.parent
    try:
        if sys.argv[1:] == ["--self-test"]:
            self_test(root)
            print("Portable source mutation self-test passed")
        elif not sys.argv[1:]:
            python_count, json_count = verify_repository(root)
            print(
                f"Portable source contracts verified: {python_count} Python, "
                f"{json_count} JSON, immutable audit {AUDIT_SHA256}"
            )
        else:
            raise ContractError("usage: verify-source-preflight.py [--self-test]")
    except (ContractError, OSError, subprocess.CalledProcessError) as error:
        print(f"Portable source contract failed: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
