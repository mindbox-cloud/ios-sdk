#!/usr/bin/env python3
import io
import json
import re
import subprocess
import sys
import zipfile
from pathlib import Path

from collect_ci_history import REPOSITORY, git, pages

RELEASE_BRANCH = re.compile(r"release/(\d+\.\d+\.\d+)")
KEPT_RELEASES = 10
KEPT_POINTS = 1000


def saved_artifacts():
    for artifact in pages("actions/artifacts?name=coverage-report", "artifacts"):
        run = artifact["workflow_run"]
        if not artifact["expired"] and run["head_repository_id"] == run["repository_id"]:
            yield artifact


def newest(artifacts, key):
    found = {}
    for artifact in sorted(artifacts, key=lambda item: item["created_at"]):
        if name := key(artifact["workflow_run"]):
            found[name] = artifact
    return found


def release_of(run):
    match = RELEASE_BRANCH.fullmatch(run["head_branch"] or "")
    return match and match[1]


def report(artifact):
    archive = subprocess.run(["gh", "api", "--allow-escape-sequences", f"repos/{REPOSITORY}/actions/artifacts/{artifact['id']}/zip"],
                             check=True, capture_output=True).stdout
    targets = json.loads(zipfile.ZipFile(io.BytesIO(archive)).read("coverage.json"))["targets"]
    return [target for target in targets if not target["name"].endswith(".xctest")]


def files_of(targets):
    checkout = "/{0}/{0}/".format(REPOSITORY.split("/")[1])
    return {target["name"]: {file["path"].split(checkout, 1)[-1]: [file["coveredLines"], file["executableLines"]]
                             for file in target["files"]} for target in targets}


def point_of(sha, targets):
    covered, executable = (sum(target[lines] for target in targets) for lines in ("coveredLines", "executableLines"))
    return {"ts": git("log", "-1", "--format=%cI", sha).stdout.strip(), "sha": sha, "coverage": round(100 * covered / executable, 2),
            "targets": {target["name"]: round(100 * target["lineCoverage"], 2) for target in targets}}


def merges(points):
    # Pull requests of a stack that were merged together have one merge commit, the newest of them comes last.
    pulls = {}
    for pull in sorted((pull for pull in pages("pulls?state=closed") if pull["merged_at"]), key=lambda pull: pull["number"]):
        pulls.setdefault(pull["merge_commit_sha"][:9], []).append(pull)
    for index, point in enumerate(points):
        previous = points[index - 1]["sha"] if index else None
        pull = pulls.get(point["sha"], [None])[-1]
        merged = git("log", "--format=%H", f"{previous}..{point['sha']}").stdout.split() if previous else [point["sha"]]
        others = [other["number"] for commit in merged for other in pulls.get(commit[:9], []) if other is not pull]
        point |= {"pr": pull and pull["number"], "title": pull["title"] if pull else git("log", "-1", "--format=%s", point["sha"]).stdout.strip(), "others": others}


def add_points(data, artifacts):
    points = data["points"]
    known = {point["sha"] for point in points}
    age = {commit[:9]: index for index, commit in enumerate(git("rev-list", "--first-parent", "origin/develop").stdout.split())}
    added = {}
    for sha, artifact in newest(artifacts, lambda run: run["head_branch"] == "develop" and run["head_sha"][:9]).items():
        if sha not in known and sha in age:
            added[sha] = artifact
    for sha in sorted(added, key=age.get, reverse=True):
        older = [index for index, point in enumerate(points) if age.get(point["sha"], len(age)) > age[sha]]
        place, targets = older[-1] + 1 if older else 0, report(added[sha])
        if place == len(points):
            data["files"] = files_of(targets)
        points.insert(place, point_of(sha, targets))
    merges(points)
    data["points"] = points[-KEPT_POINTS:]
    return len(added)


def main(path):
    data = json.loads(Path(path).read_text())
    artifacts = list(saved_artifacts())
    releases = data["releases"]
    for version, artifact in newest(artifacts, release_of).items():
        if releases.get(version, {}).get("measured", "") < artifact["created_at"]:
            releases[version] = {"measured": artifact["created_at"], "files": files_of(report(artifact))}
    kept = sorted(releases, key=lambda version: [int(part) for part in version.split(".")])[-KEPT_RELEASES:]
    data["releases"] = {version: releases[version] for version in kept}
    added = add_points(data, artifacts)
    data = {name: data[name] for name in ("points", "files", "releases")}
    Path(path).write_text(json.dumps(data, ensure_ascii=False, separators=(",", ":")) + "\n")
    print(f"{added} new points, {len(data['points'])} in total, coverage of {', '.join(kept) or 'no releases'}")


if __name__ == "__main__":
    main(sys.argv[1])
