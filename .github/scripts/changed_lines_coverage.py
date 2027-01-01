#!/usr/bin/env python3
import json
import os
import re
import subprocess
import sys
from typing import NamedTuple


class ChangedFile(NamedTuple):
    path: str
    executable: int
    covered: int
    uncovered_ranges: list
    whole_file: str


def output_of(*command):
    return subprocess.run(command, check=True, capture_output=True, text=True).stdout


def changed_lines(base):
    diff = output_of("git", "-c", "core.quotePath=false", "diff", "--unified=0", "--no-color", "--no-ext-diff",
                     "--find-renames", "--src-prefix=a/", "--dst-prefix=b/", base, "HEAD", "--", "*.swift", "*.m")
    lines = {}
    path = None
    for line in diff.splitlines():
        if line.startswith("+++ "):
            path = line.removeprefix("+++ b/").rstrip("\t") if line.startswith("+++ b/") else None
        elif path and (hunk := re.match(r"@@ -\S+ \+(\d+)(?:,(\d+))? @@", line)):
            start, count = int(hunk[1]), int(hunk[2] or 1)
            lines.setdefault(path, set()).update(range(start, start + count))
    return lines


def shipped_files(xcresult):
    summary = json.loads(output_of("xcrun", "xccov", "view", "--report", "--json", xcresult))
    return {file["path"]: file for target in summary["targets"] if not target["name"].endswith(".xctest")
            for file in target["files"]}


def uncovered_ranges(changed, counts):
    result = []
    run_end = None
    for line in sorted(changed):
        covered = counts.get(line, 0) > 0
        if covered or run_end != line - 1:
            run_end = None
        if line in counts and not covered:
            if run_end is None:
                result.append([line, line])
            result[-1][1] = line
            run_end = line
        elif run_end is not None:
            run_end = line
    return result


def link(path, start, end):
    url = f"{os.environ['GITHUB_SERVER_URL']}/{os.environ['GITHUB_REPOSITORY']}/blob/{os.environ['GITHUB_SHA']}/{path}"
    if start == end:
        return f"[{start}]({url}#L{start})"
    return f"[{start}–{end}]({url}#L{start}-L{end})"


def percent(covered, executable):
    return f"{covered / executable * 100:.1f}%"


def changed_files(xcresult, base):
    shipped = shipped_files(xcresult)
    lines_by_path = json.loads(output_of("xcrun", "xccov", "view", "--archive", "--json", xcresult))
    files = []
    for path, changed in changed_lines(base).items():
        absolute_path = next((candidate for candidate in shipped if candidate.endswith(f"/{path}")), None)
        if absolute_path is None:
            continue
        counts = {line["line"]: line["executionCount"] for line in lines_by_path[absolute_path]
                  if line["isExecutable"] and line["line"] in changed}
        if counts:
            whole = shipped[absolute_path]
            files.append(ChangedFile(
                path=path,
                executable=len(counts),
                covered=sum(count > 0 for count in counts.values()),
                uncovered_ranges=uncovered_ranges(changed, counts),
                whole_file=percent(whole["coveredLines"], whole["executableLines"])))
    return sorted(files, key=lambda file: (file.covered - file.executable, file.path))


def report(xcresult, base):
    files = changed_files(xcresult, base)
    if not files:
        return "No executable lines of the SDK changed."

    covered = sum(file.covered for file in files)
    executable = sum(file.executable for file in files)
    rows = [
        f"**Coverage of the changed lines: {percent(covered, executable)}** ({covered} of {executable})",
        "",
        "| File | Changed lines covered | Not covered | Whole file |",
        "|---|---|---|---|",
    ]
    for file in files:
        links = ", ".join(link(file.path, start, end) for start, end in file.uncovered_ranges)
        rows.append(f"| `{file.path}` | {file.covered} of {file.executable} | {links} | {file.whole_file} |")
    return "\n".join(rows)


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(f"Usage: {sys.argv[0]} <path.xcresult> <base commit>")
    print(report(*sys.argv[1:]))
