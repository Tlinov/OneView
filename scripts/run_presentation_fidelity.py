#!/usr/bin/env python3
"""Build once, then prove each fidelity selector in an isolated test process."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

from run_isolated_swift_test import isolated_environment

ROOT = Path(__file__).resolve().parent.parent

TEST_TARGETS = (
    "OneViewCoreTests",
    "OneViewApplicationTests",
    "OneViewNativePresentationTests",
)


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def select_tests(selector: str, discovered: list[str]) -> tuple[str, int]:
    suite, _, test = selector.partition(".")
    prefixes = tuple(f"{target}.{suite}/" for target in TEST_TARGETS)
    tests = [name for name in discovered if name.startswith(prefixes)]
    if test:
        tests = [name for name in tests if name.split("/", 1)[1] == f"{test}()"]
    if not tests:
        raise ValueError(f"fidelity selector discovers no tests: {selector}")
    # Swift Testing appends source locations to runtime identifiers. Anchor
    # the module and suite, then match the complete function name.
    suites = sorted({name.split("/", 1)[0] for name in tests})
    pattern = "^(?:" + "|".join(re.escape(name) for name in suites) + ")/"
    if test:
        pattern += re.escape(test) + r"\b"
    return pattern, len(tests)


def executed_test_count(output: str) -> int:
    matches = re.findall(r"Test run with ([0-9]+) tests? in", output)
    if not matches:
        raise ValueError("Swift Testing emitted no completed test count")
    return sum(map(int, matches))


def require_no_skipped_tests(output: str) -> None:
    if re.search(r"\bskipped\b", output, flags=re.IGNORECASE):
        raise ValueError("fidelity evidence contains a skipped test")


def swift_test(label: str, environment: dict[str, str], *arguments: str) -> str:
    command = ["swift", "test", "-c", "release"]
    if os.environ.get("ONEVIEW_SWIFTPM_DISABLE_SANDBOX") == "1":
        command.append("--disable-sandbox")
    isolated, directory = isolated_environment(label)
    try:
        return run_checked([*command, *arguments], cwd=ROOT, environment=isolated | environment)
    finally:
        shutil.rmtree(directory)


def run_selector(selector: str, discovered: list[str], environment: dict[str, str]) -> tuple[str, int]:
    pattern, expected = select_tests(selector, discovered)
    output = swift_test(
        f"fidelity-{selector}", environment, "--skip-build", "--no-parallel", "--filter", pattern
    )
    try:
        require_no_skipped_tests(output)
        executed = executed_test_count(output)
        if executed != expected:
            raise ValueError(f"executed {executed} tests, discovered {expected}")
    except ValueError as error:
        sys.stderr.write(output)
        raise ValueError(f"{selector}: {error}") from error
    return output, expected


def run_checked(command: list[str], *, cwd: Path, environment: dict[str, str]) -> str:
    process = subprocess.run(
        command,
        cwd=cwd,
        env=environment,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
    )
    if process.returncode != 0:
        sys.stderr.write(process.stdout)
        raise subprocess.CalledProcessError(process.returncode, command)
    return process.stdout


def run(
    corpus_path: Path,
    output: Path,
    ledger_path: Path,
    commit: str,
) -> None:
    if len(commit) not in (40, 64) or any(character not in "0123456789abcdefABCDEF" for character in commit):
        raise ValueError("fidelity run requires an exact source commit")
    corpus_bytes = corpus_path.read_bytes()
    corpus = json.loads(corpus_bytes)
    selectors = sorted({
        axis["evidenceSelector"]
        for family in corpus["families"]
        for axis in family["axes"]
    })
    environment = {
        "ONEVIEW_FIDELITY_CORPUS": str(corpus_path),
        "ONEVIEW_FIDELITY_COMMIT": commit.lower(),
        "ONEVIEW_FIDELITY_EVIDENCE": "1",
    }
    output.parent.mkdir(parents=True, exist_ok=True)
    ledger_path.parent.mkdir(parents=True, exist_ok=True)
    output.unlink(missing_ok=True)
    ledger_path.unlink(missing_ok=True)

    run_checked(
        [str(ROOT / "scripts/generate-presentation-fidelity-fixtures.sh"), "--verify"],
        cwd=ROOT,
        environment=os.environ.copy() | environment,
    )
    discovered = [
        line.strip()
        for line in swift_test("fidelity-list", environment, "list").splitlines()
        if line.startswith(tuple(f"{target}." for target in TEST_TARGETS))
    ]
    run_selector("PresentationFidelityManifestTests", discovered, environment)
    if os.getenv("ONEVIEW_TEST_DESKTOP") == "1":
        # Keep the release checks for keyboard focus, native copy restrictions
        # and the clipboard separate from the individual document contracts.
        for selector in (
            "TextDocumentEditorIntegrationTests",
            "PDFPresentationIntegrationTests.protectedCopyLeavesTheClipboardUntouched",
        ):
            run_selector(selector, discovered, environment)
            print(f"{selector} passed on desktop", flush=True)
    executions = []
    for selector in selectors:
        started = time.monotonic_ns()
        test_output, discovered_tests = run_selector(selector, discovered, environment)
        elapsed = (time.monotonic_ns() - started) / 1_000_000
        print(f"{selector} passed ({discovered_tests})", flush=True)
        executions.append({
            "selector": selector,
            "discoveredTests": discovered_tests,
            "durationMilliseconds": round(elapsed, 2),
            "outputSHA256": sha256(test_output.encode("utf-8")),
            "result": "passed",
        })

    ledger = {
        "schemaVersion": 1,
        "corpusHash": sha256(corpus_bytes),
        "commit": commit.lower(),
        "executions": executions,
    }
    temporary_ledger = ledger_path.with_suffix(ledger_path.suffix + ".tmp")
    temporary_ledger.write_text(
        json.dumps(ledger, indent=2, sort_keys=True) + "\n",
        encoding="utf-8",
    )
    temporary_ledger.replace(ledger_path)

    receipt_environment = environment | {
        "ONEVIEW_FIDELITY_RECEIPT": "1",
        "ONEVIEW_FIDELITY_LEDGER": str(ledger_path),
        "ONEVIEW_FIDELITY_OUTPUT": str(output),
    }
    try:
        run_selector("PresentationFidelityReleaseTests", discovered, receipt_environment)
    except BaseException:
        output.unlink(missing_ok=True)
        raise
    if not output.is_file():
        raise FileNotFoundError(f"fidelity receipt was not written: {output}")
    receipt = json.loads(output.read_bytes())
    if receipt.get("identity", {}).get("corpusHash") != ledger["corpusHash"]:
        output.unlink(missing_ok=True)
        raise ValueError("fidelity receipt does not own the executed corpus")
    print(f"Presentation fidelity receipt: {output}")


def self_test() -> None:
    discovered = [
        f"{TEST_TARGETS[0]}.AlphaTests/first()",
        f"{TEST_TARGETS[2]}.AlphaTests/second()",
        f"{TEST_TARGETS[1]}.BetaTests/only()",
    ]
    assert select_tests("AlphaTests", discovered)[1] == 2
    pattern, count = select_tests("BetaTests.only", discovered)
    assert count == 1 and re.match(pattern, discovered[2])
    for name in ("BetaTests/onlyExtra()", "BetaTestsXonly()", "ExtraBetaTests/only()"):
        assert not re.match(pattern, f"{TEST_TARGETS[1]}.{name}")
    try:
        select_tests("MissingTests", discovered)
    except ValueError:
        pass
    else:
        raise AssertionError("a nonexistent selector was accepted")
    assert executed_test_count("Test run with 2 tests in 1 suite passed") == 2
    assert executed_test_count("Test run with 1 test in 1 suite passed\nTest run with 2 tests in 1 suite passed") == 3
    try:
        require_no_skipped_tests("Suite AlphaTests skipped.")
    except ValueError:
        pass
    else:
        raise AssertionError("skipped fidelity evidence was accepted")
    with tempfile.TemporaryDirectory(prefix="oneview-fidelity-runner-") as temporary:
        output = Path(temporary) / "receipt.json"
        ledger = Path(temporary) / "ledger.json"
        output.write_text("stale", encoding="utf-8")
        ledger.write_text("stale", encoding="utf-8")
        output.unlink(missing_ok=True)
        ledger.unlink(missing_ok=True)
        assert not output.exists() and not ledger.exists()
        try:
            run_checked(["/usr/bin/false"], cwd=Path(temporary), environment=os.environ.copy())
        except subprocess.CalledProcessError:
            pass
        else:
            raise AssertionError("failed evidence command was accepted")
        assert not output.exists() and not ledger.exists()
    print("Presentation fidelity runner self-test passed")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--self-test", action="store_true")
    if parser.parse_args().self_test:
        self_test()
        return
    commit = subprocess.check_output(
        ["git", "rev-parse", "--verify", "HEAD"], cwd=ROOT, text=True
    ).strip()
    reports = ROOT / "Build/Benchmarks"
    run(
        Path(os.getenv("ONEVIEW_FIDELITY_CORPUS") or ROOT / "Benchmarks/PresentationFidelityCorpus.json"),
        Path(os.getenv("ONEVIEW_FIDELITY_OUTPUT") or reports / "presentation-fidelity-latest.json"),
        Path(os.getenv("ONEVIEW_FIDELITY_LEDGER") or reports / "presentation-fidelity-execution.json"),
        commit,
    )


if __name__ == "__main__":
    main()
