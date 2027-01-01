#!/usr/bin/env python3
import json
import sys
from pathlib import Path


def find(collected, releases):
    for release in releases:
        if collected.get(release["version"], {}).get("previous") != release["previous"]:
            return release
    return None


def add(collected, previous, version, changes):
    # No changes file: one of the two does not build. Saved as null, so that the next night goes on to another release.
    lines = changes.read_text().splitlines() if changes.exists() else None
    return collected | {version: {"previous": previous, "changes": lines}}


if __name__ == "__main__":
    command, path = sys.argv[1], Path(sys.argv[2])
    collected = json.loads(path.read_text()) if path.exists() else {}
    if command == "find":
        if release := find(collected, json.loads(Path(sys.argv[3]).read_text())["releases"]):
            print(f"previous={release['previous']}\nversion={release['version']}")
    else:
        previous, version, changes = sys.argv[3], sys.argv[4], Path(sys.argv[5])
        path.write_text(json.dumps(add(collected, previous, version, changes), ensure_ascii=False, indent=1) + "\n")
        print(f"{version}: {'compared' if changes.exists() else 'not compared'} with {previous}")
