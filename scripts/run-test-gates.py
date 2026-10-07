#!/usr/bin/env python3
"""Builds tests once, then gives every native suite its own process and home."""

from __future__ import annotations

import argparse
from dataclasses import dataclass
import json
import os
from pathlib import Path
import plistlib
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


@dataclass(frozen=True)
class NativeTestRuntime:
    helper: Path
    executable: Path
    environment: dict[str, str]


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


def command_output(
    arguments: list[str],
    environment: dict[str, str] | None = None,
) -> str:
    result = subprocess.run(
        arguments,
        cwd=ROOT,
        env=environment,
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
    )
    if result.returncode != 0:
        sys.stdout.write(result.stdout)
        raise GateError("command failed: " + " ".join(arguments))
    return result.stdout.strip()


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


def native_test_runtime(
    target: str,
    sanitize: bool,
) -> NativeTestRuntime:
    environment, directory = isolated_environment("native-test-runtime")
    try:
        show_bin_arguments = [
            "swift",
            "build",
            "--disable-sandbox",
            "--show-bin-path",
            "--build-tests",
        ]
        if sanitize:
            show_bin_arguments.append("--sanitize=thread")
        lines = command_output(show_bin_arguments, environment).splitlines()
    finally:
        shutil.rmtree(directory, ignore_errors=True)
    if not lines:
        raise GateError("SwiftPM returned no test product directory")

    product_directory = Path(lines[-1])
    bundle = built_test_bundle(product_directory, target)
    executable = built_test_executable(bundle)

    swift = Path(command_output(["/usr/bin/xcrun", "--find", "swift"]))
    toolchain_usr = swift.parent.parent
    helper = toolchain_usr / "libexec" / "swift" / "pm" / "swiftpm-testing-helper"
    if not helper.is_file():
        raise GateError(f"missing SwiftPM testing helper: {helper}")
    platform = Path(command_output(["/usr/bin/xcrun", "--show-sdk-platform-path"]))
    runtime_environment = {
        "DYLD_FRAMEWORK_PATH": ":".join(
            str(path)
            for path in (
                platform / "Developer" / "Library" / "Frameworks",
                platform / "Developer" / "Library" / "PrivateFrameworks",
            )
        ),
        "DYLD_LIBRARY_PATH": ":".join(
            str(path)
            for path in (
                product_directory,
                platform / "Developer" / "usr" / "lib",
            )
        ),
    }
    if sanitize:
        thread_sanitizer = (
            toolchain_usr
            / "lib"
            / "swift"
            / "clang"
            / "lib"
            / "darwin"
            / "libclang_rt.tsan_osx_dynamic.dylib"
        )
        if not thread_sanitizer.is_file():
            raise GateError(f"missing Thread Sanitizer runtime: {thread_sanitizer}")
        runtime_environment["DYLD_INSERT_LIBRARIES"] = str(thread_sanitizer)
    return NativeTestRuntime(helper, executable, runtime_environment)


def built_test_bundle(product_directory: Path, target: str) -> Path:
    target_bundle = product_directory / f"{target}.xctest"
    if target_bundle.is_dir():
        return target_bundle
    # SwiftPM's native build system produces one package test bundle; its
    # Xcode build system produces a bundle per target. Both use this runner.
    bundles = sorted(product_directory.glob("*.xctest"))
    if len(bundles) != 1:
        raise GateError(f"cannot identify built test bundle for {target}: {bundles}")
    return bundles[0]


def built_test_executable(bundle: Path) -> Path:
    # Native SwiftPM bundles omit Info.plist and name the binary after the
    # bundle. Xcode-built bundles declare that same executable in their plist.
    info_path = bundle / "Contents" / "Info.plist"
    if info_path.is_file():
        with info_path.open("rb") as stream:
            executable_name = plistlib.load(stream).get("CFBundleExecutable")
        if not isinstance(executable_name, str) or not executable_name:
            raise GateError(f"test bundle has no executable: {bundle}")
    else:
        executable_name = bundle.stem
    executable = bundle / "Contents" / "MacOS" / executable_name
    if not executable.is_file():
        raise GateError(f"missing test bundle executable: {executable}")
    return executable


def native_suite_arguments(
    helper: Path,
    executable: Path,
    target: str,
    suite: str,
) -> list[str]:
    return [
        str(helper),
        "--test-bundle-path",
        str(executable),
        "--disable-sandbox",
        "--skip-build",
        "--no-parallel",
        "--filter",
        rf"^{re.escape(target)}\.{re.escape(suite)}/",
        str(executable),
        "--testing-library",
        "swift-testing",
    ]


def selected_suite_completed(output: str, suite: str) -> bool:
    return re.search(
        rf"(?:Suite|Test Suite)[^\n]*\b{re.escape(suite)}\b"
        rf"[^\n]*(?:passed|failed|skipped)",
        output,
    ) is not None


def run_native_suite(
    runtime: NativeTestRuntime,
    target: str,
    suite: str,
) -> None:
    environment, directory = isolated_environment(suite)
    environment.update(runtime.environment)
    arguments = native_suite_arguments(
        runtime.helper,
        runtime.executable,
        target,
        suite,
    )
    try:
        result = subprocess.run(
            arguments,
            cwd=ROOT,
            env=environment,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
        )
        sys.stdout.write(result.stdout)
        sys.stdout.flush()
        if result.returncode != 0:
            raise GateError("command failed: " + " ".join(arguments))
        if not selected_suite_completed(result.stdout, suite):
            raise GateError(f"test process did not complete the selected suite: {suite}")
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
    helper = Path("/toolchain/swiftpm-testing-helper")
    executable = Path("/products/NativeTests")
    native_arguments = native_suite_arguments(
        helper,
        executable,
        TARGETS["native"],
        "SVGTests",
    )
    if native_arguments[0] != str(helper) or native_arguments[-1] != "swift-testing":
        raise GateError("self-test lost the SwiftPM test runtime")
    if native_arguments.count(str(executable)) != 2:
        raise GateError("self-test lost the built native test executable")
    if not selected_suite_completed("✔ Suite SVGTests passed after 1 second.", "SVGTests"):
        raise GateError("self-test rejected a completed native suite")
    if selected_suite_completed("◇ Suite SVGTests started.", "SVGTests"):
        raise GateError("self-test accepted an unfinished native suite")
    if selected_suite_completed("✔ Test run passed.", "SVGTests"):
        raise GateError("self-test accepted an empty native selection")
    with tempfile.TemporaryDirectory(prefix="oneview-test-products.") as temporary:
        products = Path(temporary)
        package_bundle = products / "OneViewPackageTests.xctest"
        package_bundle.mkdir()
        if built_test_bundle(products, TARGETS["native"]) != package_bundle:
            raise GateError("self-test lost the package test bundle")
        native_binary = package_bundle / "Contents" / "MacOS" / package_bundle.stem
        native_binary.parent.mkdir(parents=True)
        native_binary.touch()
        if built_test_executable(package_bundle) != native_binary:
            raise GateError("self-test lost the native bundle executable")
        info_path = package_bundle / "Contents" / "Info.plist"
        declared_binary = native_binary.with_name("DeclaredTests")
        declared_binary.touch()
        info_path.write_bytes(plistlib.dumps({"CFBundleExecutable": declared_binary.name}))
        if built_test_executable(package_bundle) != declared_binary:
            raise GateError("self-test ignored the declared bundle executable")
        declared_binary.unlink()
        try:
            built_test_executable(package_bundle)
        except GateError:
            pass
        else:
            raise GateError("self-test accepted a missing test executable")
        target_bundle = products / f"{TARGETS['native']}.xctest"
        target_bundle.mkdir()
        if built_test_bundle(products, TARGETS["native"]) != target_bundle:
            raise GateError("self-test lost the target test bundle")
        target_bundle.rmdir()
        (products / "UnrelatedTests.xctest").mkdir()
        try:
            built_test_bundle(products, TARGETS["native"])
        except GateError:
            pass
        else:
            raise GateError("self-test accepted ambiguous test products")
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
        runtime = native_test_runtime(target, arguments.sanitize)
        failures = []
        for suite in selected_suites:
            print(f"=== isolated native suite: {suite} ===", flush=True)
            try:
                run_native_suite(runtime, target, suite)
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
