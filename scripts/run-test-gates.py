#!/usr/bin/env python3
"""Run selected Swift suites, isolating each native suite in its own process and home."""

from __future__ import annotations

import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
from typing import Iterable

from test_selection import OPT_IN, Selection, changed_files, selection_for

ROOT = Path(__file__).resolve().parent.parent
TARGETS = {
    "core": "OneViewCoreTests",
    "application": "OneViewApplicationTests",
    "native": "OneViewNativePresentationTests",
}


class GateError(RuntimeError):
    pass


def discovered_suites(lines: Iterable[str], target: str) -> set[str]:
    prefix = f"{target}."
    return {
        line[len(prefix) :].split("/", 1)[0]
        for line in lines
        if line.startswith(prefix) and "/" in line
    }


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


def target_test_arguments(
    target: str, sanitize: bool, parallel: bool, suites: set[str] | None = None
) -> list[str]:
    pattern = rf"^{re.escape(target)}\."
    if suites is not None:
        pattern += "(?:" + "|".join(re.escape(name) for name in sorted(suites)) + ")/"
    execution_mode = "--parallel" if parallel else "--no-parallel"
    return swift_test_arguments(sanitize) + [
        "--skip-build",
        execution_mode,
        "--filter",
        pattern,
    ]


def run_target(
    target: str, sanitize: bool, parallel: bool, suites: set[str] | None = None
) -> None:
    environment, directory = isolated_environment(target)
    try:
        run(target_test_arguments(target, sanitize, parallel, suites), environment)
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
    sample = ["OneViewNativePresentationTests.SVGTests/opens()", "OneViewCoreTests.CoreTests/works()"]
    if discovered_suites(sample, TARGETS["native"]) != {"SVGTests"}:
        raise GateError("test discovery mixed targets")
    svg = selection_for({"Sources/OneView/UI/SVGCanvasView.swift", "README.md"}, ROOT)
    if svg.matching({"SVGPresentationIntegrationTests", "OneViewEmbeddingTests", "PDFPreviewRendererTests"}) != {
        "SVGPresentationIntegrationTests", "OneViewEmbeddingTests",
    }:
        raise GateError("SVG selection lost its format or integration coverage")
    if selection_for({"README.md"}, ROOT).mode != "none" or selection_for({"Package.swift"}, ROOT).mode != "all":
        raise GateError("documentation and shared changes need different coverage")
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
    print("Test runner self-test passed")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--lane", choices=("all", *TARGETS), help="run a complete test target or all targets")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--suite", action="append", default=[], metavar="NAME", help="select an exact suite in any target")
    mode.add_argument("--changed", nargs="?", const="", metavar="BASE", help="test working changes or compare to BASE")
    parser.add_argument("--print-scope", action="store_true", help="report none, focused, or all without invoking Swift")
    parser.add_argument("--sanitize", action="store_true")
    parser.add_argument("--self-test", action="store_true")
    arguments = parser.parse_args()
    if arguments.self_test:
        self_test()
        return

    if arguments.suite:
        selection = Selection("focused", names=set(arguments.suite))
    elif arguments.changed is not None or not (arguments.lane or arguments.sanitize):
        selection = selection_for(changed_files(ROOT, arguments.changed or ""), ROOT)
    else:
        selection = Selection("all")
    if arguments.print_scope:
        print(selection.mode)
        return
    if selection.mode == "none":
        print("No product or test inputs changed; skipping Swift tests.")
        return

    for suite in arguments.suite:
        flag = OPT_IN.get(suite)
        if flag and os.environ.get(flag) != "1":
            raise GateError(f"{suite} requires {flag}=1 and its release inputs")

    listed = test_list(arguments.sanitize)
    lanes = list(TARGETS) if arguments.lane in (None, "all") else [arguments.lane]
    available = {lane: discovered_suites(listed, target) for lane, target in TARGETS.items()}
    if any(not available[lane] for lane in lanes):
        raise GateError("SwiftPM returned an empty test target")
    searched_lanes = lanes if arguments.suite else TARGETS
    valid = set().union(*(available[lane] for lane in searched_lanes))
    missing = selection.names - valid
    if missing:
        raise GateError("suite not found in the selected targets: " + ", ".join(sorted(missing)))
    selected = {lane: selection.matching(available[lane]) for lane in lanes}
    for suite, flag in OPT_IN.items():
        if "native" in selected and os.environ.get(flag) != "1":
            selected["native"].discard(suite)
    if not any(selected.values()):
        raise GateError("no suites match the selection")
    for lane, names in selected.items():
        if names:
            label = "suite" if len(names) == 1 else "suites"
            details = " — " + ", ".join(sorted(names)) if selection.mode == "focused" else ""
            print(f"{lane}: {len(names)} {label}{details}", flush=True)

    for lane in ("core", "application"):
        if names := selected.get(lane):
            run_target(TARGETS[lane], arguments.sanitize, parallel=lane == "core",
                       suites=names if selection.mode == "focused" else None)
    if names := selected.get("native"):
        failures = []
        for suite in sorted(names):
            print(f"=== isolated native suite: {suite} ===", flush=True)
            try:
                run_native_suite(TARGETS["native"], suite, arguments.sanitize)
            except GateError as error:
                failures.append(suite)
                print(f"=== failed native suite: {suite}: {error} ===", file=sys.stderr)
        if failures:
            raise GateError("failed native suites: " + ", ".join(failures))


if __name__ == "__main__":
    try:
        main()
    except (GateError, OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f"Test runner failed: {error}", file=sys.stderr)
        raise SystemExit(1)
