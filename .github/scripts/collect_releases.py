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
PULL_IN_SUBJECT = re.compile(r"^Merge pull request #(\d+) |\(#(\d+)\)$")


def git(*arguments):
    return subprocess.run(["git", *arguments], check=True, capture_output=True, text=True).stdout


def version_key(tag):
    return [int(part) for part in tag.split("-")[0].split(".")]


def is_merge(commit):
    return len(git("log", "-1", "--format=%P", commit).split()) > 1


def is_saved(commit):
    return subprocess.run(["git", "cat-file", "-e", commit], capture_output=True).returncode == 0


def is_saved_merge(commit):
    return is_saved(commit) and is_merge(commit)


def contains(version, commit):
    return subprocess.run(["git", "merge-base", "--is-ancestor", commit, version], capture_output=True).returncode == 0


def pull_in_subject(subject):
    found = PULL_IN_SUBJECT.search(subject)
    return found and int(found[1] or found[2])


def changed_files(pull):
    commit = pull["merge_commit_sha"]
    if is_saved(commit) and (is_merge(commit) or f"(#{pull['number']})" in git("log", "-1", "--format=%s", commit)):
        return git("diff", "--name-only", f"{commit}^1", commit).splitlines()
    return [file["filename"] for file in pages(f"pulls/{pull['number']}/files")]


def merged_between(pulls, start, end):
    subjects = dict(line.split(" ", 1) for line in git("log", "--format=%H %s", f"{start}..{end}").splitlines())
    named = {pull_in_subject(subject) for subject in subjects.values()}
    merged = [pull for pull in pulls if pull["merge_commit_sha"] in subjects or pull["number"] in named]
    listed = {pull["number"] for pull in merged}
    for mission in [pull for pull in merged if pull["head"]["ref"].startswith("mission/") and not is_saved_merge(pull["merge_commit_sha"])]:
        branch, end = mission["head"]["ref"], mission["merged_at"]
        start = max((pull["merged_at"] for pull in pulls if pull["head"]["ref"] == branch and pull["merged_at"] < end), default="")
        merged += [pull for pull in pulls if pull["base"]["ref"] == branch and start < pull["merged_at"] <= end and pull["number"] not in listed]
    return merged


def is_listed_by_parts(mission, merged):
    commit, branch = mission["merge_commit_sha"], mission["head"]["ref"]
    parts = [pull for pull in merged if pull["base"]["ref"] == branch]
    if not parts or not is_saved_merge(commit):
        return bool(parts)
    numbers, covered = {pull["number"] for pull in merged}, set()
    for part in parts:
        if is_saved(part["merge_commit_sha"]):
            covered |= set(git("rev-list", f"{part['merge_commit_sha']}^1..{part['merge_commit_sha']}").split())
    commits = [line.split(" ", 1) for line in git("log", "--no-merges", "--format=%H %s", f"{commit}^1..{commit}^2").splitlines()]
    return 2 * sum(sha in covered or pull_in_subject(subject) in numbers for sha, subject in commits) >= len(commits)


def changes(pulls, start, end):
    merged = merged_between(pulls, start, end)
    result = []
    for pull in sorted(merged, key=lambda pull: pull["merged_at"], reverse=True):
        branch = pull["head"]["ref"]
        if SERVICE_BRANCHES.match(branch) or BRANCH_UPDATE.match(pull["title"]) or branch.startswith("mission/") and is_listed_by_parts(pull, merged):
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
    described = [release for release in pages("releases") if not release["draft"]]
    published = {release["tag_name"]: release["published_at"] for release in described}
    notes = {release["tag_name"]: (release["body"] or "").replace("\r\n", "\n").strip() for release in described}
    stable = sorted((tag for tag in published if STABLE.fullmatch(tag)), key=version_key)
    release_pulls = [pull for pull in merged_pulls if re.match(r"master$|support/", pull["base"]["ref"])]
    pulls = {key: pull for pull in release_pulls for key in (pull["head"]["ref"], pull["merge_commit_sha"])}
    released_in = {tag: next((version for version in stable if contains(version, tag)),
                             next((version for version in stable if version_key(tag) <= version_key(version)), None))
                   for tag in published if CANDIDATE.fullmatch(tag)}

    def candidates(previous, version=None):
        tags = [tag for tag in released_in if released_in[tag] == version]
        return [{"tag": tag, "published": published[tag], "notes": notes[tag]} | content(merged_pulls, previous, tag) for tag in sorted(tags, key=published.get)]

    result, listed = [], {}
    for previous, version in zip(stable, stable[1:]):
        pull = pulls.get(git("rev-list", "-1", version).strip()) or pulls.get(f"release/{version}", {})
        released = set().union(*(numbers for older, numbers in listed.items() if published[older] < published[version]))
        merged = content([pull for pull in merged_pulls if pull["number"] not in released], previous, version)
        listed[version] = {change["pr"] for change in merged["changes"]}
        result.append({
            "version": version,
            "previous": previous,
            "published": published[version],
            "notes": notes[version],
            "candidates": candidates(previous, version),
            "pr": pull.get("number"),
            "opened": pull.get("created_at"),
            "merged": pull.get("merged_at"),
            "base": pull.get("base", {}).get("ref"),
        } | merged)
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
