#!/usr/bin/env python3

import copy
import json
import math
import sys
import tempfile
from pathlib import Path
from typing import Optional

MENU_KEYS = {
    "menu.file",
    "menu.edit",
    "menu.view",
    "menu.window",
    "menu.help",
    "menu.help.oneview_help",
}
HELP_KEYS = {
    "help.tagline",
    "help.section.open.title",
    "help.section.open.body",
    "help.section.zoom.title",
    "help.section.zoom.body",
    "help.section.documents.title",
    "help.section.documents.body",
    "help.section.edit.title",
    "help.section.edit.body",
}
LOCALIZED_KEYS = MENU_KEYS | HELP_KEYS | {
    "viewer.loading",
    "error.prepare_image",
    "settings.tab.viewing",
    "settings.tab.files",
    "settings.window.title",
    "help.window.title",
}

COLD_FAILURE = "runtime-cold-failure.png"
COMMITTED = "runtime-committed.png"
HOT_FAILURE = "runtime-hot-failure.png"
GENERIC_ROLES = {"AXGroup", "AXGenericElement", "AXScrollArea"}


def localized(catalog: dict, key: str, language: str) -> str:
    return catalog[key]["localizations"][language]["stringUnit"]["value"]


def require_size(value: dict, width: float, height: float, name: str) -> None:
    if not isinstance(value, dict):
        raise ValueError(f"{name} has no observed size")
    if not math.isclose(value.get("width", -1), width, abs_tol=0.5):
        raise ValueError(f"{name} has the wrong width")
    if not math.isclose(value.get("height", -1), height, abs_tol=0.5):
        raise ValueError(f"{name} has the wrong height")


def require_committed_size(value: dict) -> None:
    if not isinstance(value, dict):
        raise ValueError("committed Viewer has no observed size")
    width = value.get("width", -1)
    height = value.get("height", -1)
    if not 360 <= width <= 640 or not 240 <= height <= 360:
        raise ValueError("committed Viewer is outside its fixture geometry bounds")


def require_accessibility(
    value: dict,
    identifier: str,
    roles: set[str],
    required_values: set[str],
    name: str,
) -> None:
    if not isinstance(value, dict):
        raise ValueError(f"{name} has no observed accessibility element")
    if value.get("identifier") != identifier:
        raise ValueError(f"{name} has another accessibility identifier")
    if value.get("role") not in roles:
        raise ValueError(f"{name} has another accessibility role")
    tree_values = value.get("treeValues")
    if not isinstance(tree_values, list) or tree_values != sorted(set(tree_values)):
        raise ValueError(f"{name} has an invalid accessibility value tree")
    if not required_values <= set(tree_values):
        raise ValueError(f"{name} is missing observed localized accessibility values")
    scalar_values = {
        item for item in (value.get("label"), value.get("title"), value.get("value"))
        if isinstance(item, str) and item
    }
    if not scalar_values:
        raise ValueError(f"{name} has no observed scalar accessibility value")


def require_model(value: dict, expected: dict, name: str) -> None:
    if not isinstance(value, dict):
        raise ValueError(f"{name} has no ViewerModel evidence")
    for key, expected_value in expected.items():
        if value.get(key) != expected_value:
            raise ValueError(f"{name} has the wrong ViewerModel {key}")


def require_viewer_window(stage: dict, title: str, name: str) -> None:
    require_accessibility(
        stage.get("windowAccessibility"),
        "viewer.window",
        {"AXWindow"},
        {title},
        f"{name} window",
    )


def validate(receipt_path: Path, catalog_path: Path, language: str) -> None:
    receipt = json.loads(receipt_path.read_text(encoding="utf-8"))
    catalog = json.loads(catalog_path.read_text(encoding="utf-8"))["strings"]
    if receipt.get("schemaVersion") != 3 or receipt.get("language") != language:
        raise ValueError("runtime interface receipt has another schema or language")

    expected = {key: localized(catalog, key, language) for key in LOCALIZED_KEYS}
    if not {expected[key] for key in MENU_KEYS} <= set(receipt.get("menuTitles", [])):
        raise ValueError("localized runtime menu is incomplete")

    stages = receipt.get("viewerStages")
    expected_names = ["coldLoading", "coldFailure", "committed", "hotReplacementFailure"]
    if not isinstance(stages, list) or [stage.get("name") for stage in stages] != expected_names:
        raise ValueError("runtime Viewer journey is missing, duplicated, or out of order")
    stage_by_name = {stage["name"]: stage for stage in stages}
    if len(stage_by_name) != len(expected_names):
        raise ValueError("runtime Viewer journey contains duplicate states")

    loading = stage_by_name["coldLoading"]
    require_model(
        loading.get("model"),
        {
            "state": "empty",
            "visibleAsset": None,
            "pendingAsset": COLD_FAILURE,
            "replacementFailureAsset": None,
            "message": None,
        },
        "cold loading",
    )
    require_size(loading.get("viewerContentSize"), 360, 360, "cold loading Viewer")
    require_viewer_window(loading, COLD_FAILURE, "cold loading")
    require_accessibility(
        loading.get("accessibility"),
        "viewer.coldLoading",
        GENERIC_ROLES,
        {expected["viewer.loading"].replace("%@", COLD_FAILURE)},
        "cold loading",
    )

    failure_message = expected["error.prepare_image"]
    cold_failure = stage_by_name["coldFailure"]
    require_model(
        cold_failure.get("model"),
        {
            "state": "failed",
            "visibleAsset": COLD_FAILURE,
            "pendingAsset": None,
            "replacementFailureAsset": None,
            "message": failure_message,
        },
        "cold failure",
    )
    require_size(cold_failure.get("viewerContentSize"), 360, 360, "cold failure Viewer")
    require_viewer_window(cold_failure, COLD_FAILURE, "cold failure")
    require_accessibility(
        cold_failure.get("accessibility"),
        "viewer.coldFailure",
        GENERIC_ROLES,
        {COLD_FAILURE, failure_message},
        "cold failure",
    )

    committed = stage_by_name["committed"]
    require_model(
        committed.get("model"),
        {
            "state": "presented",
            "visibleAsset": COMMITTED,
            "pendingAsset": None,
            "replacementFailureAsset": None,
            "message": None,
        },
        "committed presentation",
    )
    committed_size = committed.get("viewerContentSize")
    require_committed_size(committed_size)
    require_viewer_window(committed, COMMITTED, "committed Viewer")
    require_accessibility(
        committed.get("accessibility"),
        "viewer.presentation.raster",
        {"AXImage"},
        {COMMITTED},
        "committed presentation",
    )

    hot_failure = stage_by_name["hotReplacementFailure"]
    require_model(
        hot_failure.get("model"),
        {
            "state": "presented",
            "visibleAsset": COMMITTED,
            "pendingAsset": None,
            "replacementFailureAsset": HOT_FAILURE,
            "message": failure_message,
        },
        "hot replacement failure",
    )
    if hot_failure.get("viewerContentSize") != committed_size:
        raise ValueError("hot failure changed the committed Viewer window size")
    require_viewer_window(hot_failure, COMMITTED, "hot failure")
    require_accessibility(
        hot_failure.get("accessibility"),
        "viewer.hotReplacementFailure",
        GENERIC_ROLES,
        {HOT_FAILURE, failure_message},
        "hot replacement failure",
    )

    tabs = receipt.get("settingsTabs")
    if not isinstance(tabs, list) or [tab.get("name") for tab in tabs] != ["viewing", "files"]:
        raise ValueError("both Settings tabs were not opened in order")
    viewing = tabs[0].get("interface", {})
    require_size(viewing.get("contentSize"), 580, 430, "Viewing Settings")
    require_accessibility(
        viewing.get("windowAccessibility"),
        "settings.window",
        {"AXWindow"},
        {expected["settings.window.title"]},
        "Viewing Settings window",
    )
    require_accessibility(
        viewing.get("accessibility"),
        "settings.tab.viewing.content",
        GENERIC_ROLES,
        {expected["settings.tab.viewing"]},
        "Viewing Settings",
    )
    if viewing["accessibility"].get("label") != expected["settings.tab.viewing"]:
        raise ValueError("Viewing Settings did not expose the selected tab value")
    files = tabs[1].get("interface", {})
    require_size(files.get("contentSize"), 580, 430, "Files Settings")
    require_accessibility(
        files.get("windowAccessibility"),
        "settings.window",
        {"AXWindow"},
        {expected["settings.window.title"]},
        "Files Settings window",
    )
    require_accessibility(
        files.get("accessibility"),
        "settings.tab.files.content",
        GENERIC_ROLES,
        {expected["settings.tab.files"]},
        "Files Settings",
    )
    if files["accessibility"].get("label") != expected["settings.tab.files"]:
        raise ValueError("Files Settings did not expose the selected tab value")

    help_interface = receipt.get("help", {})
    require_size(help_interface.get("contentSize"), 620, 500, "Help")
    require_accessibility(
        help_interface.get("windowAccessibility"),
        "help.window",
        {"AXWindow"},
        {expected["help.window.title"]},
        "Help window",
    )
    require_accessibility(
        help_interface.get("accessibility"),
        "help.content",
        {"AXGroup"},
        {expected[key] for key in HELP_KEYS},
        "Help",
    )
    if help_interface["accessibility"].get("label") != expected["help.window.title"]:
        raise ValueError("Help did not expose its localized content label")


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
            "schemaVersion": 3,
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


if __name__ == "__main__":
    if sys.argv[1:] == ["--self-test"]:
        self_test()
        print("Runtime interface receipt self-test passed")
    elif len(sys.argv) == 4:
        validate(Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3])
        print(f"Runtime interface receipt verified: {sys.argv[1]}")
    else:
        raise SystemExit(
            "usage: verify-runtime-interface-receipt.py RECEIPT XCSTRINGS LANGUAGE | --self-test"
        )
