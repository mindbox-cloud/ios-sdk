#!/usr/bin/env python3
import json
import sys
from pathlib import Path

ATTEMPTS = 3


def find(collected, releases):
    def attempts(release):
        saved = collected.get(release["version"], {})
        return saved.get("failed", ATTEMPTS) if saved.get("previous") == release["previous"] else 0

    return min((release for release in releases if attempts(release) < ATTEMPTS), key=attempts, default=None)


def add(collected, previous, version, changes):
    if changes.exists():
        return collected | {version: {"previous": previous, "changes": changes.read_text().splitlines()}}
    # One of the two does not build: the release itself or the machine. Other releases go first, then it is tried again.
    saved = collected.get(version, {})
    failed = saved.get("failed", 0) if saved.get("previous") == previous else 0
    return collected | {version: {"previous": previous, "changes": None, "failed": failed + 1}}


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
