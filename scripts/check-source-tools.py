#!/usr/bin/env python3
"""Exercise the pinned source tools and parse each supplied shell program."""

from __future__ import annotations

import os
from pathlib import Path
import subprocess
import sys
import tempfile


def verify_syntax(paths: list[str], quiet: bool = False) -> int:
    for path in paths:
        result = subprocess.run(["/bin/zsh", "-n", path], capture_output=quiet)
        if result.returncode:
            return result.returncode
    return 0


def self_test() -> None:
    root = Path(__file__).resolve().parent.parent
    with tempfile.TemporaryDirectory(prefix="oneview-source-tools-") as directory:
        work = Path(directory)
        valid = work / "valid.sh"
        invalid = work / "invalid.sh"
        valid.write_text("true\n")
        invalid.write_text("if then\n")
        if verify_syntax([str(valid)]) or not verify_syntax([str(valid), str(invalid)], quiet=True):
            raise RuntimeError("the second script escaped syntax checking")

        (work / ".swift-version").write_text((root / ".swift-version").read_text())
        (work / "scripts").mkdir()
        installer = work / "scripts/install-source-check-tools.sh"
        installer.write_text('#!/bin/sh\necho "$PWD"\nexit 42\n')
        installer.chmod(0o700)
        for binary in ("swiftformat", "swiftlint"):
            (work / binary).symlink_to("/usr/bin/true")
        for target in ("format", "lint"):
            result = subprocess.run(
                ["/usr/bin/make", "-f", str(root / "Makefile"), target],
                env={**os.environ, "PATH": f"{work}:/usr/bin:/bin", "MAKEFLAGS": ""},
                cwd=work, capture_output=True,
            )
            if result.returncode == 0 or b"42" not in result.stderr:
                raise RuntimeError(f"{target} failed to propagate the installer error")


if __name__ == "__main__":
    if sys.argv[1:] == ["--self-test"]:
        self_test()
        print("Source tools self-test passed")
    elif sys.argv[1:]:
        raise SystemExit(verify_syntax(sys.argv[1:]))
    else:
        raise SystemExit("Pass shell script paths or --self-test")
