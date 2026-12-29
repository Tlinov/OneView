#!/usr/bin/env python3
"""Run selected Swift suites, isolating each native suite in its own process and home."""

from __future__ import annotations

import argparse
from dataclasses import dataclass
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
from typing import Iterable

from run_isolated_swift_test import isolated_environment
from test_selection import OPT_IN, Selection, changed_files, selection_for

ROOT = Path(__file__).resolve().parent.parent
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


def discovered_suites(lines: Iterable[str], target: str) -> set[str]:
    prefix = f"{target}."
    return {
        line[len(prefix) :].split("/", 1)[0]
        for line in lines
        if line.startswith(prefix) and "/" in line
    }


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
    platform = Path(command_output(["/usr/bin/xcrun", "--sdk", "macosx", "--show-sdk-platform-path"]))
    developer_library = platform / "Developer" / "Library"
    runtime_environment = {
        "DYLD_FRAMEWORK_PATH": f"{developer_library / 'Frameworks'}:{developer_library / 'PrivateFrameworks'}",
        "DYLD_LIBRARY_PATH": f"{product_directory}:{platform / 'Developer' / 'usr' / 'lib'}",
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
        lines: list[str] = []
        with subprocess.Popen(
            arguments,
            cwd=ROOT,
            env=environment,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
        ) as process:
            assert process.stdout is not None
            for line in process.stdout:
                sys.stdout.write(line)
                sys.stdout.flush()
                lines.append(line)
        if process.returncode != 0:
            raise GateError("command failed: " + " ".join(arguments))
        if not selected_suite_completed("".join(lines), suite):
            raise GateError(f"test process did not complete the selected suite: {suite}")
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
    for file in ("Imaging/SVGPreparedSource.swift", "Documents/TextDocumentLoader.swift"):
        owner = selection_for({f"Sources/OneView/{file}"}, ROOT)
        if not owner.matching({"PresentationResolverTests"}):
            raise GateError(f"{file} lost resolver coverage")
    raster_consumers = {
        "DocumentPagePreviewProviderTests", "ViewerPagePrefetchTests", "OneViewPreviewRetentionAndPlaybackTests",
        "ViewerPagePresentationLifecycleTests", "FramePlaybackControllerTests",
    }
    for file in ("RasterPipeline.swift", "RasterPipeline+DecodeLifecycle.swift"):
        owner = selection_for({f"Sources/OneView/Imaging/{file}"}, ROOT)
        if owner.matching(raster_consumers) != raster_consumers:
            raise GateError(f"{file} lost page, preview or playback coverage")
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
        runtime = native_test_runtime(TARGETS["native"], arguments.sanitize)
        failures = []
        for suite in sorted(names):
            print(f"=== isolated native suite: {suite} ===", flush=True)
            try:
                run_native_suite(runtime, TARGETS["native"], suite)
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
