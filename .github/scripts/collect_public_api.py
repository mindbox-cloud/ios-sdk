#!/usr/bin/env python3
import json
import sys
from pathlib import Path


def load(path):
    return json.loads(path.read_text()) if path.exists() else {}


def first_without_changes(releases, collected):
    # Older releases may not build with the current Xcode.
    newest = next((index for index, release in enumerate(releases) if release["version"] in collected), 1)
    return releases[newest - 1] if newest else None


if __name__ == "__main__":
    command, path = sys.argv[1], Path(sys.argv[2])
    collected = load(path)
    if command == "find":
        if release := first_without_changes(load(Path(sys.argv[3]))["releases"], collected):
            print(f"previous={release['previous']}\nversion={release['version']}")
    else:
        version, changes = sys.argv[3], Path(sys.argv[4]).read_text().splitlines()
        path.write_text(json.dumps({version: changes} | collected, ensure_ascii=False, indent=1) + "\n")
        print(f"{version}: {len(changes)} changed lines")
