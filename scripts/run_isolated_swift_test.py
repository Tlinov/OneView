#!/usr/bin/env python3
"""Runs one Swift test command with process-owned user and temporary state."""

from __future__ import annotations

import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parent.parent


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


def self_test() -> None:
    environment, directory = isolated_environment("self test")
    try:
        owned_paths = {
            Path(environment["HOME"]),
            Path(environment["TMPDIR"]),
            Path(environment["CFFIXED_USER_HOME"]),
            Path(environment["XDG_CACHE_HOME"]),
            Path(environment["CLANG_MODULE_CACHE_PATH"]),
            Path(environment["SWIFTPM_MODULECACHE_OVERRIDE"]),
        }
        if not all(path.is_dir() and path.is_relative_to(directory) for path in owned_paths):
            raise RuntimeError("isolated test environment escaped its owner")
    finally:
        shutil.rmtree(directory, ignore_errors=True)
    if directory.exists():
        raise RuntimeError("isolated test environment was not retired")
    print("Isolated Swift test runner self-test passed")


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--label", default="swift-test")
    parser.add_argument("--self-test", action="store_true")
    parser.add_argument("command", nargs=argparse.REMAINDER)
    arguments = parser.parse_args()
    if arguments.self_test:
        self_test()
        return 0
    command = arguments.command
    if command[:1] == ["--"]:
        command = command[1:]
    if not command:
        parser.error("a command is required after --")

    environment, directory = isolated_environment(arguments.label)
    try:
        return subprocess.run(command, cwd=ROOT, env=environment).returncode
    finally:
        shutil.rmtree(directory, ignore_errors=True)


if __name__ == "__main__":
    raise SystemExit(main())
