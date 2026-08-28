#!/usr/bin/python3
"""Verify the release workflow's exact promotion and secret boundary."""

from __future__ import annotations

import re
import sys
from pathlib import Path


PINNED_ACTIONS = {
    "actions/checkout": "3d3c42e5aac5ba805825da76410c181273ba90b1",
    "actions/upload-artifact": "043fb46d1a93c77aae656e7c1c64a875d1fc6a0a",
    "actions/download-artifact": "3e5f45b2cfb9172054b4087a40e8e0b5a5461e7c",
}
JOBS = {
    "gate",
    "thread-sanitizer",
    "reserve-release-tag",
    "sign-notarize",
    "publish",
}
PRIVILEGED_JOBS = {"sign-notarize", "publish"}
RELEASE_SECRETS = {
    "ONEVIEW_DEVELOPER_ID_P12_BASE64",
    "ONEVIEW_DEVELOPER_ID_P12_PASSWORD",
    "ONEVIEW_NOTARY_API_KEY_BASE64",
    "ONEVIEW_NOTARY_KEY_ID",
    "ONEVIEW_NOTARY_ISSUER_ID",
    "ONEVIEW_SPARKLE_PRIVATE_KEY",
    "ONEVIEW_SPARKLE_PUBLIC_KEY",
    "ONEVIEW_RELEASE_REPOSITORY_TOKEN",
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


def secret_references(text: str) -> set[str]:
    dot_references = list(
        re.finditer(r"\bsecrets\s*\.\s*([A-Za-z_][A-Za-z0-9_]*)\b", text)
    )
    bracket_references = list(
        re.finditer(
            r"\bsecrets\s*\[\s*(['\"])([A-Za-z_][A-Za-z0-9_]*)\1\s*\]",
            text,
        )
    )
    contexts = list(re.finditer(r"\bsecrets\b", text))
    require(
        len(contexts) == len(dot_references) + len(bracket_references),
        "secret references must name one literal secret",
    )
    return {
        *(match.group(1) for match in dot_references),
        *(match.group(2) for match in bracket_references),
    }


def environment_keys(block: str) -> list[str]:
    return re.findall(
        r"^    (?:environment|'environment'|\"environment\")\s*:(.*)$",
        block,
        re.M,
    )


def verify_release_workflow(
    workflow: Path,
    text: str,
    workflow_texts: dict[Path, str],
) -> None:
    lines = text.splitlines()
    require(
        top_block(lines, "on") == ["  workflow_dispatch:"],
        "release must have workflow_dispatch as its only trigger",
    )
    require(
        top_block(lines, "env") == ["  PROMOTION_SHA: ${{ github.sha }}"],
        "github.sha must be the one promotion identity",
    )
    concurrency = top_block(lines, "concurrency")
    require(
        concurrency
        == ["  group: production-release", "  cancel-in-progress: false"],
        "release must use one non-cancelling production-release lock",
    )
    require(text.count("github.sha") == 1, "github.sha may only define PROMOTION_SHA")
    require("GITHUB_REF_NAME" not in text, "release identity must come from the manifest")

    jobs = job_blocks(lines)
    require(set(jobs) == JOBS, "release workflow has an unowned or missing job")
    for name, block in jobs.items():
        keys = environment_keys(block)
        environments = re.findall(r"^    environment:\s*(\S+)\s*$", block, re.M)
        if name in PRIVILEGED_JOBS:
            require(
                keys == [" production-release"]
                and environments == ["production-release"],
                f"{name} must use production-release exactly once",
            )
        else:
            require(not keys, f"{name} must remain outside the Environment")

        secrets = secret_references(block)
        if name == "sign-notarize":
            require(secrets == RELEASE_SECRETS, "sign-notarize must preflight all eight inputs")
        elif name == "publish":
            require(
                secrets
                == {"ONEVIEW_SPARKLE_PRIVATE_KEY", "ONEVIEW_RELEASE_REPOSITORY_TOKEN"},
                "publish must receive only its two release inputs",
            )
        else:
            require(not secrets, f"unprivileged job {name} references a release secret")

    require(secret_references(text) == RELEASE_SECRETS, "release input set is not exactly eight")
    for path, candidate in workflow_texts.items():
        if path != workflow:
            references = secret_references(candidate)
            require(
                "production-release" not in candidate,
                f"only release.yml may open production-release: {path.name}",
            )
            require(
                references.isdisjoint(RELEASE_SECRETS),
                f"ordinary workflow references a release input: {path.name}",
            )

    uses = re.findall(r"^\s*- uses:\s*([^\s#]+)", text, re.M)
    require(uses, "release workflow contains no actions")
    for value in uses:
        require("@" in value, f"action has no revision: {value}")
        action, revision = value.rsplit("@", 1)
        require(action in PINNED_ACTIONS, f"release uses an unowned action: {action}")
        require(
            revision == PINNED_ACTIONS[action],
            f"release action is not pinned to its reviewed commit: {action}",
        )
    require(
        sum(value.startswith("actions/checkout@") for value in uses) == 6,
        "release must have five source checkouts and one publication checkout",
    )
    require(
        text.count("ref: ${{ env.PROMOTION_SHA }}") == 5,
        "every source checkout must read PROMOTION_SHA",
    )
    require(text.count("ref: main") == 1, "only the release-site checkout may read main")

    require(
        './scripts/verify-promotion-checkout.sh main "$PROMOTION_SHA"'
        in jobs["gate"],
        "gate must bind PROMOTION_SHA to current origin/main",
    )
    require(
        'ONEVIEW_EXPECT_SOURCE_COMMIT="$PROMOTION_SHA" make release-verify'
        in jobs["gate"],
        "gate must produce release evidence from PROMOTION_SHA",
    )
    require(
        "needs: [gate, thread-sanitizer]" in jobs["reserve-release-tag"]
        and './scripts/verify-promotion-checkout.sh main "$PROMOTION_SHA"'
        in jobs["reserve-release-tag"]
        and './scripts/reserve-release-tag.sh reserve "$PROMOTION_SHA"'
        in jobs["reserve-release-tag"],
        "tag reservation must follow both unprivileged gates",
    )
    require(
        "needs: reserve-release-tag" in jobs["sign-notarize"],
        "signing must follow exact tag reservation",
    )
    require(
        "needs: sign-notarize" in jobs["publish"],
        "publication must consume the signing job",
    )
    require(
        text.count("OneView-${{ env.PROMOTION_SHA }}-") == 4,
        "release evidence and distribution artifacts must use PROMOTION_SHA",
    )
    require(
        jobs["reserve-release-tag"].count("contents: write") == 1
        and "contents: write" not in jobs["sign-notarize"]
        and "contents: write" not in jobs["publish"],
        "only tag reservation may write the source repository",
    )


def replace_once(text: str, old: str, new: str) -> str:
    require(text.count(old) >= 1, f"self-test mutation anchor is missing: {old}")
    return text.replace(old, new, 1)


def self_test(workflow: Path, text: str, workflow_texts: dict[Path, str]) -> None:
    verify_release_workflow(workflow, text, workflow_texts)
    mutations = [
        ("manual trigger", "  workflow_dispatch:", "  push:"),
        (
            "pinned action",
            "actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1",
            "actions/checkout@v7",
        ),
        ("promotion identity", "PROMOTION_SHA: ${{ github.sha }}", "PROMOTION_SHA: deadbeef"),
        ("signing environment", "environment: production-release", "environment: staging"),
        (
            "unprivileged secret boundary",
            "run: ./scripts/verify-build-host.sh --performance",
            "env:\n          LEAK: ${{ secrets.ONEVIEW_SPARKLE_PRIVATE_KEY }}\n        run: ./scripts/verify-build-host.sh --performance",
        ),
        (
            "unprivileged bracket secret boundary",
            "run: ./scripts/verify-build-host.sh --performance",
            "env:\n          LEAK: ${{ secrets['ONEVIEW_SPARKLE_PRIVATE_KEY'] }}\n        run: ./scripts/verify-build-host.sh --performance",
        ),
        (
            "unprivileged dynamic secret boundary",
            "run: ./scripts/verify-build-host.sh --performance",
            "env:\n          LEAK: ${{ secrets[env.RELEASE_SECRET] }}\n        run: ./scripts/verify-build-host.sh --performance",
        ),
        (
            "unprivileged environment mapping",
            "  gate:\n    runs-on: macos-26-xlarge",
            "  gate:\n    environment:\n      name: production-release\n    runs-on: macos-26-xlarge",
        ),
        ("exact checkout", "ref: ${{ env.PROMOTION_SHA }}", "ref: main"),
    ]
    for label, old, new in mutations:
        candidate = replace_once(text, old, new)
        try:
            verify_release_workflow(workflow, candidate, workflow_texts | {workflow: candidate})
        except ContractError:
            continue
        raise ContractError(f"self-test accepted mutation of {label}")

    ordinary_yaml = workflow.parent / "ordinary.yaml"
    ordinary_mutations = {
        "alternate environment syntax": "environment:\n  name: production-release\n",
        "alternate secret syntax": "${{ secrets['ONEVIEW_DEVELOPER_ID_P12_PASSWORD'] }}\n",
    }
    for label, candidate in ordinary_mutations.items():
        try:
            verify_release_workflow(
                workflow,
                text,
                workflow_texts | {ordinary_yaml: candidate},
            )
        except ContractError:
            continue
        raise ContractError(f"self-test accepted {label} in an ordinary .yaml workflow")


def main() -> int:
    root = Path(__file__).resolve().parent.parent
    workflow = root / ".github/workflows/release.yml"
    workflow_texts = {
        path: path.read_text(encoding="utf-8")
        for path in workflow.parent.iterdir()
        if path.suffix in {".yml", ".yaml"}
    }
    text = workflow_texts[workflow]
    try:
        if sys.argv[1:] == ["--self-test"]:
            self_test(workflow, text, workflow_texts)
            print("Release workflow mutation self-test passed")
        elif not sys.argv[1:]:
            verify_release_workflow(workflow, text, workflow_texts)
            print("Release workflow contract verified")
        else:
            raise ContractError("usage: verify-release-workflow.py [--self-test]")
    except (ContractError, ValueError) as error:
        print(error, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
