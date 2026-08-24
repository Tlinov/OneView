#!/usr/bin/env python3
"""Builds tests once, then gives every native suite its own process and home."""

from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
from typing import Iterable

ROOT = Path(__file__).resolve().parent.parent
MANIFEST = ROOT / "Tests" / "NativePresentationSuites.json"
TARGETS = {
    "core": "OneViewCoreTests",
    "application": "OneViewApplicationTests",
    "native": "OneViewNativePresentationTests",
}


class GateError(RuntimeError):
    pass


def load_manifest(path: Path = MANIFEST) -> tuple[str, list[str]]:
    document = json.loads(path.read_text(encoding="utf-8"))
    if document.get("schemaVersion") != 1:
        raise GateError("native-suite manifest has an unsupported schema")
    target = document.get("target")
    suites = document.get("suites")
    if target != TARGETS["native"]:
        raise GateError("native-suite manifest names the wrong test target")
    if not isinstance(suites, list) or not suites:
        raise GateError("native-suite manifest must contain suites")
    if any(not isinstance(name, str) or not name for name in suites):
        raise GateError("native-suite manifest contains an invalid suite name")
    if suites != sorted(set(suites)):
        raise GateError("native-suite manifest must be unique and sorted")
    return target, suites


def discovered_suites(lines: Iterable[str], target: str) -> set[str]:
    prefix = f"{target}."
    return {
        line[len(prefix) :].split("/", 1)[0]
        for line in lines
        if line.startswith(prefix) and "/" in line
    }


def validate_manifest(discovered: set[str], expected: list[str]) -> None:
    expected_set = set(expected)
    if discovered == expected_set:
        return
    missing = sorted(expected_set - discovered)
    unowned = sorted(discovered - expected_set)
    details = []
    if missing:
        details.append("missing from test list: " + ", ".join(missing))
    if unowned:
        details.append("missing from manifest: " + ", ".join(unowned))
    raise GateError("native-suite manifest mismatch; " + "; ".join(details))


def isolated_environment(label: str) -> tuple[dict[str, str], Path]:
    safe_label = re.sub(r"[^A-Za-z0-9_.-]", "-", label)
    directory = Path(tempfile.mkdtemp(prefix=f"oneview-{safe_label}.", dir="/private/tmp"))
    home = directory / "home"
    temporary = directory / "tmp"
    cache = directory / "cache"
    clang = directory / "clang"
    for path in (home, temporary, cache, clang):
        path.mkdir()
    environment = os.environ.copy()
    environment.update(
        HOME=str(home),
        TMPDIR=str(temporary),
        CFFIXED_USER_HOME=str(home),
        XDG_CACHE_HOME=str(cache),
        CLANG_MODULE_CACHE_PATH=str(clang),
        SWIFTPM_MODULECACHE_OVERRIDE=str(clang),
    )
    return environment, directory


def swift_test_arguments(sanitize: bool) -> list[str]:
    arguments = ["swift", "test", "--disable-sandbox"]
    if sanitize:
        arguments.append("--sanitize=thread")
    return arguments


def run(arguments: list[str], environment: dict[str, str]) -> None:
    result = subprocess.run(arguments, cwd=ROOT, env=environment)
    if result.returncode != 0:
        raise GateError("command failed: " + " ".join(arguments))


def test_list(sanitize: bool) -> list[str]:
    environment, directory = isolated_environment("test-list")
    try:
        result = subprocess.run(
            swift_test_arguments(sanitize) + ["list"],
            cwd=ROOT,
            env=environment,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
        )
        if result.returncode != 0:
            sys.stdout.write(result.stdout)
            raise GateError("test discovery failed")
        return result.stdout.splitlines()
    finally:
        shutil.rmtree(directory, ignore_errors=True)


def target_test_arguments(target: str, sanitize: bool, parallel: bool) -> list[str]:
    execution_mode = "--parallel" if parallel else "--no-parallel"
    return swift_test_arguments(sanitize) + [
        "--skip-build",
        execution_mode,
        "--filter",
        rf"^{re.escape(target)}\.",
    ]


def run_target(target: str, sanitize: bool, parallel: bool) -> None:
    environment, directory = isolated_environment(target)
    try:
        run(target_test_arguments(target, sanitize, parallel), environment)
    finally:
        shutil.rmtree(directory, ignore_errors=True)


def run_native_suite(target: str, suite: str, sanitize: bool) -> None:
    environment, directory = isolated_environment(suite)
    try:
        run(
            swift_test_arguments(sanitize)
            + [
                "--skip-build",
                "--no-parallel",
                "--filter",
                rf"^{re.escape(target)}\.{re.escape(suite)}/",
            ],
            environment,
        )
    finally:
        shutil.rmtree(directory, ignore_errors=True)


def self_test() -> None:
    expected = ["PDFTests", "SVGTests"]
    discovered = discovered_suites(
        [
            "OneViewNativePresentationTests.PDFTests/loads()",
            "OneViewNativePresentationTests.SVGTests/loads()",
            "OneViewCoreTests.CoreTests/works()",
        ],
        TARGETS["native"],
    )
    validate_manifest(discovered, expected)
    try:
        validate_manifest(discovered | {"VideoTests"}, expected)
    except GateError as error:
        if "VideoTests" not in str(error):
            raise
    else:
        raise GateError("self-test accepted an unowned native suite")
    core_arguments = target_test_arguments(TARGETS["core"], False, parallel=True)
    application_arguments = target_test_arguments(
        TARGETS["application"], False, parallel=False
    )
    if "--parallel" not in core_arguments or "--no-parallel" in core_arguments:
        raise GateError("self-test lost parallel core execution")
    if (
        "--no-parallel" not in application_arguments
        or "--parallel" in application_arguments
    ):
        raise GateError("self-test allowed concurrent application suites")
    print("Native presentation test gate self-test passed")


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--lane",
        choices=("all", "core", "application", "native"),
        default="all",
    )
    parser.add_argument("--sanitize", action="store_true")
    parser.add_argument("--suite", action="append", default=[])
    parser.add_argument("--self-test", action="store_true")
    arguments = parser.parse_args()
    if arguments.self_test:
        self_test()
        return

    target, suites = load_manifest()
    listed = test_list(arguments.sanitize)
    validate_manifest(discovered_suites(listed, target), suites)
    selected_suites = arguments.suite or suites
    unknown_suites = sorted(set(selected_suites) - set(suites))
    if unknown_suites:
        raise GateError("unknown native suite: " + ", ".join(unknown_suites))
    if arguments.suite and arguments.lane not in ("all", "native"):
        raise GateError("--suite requires the native lane")

    if arguments.lane in ("all", "core"):
        run_target(TARGETS["core"], arguments.sanitize, parallel=True)
    if arguments.lane in ("all", "application"):
        run_target(TARGETS["application"], arguments.sanitize, parallel=False)
    if arguments.lane in ("all", "native"):
        failures = []
        for suite in selected_suites:
            print(f"=== isolated native suite: {suite} ===", flush=True)
            try:
                run_native_suite(target, suite, arguments.sanitize)
            except GateError as error:
                failures.append(suite)
                print(f"=== failed native suite: {suite}: {error} ===", file=sys.stderr)
        if failures:
            raise GateError("failed native suites: " + ", ".join(failures))


if __name__ == "__main__":
    try:
        main()
    except (GateError, OSError, ValueError, json.JSONDecodeError) as error:
        print(f"Native presentation test gate failed: {error}", file=sys.stderr)
        raise SystemExit(1)
