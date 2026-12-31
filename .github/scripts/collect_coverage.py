#!/usr/bin/env python3
import csv
import io
import json
import re
import subprocess
import sys
import zipfile
from pathlib import Path
from urllib.request import urlopen

from collect_ci_history import REPOSITORY, git, pages

HISTORY = "https://mindbox-cloud.github.io/ios-sdk/coverage/history.json"
RELEASE_BRANCH = re.compile(r"release/(\d+\.\d+\.\d+)")
KEPT_RELEASES = 10


def deploys(saved):
    known = {deploy["sha"]: deploy for deploy in saved}
    with urlopen(HISTORY, timeout=60) as answer:
        points = json.load(answer)
    previous = dict(zip([point["sha"] for point in points[1:]], [point["sha"] for point in points]))
    missing = [point["sha"] for point in points if point["sha"] not in known]
    pulls = {pull["merge_commit_sha"]: pull for pull in pages("pulls?state=closed") if pull["merged_at"]} if missing else {}
    for sha in missing:
        pull = next((pull for commit, pull in pulls.items() if commit and commit.startswith(sha)), None)
        title = pull["title"] if pull else git("log", "-1", "--format=%s", sha).stdout.strip()
        merged = git("log", "--format=%H", f"{previous[sha]}..{sha}").stdout.split() if sha in previous else []
        others = [pulls[commit]["number"] for commit in merged if commit in pulls and pulls[commit] is not pull]
        known[sha] = {"sha": sha, "pr": pull and pull["number"], "title": title, **({"others": others} if others else {})}
    return [known[point["sha"]] for point in points]


def release_artifacts():
    latest = {}
    for artifact in pages("actions/artifacts?name=coverage-site", "artifacts"):
        run = artifact["workflow_run"]
        match = RELEASE_BRANCH.fullmatch(run["head_branch"] or "")
        if match and not artifact["expired"] and run["head_repository_id"] == run["repository_id"]:
            latest[match[1]] = max(latest.get(match[1], artifact), artifact, key=lambda item: item["created_at"])
    return latest


def files_of(artifact):
    archive = subprocess.run(["gh", "api", "--allow-escape-sequences", f"repos/{REPOSITORY}/actions/artifacts/{artifact['id']}/zip"], check=True, capture_output=True).stdout
    with zipfile.ZipFile(io.BytesIO(archive)) as content:
        files = {}
        for row in csv.DictReader(io.StringIO(content.read("coverage.csv").decode())):
            files.setdefault(row["target"], {})[row["path"]] = [int(row["covered_lines"]), int(row["executable_lines"])]
        return files


def main(path):
    saved = json.loads(Path(path).read_text()) if Path(path).exists() else {"deploys": [], "releases": {}}
    releases = saved["releases"]
    for version, artifact in release_artifacts().items():
        if releases.get(version, {}).get("measured", "") < artifact["created_at"]:
            releases[version] = {"measured": artifact["created_at"], "files": files_of(artifact)}
    newest = sorted(releases, key=lambda version: [int(part) for part in version.split(".")])[-KEPT_RELEASES:]
    data = {"deploys": deploys(saved["deploys"]), "releases": {version: releases[version] for version in newest}}
    Path(path).write_text(json.dumps(data, ensure_ascii=False, separators=(",", ":")) + "\n")
    print(f"{len(data['deploys'])} deploys, coverage of {', '.join(newest) or 'no releases'}")


if __name__ == "__main__":
    main(sys.argv[1])
