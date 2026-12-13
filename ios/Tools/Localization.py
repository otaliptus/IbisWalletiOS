#!/usr/bin/env python3
"""Check localizable Swift copy against Android translations and the iOS catalog."""
import csv
import json
from pathlib import Path
import re
import sys
import unicodedata


IOS = Path(__file__).resolve().parents[1]
TOOLS = IOS / "Tools"
LANGUAGES = ["en", "es", "pt-BR", "ru", "fr", "de", "ja", "zh-Hans", "id"]
PERMISSIONS = {
    "NSCameraUsageDescription": "Scan wallet addresses, payment requests and signing QR codes.",
    "NSFaceIDUsageDescription": "Unlock Ibis Wallet and confirm spending.",
    "NFCReaderUsageDescription": "Read or write payment requests and partially signed transactions.",
    "NSLocalNetworkUsageDescription": "Connect to your selected wallet servers and Lightning node.",
}
STRINGS = re.compile(r'"((?:[^"\\\n]|\\["\\nt])*)"')
LOCAL_CONTROLS = re.compile(
    r'(?:\b(?:tr|Hint|Panel|Page|Field|LabeledPicker|LabeledContent|MenuRow|Text|Label|Toggle|Button|Section)'
    r'\(|\.accessibilityLabel\(|\.navigationTitle\(|\.alert\(|\.confirmationDialog\(|\.message\s*=)'
)
# Keep brand names, file names, script formats and wire values unchanged.
LITERAL = {
    "AC", "AMOLED", "API", "Ark", "Atkinson Hyperlegible", "AtkinsonHyperlegible-", "BIP 329",
    "BIP 329 · CSV", "BIP 389", "BSMS", "BSMS 1.0", "BIP39", "BOLT 12", "BOLT11", "BOLT12", "BTC", "Base64", "Bitcoin", "Bold",
    "CPFP", "Electrum", "Ibis", "Ibis Wallet", "Ibis-labels.jsonl", "L", "LND", "LNURL", "Legacy",
    "Legacy (P2PKH)", "Lightning", "Liquid", "MIT License · aeonBTC", "NFC", "NWC", "Nested SegWit",
    "OK", "Open Runde", "OpenRunde-", "P2SH", "PSBT", "PSET", "Payjoin", "QR", "RBF", "Regular",
    "SeedQR", "SegWit", "SegWit (P2WPKH)", "SegWit (P2WSH)", "Semibold", "SideSwap", "Spark",
    "Bitcoin Development Kit · Liquid Wallet Kit · Bark · Breez SDK · Tor · URKit",
    "CFBundleShortVersionString", "SETTLEMENT", "NATIVE", "Policy:", "L-sats",
    "TCP", "TLS", "Taproot", "Taproot (P2TR)", "Tor", "URL", "V",
}
# Additional states come from the SDK adapters or label properties.
STATE_FILES = {
    "WalletModel.swift", "Cryptography.swift", "SparkRecovery.swift", "SparkPayments.swift",
    "SparkModels.swift", "PaymentInspection.swift", "ArkModels.swift", "ArkExits.swift",
    "ArkPayments.swift", "Connection.swift", "NFCSession.swift", "DisplayOptions.swift",
    "HistoryMetadata.swift", "FeeBump.swift",
}


def swift_strings(line):
    """Yield plain (non-interpolated) Swift string literals on a line, including
    literals nested inside \\(...) interpolations, without losing quote sync."""
    i = 0
    n = len(line)
    while i < n:
        ch = line[i]
        if ch == "/" and i + 1 < n and line[i + 1] == "/":
            break
        if ch != '"':
            i += 1
            continue
        i += 1
        chars = []
        interpolated = False
        while i < n:
            c = line[i]
            if c == '"':
                i += 1
                if not interpolated:
                    yield "".join(chars)
                break
            if c == "\\" and i + 1 < n:
                nxt = line[i + 1]
                if nxt == "(":
                    interpolated = True
                    i += 2
                    depth = 1
                    start = i
                    while i < n and depth > 0:
                        if line[i] == '"':
                            # Skip nested string literal inside interpolation, scanning it via recursion.
                            i += 1
                            while i < n:
                                if line[i] == "\\" and i + 1 < n:
                                    i += 2
                                elif line[i] == '"':
                                    i += 1
                                    break
                                else:
                                    i += 1
                            continue
                        if line[i] == "(":
                            depth += 1
                        elif line[i] == ")":
                            depth -= 1
                        i += 1
                    yield from swift_strings(line[start : i - 1])
                    continue
                chars.append(c)
                chars.append(nxt)
                i += 2
                continue
            chars.append(c)
            i += 1


def ui_copy():
    """Find literal labels and alternatives. Add computed labels to the catalog explicitly."""
    keys = set(PERMISSIONS.values()) | {"Electrum server", "Custom", "Direct", "Low", "Medium", "High"}
    for path in (IOS / "Core").rglob("*.swift"):
        view = path.parent.name in ("Views", "Design")
        for line in path.read_text().splitlines():
            if line.lstrip().startswith("//"):
                continue
            if view or LOCAL_CONTROLS.search(line) or path.name in STATE_FILES:
                for raw in swift_strings(line):
                    value = raw.strip()
                    if not re.match(r'[A-Z]|^iOS |^\d+ attempts?$|^(blocks|selected|words)$', value) or value in LITERAL:
                        continue
                    if re.search(r'[{}\\]|\.swift|^https?://|^[A-Z_]+_[A-Z_]+$', value):
                        continue
                    keys.add(value)
    return keys


def normalized(text):
    return " ".join(unicodedata.normalize("NFC", text).casefold().replace("’", "'").split())


def numeric_values(text):
    """Match quantities despite localized grouping marks and percent spacing."""
    text = unicodedata.normalize("NFKC", text)
    text = re.sub(r"(?<=\d)[., ](?=\d{3}(?!\d))", "", text)
    return sorted(map(int, re.findall(r"\d+", text)))


def check_quantities(english, translation, where):
    # Android's Layer 2 label is written as an ordinal in some languages.
    if "Layer 2" in english:
        translation = translation.replace("второго уровня", "2").replace("二层", "2")
    numbers = numeric_values(english)
    if numbers and numbers != numeric_values(translation):
        raise ValueError(f"{where} changed a number in {english!r}")
    for unit in ["%", "UTC", "sat/vB", "BIP39", "PSET", "PSBT", "NIP-44", "TLS", "Tor", "NFC"]:
        if unit in english and unit not in translation:
            # Satoshis have a common localized short form in Chinese and Russian.
            if unit == "sat/vB" and ("聪/vB" in translation or "сат/vB" in translation):
                continue
            raise ValueError(f"{where} missing {unit} in {english!r}")


def catalog():
    """A row is the English key followed by one translation per supported locale."""
    result = {}
    for path in sorted((TOOLS / "Translations").glob("*.tsv")):
        with path.open(encoding="utf-8", newline="") as stream:
            rows = csv.reader(stream, delimiter="\t", quoting=csv.QUOTE_NONE)
            if next(rows) != LANGUAGES:
                raise ValueError(f"{path} has the wrong language order")
            for number, row in enumerate(rows, start=2):
                if len(row) != len(LANGUAGES) or any(not item.strip() or item.strip() != item for item in row):
                    raise ValueError(f"{path}:{number} has missing or untrimmed text")
                if row[0] in result:
                    raise ValueError(f"{path}:{number} has duplicate key {row[0]}")
                for locale, translation in zip(LANGUAGES[1:], row[1:]):
                    check_quantities(row[0], translation, f"{path}:{number} ({locale})")
                result[row[0]] = dict(zip(LANGUAGES, row))
    return result


def entries(english, localized):
    # SwiftUI keys are the original English labels. Avoid platform-specific
    # descriptions and Android's positional printf placeholders.
    result = {}
    for identifier, original in english.items():
        if original and "%" not in original and "Android" not in original and "APK" not in original:
            result.setdefault(original, localized.get(identifier, original))
    return result


def localized_copy(english, localized, locale, labels, overrides):
    pairs = entries(english, localized)
    matches = {normalized(key): value for key, value in pairs.items()}
    for key in labels:
        if normalized(key) in matches:
            pairs.setdefault(key, matches[normalized(key)])
    pairs.update({key: row[locale] for key, row in overrides.items()})
    return pairs


def write_strings(path, pairs):
    def quote(text):
        return json.dumps(text, ensure_ascii=False)

    path.parent.mkdir(exist_ok=True, parents=True)
    path.write_text(
        "// Generated by Tools/ImportResources.py\n"
        + "".join(f"{quote(k)} = {quote(v)};\n" for k, v in sorted(pairs.items())),
        encoding="utf-8",
    )


if __name__ == "__main__":
    from ImportResources import strings
    english = strings("")
    labels = ui_copy()
    originals = entries(english, english)
    overrides = catalog()
    missing = labels - localized_copy(english, english, "en", labels, overrides).keys()
    print(len(labels), "detected labels,", len(overrides), "iOS translations,", len(missing), "untranslated")
    for item in sorted(missing):
        print(item)
    if "--check" in sys.argv and missing:
        sys.exit(1)
