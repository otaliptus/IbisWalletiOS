#!/usr/bin/env python3
"""Refresh the shared Android images, fonts, BIP39 list and translations from this checkout."""
import json
from pathlib import Path
import shutil
import subprocess
import xml.etree.ElementTree as ET

IOS = Path(__file__).resolve().parents[1]
MAIN = IOS.parent / "app/src/main"
ANDROID = MAIN / "res"
RESOURCES = IOS / "Core/Resources"
APP = IOS / "App/Resources"
LOCALES = {
    "en": "", "es": "-es", "pt-BR": "-pt-rBR", "ru": "-ru", "fr": "-fr", "de": "-de",
    "ja": "-ja", "zh-Hans": "-zh-rCN", "id": "-in",
}


def strings(suffix):
    path = ANDROID / f"values{suffix}/strings.xml"
    entries = {}
    for element in ET.parse(path).findall("string"):
        text = "".join(element.itertext())
        text = text.replace("\\'", "'").replace('\\"', '"').replace("\\n", "\n")
        entries[element.attrib["name"]] = text
    return entries


def translations():
    from Localization import LANGUAGES, PERMISSIONS, catalog, localized_copy, ui_copy, write_strings
    assert list(LOCALES) == LANGUAGES
    english = strings("")
    labels = ui_copy()
    overrides = catalog()
    for locale, suffix in LOCALES.items():
        pairs = localized_copy(english, strings(suffix), locale, labels, overrides)
        folder = locale + ".lproj"
        write_strings(RESOURCES / folder / "Localizable.strings", pairs)
        permissions = {key: pairs.get(text, text) for key, text in PERMISSIONS.items()}
        write_strings(APP / folder / "InfoPlist.strings", permissions)


def icons():
    # Translate the vector path commands directly. iOS supplies its own icon mask.
    assets = APP / "Assets.xcassets"
    assets.mkdir(parents=True, exist_ok=True)
    info = {"author": "xcode", "version": 1}
    (assets / "Contents.json").write_text(json.dumps({"info": info}, indent=2) + "\n")
    for file in (ANDROID / "drawable-nodpi").glob("*.png"):
        folder = assets / (file.stem + ".imageset")
        folder.mkdir(exist_ok=True)
        shutil.copyfile(file, folder / file.name)
        image = {"filename": file.name, "idiom": "universal", "scale": "2x"}
        (folder / "Contents.json").write_text(json.dumps({"images": [image], "info": info}, indent=2) + "\n")
    for suffix, name in [("", "AppIcon"), ("_calculator", "Calculator")]:
        def vector(layer):
            xml = ANDROID / f"drawable/ic_launcher{suffix}_{layer}.xml"
            return ET.parse(xml).find(".//path")

        key = "{http://schemas.android.com/apk/res/android}"
        color = vector("background").get(key + "fillColor")
        foreground = vector("foreground")
        path = foreground.get(key + "pathData")
        # Android defaults to nonzero winding. Even-odd would punch a hole in the Ibis mark.
        fill_rule = "evenodd" if foreground.get(key + "fillType") == "evenOdd" else "nonzero"
        # Frame the original vector to match the square Android store icon in fastlane.
        rect = "0.375 -8.375 99.625 99.625" if not suffix else "-120 -120 752 752"
        xml = f"""<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="{rect}">
        <rect x="-500" y="-500" width="1500" height="1500" fill="{color}"/>
        <path d="{path}" fill="white" fill-rule="{fill_rule}"/></svg>"""
        folder = assets / (name + ".appiconset")
        folder.mkdir(exist_ok=True)
        image = {"filename": name + ".png", "idiom": "universal", "platform": "ios", "size": "1024x1024"}
        (folder / "Contents.json").write_text(json.dumps({"images": [image], "info": info}, indent=2) + "\n")
        subprocess.run(["swift", "-module-cache-path", str(IOS / ".build/ModuleCache"),
                        str(IOS / "Tools/RenderVector.swift"), str(folder / image["filename"])],
                       input=xml.encode(), check=True)


if __name__ == "__main__":
    import sys
    if sys.argv[1:] == ["--translations"]:
        translations()
        sys.exit(0)
    APP.mkdir(exist_ok=True, parents=True)
    RESOURCES.mkdir(exist_ok=True, parents=True)
    for source in ["font", "raw"]:
        for file in (ANDROID / source).iterdir():
            if not file.is_file():
                continue
            if file.suffix == ".txt":
                lines = [line.rstrip() for line in file.read_text().splitlines()]
                (APP / file.name).write_text("\n".join(lines) + "\n")
            else:
                shutil.copyfile(file, APP / file.name)
    shutil.copyfile(MAIN / "assets/bip39_english.txt", RESOURCES / "bip39_english.txt")
    translations()
    icons()
