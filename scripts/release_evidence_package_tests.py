#!/usr/bin/env python3
"""Mutation courts for the release evidence package owner."""

from __future__ import annotations

import json
from pathlib import Path
import subprocess
import tempfile
from typing import Callable

from release_evidence_package import (
    BUDGET_INPUT,
    BUDGET_SOURCE,
    FIDELITY_CORPUS_SOURCE,
    FIDELITY_FIXTURE_SOURCE,
    FIDELITY_INPUT_ROOT,
    KINDS,
    MANIFEST_NAME,
    TRACE_CORPUS_SOURCE,
    collect,
    sha256,
    verify,
)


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
        fixture_name = "fixture.bin"
        generator_path = Path("scripts/generate-presentation-fidelity-fixtures.sh")
        license_path = Path("Benchmarks/PresentationFidelityFixtures.LICENSE")
        fidelity.write_text(json.dumps({
            "schemaVersion": 1,
            "binaryFixtures": [{
                "file": fixture_name,
                "generator": generator_path.as_posix(),
                "licenseReceipt": license_path.as_posix(),
            }],
        }), encoding="utf-8")
        generator = repository / generator_path
        generator.parent.mkdir(parents=True, exist_ok=True)
        generator.write_text("#!/bin/zsh\n", encoding="utf-8")
        license_receipt = repository / license_path
        license_receipt.write_text("CC0 fixture receipt\n", encoding="utf-8")
        fixture = repository / FIDELITY_FIXTURE_SOURCE / fixture_name
        fixture.parent.mkdir(parents=True, exist_ok=True)
        fixture.write_bytes(b"fixture")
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

        packaged_fixture = output / FIDELITY_INPUT_ROOT / FIDELITY_FIXTURE_SOURCE / fixture_name
        packaged_fixture.write_bytes(b"changed fixture")
        expect_failure(
            "tampered presentation fidelity fixture was accepted",
            lambda: verify(repository, output, commit, unexpected_verifier),
        )

        collect(repository, output, commit, record_verifier)
        packaged_generator = output / FIDELITY_INPUT_ROOT / generator_path
        packaged_generator.unlink()
        expect_failure(
            "release evidence without its fidelity generator was accepted",
            lambda: verify(repository, output, commit, unexpected_verifier),
        )

        collect(repository, output, commit, record_verifier)
        original_generator = generator.read_bytes()
        generator.write_bytes(original_generator + b"changed")
        expect_failure(
            "fidelity generator from another source tree was accepted",
            lambda: verify(repository, output, commit, unexpected_verifier),
        )
        generator.write_bytes(original_generator)

        manifest_source = fidelity.read_bytes()
        unsafe_manifest = json.loads(manifest_source)
        unsafe_manifest["binaryFixtures"][0]["generator"] = "../outside"
        fidelity.write_text(json.dumps(unsafe_manifest), encoding="utf-8")
        expect_failure(
            "fidelity dependency outside the repository was collected",
            lambda: collect(repository, output, commit, unexpected_verifier),
        )
        fidelity.write_bytes(manifest_source)

        collect(repository, output, commit, record_verifier)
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



if __name__ == "__main__":
    self_test()
