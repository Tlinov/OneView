#!/usr/bin/env python3

import json
import math
import sys
import tempfile
from pathlib import Path

LOCALIZED_KEYS = {
    "menu.file",
    "menu.edit",
    "menu.view",
    "menu.window",
    "menu.help",
    "menu.help.oneview_help",
    "help.window.title",
    "help.tagline",
    "help.section.open.title",
    "help.section.open.body",
    "help.section.zoom.title",
    "help.section.zoom.body",
    "help.section.documents.title",
    "help.section.documents.body",
    "help.section.edit.title",
    "help.section.edit.body",
    "settings.window.title",
    "settings.tab.viewing",
    "settings.tab.files",
    "viewer.loading",
    "error.preview",
    "error.pdf_password",
    "file.rename.title",
    "viewer.open.title",
    "text.save",
    "format.category.images",
}
MENU_KEYS = {
    "menu.file",
    "menu.edit",
    "menu.view",
    "menu.window",
    "menu.help",
    "menu.help.oneview_help",
}
SETTINGS_ACCESSIBILITY_KEYS = {
    "settings.window.title",
    "settings.tab.viewing",
    "settings.tab.files",
}
HELP_ACCESSIBILITY_KEYS = {
    "help.window.title",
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


def require_size(receipt: dict, name: str, width: float, height: float) -> None:
    size = receipt.get(name, {})
    if not math.isclose(size.get("width", -1), width, abs_tol=0.5):
        raise ValueError(f"{name} has the wrong width")
    if not math.isclose(size.get("height", -1), height, abs_tol=0.5):
        raise ValueError(f"{name} has the wrong height")


def validate(receipt_path: Path, catalog_path: Path, language: str) -> None:
    receipt = json.loads(receipt_path.read_text(encoding="utf-8"))
    catalog = json.loads(catalog_path.read_text(encoding="utf-8"))["strings"]
    if receipt.get("schemaVersion") != 2 or receipt.get("language") != language:
        raise ValueError("runtime interface receipt has another schema or language")

    expected = {
        key: catalog[key]["localizations"][language]["stringUnit"]["value"]
        for key in LOCALIZED_KEYS
    }
    if receipt.get("localizedStrings") != expected:
        raise ValueError("runtime strings differ from the selected compiled localization")
    if not {expected[key] for key in MENU_KEYS} <= set(receipt.get("menuTitles", [])):
        raise ValueError("localized runtime menu is incomplete")
    if not {expected[key] for key in SETTINGS_ACCESSIBILITY_KEYS} <= set(
        receipt.get("settingsAccessibilityStrings", [])
    ):
        raise ValueError("localized Settings accessibility tree is incomplete")
    if not {expected[key] for key in HELP_ACCESSIBILITY_KEYS} <= set(
        receipt.get("helpAccessibilityStrings", [])
    ):
        raise ValueError("localized Help accessibility tree is incomplete")
    examples = receipt.get("userFacingExamples", {})
    if examples != {
        "loading": expected["viewer.loading"].replace("%@", "fixture.svg"),
        "previewError": expected["error.preview"],
        "pdfPasswordError": expected["error.pdf_password"],
    }:
        raise ValueError("localized loading or failure path differs from its owner")
    require_size(receipt, "viewerContentSize", 360, 360)
    require_size(receipt, "settingsContentSize", 580, 430)
    require_size(receipt, "helpContentSize", 620, 500)


def expect_failure(operation, label: str) -> None:
    try:
        operation()
    except (KeyError, TypeError, ValueError):
        return
    raise AssertionError(f"runtime receipt self-test accepted {label}")


def self_test() -> None:
    with tempfile.TemporaryDirectory(prefix="oneview-runtime-receipt-") as temporary:
        root = Path(temporary)
        catalog_path = root / "Localizable.xcstrings"
        receipt_path = root / "receipt.json"
        strings = {}
        for key in LOCALIZED_KEYS:
            strings[key] = {
                "localizations": {
                    "en": {"stringUnit": {"value": f"en:{key}"}},
                    "ru": {"stringUnit": {"value": f"ru:{key}"}},
                }
            }
        catalog_path.write_text(json.dumps({"strings": strings}), encoding="utf-8")
        expected = {key: f"ru:{key}" for key in LOCALIZED_KEYS}
        receipt = {
            "schemaVersion": 2,
            "language": "ru",
            "localizedStrings": expected,
            "menuTitles": [expected[key] for key in MENU_KEYS],
            "settingsAccessibilityStrings": [
                expected[key] for key in SETTINGS_ACCESSIBILITY_KEYS
            ],
            "helpAccessibilityStrings": [
                expected[key] for key in HELP_ACCESSIBILITY_KEYS
            ],
            "userFacingExamples": {
                "loading": expected["viewer.loading"].replace("%@", "fixture.svg"),
                "previewError": expected["error.preview"],
                "pdfPasswordError": expected["error.pdf_password"],
            },
            "viewerContentSize": {"width": 360, "height": 360},
            "settingsContentSize": {"width": 580, "height": 430},
            "helpContentSize": {"width": 620, "height": 500},
        }
        receipt_path.write_text(json.dumps(receipt), encoding="utf-8")
        validate(receipt_path, catalog_path, "ru")

        for label, mutation in [
            ("another language", lambda value: value.update(language="en")),
            (
                "a host-owned localization",
                lambda value: value["localizedStrings"].update({"menu.file": "Host File"}),
            ),
            ("an incomplete menu", lambda value: value.update(menuTitles=[])),
            (
                "an incomplete Settings accessibility tree",
                lambda value: value.update(settingsAccessibilityStrings=[]),
            ),
            (
                "an incomplete Help accessibility tree",
                lambda value: value.update(helpAccessibilityStrings=[]),
            ),
            (
                "another user-facing failure",
                lambda value: value["userFacingExamples"].update(
                    {"previewError": "unlocalized"}
                ),
            ),
            (
                "another viewer geometry",
                lambda value: value.update(viewerContentSize={"width": 1, "height": 1}),
            ),
            (
                "another Help geometry",
                lambda value: value.update(helpContentSize={"width": 1, "height": 1}),
            ),
        ]:
            mutated = json.loads(json.dumps(receipt))
            mutation(mutated)
            receipt_path.write_text(json.dumps(mutated), encoding="utf-8")
            expect_failure(
                lambda: validate(receipt_path, catalog_path, "ru"),
                label,
            )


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
