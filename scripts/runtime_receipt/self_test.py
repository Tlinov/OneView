import copy
import json
import tempfile
from pathlib import Path
from typing import Optional

from .schema import (
    COLD_FAILURE,
    COMMITTED,
    HELP_KEYS,
    HOT_FAILURE,
    LOCALIZED_KEYS,
    MENU_KEYS,
    SVG_SECURITY,
    localized,
)
from .validator import validate

def expect_failure(operation, label: str) -> None:
    try:
        operation()
    except (KeyError, TypeError, ValueError):
        return
    raise AssertionError(f"runtime receipt self-test accepted {label}")


def element(
    identifier: str,
    role: str,
    values: set[str],
    label: Optional[str] = None,
) -> dict:
    ordered = sorted(values)
    return {
        "identifier": identifier,
        "role": role,
        "label": label or ordered[0],
        "treeValues": ordered,
    }


def model(
    state: str,
    visible: Optional[str] = None,
    pending: Optional[str] = None,
    replacement: Optional[str] = None,
    message: Optional[str] = None,
) -> dict:
    return {
        "state": state,
        "visibleAsset": visible,
        "pendingAsset": pending,
        "replacementFailureAsset": replacement,
        "message": message,
    }


def self_test() -> None:
    with tempfile.TemporaryDirectory(prefix="oneview-runtime-receipt-") as temporary:
        root = Path(temporary)
        catalog_path = root / "Localizable.xcstrings"
        receipt_path = root / "receipt.json"
        strings = {
            key: {
                "localizations": {
                    "en": {"stringUnit": {"value": f"en:{key}"}},
                    "ru": {"stringUnit": {"value": f"ru:{key}"}},
                }
            }
            for key in LOCALIZED_KEYS
        }
        strings["viewer.loading"]["localizations"]["ru"]["stringUnit"]["value"] = "ru:Loading %@"
        catalog_path.write_text(json.dumps({"strings": strings}), encoding="utf-8")
        expected = {key: localized(strings, key, "ru") for key in LOCALIZED_KEYS}
        failure = expected["error.prepare_image"]
        receipt = {
            "schemaVersion": 4,
            "language": "ru",
            "menuTitles": [expected[key] for key in MENU_KEYS],
            "viewerStages": [
                {
                    "name": "coldLoading",
                    "model": model("empty", pending=COLD_FAILURE),
                    "viewerContentSize": {"width": 360, "height": 360},
                    "windowAccessibility": element(
                        "viewer.window", "AXWindow", {COLD_FAILURE}
                    ),
                    "accessibility": element(
                        "viewer.coldLoading",
                        "AXGroup",
                        {expected["viewer.loading"].replace("%@", COLD_FAILURE)},
                    ),
                },
                {
                    "name": "coldFailure",
                    "model": model("failed", visible=COLD_FAILURE, message=failure),
                    "viewerContentSize": {"width": 360, "height": 360},
                    "windowAccessibility": element(
                        "viewer.window", "AXWindow", {COLD_FAILURE}
                    ),
                    "accessibility": element(
                        "viewer.coldFailure", "AXGroup", {COLD_FAILURE, failure}
                    ),
                },
                {
                    "name": "committed",
                    "model": model("presented", visible=COMMITTED),
                    "viewerContentSize": {"width": 640, "height": 360},
                    "windowAccessibility": element(
                        "viewer.window", "AXWindow", {COMMITTED}
                    ),
                    "accessibility": element(
                        "viewer.presentation.raster", "AXImage", {COMMITTED}
                    ),
                },
                {
                    "name": "hotReplacementFailure",
                    "model": model(
                        "presented",
                        visible=COMMITTED,
                        replacement=HOT_FAILURE,
                        message=failure,
                    ),
                    "viewerContentSize": {"width": 640, "height": 360},
                    "windowAccessibility": element(
                        "viewer.window", "AXWindow", {COMMITTED}
                    ),
                    "accessibility": element(
                        "viewer.hotReplacementFailure",
                        "AXGroup",
                        {HOT_FAILURE, failure},
                    ),
                },
            ],
            "svgSecurity": {
                "fileName": SVG_SECURITY,
                "model": model("presented", visible=SVG_SECURITY),
                "siblingStyle": "rgb(17, 101, 203)",
                "authoredScript": "executed",
                "interactionCount": 1,
                "networkControlResult": "loaded",
                "networkResult": "blocked",
                "topLevelProtocol": "oneview-svg:",
                "windowAccessibility": element(
                    "viewer.window", "AXWindow", {SVG_SECURITY}
                ),
            },
            "settingsTabs": [
                {
                    "name": "viewing",
                    "interface": {
                        "contentSize": {"width": 580, "height": 430},
                        "windowAccessibility": element(
                            "settings.window",
                            "AXWindow",
                            {expected["settings.window.title"]},
                        ),
                        "accessibility": element(
                            "settings.tab.viewing.content",
                            "AXGroup",
                            {expected["settings.tab.viewing"]},
                        ),
                    },
                },
                {
                    "name": "files",
                    "interface": {
                        "contentSize": {"width": 580, "height": 430},
                        "windowAccessibility": element(
                            "settings.window",
                            "AXWindow",
                            {expected["settings.window.title"]},
                        ),
                        "accessibility": element(
                            "settings.tab.files.content",
                            "AXGroup",
                            {expected["settings.tab.files"]},
                        ),
                    },
                },
            ],
            "help": {
                "contentSize": {"width": 620, "height": 500},
                "windowAccessibility": element(
                    "help.window", "AXWindow", {expected["help.window.title"]}
                ),
                "accessibility": element(
                    "help.content",
                    "AXGroup",
                    {expected[key] for key in HELP_KEYS},
                    label=expected["help.window.title"],
                ),
            },
        }
        receipt_path.write_text(json.dumps(receipt), encoding="utf-8")
        validate(receipt_path, catalog_path, "ru")

        mutations = [
            ("another language", lambda value: value.update(language="en")),
            ("an incomplete menu", lambda value: value.update(menuTitles=[])),
            ("a missing Viewer stage", lambda value: value["viewerStages"].pop()),
            (
                "Viewer stages in another order",
                lambda value: value["viewerStages"].reverse(),
            ),
            (
                "another ViewerModel state",
                lambda value: value["viewerStages"][1]["model"].update(state="empty"),
            ),
            (
                "an unlocalized observed failure",
                lambda value: value["viewerStages"][1]["accessibility"].update(
                    treeValues=[COLD_FAILURE, "unlocalized"]
                ),
            ),
            (
                "a missing accessibility identifier",
                lambda value: value["viewerStages"][2]["accessibility"].update(identifier=""),
            ),
            (
                "a missing Viewer window",
                lambda value: value["viewerStages"][2].update(windowAccessibility={}),
            ),
            (
                "another accessibility role",
                lambda value: value["viewerStages"][2]["accessibility"].update(role="AXButton"),
            ),
            (
                "another Viewer geometry",
                lambda value: value["viewerStages"][2].update(
                    viewerContentSize={"width": 1, "height": 1}
                ),
            ),
            (
                "a reserved header shrinking the fixture viewport",
                lambda value: value["viewerStages"][2].update(
                    viewerContentSize={"width": 640, "height": 404}
                ),
            ),
            ("a missing Settings tab", lambda value: value["settingsTabs"].pop()),
            (
                "another Settings value",
                lambda value: value["settingsTabs"][0]["interface"]["accessibility"].update(
                    treeValues=["wrong"]
                ),
            ),
            (
                "another selected Settings tab",
                lambda value: value["settingsTabs"][0]["interface"]["accessibility"].update(
                    label="wrong"
                ),
            ),
            (
                "a hot failure window resize",
                lambda value: value["viewerStages"][3].update(
                    viewerContentSize={"width": 600, "height": 300}
                ),
            ),
            (
                "missing SVG security evidence",
                lambda value: value.update(svgSecurity={}),
            ),
            (
                "an unreachable SVG network control",
                lambda value: value["svgSecurity"].update(
                    networkControlResult="blocked"
                ),
            ),
            (
                "an allowed SVG network request",
                lambda value: value["svgSecurity"].update(networkResult="loaded"),
            ),
            (
                "a missing SVG sibling style",
                lambda value: value["svgSecurity"].update(siblingStyle=""),
            ),
            (
                "a successful SVG top-level escape",
                lambda value: value["svgSecurity"].update(topLevelProtocol="https:"),
            ),
            (
                "missing Help evidence",
                lambda value: value["help"].update(accessibility={}),
            ),
            (
                "another Help content label",
                lambda value: value["help"]["accessibility"].update(label="wrong"),
            ),
        ]
        for label, mutation in mutations:
            mutated = copy.deepcopy(receipt)
            mutation(mutated)
            receipt_path.write_text(json.dumps(mutated), encoding="utf-8")
            expect_failure(lambda: validate(receipt_path, catalog_path, "ru"), label)
