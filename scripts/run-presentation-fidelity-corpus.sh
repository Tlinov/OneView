#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
ACTION="${1:---run}"
CORPUS="${ONEVIEW_FIDELITY_CORPUS:-$ROOT/Benchmarks/PresentationFidelityCorpus.json}"
OUTPUT="${ONEVIEW_FIDELITY_OUTPUT:-$ROOT/Build/Benchmarks/presentation-fidelity-latest.json}"
LEDGER="${ONEVIEW_FIDELITY_LEDGER:-$ROOT/Build/Benchmarks/presentation-fidelity-execution.json}"
COMMIT="${ONEVIEW_FIDELITY_COMMIT:-$(git -C "$ROOT" rev-parse --verify HEAD)}"

/usr/bin/python3 - "$ACTION" "$ROOT" "$CORPUS" "$OUTPUT" "$LEDGER" "$COMMIT" <<'PY'
import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile
import time
from pathlib import Path

TEST_TARGETS = (
    "OneViewCoreTests",
    "OneViewApplicationTests",
    "OneViewNativePresentationTests",
)


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def canonical_test_count(selector: str, discovered: list[str]) -> int:
    if "." in selector:
        suite, test = selector.split(".", 1)
        expected = {
            f"{target}.{suite}/{test}()"
            for target in TEST_TARGETS
        }
        return sum(line in expected for line in discovered)
    prefixes = tuple(f"{target}.{selector}/" for target in TEST_TARGETS)
    return sum(line.startswith(prefixes) for line in discovered)


def executed_test_count(output: str) -> int:
    matches = re.findall(r"Test run with ([0-9]+) tests? in", output)
    if not matches:
        raise ValueError("Swift Testing emitted no completed test count")
    return int(matches[-1])


def require_no_skipped_tests(output: str) -> None:
    if re.search(r"\bskipped\b", output, flags=re.IGNORECASE):
        raise ValueError("fidelity evidence contains a skipped test")


def swift_command(root: Path, label: str, *arguments: str) -> list[str]:
    command = [
        str(root / "scripts/run_isolated_swift_test.py"),
        "--label",
        label,
        "--",
        "swift",
        "test",
    ]
    if os.environ.get("ONEVIEW_SWIFTPM_DISABLE_SANDBOX") == "1":
        command.append("--disable-sandbox")
    command.extend(arguments)
    return command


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
    root: Path,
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
    environment = os.environ.copy()
    environment.update({
        "ONEVIEW_FIDELITY_CORPUS": str(corpus_path),
        "ONEVIEW_FIDELITY_COMMIT": commit.lower(),
        "ONEVIEW_FIDELITY_EVIDENCE": "1",
    })
    output.parent.mkdir(parents=True, exist_ok=True)
    ledger_path.parent.mkdir(parents=True, exist_ok=True)
    output.unlink(missing_ok=True)
    ledger_path.unlink(missing_ok=True)

    run_checked(
        [str(root / "scripts/generate-presentation-fidelity-fixtures.sh"), "--verify"],
        cwd=root,
        environment=environment,
    )
    run_checked(
        swift_command(
            root,
            "fidelity-manifest",
            "-c",
            "release",
            "--filter",
            "PresentationFidelityManifestTests",
        ),
        cwd=root,
        environment=environment,
    )
    discovered_output = run_checked(
        swift_command(root, "fidelity-list", "-c", "release", "list"),
        cwd=root,
        environment=environment,
    )
    discovered = [
        line.strip()
        for line in discovered_output.splitlines()
        if line.startswith(tuple(f"{target}." for target in TEST_TARGETS))
    ]

    executions = []
    for selector in selectors:
        discovered_tests = canonical_test_count(selector, discovered)
        if discovered_tests == 0:
            raise ValueError(f"fidelity selector discovers no tests: {selector}")
        started = time.monotonic_ns()
        test_output = run_checked(
            swift_command(root, f"fidelity-{selector}", "-c", "release", "--filter", selector),
            cwd=root,
            environment=environment,
        )
        require_no_skipped_tests(test_output)
        executed_tests = executed_test_count(test_output)
        if executed_tests != discovered_tests:
            raise ValueError(
                f"{selector} executed {executed_tests} tests; discovered {discovered_tests}"
            )
        elapsed = (time.monotonic_ns() - started) / 1_000_000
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
        run_checked(
            swift_command(
                root,
                "fidelity-receipt",
                "-c",
                "release",
                "--filter",
                "PresentationFidelityReleaseTests",
            ),
            cwd=root,
            environment=receipt_environment,
        )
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
    assert canonical_test_count("AlphaTests", discovered) == 2
    assert canonical_test_count("BetaTests.only", discovered) == 1
    assert canonical_test_count("MissingTests", discovered) == 0
    assert executed_test_count("Test run with 2 tests in 1 suite passed") == 2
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


action = sys.argv[1]
root = Path(sys.argv[2]).resolve()
corpus = Path(sys.argv[3]).resolve()
output = Path(sys.argv[4]).resolve()
ledger = Path(sys.argv[5]).resolve()
commit = sys.argv[6]
if action == "--run":
    run(root, corpus, output, ledger, commit)
elif action == "--self-test":
    self_test()
else:
    raise SystemExit("usage: run-presentation-fidelity-corpus.sh [--run|--self-test]")
PY
