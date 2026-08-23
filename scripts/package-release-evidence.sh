#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
ACTION="${1:-collect}"
OUTPUT="${2:-$ROOT/Build/ReleaseEvidence}"
COMMIT="${ONEVIEW_RELEASE_EVIDENCE_COMMIT:-$(git -C "$ROOT" rev-parse --verify HEAD)}"

/usr/bin/python3 - "$ACTION" "$ROOT" "$OUTPUT" "$COMMIT" <<'PY'
import hashlib
import json
import shutil
import sys
import tempfile
from pathlib import Path

KINDS = {
    "raster": Path("Build/Benchmarks/latest.json"),
    "diagram": Path("Build/Benchmarks/diagram-renderer-latest.json"),
    "text": Path("Build/Benchmarks/text-document-latest.json"),
    "native": Path("Build/Benchmarks/native-presentations-latest.json"),
    "parity": Path("Build/Benchmarks/presentation-parity-latest.json"),
    "fidelity": Path("Build/Benchmarks/presentation-fidelity-latest.json"),
    "presentationTrace": Path("Build/Benchmarks/presentation-trace/receipt.json"),
}
MANIFEST_NAME = "ReleasePerformanceEvidence.json"
BUDGET_PATH = Path("Sources/OneView/Resources/ReleasePerformanceBudgets.json")


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def require_hash(value: object, label: str) -> str:
    if not isinstance(value, str) or len(value) != 64:
        raise ValueError(f"{label} is not a SHA-256 value")
    try:
        int(value, 16)
    except ValueError as error:
        raise ValueError(f"{label} is not hexadecimal") from error
    return value.lower()


def require_commit(value: object, expected: str) -> str:
    if not isinstance(value, str) or len(value) not in (40, 64):
        raise ValueError("receipt source commit is invalid")
    try:
        int(value, 16)
    except ValueError as error:
        raise ValueError("receipt source commit is not hexadecimal") from error
    if value.lower() != expected.lower():
        raise ValueError(f"receipt belongs to {value}, expected {expected}")
    return value.lower()


def budget_identity(repository: Path) -> tuple[int, str]:
    data = (repository / BUDGET_PATH).read_bytes()
    manifest = json.loads(data)
    version = manifest.get("schemaVersion")
    if not isinstance(version, int) or version <= 0:
        raise ValueError("release performance budget schema is invalid")
    return version, sha256(data)


def receipt_entry(
    kind: str,
    data: bytes,
    expected_commit: str,
    budget_version: int,
    budget_hash: str,
    file_name: str,
) -> dict:
    receipt = json.loads(data)
    identity = receipt.get("identity")
    if not isinstance(identity, dict):
        raise ValueError(f"{kind} receipt has no identity")
    if identity.get("budgetSchemaVersion") != budget_version:
        raise ValueError(f"{kind} receipt uses another budget schema")
    if require_hash(identity.get("budgetHash"), f"{kind} budget hash") != budget_hash:
        raise ValueError(f"{kind} receipt uses another release budget")
    commit = require_commit(identity.get("commit"), expected_commit)
    corpus_hash = require_hash(identity.get("corpusHash"), f"{kind} corpus hash")
    return {
        "kind": kind,
        "file": file_name,
        "bytes": len(data),
        "sha256": sha256(data),
        "corpusHash": corpus_hash,
        "commit": commit,
    }


def collect(repository: Path, output: Path, commit: str) -> None:
    require_commit(commit, commit)
    budget_version, budget_hash = budget_identity(repository)
    if output.exists():
        shutil.rmtree(output)
    receipts_dir = output / "Receipts"
    receipts_dir.mkdir(parents=True)
    entries = []
    for kind, relative_path in KINDS.items():
        source = repository / relative_path
        if not source.is_file():
            raise FileNotFoundError(f"missing {kind} release receipt: {source}")
        data = source.read_bytes()
        file_name = f"Receipts/{kind}.json"
        entries.append(receipt_entry(
            kind,
            data,
            commit,
            budget_version,
            budget_hash,
            file_name,
        ))
        (output / file_name).write_bytes(data)
    manifest = {
        "schemaVersion": 1,
        "sourceCommit": commit.lower(),
        "budgetSchemaVersion": budget_version,
        "budgetSHA256": budget_hash,
        "receipts": sorted(entries, key=lambda item: item["kind"]),
    }
    (output / MANIFEST_NAME).write_text(
        json.dumps(manifest, indent=2, sort_keys=True) + "\n",
        encoding="utf-8",
    )
    verify(repository, output, commit)


def verify(repository: Path, output: Path, commit: str) -> None:
    require_commit(commit, commit)
    budget_version, budget_hash = budget_identity(repository)
    manifest_path = output / MANIFEST_NAME
    if not manifest_path.is_file():
        raise FileNotFoundError(f"missing release evidence manifest: {manifest_path}")
    manifest = json.loads(manifest_path.read_bytes())
    if manifest.get("schemaVersion") != 1:
        raise ValueError("release evidence manifest schema is invalid")
    require_commit(manifest.get("sourceCommit"), commit)
    if manifest.get("budgetSchemaVersion") != budget_version:
        raise ValueError("release evidence manifest uses another budget schema")
    if require_hash(manifest.get("budgetSHA256"), "evidence budget hash") != budget_hash:
        raise ValueError("release evidence manifest uses another release budget")
    entries = manifest.get("receipts")
    if not isinstance(entries, list) or len(entries) != len(KINDS):
        raise ValueError("release evidence has an incomplete receipt set")
    actual_kinds = {entry.get("kind") for entry in entries if isinstance(entry, dict)}
    if actual_kinds != set(KINDS):
        raise ValueError("release evidence has an unknown or missing receipt family")
    for entry in entries:
        kind = entry["kind"]
        expected_file = f"Receipts/{kind}.json"
        if entry.get("file") != expected_file:
            raise ValueError(f"{kind} receipt path is not canonical")
        path = output / expected_file
        data = path.read_bytes()
        rebuilt = receipt_entry(
            kind,
            data,
            commit,
            budget_version,
            budget_hash,
            expected_file,
        )
        if rebuilt != entry:
            raise ValueError(f"{kind} release receipt differs from its evidence manifest")
    files = {
        path.relative_to(output).as_posix()
        for path in output.rglob("*")
        if path.is_file()
    }
    expected_files = {MANIFEST_NAME} | {f"Receipts/{kind}.json" for kind in KINDS}
    if files != expected_files:
        raise ValueError("release evidence directory contains unowned files")


def self_test() -> None:
    commit = "a" * 40
    with tempfile.TemporaryDirectory(prefix="oneview-release-evidence-") as temporary:
        repository = Path(temporary) / "repository"
        output = Path(temporary) / "evidence"
        budget = repository / BUDGET_PATH
        budget.parent.mkdir(parents=True)
        budget.write_text('{"schemaVersion":1}\n', encoding="utf-8")
        budget_hash = sha256(budget.read_bytes())
        for index, relative_path in enumerate(KINDS.values()):
            path = repository / relative_path
            path.parent.mkdir(parents=True, exist_ok=True)
            receipt = {
                "identity": {
                    "budgetSchemaVersion": 1,
                    "budgetHash": budget_hash,
                    "corpusHash": f"{index + 1:064x}",
                    "commit": commit,
                },
                "measurement": index,
            }
            path.write_text(json.dumps(receipt), encoding="utf-8")
        collect(repository, output, commit)
        verify(repository, output, commit)
        tampered = output / "Receipts/raster.json"
        tampered.write_bytes(tampered.read_bytes() + b" ")
        try:
            verify(repository, output, commit)
        except ValueError:
            pass
        else:
            raise AssertionError("tampered release receipt was accepted")
        collect(repository, output, commit)
        receipt = json.loads((repository / KINDS["text"]).read_bytes())
        receipt["identity"]["commit"] = "b" * 40
        (repository / KINDS["text"]).write_text(json.dumps(receipt), encoding="utf-8")
        try:
            collect(repository, output, commit)
        except ValueError:
            pass
        else:
            raise AssertionError("receipt from another source commit was accepted")


action = sys.argv[1]
repository = Path(sys.argv[2]).resolve()
output = Path(sys.argv[3]).resolve()
commit = sys.argv[4]
if action == "collect":
    collect(repository, output, commit)
    print(f"Release performance evidence: {output}")
elif action == "verify":
    verify(repository, output, commit)
    print(f"Release performance evidence verified: {output}")
elif action == "--self-test":
    self_test()
    print("Release performance evidence self-test passed")
else:
    raise SystemExit("usage: package-release-evidence.sh [collect|verify|--self-test] [directory]")
PY
