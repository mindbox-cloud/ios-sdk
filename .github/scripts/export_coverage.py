#!/usr/bin/env python3
import csv
import json
import os
import subprocess
import sys
from datetime import datetime, timezone

HISTORY_LIMIT = 1000


def load_history(path):
    if not path or not os.path.exists(path):
        return []
    try:
        history = json.load(open(path))
        if not isinstance(history, list):
            return []
    except (json.JSONDecodeError, OSError):
        return []
    return history


def repo_relative(path, repo):
    workspace = os.environ.get("GITHUB_WORKSPACE")
    if workspace and path.startswith(workspace + "/"):
        return path[len(workspace) + 1:]
    marker = f"/{repo.rsplit('/', 1)[-1]}/"
    idx = path.rfind(marker)
    return path[idx + len(marker):] if idx >= 0 else None


def write_csv(path, targets, repo):
    with open(path, "w", newline="") as f:
        writer = csv.writer(f)
        writer.writerow(["target", "file", "path", "executable_lines",
                         "covered_lines", "uncovered_lines", "line_coverage_percent"])
        for t in targets:
            for fl in t.get("files", []):
                writer.writerow([
                    t["name"], fl["name"],
                    repo_relative(fl.get("path", ""), repo) or fl.get("path", ""),
                    fl["executableLines"], fl["coveredLines"],
                    fl["executableLines"] - fl["coveredLines"],
                    round(fl["lineCoverage"] * 100, 2),
                ])


def main():
    xcresult, outdir = sys.argv[1], sys.argv[2]
    previous_history = sys.argv[3] if len(sys.argv) > 3 else None
    repo = os.environ.get("GITHUB_REPOSITORY", "mindbox-cloud/ios-sdk")
    branch = os.environ.get("GITHUB_REF_NAME", "local")
    sha = os.environ.get("GITHUB_SHA", "local")[:9]
    now = datetime.now(timezone.utc)
    date = now.strftime("%Y-%m-%d %H:%M UTC")
    iso = now.isoformat(timespec="seconds")

    report = json.loads(subprocess.run(
        ["xcrun", "xccov", "view", "--report", "--json", xcresult],
        check=True, capture_output=True).stdout)
    targets = [t for t in report["targets"] if not t["name"].endswith(".xctest")]
    executable = sum(t["executableLines"] for t in targets)
    covered = sum(t["coveredLines"] for t in targets)
    overall = covered / executable if executable else 0.0

    history = load_history(previous_history)
    if not history or history[-1].get("sha") != sha:
        history.append({
            "date": date,
            "ts": iso,
            "branch": branch,
            "sha": sha,
            "coverage": round(overall * 100, 2),
            "targets": {t["name"]: round(t["lineCoverage"] * 100, 2) for t in targets},
        })
    history = history[-HISTORY_LIMIT:]

    os.makedirs(outdir, exist_ok=True)
    with open(os.path.join(outdir, "history.json"), "w") as f:
        json.dump(history, f, indent=1)
    write_csv(os.path.join(outdir, "coverage.csv"), targets, repo)
    print(f"coverage: {overall:.1%} overall, {len(targets)} targets, "
          f"{len(history)} history points -> {outdir}/")


if __name__ == "__main__":
    main()
