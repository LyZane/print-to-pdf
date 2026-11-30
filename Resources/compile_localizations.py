#!/usr/bin/env python3
import json
import re
import sys
from collections import Counter
from pathlib import Path

PLACEHOLDER = re.compile(r"%(?:\d+\$)?(?:\d+)?(?:ll)?[@dfuxX]")


def escape(value: str) -> str:
    return (
        value.replace("\\", "\\\\")
        .replace('"', '\\"')
        .replace("\n", "\\n")
        .replace("\r", "\\r")
        .replace("\t", "\\t")
    )


def main() -> None:
    source = Path(sys.argv[1])
    output = Path(sys.argv[2])
    catalog = json.loads(source.read_text(encoding="utf-8"))
    locales = catalog["locales"]
    strings = catalog["strings"]
    if "en" not in locales or len(locales) != len(set(locales)):
        raise ValueError("The locale list must contain unique values and English")

    for key, translations in strings.items():
        if set(translations) != set(locales):
            missing = set(locales) - set(translations)
            extra = set(translations) - set(locales)
            raise ValueError(f"{key}: missing={sorted(missing)}, extra={sorted(extra)}")
        expected = Counter(PLACEHOLDER.findall(translations["en"]))
        for locale, value in translations.items():
            if not value.strip():
                raise ValueError(f"{key}: empty translation for {locale}")
            if Counter(PLACEHOLDER.findall(value)) != expected:
                raise ValueError(f"{key}: placeholder mismatch for {locale}")

    output.mkdir(parents=True, exist_ok=True)
    for locale in locales:
        directory = output / f"{locale}.lproj"
        directory.mkdir(exist_ok=True)
        lines = [f'"{escape(key)}" = "{escape(translations[locale])}";' for key, translations in strings.items()]
        (directory / "Localizable.strings").write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(f"Compiled {len(strings)} strings for {len(locales)} locales")


if __name__ == "__main__":
    main()
