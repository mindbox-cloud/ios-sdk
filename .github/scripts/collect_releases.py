#!/usr/bin/env python3
import json
import re
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path

from collect_ci_history import SDK_SOURCES, pages

PACKAGE_FILES = ("Package.swift", "Mindbox.podspec", "MindboxLogger.podspec", "MindboxNotifications.podspec")
TICKET = re.compile(r"\b((?:MBX|MOBILE|MOBILEWEBVIEW|PERSOMSN|WMSDK)[- ]\d+)", re.IGNORECASE)
TRACKER_LINK = re.compile(r"tracker\.yandex\.ru/([A-Z]+-\d+)")
STABLE = re.compile(r"\d+\.\d+\.\d+")
CANDIDATE = re.compile(r"\d+\.\d+\.\d+-rc")
SERVICE_BRANCHES = re.compile(r"(develop|master)$|(release|support)/")
BRANCH_UPDATE = re.compile(r"Merge\b.*\binto mission/", re.IGNORECASE)


def git(*arguments):
    return subprocess.run(["git", *arguments], check=True, capture_output=True, text=True).stdout


def version_key(tag):
    return [int(part) for part in tag.split("-")[0].split(".")]


def is_merge(commit):
    return len(git("log", "-1", "--format=%P", commit).split()) > 1


def changed_files(pull):
    commit = pull["merge_commit_sha"]
    saved = subprocess.run(["git", "cat-file", "-e", commit], capture_output=True).returncode == 0
    if saved and (is_merge(commit) or f"(#{pull['number']})" in git("log", "-1", "--format=%s", commit)):
        return git("diff", "--name-only", f"{commit}^1", commit).splitlines()
    return [file["filename"] for file in pages(f"pulls/{pull['number']}/files")]


def merged_between(pulls, start, end):
    commits = set(git("rev-list", f"{start}..{end}").split())
    merged = [pull for pull in pulls if pull["merge_commit_sha"] in commits]
    listed = {pull["number"] for pull in merged}
    for mission in [pull for pull in merged if pull["head"]["ref"].startswith("mission/") and not is_merge(pull["merge_commit_sha"])]:
        branch, end = mission["head"]["ref"], mission["merged_at"]
        start = max((pull["merged_at"] for pull in pulls if pull["head"]["ref"] == branch and pull["merged_at"] < end), default="")
        merged += [pull for pull in pulls if pull["base"]["ref"] == branch and start < pull["merged_at"] <= end and pull["number"] not in listed]
    return merged


def changes(pulls, start, end):
    merged = merged_between(pulls, start, end)
    listed_one_by_one = {pull["base"]["ref"] for pull in merged}
    result = []
    for pull in sorted(merged, key=lambda pull: pull["merged_at"], reverse=True):
        branch = pull["head"]["ref"]
        if SERVICE_BRANCHES.match(branch) or BRANCH_UPDATE.match(pull["title"]) or branch.startswith("mission/") and branch in listed_one_by_one:
            continue
        title = pull["title"]
        found = TRACKER_LINK.search(pull["body"] or "") or TICKET.search(title) or TICKET.search(branch.replace("_", "-"))
        key = found[1].upper().replace(" ", "-") if found else ""
        result.append({
            "pr": pull["number"],
            "ticket": key if key and not key.endswith("-0000") else None,
            "title": re.sub(r"^\[?[A-Z]+-\d+\]?:?\s+", "", title, flags=re.IGNORECASE),
            "date": pull["merged_at"],
            "sdk": any(file.split("/")[0] in SDK_SOURCES or file in PACKAGE_FILES for file in changed_files(pull)),
        })
    return result


def size(start, end):
    lines = git("diff", "--numstat", f"{start}...{end}", "--", *SDK_SOURCES).splitlines()
    counts = [line.split("\t") for line in lines if not line.startswith("-")]
    return {"files": len(lines), "added": sum(int(count[0]) for count in counts),
            "removed": sum(int(count[1]) for count in counts)}


def content(pulls, start, end):
    return {"size": size(start, end), "changes": changes(pulls, start, end)}


def releases(merged_pulls):
    published = {release["tag_name"]: release["published_at"] for release in pages("releases") if not release["draft"]}
    stable = sorted((tag for tag in published if STABLE.fullmatch(tag)), key=version_key)
    pulls = {pull["head"]["ref"]: pull for pull in merged_pulls if re.match(r"master$|support/", pull["base"]["ref"])}

    def candidates(previous, version=None):
        tags = [tag for tag in published if CANDIDATE.fullmatch(tag) and version_key(previous) < version_key(tag)
                and (not version or version_key(tag) <= version_key(version))]
        return [{"tag": tag, "published": published[tag]} | content(merged_pulls, previous, tag) for tag in sorted(tags, key=published.get)]

    result = []
    for previous, version in zip(stable, stable[1:]):
        pull = pulls.get(f"release/{version}", {})
        result.append({
            "version": version,
            "previous": previous,
            "published": published[version],
            "candidates": candidates(previous, version),
            "pr": pull.get("number"),
            "opened": pull.get("created_at"),
            "merged": pull.get("merged_at"),
        } | content(merged_pulls, previous, version))
    upcoming = {"previous": stable[-1], "candidates": candidates(stable[-1])} | content(merged_pulls, stable[-1], "origin/develop")
    return result, upcoming


def missions(merged_pulls):
    result = []
    for branch in git("for-each-ref", "--format=%(refname:short)", "refs/remotes/origin/mission/").split():
        behind, ahead = git("rev-list", "--left-right", "--count", f"origin/develop...{branch}").split()
        result.append({
            "branch": branch.removeprefix("origin/"),
            "behind": int(behind),
            "ahead": int(ahead),
            "updated": git("log", "-1", "--format=%cI", branch).strip(),
        } | content(merged_pulls, "origin/develop", branch))
    return sorted(result, key=lambda mission: mission["updated"], reverse=True)


if __name__ == "__main__":
    merged_pulls = list({pull["number"]: pull for pull in pages("pulls?state=closed") if pull["merged_at"]}.values())
    published, upcoming = releases(merged_pulls)
    data = {"updated": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"), "releases": published[::-1], "next": upcoming, "missions": missions(merged_pulls)}
    Path(sys.argv[1]).write_text(json.dumps(data, ensure_ascii=False, indent=1) + "\n")
    print(f"{len(published)} releases, {len(data['missions'])} mission branches")
