#!/usr/bin/env python3
"""Turns the Android string resources (values/ and values-ru/) into iOS Localizable.strings, same keys."""
import re, sys, pathlib, xml.etree.ElementTree as ET

res = pathlib.Path(sys.argv[1]); out = pathlib.Path(sys.argv[2])

# Platform wording: the same sentences, but for the iPhone's own security and backup features.
PLATFORM = [
    ("Android Keystore", "the iOS Keychain"), ("Android cloud backup", "iCloud backup"),
    ("Keystore", "Keychain"), ("StrongBox hardware", "Secure Enclave hardware"), ("StrongBox", "Secure Enclave"),
    ("Android", "iOS"),
]
PLATFORM_RU = [
    ("Android Keystore", "Keychain iOS"), ("Облачное резервное копирование Android", "Резервное копирование iCloud"),
    ("Keystore", "Keychain"), ("StrongBox", "Secure Enclave"), ("Android", "iOS"),
]

def convert(text, lang="en"):
    for a, b in (PLATFORM_RU if lang == "ru" else PLATFORM): text = text.replace(a, b)
    text = text.replace("\\'", "'").replace('\\"', '"').replace("\\@", "@").replace("\\n", "\n")
    text = re.sub(r"%(\d+)\$s", r"%\1$@", text)       # %1$s -> %1$@
    text = re.sub(r"%(\d+)\$d", r"%\1$ld", text)      # %1$d -> %1$ld (64-bit Int)
    text = re.sub(r"%s", "%@", text)
    text = re.sub(r"(?<![\d$])%d", "%ld", text)
    return text

def esc(s): return s.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n")

for lang, folder in (("en", "values"), ("ru", "values-ru")):
    rows = {}
    for f in sorted((res / folder).glob("strings*.xml")):
        for el in ET.parse(f).getroot().iter("string"):
            if el.get("translatable") == "false": continue
            rows[el.get("name")] = convert("".join(el.itertext()), lang)
    d = out / f"{lang}.lproj"; d.mkdir(parents=True, exist_ok=True)
    (d / "Localizable.strings").write_text("\n".join(f'"{k}" = "{esc(v)}";' for k, v in sorted(rows.items())) + "\n", encoding="utf-8")
    print(lang, len(rows), "strings")
