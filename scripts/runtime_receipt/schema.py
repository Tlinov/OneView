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
SVG_SECURITY = "runtime-interactive.svg"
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
    # The fixed file header occupies its own space, outside the raster viewport.
    # Keep the fixture's existing canvas bounds, rather than stretching them.
    media_height = value.get("height", -1) - 44
    if not 360 <= width <= 640 or not 240 <= media_height <= 360:
        raise ValueError(f"committed Viewer has invalid fixture viewport: {width}x{media_height}")
    if not math.isclose(media_height, width * 360 / 640, abs_tol=1):
        raise ValueError("committed Viewer did not reserve the header outside the fixture")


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
