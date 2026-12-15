#!/usr/bin/env python3
"""Own the files, identities, and validators in a release evidence package."""

from __future__ import annotations

import hashlib
import json
import shutil
import subprocess
from pathlib import Path
from typing import Callable

KINDS = {
    "raster": Path("Build/Benchmarks/latest.json"),
    "diagram": Path("Build/Benchmarks/diagram-renderer-latest.json"),
    "text": Path("Build/Benchmarks/text-document-latest.json"),
    "native": Path("Build/Benchmarks/native-presentations-latest.json"),
    "pdfReading": Path("Build/Benchmarks/pdf-reading-latest.json"),
    "parity": Path("Build/Benchmarks/presentation-parity-latest.json"),
    "fidelity": Path("Build/Benchmarks/presentation-fidelity-latest.json"),
    "presentationTrace": Path("Build/Benchmarks/presentation-trace/receipt.json"),
}
MANIFEST_NAME = "ReleasePerformanceEvidence.json"
MANIFEST_SCHEMA_VERSION = 3
FAMILY_VERDICT_VERSION = 1
BUDGET_SOURCE = Path("Sources/OneView/Resources/ReleasePerformanceBudgets.json")
FIDELITY_CORPUS_SOURCE = Path("Benchmarks/PresentationFidelityCorpus.json")
FIDELITY_FIXTURE_SOURCE = Path("Tests/OneViewTests/Fixtures")
TRACE_CORPUS_SOURCE = Path("Build/Benchmarks/presentation-trace/Corpus")
BUDGET_INPUT = Path("Inputs/ReleasePerformanceBudgets.json")
FIDELITY_INPUT_ROOT = Path("Inputs/PresentationFidelity")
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


def require_repository_path(value: object, label: str) -> Path:
    if not isinstance(value, str) or not value:
        raise ValueError(f"{label} is missing")
    path = Path(value)
    if (
        path.is_absolute()
        or path.as_posix() != value
        or any(part in ("", ".", "..") or part.startswith(".") for part in path.parts)
    ):
        raise ValueError(f"{label} is not a safe repository path")
    return path


def fidelity_source_paths(corpus_data: bytes) -> list[Path]:
    manifest = json.loads(corpus_data)
    if not isinstance(manifest, dict):
        raise ValueError("presentation fidelity corpus root is invalid")
    fixtures = manifest.get("binaryFixtures")
    if not isinstance(fixtures, list) or not fixtures:
        raise ValueError("presentation fidelity corpus has no binary fixture receipts")

    paths = {FIDELITY_CORPUS_SOURCE}
    fixture_names = set()
    for index, fixture in enumerate(fixtures):
        if not isinstance(fixture, dict):
            raise ValueError(f"presentation fidelity fixture {index} is invalid")
        name = require_repository_path(
            fixture.get("file"),
            f"presentation fidelity fixture {index}",
        )
        if len(name.parts) != 1 or name in fixture_names:
            raise ValueError(f"presentation fidelity fixture {index} has an invalid name")
        fixture_names.add(name)
        paths.add(require_repository_path(
            fixture.get("generator"),
            f"presentation fidelity fixture {name} generator",
        ))
        paths.add(require_repository_path(
            fixture.get("licenseReceipt"),
            f"presentation fidelity fixture {name} license receipt",
        ))
        paths.add(FIDELITY_FIXTURE_SOURCE / name)
    return sorted(paths)


def copy_fidelity_inputs(repository: Path, output: Path, corpus_data: bytes) -> None:
    for relative_path in fidelity_source_paths(corpus_data):
        source = repository / relative_path
        require_regular_file(source, f"presentation fidelity input {relative_path}")
        destination = output / FIDELITY_INPUT_ROOT / relative_path
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(source, destination)


def file_entry(output: Path, relative_path: Path) -> dict:
    data = require_regular_file(output / relative_path, relative_path.as_posix())
    return {
        "file": relative_path.as_posix(),
        "bytes": len(data),
        "sha256": sha256(data),
    }


def packaged_tree_files(output: Path, relative_root: Path, label: str) -> list[Path]:
    root = output / relative_root
    if root.is_symlink() or not root.is_dir():
        raise ValueError(f"release evidence has no packaged {label}")
    files = []
    for path in root.rglob("*"):
        if path.is_symlink():
            raise ValueError(f"packaged {label} contains a symlink: {path}")
        if path.is_dir():
            continue
        if not path.is_file():
            raise ValueError(f"packaged {label} contains a non-file entry: {path}")
        files.append(path.relative_to(output))
    files.sort()
    if not files:
        raise ValueError(f"packaged {label} is empty")
    if any(part.startswith(".") for path in files for part in path.parts):
        raise ValueError(f"packaged {label} contains a hidden file")
    return files


def packaged_input_entries(output: Path) -> list[dict]:
    fidelity_files = packaged_tree_files(
        output,
        FIDELITY_INPUT_ROOT,
        "presentation fidelity inputs",
    )
    trace_files = packaged_tree_files(
        output,
        TRACE_CORPUS_INPUT,
        "presentation trace corpus",
    )
    paths = [BUDGET_INPUT, *fidelity_files, *trace_files]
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
    copy_fidelity_inputs(repository, output, fidelity_data)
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
    fidelity_sources = fidelity_source_paths(fidelity_data)
    expected_fidelity_files = {
        FIDELITY_INPUT_ROOT / relative_path
        for relative_path in fidelity_sources
    }
    actual_fidelity_files = set(packaged_tree_files(
        output,
        FIDELITY_INPUT_ROOT,
        "presentation fidelity inputs",
    ))
    if actual_fidelity_files != expected_fidelity_files:
        raise ValueError("packaged presentation fidelity input set differs from the source commit")
    for relative_path in fidelity_sources:
        source_data = require_regular_file(
            repository / relative_path,
            f"source presentation fidelity input {relative_path}",
        )
        packaged_data = require_regular_file(
            output / FIDELITY_INPUT_ROOT / relative_path,
            f"packaged presentation fidelity input {relative_path}",
        )
        if packaged_data != source_data:
            raise ValueError(
                f"packaged presentation fidelity input differs from source: {relative_path}"
            )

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
