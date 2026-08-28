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
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Callable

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
MANIFEST_SCHEMA_VERSION = 2
FAMILY_VERDICT_VERSION = 1
BUDGET_SOURCE = Path("Sources/OneView/Resources/ReleasePerformanceBudgets.json")
FIDELITY_CORPUS_SOURCE = Path("Benchmarks/PresentationFidelityCorpus.json")
TRACE_CORPUS_SOURCE = Path("Build/Benchmarks/presentation-trace/Corpus")
BUDGET_INPUT = Path("Inputs/ReleasePerformanceBudgets.json")
FIDELITY_CORPUS_INPUT = Path("Inputs/PresentationFidelityCorpus.json")
TRACE_CORPUS_INPUT = Path("Inputs/PresentationTraceCorpus")

FamilyVerifier = Callable[[Path, Path, str], None]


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


def source_budget_identity(repository: Path) -> tuple[int, str, bytes]:
    data = (repository / BUDGET_SOURCE).read_bytes()
    manifest = json.loads(data)
    version = manifest.get("schemaVersion")
    if not isinstance(version, int) or version <= 0:
        raise ValueError("release performance budget schema is invalid")
    return version, sha256(data), data


def require_regular_file(path: Path, label: str) -> bytes:
    if path.is_symlink() or not path.is_file():
        raise ValueError(f"{label} is not a regular file")
    return path.read_bytes()


def copy_regular_tree(source: Path, destination: Path, label: str) -> None:
    if source.is_symlink() or not source.is_dir():
        raise ValueError(f"missing {label}: {source}")
    for path in source.rglob("*"):
        if path.is_symlink():
            raise ValueError(f"{label} contains a symlink: {path}")
        if not path.is_dir() and not path.is_file():
            raise ValueError(f"{label} contains a non-file entry: {path}")
    shutil.copytree(source, destination)


def file_entry(output: Path, relative_path: Path) -> dict:
    data = require_regular_file(output / relative_path, relative_path.as_posix())
    return {
        "file": relative_path.as_posix(),
        "bytes": len(data),
        "sha256": sha256(data),
    }


def packaged_input_entries(output: Path) -> list[dict]:
    trace_root = output / TRACE_CORPUS_INPUT
    if trace_root.is_symlink() or not trace_root.is_dir():
        raise ValueError("release evidence has no packaged presentation trace corpus")
    trace_files = sorted(
        path.relative_to(output)
        for path in trace_root.rglob("*")
        if path.is_file() or path.is_symlink()
    )
    if not trace_files:
        raise ValueError("packaged presentation trace corpus is empty")
    if any(part.startswith(".") for path in trace_files for part in path.parts):
        raise ValueError("packaged presentation trace corpus contains a hidden file")
    paths = [BUDGET_INPUT, FIDELITY_CORPUS_INPUT, *trace_files]
    return [file_entry(output, path) for path in paths]


def receipt_entry(
    family: str,
    data: bytes,
    expected_commit: str,
    budget_version: int,
    budget_hash: str,
    file_name: str,
) -> dict:
    receipt = json.loads(data)
    identity = receipt.get("identity")
    if not isinstance(identity, dict):
        raise ValueError(f"{family} receipt has no identity")
    if identity.get("budgetSchemaVersion") != budget_version:
        raise ValueError(f"{family} receipt uses another budget schema")
    if require_hash(identity.get("budgetHash"), f"{family} budget hash") != budget_hash:
        raise ValueError(f"{family} receipt uses another release budget")
    source_commit = require_commit(identity.get("commit"), expected_commit)
    corpus_hash = require_hash(identity.get("corpusHash"), f"{family} corpus hash")
    return {
        "version": FAMILY_VERDICT_VERSION,
        "family": family,
        "passed": True,
        "sourceCommit": source_commit,
        "file": file_name,
        "bytes": len(data),
        "sha256": sha256(data),
        "corpusSHA256": corpus_hash,
        "budgetSHA256": budget_hash,
    }


def run_family_verifier(repository: Path, output: Path, commit: str) -> None:
    subprocess.run(
        [
            str(repository / "scripts/verify-release-evidence-families.sh"),
            str(output),
            commit,
        ],
        cwd=repository,
        check=True,
    )


def collect(
    repository: Path,
    output: Path,
    commit: str,
    family_verifier: FamilyVerifier,
) -> None:
    require_commit(commit, commit)
    budget_version, budget_hash, budget_data = source_budget_identity(repository)
    if output.exists():
        shutil.rmtree(output)
    receipts_dir = output / "Receipts"
    inputs_dir = output / "Inputs"
    receipts_dir.mkdir(parents=True)
    inputs_dir.mkdir()

    entries = []
    for family, relative_path in KINDS.items():
        source = repository / relative_path
        data = require_regular_file(source, f"{family} release receipt")
        file_name = f"Receipts/{family}.json"
        entries.append(receipt_entry(
            family,
            data,
            commit,
            budget_version,
            budget_hash,
            file_name,
        ))
        (output / file_name).write_bytes(data)

    (output / BUDGET_INPUT).write_bytes(budget_data)
    fidelity_data = require_regular_file(
        repository / FIDELITY_CORPUS_SOURCE,
        "presentation fidelity corpus",
    )
    (output / FIDELITY_CORPUS_INPUT).write_bytes(fidelity_data)
    copy_regular_tree(
        repository / TRACE_CORPUS_SOURCE,
        output / TRACE_CORPUS_INPUT,
        "presentation trace corpus",
    )

    manifest = {
        "schemaVersion": MANIFEST_SCHEMA_VERSION,
        "sourceCommit": commit.lower(),
        "budgetSchemaVersion": budget_version,
        "budgetSHA256": budget_hash,
        "inputs": packaged_input_entries(output),
        "receipts": sorted(entries, key=lambda item: item["family"]),
    }
    (output / MANIFEST_NAME).write_text(
        json.dumps(manifest, indent=2, sort_keys=True) + "\n",
        encoding="utf-8",
    )
    verify(repository, output, commit, family_verifier)


def verify(
    repository: Path,
    output: Path,
    commit: str,
    family_verifier: FamilyVerifier,
) -> None:
    require_commit(commit, commit)
    budget_version, budget_hash, budget_data = source_budget_identity(repository)
    manifest_path = output / MANIFEST_NAME
    if not manifest_path.is_file() or manifest_path.is_symlink():
        raise FileNotFoundError(f"missing release evidence manifest: {manifest_path}")
    manifest = json.loads(manifest_path.read_bytes())
    if manifest.get("schemaVersion") != MANIFEST_SCHEMA_VERSION:
        raise ValueError("release evidence manifest schema is invalid")
    require_commit(manifest.get("sourceCommit"), commit)
    if manifest.get("budgetSchemaVersion") != budget_version:
        raise ValueError("release evidence manifest uses another budget schema")
    if require_hash(manifest.get("budgetSHA256"), "evidence budget hash") != budget_hash:
        raise ValueError("release evidence manifest uses another release budget")
    if require_regular_file(output / BUDGET_INPUT, "packaged release budget") != budget_data:
        raise ValueError("packaged release budget differs from the source commit")
    fidelity_data = require_regular_file(
        repository / FIDELITY_CORPUS_SOURCE,
        "source presentation fidelity corpus",
    )
    if require_regular_file(
        output / FIDELITY_CORPUS_INPUT,
        "packaged presentation fidelity corpus",
    ) != fidelity_data:
        raise ValueError("packaged presentation fidelity corpus differs from the source commit")

    rebuilt_inputs = packaged_input_entries(output)
    if manifest.get("inputs") != rebuilt_inputs:
        raise ValueError("release evidence input bytes differ from their manifest")

    entries = manifest.get("receipts")
    if not isinstance(entries, list) or len(entries) != len(KINDS):
        raise ValueError("release evidence has an incomplete receipt set")
    actual_families = {
        entry.get("family")
        for entry in entries
        if isinstance(entry, dict)
    }
    if actual_families != set(KINDS):
        raise ValueError("release evidence has an unknown or missing receipt family")
    for entry in entries:
        family = entry["family"]
        expected_file = f"Receipts/{family}.json"
        if entry.get("file") != expected_file:
            raise ValueError(f"{family} receipt path is not canonical")
        data = require_regular_file(output / expected_file, f"{family} packaged receipt")
        rebuilt = receipt_entry(
            family,
            data,
            commit,
            budget_version,
            budget_hash,
            expected_file,
        )
        if rebuilt != entry:
            raise ValueError(f"{family} release verdict differs from its evidence manifest")

    files = {
        path.relative_to(output).as_posix()
        for path in output.rglob("*")
        if path.is_file() or path.is_symlink()
    }
    expected_files = {
        MANIFEST_NAME,
        *(f"Receipts/{family}.json" for family in KINDS),
        *(entry["file"] for entry in rebuilt_inputs),
    }
    if files != expected_files:
        raise ValueError("release evidence directory contains unowned files")
    directories = {
        path.relative_to(output).as_posix()
        for path in output.rglob("*")
        if path.is_dir() and not path.is_symlink()
    }
    expected_directories = {"Receipts", "Inputs"}
    for entry in rebuilt_inputs:
        for parent in Path(entry["file"]).parents:
            if parent == Path("."):
                break
            expected_directories.add(parent.as_posix())
    if directories != expected_directories:
        raise ValueError("release evidence directory contains unowned directories")

    family_verifier(repository, output, commit.lower())


def expect_failure(label: str, operation: Callable[[], None]) -> None:
    try:
        operation()
    except (FileNotFoundError, ValueError, RuntimeError, subprocess.CalledProcessError):
        return
    raise AssertionError(label)


def self_test() -> None:
    commit = "a" * 40
    with tempfile.TemporaryDirectory(prefix="oneview-release-evidence-") as temporary:
        repository = Path(temporary) / "repository"
        output = Path(temporary) / "evidence"
        budget = repository / BUDGET_SOURCE
        budget.parent.mkdir(parents=True)
        budget.write_text('{"schemaVersion":1}\n', encoding="utf-8")
        budget_hash = sha256(budget.read_bytes())
        fidelity = repository / FIDELITY_CORPUS_SOURCE
        fidelity.parent.mkdir(parents=True)
        fidelity.write_text('{"schemaVersion":1}\n', encoding="utf-8")
        trace_corpus = repository / TRACE_CORPUS_SOURCE
        trace_corpus.mkdir(parents=True)
        (trace_corpus / "fixture.txt").write_text("trace", encoding="utf-8")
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

        verifier_calls: list[tuple[Path, str]] = []

        def record_verifier(_repository: Path, evidence: Path, source_commit: str) -> None:
            verifier_calls.append((evidence, source_commit))

        def unexpected_verifier(_repository: Path, _evidence: Path, _source_commit: str) -> None:
            raise AssertionError("invalid envelope reached the family verifier")

        collect(repository, output, commit, record_verifier)
        if verifier_calls != [(output, commit)]:
            raise AssertionError("collection did not invoke the family verifier exactly once")

        tampered = output / "Receipts/raster.json"
        tampered.write_bytes(tampered.read_bytes() + b" ")
        expect_failure(
            "tampered release receipt was accepted",
            lambda: verify(repository, output, commit, unexpected_verifier),
        )

        collect(repository, output, commit, record_verifier)
        manifest_path = output / MANIFEST_NAME
        manifest = json.loads(manifest_path.read_bytes())
        manifest["receipts"][0]["passed"] = False
        manifest_path.write_text(json.dumps(manifest), encoding="utf-8")
        expect_failure(
            "passed=false release verdict was accepted",
            lambda: verify(repository, output, commit, unexpected_verifier),
        )

        collect(repository, output, commit, record_verifier)
        manifest = json.loads(manifest_path.read_bytes())
        del manifest["receipts"][0]["passed"]
        manifest_path.write_text(json.dumps(manifest), encoding="utf-8")
        expect_failure(
            "release evidence without a verdict was accepted",
            lambda: verify(repository, output, commit, unexpected_verifier),
        )

        collect(repository, output, commit, record_verifier)
        manifest = json.loads(manifest_path.read_bytes())
        manifest["receipts"][0]["sourceCommit"] = "b" * 40
        manifest_path.write_text(json.dumps(manifest), encoding="utf-8")
        expect_failure(
            "release verdict from another source commit was accepted",
            lambda: verify(repository, output, commit, unexpected_verifier),
        )

        collect(repository, output, commit, record_verifier)
        (output / BUDGET_INPUT).write_text('{"schemaVersion":2}\n', encoding="utf-8")
        expect_failure(
            "another packaged budget was accepted",
            lambda: verify(repository, output, commit, unexpected_verifier),
        )

        receipt = json.loads((repository / KINDS["text"]).read_bytes())
        receipt["identity"]["commit"] = "b" * 40
        (repository / KINDS["text"]).write_text(json.dumps(receipt), encoding="utf-8")
        expect_failure(
            "receipt from another source commit was collected",
            lambda: collect(repository, output, commit, unexpected_verifier),
        )
        receipt["identity"]["commit"] = commit
        (repository / KINDS["text"]).write_text(json.dumps(receipt), encoding="utf-8")

        collect(repository, output, commit, record_verifier)

        def reject_verifier(_repository: Path, _evidence: Path, _source_commit: str) -> None:
            raise RuntimeError("family verdict failed")

        expect_failure(
            "a failing family verifier was accepted",
            lambda: verify(repository, output, commit, reject_verifier),
        )


action = sys.argv[1]
repository = Path(sys.argv[2]).resolve()
output = Path(sys.argv[3]).resolve()
commit = sys.argv[4]
if action == "collect":
    collect(repository, output, commit, run_family_verifier)
    print(f"Release performance evidence: {output}")
elif action == "verify":
    verify(repository, output, commit, run_family_verifier)
    print(f"Release performance evidence verified: {output}")
elif action == "--self-test":
    self_test()
    print("Release performance evidence self-test passed")
else:
    raise SystemExit("usage: package-release-evidence.sh [collect|verify|--self-test] [directory]")
PY
