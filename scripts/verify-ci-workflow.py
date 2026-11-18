#!/usr/bin/env python3
"""Verify that ordinary CI spends each runner only on its owned proof."""

from __future__ import annotations

import re
import sys
from pathlib import Path


PINNED_ACTIONS = {
    "actions/checkout": "3d3c42e5aac5ba805825da76410c181273ba90b1",
    "actions/upload-artifact": "043fb46d1a93c77aae656e7c1c64a875d1fc6a0a",
}
JOBS = {
    "branch-preflight",
    "source-gate",
    "thread-sanitizer",
    "release-evidence",
}


class ContractError(RuntimeError):
    pass


def require(condition: bool, message: str) -> None:
    if not condition:
        raise ContractError(message)


def top_block(lines: list[str], name: str) -> list[str]:
    marker = f"{name}:"
    indexes = [index for index, line in enumerate(lines) if line == marker]
    require(len(indexes) == 1, f"workflow must contain one top-level {marker}")
    result: list[str] = []
    for line in lines[indexes[0] + 1 :]:
        if line and not line.startswith(" "):
            break
        if line:
            result.append(line)
    return result


def job_blocks(lines: list[str]) -> dict[str, str]:
    jobs_index = lines.index("jobs:")
    starts: list[tuple[str, int]] = []
    for index in range(jobs_index + 1, len(lines)):
        match = re.fullmatch(r"  ([a-z0-9-]+):", lines[index])
        if match:
            starts.append((match.group(1), index))
    result: dict[str, str] = {}
    for position, (name, start) in enumerate(starts):
        end = starts[position + 1][1] if position + 1 < len(starts) else len(lines)
        result[name] = "\n".join(lines[start:end])
    return result


def job_condition(block: str) -> str:
    lines = block.splitlines()
    indexes = [index for index, line in enumerate(lines) if line.startswith("    if:")]
    require(len(indexes) == 1, "each routed CI job must have one job-level condition")
    first = lines[indexes[0]]
    if first != "    if: >-":
        return first.removeprefix("    if: ")
    expression: list[str] = []
    for line in lines[indexes[0] + 1 :]:
        if not line.startswith("      "):
            break
        expression.append(line.strip())
    return " ".join(expression)


def verify_triggers(lines: list[str]) -> None:
    block = top_block(lines, "on")
    trigger_names = [
        match.group(1)
        for line in block
        if (match := re.fullmatch(r"  ([a-z_]+):", line))
    ]
    require(
        trigger_names == ["pull_request", "push", "workflow_dispatch"],
        "CI must receive pull requests, every push, and manual dispatch only",
    )
    require(
        block[:3] == ["  pull_request:", "  push:", "  workflow_dispatch:"],
        "pull_request and push must remain unfiltered",
    )
    dispatch = "\n".join(block[3:])
    input_names = re.findall(r"^      ([a-z0-9_-]+):", dispatch, re.M)
    require(input_names == ["lane"], "manual CI must expose only the lane input")
    require("        required: true" in dispatch, "manual lane must be explicit")
    require(
        "        default: source" in dispatch, "manual CI must default to source proof"
    )
    require("        type: choice" in dispatch, "manual lane must be a choice")
    options = re.findall(r"^          - (\S+)\s*$", dispatch, re.M)
    require(
        options == ["source", "release"], "manual CI choices must be source and release"
    )


def verify_ci_workflow(text: str) -> None:
    lines = text.splitlines()
    verify_triggers(lines)
    require(
        top_block(lines, "permissions") == ["  contents: read"],
        "ordinary CI must have read-only repository access",
    )
    require(
        text.count("permissions:") == 1, "CI jobs cannot override global permissions"
    )
    require(
        top_block(lines, "concurrency")
        == [
            "  group: ci-${{ github.event_name }}-${{ github.ref }}-${{ github.event.inputs.lane || 'event' }}",
            "  cancel-in-progress: true",
        ],
        "CI must cancel only an older run of the same event, ref, and lane",
    )

    jobs = job_blocks(lines)
    require(set(jobs) == JOBS, "CI workflow has an unowned or missing job")

    branch = jobs["branch-preflight"]
    require(
        job_condition(branch)
        == "github.event_name == 'push' || github.event_name == 'pull_request'",
        "preflight must classify pushes and pull requests",
    )
    require("runs-on: ubuntu-24.04" in branch, "branch preflight must use Ubuntu")
    require(
        "run: make source-preflight" in branch,
        "branch preflight must run its portable gate",
    )
    require(
        "make verify" not in branch, "branch preflight cannot impersonate product proof"
    )

    classify = "if: github.event_name == 'pull_request' || github.ref == 'refs/heads/main'"
    require(classify in branch and '--changed "$BASE_SHA" --print-scope' in branch,
            "only PRs and main pushes can schedule macOS from the change scope")

    source = jobs["source-gate"]
    require(
        job_condition(source) == (
            "!failure() && !cancelled() && "
            "(needs.branch-preflight.outputs.scope == 'all' || needs.branch-preflight.outputs.scope == 'focused' || "
            "(github.event_name == 'workflow_dispatch' && inputs.lane == 'source'))"
        ),
        "macOS source checks must require a product change or manual source dispatch",
    )
    require("    runs-on: macos-26\n" in source, "source checks need the canonical macOS host")
    require("    needs: branch-preflight" in source, "source checks depend on the change scope")
    focused = "github.event_name == 'pull_request' && needs.branch-preflight.outputs.scope == 'focused'"
    full = "github.event_name != 'pull_request' || needs.branch-preflight.outputs.scope != 'focused'"
    require(f"if: {focused}" in source and "run: make lint test" in source,
            "a focused PR must run lint and the affected suites")
    require(f"if: {full}" in source and
            'ONEVIEW_EXPECT_SOURCE_COMMIT="$GITHUB_SHA" make diagram-renderer-reproducibility verify-product' in source,
            "the full source check must rebuild the renderer and verify the exact commit")

    sanitizer = jobs["thread-sanitizer"]
    require(
        job_condition(sanitizer) == (
            "!failure() && !cancelled() && "
            "((github.event_name == 'push' && github.ref == 'refs/heads/main' && "
            "needs.branch-preflight.outputs.scope != 'none') || "
            "(github.event_name == 'workflow_dispatch' && inputs.lane == 'release'))"
        ),
        "TSan must run on main product changes and manual release proof",
    )
    require("    runs-on: macos-26\n" in sanitizer, "TSan needs the canonical macOS host")
    require("run: make test-tsan" in sanitizer, "TSan job must execute the sanitizer gate")

    release = jobs["release-evidence"]
    require(
        job_condition(release)
        == "github.event_name == 'workflow_dispatch' && inputs.lane == 'release'",
        "release evidence must require the explicit release lane",
    )
    require(
        "runs-on: macos-26-xlarge" in release,
        "measured evidence must use its fixed host",
    )
    require(
        'ONEVIEW_EXPECT_SOURCE_COMMIT="$GITHUB_SHA" make release-verify' in release,
        "release evidence must bind release-verify to the event SHA",
    )
    require("fetch-depth: 0" in release, "release evidence needs source history")

    uses = re.findall(r"^\s*-?\s*uses:\s*([^\s#]+)", text, re.M)
    for value in uses:
        require("@" in value, f"action has no revision: {value}")
        action, revision = value.rsplit("@", 1)
        require(action in PINNED_ACTIONS, f"CI uses an unowned action: {action}")
        require(
            revision == PINNED_ACTIONS[action],
            f"CI action is not pinned to its reviewed commit: {action}",
        )
    for name, block in jobs.items():
        require(block.count("uses: actions/checkout@") == 1, f"{name} needs one checkout")
        uploads = block.count("uses: actions/upload-artifact@")
        require(uploads == int(name == "release-evidence"), "only release evidence uploads an artifact")
    require("secrets" not in text, "ordinary CI must not read secrets")
    require(
        "production-release" not in text,
        "ordinary CI must not enter the release Environment",
    )
    require(
        "environment:" not in text,
        "ordinary CI jobs must remain outside every Environment",
    )
    require(
        "contents: write" not in text, "ordinary CI must not write repository contents"
    )


def replace_once(text: str, old: str, new: str) -> str:
    require(text.count(old) >= 1, f"self-test mutation anchor is missing: {old}")
    return text.replace(old, new, 1)


def self_test(text: str) -> None:
    verify_ci_workflow(text)
    mutations = [
        ("branch runner", "runs-on: ubuntu-24.04", "runs-on: macos-26"),
        ("manual default", "default: source", "default: release"),
        (
            "source route",
            "if: github.event_name == 'pull_request' && needs.branch-preflight.outputs.scope == 'focused'",
            "if: false",
        ),
        (
            "release route",
            "inputs.lane == 'release'\n    runs-on: macos-26-xlarge",
            "inputs.lane == 'source'\n    runs-on: macos-26-xlarge",
        ),
        (
            "pinned action",
            "actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1",
            "actions/checkout@v7",
        ),
        ("permissions", "contents: read", "contents: write"),
        (
            "secret boundary",
            "run: make source-preflight",
            "env:\n          LEAK: ${{ secrets.ONEVIEW_SPARKLE_PRIVATE_KEY }}\n        run: make source-preflight",
        ),
    ]
    for label, old, new in mutations:
        candidate = replace_once(text, old, new)
        try:
            verify_ci_workflow(candidate)
        except ContractError:
            continue
        raise ContractError(f"self-test accepted mutation of {label}")


def main() -> int:
    root = Path(__file__).resolve().parent.parent
    workflow = root / ".github/workflows/ci.yml"
    text = workflow.read_text(encoding="utf-8")
    try:
        if sys.argv[1:] == ["--self-test"]:
            self_test(text)
            print("CI workflow mutation self-test passed")
        elif not sys.argv[1:]:
            verify_ci_workflow(text)
            print("CI workflow contract verified")
        else:
            raise ContractError("usage: verify-ci-workflow.py [--self-test]")
    except ContractError as error:
        print(f"CI workflow contract failed: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
