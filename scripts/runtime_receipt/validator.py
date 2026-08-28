import json
from pathlib import Path

from .schema import (
    COLD_FAILURE,
    COMMITTED,
    GENERIC_ROLES,
    HELP_KEYS,
    HOT_FAILURE,
    LOCALIZED_KEYS,
    MENU_KEYS,
    SVG_SECURITY,
    localized,
    require_accessibility,
    require_committed_size,
    require_model,
    require_size,
    require_viewer_window,
)

def validate(receipt_path: Path, catalog_path: Path, language: str) -> None:
    receipt = json.loads(receipt_path.read_text(encoding="utf-8"))
    catalog = json.loads(catalog_path.read_text(encoding="utf-8"))["strings"]
    if receipt.get("schemaVersion") != 4 or receipt.get("language") != language:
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

    svg = receipt.get("svgSecurity")
    if not isinstance(svg, dict) or svg.get("fileName") != SVG_SECURITY:
        raise ValueError("packaged SVG security journey is missing")
    require_model(
        svg.get("model"),
        {
            "state": "presented",
            "visibleAsset": SVG_SECURITY,
            "pendingAsset": None,
            "replacementFailureAsset": None,
            "message": None,
        },
        "SVG security journey",
    )
    if (
        svg.get("siblingStyle") != "rgb(17, 101, 203)"
        or svg.get("authoredScript") != "executed"
        or svg.get("interactionCount") != 1
        or svg.get("networkControlResult") != "loaded"
        or svg.get("networkResult") != "blocked"
        or svg.get("topLevelProtocol") != "oneview-svg:"
    ):
        raise ValueError("packaged SVG security contract was not observed")
    require_viewer_window(svg, SVG_SECURITY, "SVG security journey")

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
