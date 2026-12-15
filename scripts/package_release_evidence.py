#!/usr/bin/env python3
"""Collect or verify the release performance evidence for this checkout."""

from __future__ import annotations

import os
from pathlib import Path
import subprocess
import sys

sys.dont_write_bytecode = True

from release_evidence_package import collect, run_family_verifier, verify


def source_commit(repository: Path) -> str:
    commit = os.environ.get("ONEVIEW_EXPECT_SOURCE_COMMIT") or subprocess.check_output(
        ["git", "-C", str(repository), "rev-parse", "--verify", "HEAD"],
        text=True,
    ).strip()
    checkout = subprocess.run(
        [str(repository / "scripts/verify-promotion-checkout.sh"), "exact", commit],
        check=False,
    )
    if checkout.returncode:
        raise SystemExit(checkout.returncode)
    return commit


def main() -> None:
    arguments = sys.argv[1:]
    if len(arguments) > 2:
        raise SystemExit(
            "usage: package_release_evidence.py [collect|verify|--self-test] [directory]"
        )
    action = arguments[0] if arguments else "collect"
    if action == "--self-test":
        if len(arguments) != 1:
            raise SystemExit("usage: package_release_evidence.py --self-test")
        from release_evidence_package_tests import self_test

        self_test()
        print("Release performance evidence self-test passed")
        return

    repository = Path(__file__).resolve().parent.parent
    output = Path(arguments[1]).resolve() if len(arguments) == 2 else (
        repository / "Build/ReleaseEvidence"
    )
    commit = source_commit(repository)
    if action == "collect":
        collect(repository, output, commit, run_family_verifier)
        print(f"Release performance evidence: {output}")
    elif action == "verify":
        verify(repository, output, commit, run_family_verifier)
        print(f"Release performance evidence verified: {output}")
    else:
        raise SystemExit(
            "usage: package_release_evidence.py [collect|verify|--self-test] [directory]"
        )


if __name__ == "__main__":
    main()
