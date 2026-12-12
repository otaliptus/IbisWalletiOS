"""Copy original simulator PNGs only from disposable wallet runs into the offline storyboard."""
import argparse
import json
from pathlib import Path
import re
import shutil
import struct

ROOT = Path(__file__).resolve().parents[2]
IMAGES = ROOT / "Storyboard" / "images"
# Explicitly named XCTest attachments. Exclude automatic failure captures, logs and videos.
ATTACHMENTS = {
    "Welcome": "welcome", "Empty wallet": "empty", "Dashboard": "home",
    "Spanish welcome": "spanish", "Welcome Deutsch": "german",
    "Welcome Português (Brasil)": "portuguese", "Welcome 简体中文": "chinese",
    "App lock": "lock", "Locked wallet": "locked-wallet", "Calculator": "calculator",
    "Shuffled PIN": "shuffled", "Clipboard timing": "clipboard",
    "Security settings": "lock-settings", "Secondary profile setup": "duress",
    "Spanish lock screen": "spanish-lock", "Selective restore": "restore",
    "Label export": "label-export", "Multisig policy": "multisig-policy",
    "Silent receive": "silent-receive", "Silent scan height": "silent-height",
    "Offline Payjoin": "payjoin-receive", "Payjoin options": "payjoin-settings",
    "Receive": "request", "Send": "batch", "Landscape send": "landscape",
    "Local payment received": "funded", "Local output selected": "chosen",
    "Local payment review": "review", "Local broadcast accepted": "submitted",
    "Confirm wallet removal": "delete-wallet", "Confirm account change": "change-account",
    "Confirm watch-only removal": "delete-watch",
    "Donation address": "donation", "Paste signed transaction": "paste-signed",
    "Search later address": "address-search", "Show remaining used addresses": "show-all",
    "Scanner without camera": "scan", "Import multisig configuration": "multi-import",
    "Bitcoin address details": "address-detail",
    "Spent and change addresses": "used", "Animated PSBT": "animated",
    "Broadcast transaction": "manual-review", "Broadcast confirmation": "manual-confirm",
    "Offline signer outputs": "offline-review", "Signed for export": "signed",
    "Decoded Lightning address": "decoded", "Opened from a link": "link",
    "Price settings": "prices", "Custom dust threshold": "dust",
    "Large balance": "large-balance", "Large secure entry": "large-entry",
    "Large send": "large-send", "Large receive": "large-receive",
    "Node balance": "node-home", "Lightning payment": "node-send",
    "Liquid address": "liquid-request", "Liquid change addresses": "liquid-change",
    "Liquid dashboard": "liquid-home", "Swap offline": "swap-offline",
    "Ark dashboard": "ark-home", "Ark database": "ark-database", "Ark transfer": "ark-board",
    "Spark dashboard": "spark-home", "Spark deposit": "spark-deposit",
    "Spark recovery": "spark-recovery", "Spark transfer": "spark-funding",
}
# The second challenge frame scrolls the covered content behind the PIN sheet.
# Extra pages of an address list repeat the first row’s controls.
SKIP = {"drawer-2", "challenge-2", *(f"{book}-{n}" for book in ("addresses", "liquid-addresses") for n in range(2, 7))}


def copy(source, key):
    if not re.fullmatch(r"[a-z0-9-]+", key):
        raise ValueError(f"Unexpected image name {key}")
    with source.open("rb") as stream:
        header = stream.read(24)
    if header[:8] != b"\x89PNG\r\n\x1a\n" or min(struct.unpack(">II", header[16:])) < 320:
        raise ValueError(f"Expected a simulator PNG at {source}")
    shutil.copyfile(source, IMAGES / f"{key}.png")


def attachments(folders):
    # First occurrence wins. Put the newest successful iPhone results first.
    copied = set()
    for path in folders:
        tests = json.loads((path / "manifest.json").read_text())
        for test in tests:
            for image in test["attachments"]:
                if image.get("isAssociatedWithFailure"):
                    continue
                title = image["suggestedHumanReadableName"].split("_0_")[0]
                key = ATTACHMENTS.get(title)
                if key is None or key in copied:
                    continue
                file = path / Path(image["exportedFileName"]).name
                copy(file, "test-" + key)
                copied.add(key)
    print(f"Copied {len(copied)} named UI test images")
    missing = sorted(set(ATTACHMENTS.values()) - copied)
    if missing:
        print("No new captures for", ", ".join(missing))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--frames", type=Path, help="Output directory from capture.sh")
    parser.add_argument("--tests", type=Path, nargs="+", help="Exported xcresult attachment directories")
    args = parser.parse_args()
    IMAGES.mkdir(parents=True, exist_ok=True)
    if args.frames:
        frames = [file for file in args.frames.glob("*.png") if file.stem not in SKIP]
        for frame in frames:
            copy(frame, frame.stem)
        print(f"Copied {len(frames)} SwiftUI previews")
    if args.tests:
        attachments(args.tests)
