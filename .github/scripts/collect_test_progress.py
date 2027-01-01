#!/usr/bin/env python3
import json
import sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

from collect_ci_history import TEST_SOURCES, count_tests, git, swift_files

SINCE = "2025-01-01"
SLEEP = ["-e", r"(Task|Thread)\.sleep\(|(^|[^.[:alnum:]_])u?sleep\(", "--and", "--not", "-e", r"func u?sleep\("]


def last_commits_of_days():
    log = git("log", "--first-parent", "--date=format-local:%Y-%m-%dT%H:%M:%SZ", "--format=%cd %H", f"--since={SINCE}T00:00:00Z", "origin/develop").stdout
    days = {}
    for line in log.splitlines():
        ts, commit = line.split()
        days.setdefault(ts[:10], (ts, commit))
    return sorted(days.values())


def measure(ts, commit):
    swift_testing, xctest = count_tests(commit)
    return {"ts": ts, "sha": commit[:9], "swift_testing": swift_testing, "xctest": xctest,
            "sleeping_files": len(git("grep", "-lE", *SLEEP, commit, "--", *swift_files(TEST_SOURCES)).stdout.splitlines())}


def main(path):
    with ThreadPoolExecutor(8) as pool:
        points = list(pool.map(lambda last: measure(*last), last_commits_of_days()))
    Path(path).write_text("[\n" + ",\n".join(json.dumps(point, separators=(",", ":")) for point in points) + "\n]\n")
    print(f"{len(points)} days, {points[-1]['swift_testing']} tests on Swift Testing and {points[-1]['xctest']} on XCTest now")


if __name__ == "__main__":
    main(sys.argv[1])
