#!/usr/bin/env python3
"""Check the app's .strings tables on macOS."""

import json
from pathlib import Path
import re
import subprocess
import sys


APP = Path(__file__).resolve().parents[1] / "app/DLiPARebuild"
LOCALIZATION = APP / "Localization"
PLACEHOLDER = re.compile(r"%%|%(?:(\d+)\$)?(ld|d|@)")


def format_arguments(text):
    """Compare argument types by position, allowing a translator to reorder them."""
    arguments = []
    for match in PLACEHOLDER.finditer(text):
        if match.group() != "%%":
            index = int(match[1]) if match[1] else len(arguments) + 1
            arguments.append((index, match[2]))
    return sorted(arguments)


def main():
    swift = (LOCALIZATION / "AppLocalization.swift").read_text(encoding="utf-8")
    supported = set(re.findall(r'^    case \w+ = "([\w-]+)"$', swift, re.MULTILINE))
    tables = {path.parent.stem: path for path in LOCALIZATION.glob("*.lproj/Localizable.strings")}
    if not supported or supported != tables.keys() or list(APP.glob("*.lproj")):
        sys.exit("Language choices and .lproj files must match under Localization/.")

    localized = {}
    for language, path in sorted(tables.items()):
        data = subprocess.check_output(["plutil", "-convert", "json", "-o", "-", str(path)])
        localized[language] = json.loads(data)

    english = localized["en"]
    problems = []
    for language, table in localized.items():
        if missing := english.keys() - table.keys():
            problems.append(f"{language}: missing keys: {', '.join(sorted(missing))}")
        if extra := table.keys() - english.keys():
            problems.append(f"{language}: extra keys: {', '.join(sorted(extra))}")
        for key in table.keys() & english.keys():
            value = table[key]
            if not isinstance(value, str) or not value.strip():
                problems.append(f"{language}: empty or non-string value for {key}")
            elif format_arguments(value) != format_arguments(english[key]):
                problems.append(f"{language}: mismatched format arguments for {key}")

    if problems:
        sys.exit("\n".join(problems))
    print(f"Localization tables match: {len(localized)} languages, {len(english)} strings each.")


if __name__ == "__main__":
    main()
