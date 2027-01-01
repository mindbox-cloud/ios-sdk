#!/usr/bin/env python3
import json
import os
import re
import subprocess
import sys
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from datetime import date, datetime, timedelta, timezone
from functools import cache
from pathlib import Path
from time import sleep

REPOSITORY = os.environ["GITHUB_REPOSITORY"]
GITHUB_FOLDER = Path(__file__).resolve().parents[1]
NAMES = json.loads((GITHUB_FOLDER / "pages/ci/names.json").read_text())
SKIPPED_BRANCHES = re.compile(r"^probe/|ci-probe|^test/failed-run-post$")
RUNS_WITH_SLOW_TESTS = 30
KEPT_DAYS = 365
SLOW_TESTS = 20
SLOW_SECONDS = 1
SLOW_RUNS_TO_WATCH = 5
MOST_ERRORS = 10
LOG_LINES = 40
LOG_WIDTH = 300
SDK_SOURCES = ("Mindbox", "MindboxLogger", "MindboxNotifications", "MindboxShared", "SDKVersionProvider")
TEST_SOURCES = ("MindboxTests", "MindboxIntegrationTests", "MindboxLoggerTests", "MindboxNotificationsTests",
                "MindboxNotificationsIntegrationTests", "IntegrationTestsSetup")
TEST_OR_FUNCTION = r"@Test([^[:alnum:]_]|$)|func [[:alnum:]_]+"

ERROR_LINE = re.compile(r"^\s*(\S+:\d+:(\d+:)? |\w+: )?(fatal )?(error|fatal): |^\s*\[!\] |^\s*- ERROR|❌|leaks found|\.swift:\d+: .*failed", re.IGNORECASE)
NOT_AN_ERROR = re.compile(r"failed with exit code 0 but|^##\[|^\s*CoreData: ")
FASTLANE_CHANGELOG = re.compile(r"\* .* via |#+$|# ")
RELEASE_INPUT = re.compile(r"^\s*(?:RELEASE_VERSION|ref): (\d+\.\d+\.\d+(?:-rc)?)$")
RELEASE_WORKFLOWS = ("manual-prepare_release_branch.yml", "publish-manual.yml", "publish-specs.yml")
FIXES_FLAKY = re.compile(r"^[\s*-]*Fixes flaky:(.+)$", re.IGNORECASE | re.MULTILINE)
STOPPED_BY_GITHUB = re.compile(r"exceeded the maximum execution time|lost communication|shutdown signal")

VERSIONS = {
    "image": r"^Image: macos.*\n.*?Version: (\S+)",
    "xcode": r"/Applications/Xcode_([\d.]+)\.app",
    "fastlane": r"fastlane (\d\S*) \(Ruby",
    "ruby": r"fastlane \d\S* \(Ruby ([\d.]+)",
    "simslim": r"SIMSLIM_VERSION: v([\d.]+)",
    "simulator": r"^Simulator: (.+, iOS [\d.]+)$",
}


def api(path):
    for pause in (5, 20, 60, 0):
        result = subprocess.run(["gh", "api", "--allow-escape-sequences", f"repos/{REPOSITORY}/{path}"],
                                capture_output=True, text=True, errors="replace")
        if result.returncode == 0:
            return result.stdout
        if "HTTP 404" in result.stderr or "HTTP 410" in result.stderr:
            return None
        sleep(pause)
    raise SystemExit(f"{path}: {result.stderr.strip()}")


def pages(path, key=None):
    page = 1
    while True:
        answer = json.loads(api(f"{path}{'&' if '?' in path else '?'}per_page=100&page={page}") or "[]")
        items = answer[key] if key and answer else answer
        yield from items
        if len(items) < 100:
            return
        page += 1


def pull_of(run, pulls):
    if run["event"] != "pull_request":
        return next((pull for pull in pulls if pull["merge_commit_sha"] == run["head_sha"] and pull["merged_at"]), None)
    repository = (run["head_repository"] or {}).get("full_name")
    return max((pull for pull in pulls if pull["head"]["ref"] == run["head_branch"] and pull["created_at"] <= run["created_at"]
                and (pull["head"]["repo"] or {}).get("full_name") == repository), key=lambda pull: pull["created_at"], default=None)


def branch_of(run):
    repository = (run["head_repository"] or {}).get("full_name", "deleted fork/")
    return run["head_branch"] if repository == REPOSITORY else f"{repository.split('/')[0]}:{run['head_branch']}"


def seconds(start, end):
    return round((moment(end) - moment(start)).total_seconds()) if start and end else None


def moment(text):
    return datetime.fromisoformat(re.sub(r"\.\d+", "", text).replace("Z", "+00:00"))


def log_lines(job_id):
    log = api(f"actions/jobs/{job_id}/logs")
    if not log:
        return []
    lines = []
    for line in re.sub(r"\x1b\[[0-9;]*m", "", log).split("\n"):
        time, _, text = line.rstrip("\r").partition(" ")
        if re.fullmatch(r"\d{4}-\d\d-\d\dT[\d:.]+Z", time):
            lines.append((time, re.sub(r"^\[[\d:]+\]: (▸ )?", "", text)))
    return lines


def job_key(workflow, name):
    key = f"{NAMES['renamed']['workflows'].get(workflow, workflow)} / {name}"
    return NAMES["renamed"]["jobs"].get(key, key)


def check_unit_test_name():
    workflow, name = NAMES["unitTests"].split(" / ", 1)
    path = GITHUB_FOLDER / "workflows" / workflow
    jobs = re.findall(r"^  ([\w-]+):[ ]*\n((?:(?:    .*)?\n)*)", path.read_text().partition("\njobs:\n")[2], re.MULTILINE) if path.exists() else []
    shown = [display[1].strip("\"'") if (display := re.search(r"^    name: *(.+?) *$", body, re.MULTILINE)) else job for job, body in jobs]
    if name not in shown:
        raise SystemExit(f"No job {NAMES['unitTests']}: write its new name to .github/pages/ci/names.json")


def failed_tests(lines):
    texts = [text.strip() for _, text in lines]
    if "Failing tests:" in texts:
        found = []
        for text in texts[texts.index("Failing tests:") + 1:]:
            if not (match := re.match(r"-\[(.+)\]$|(?:.+[./])?(\w+)\.(\w+\(.*\))$", text)):
                break
            found.append(match[1] or f"{match[2]} {match[3]}")
        return found
    return []


def tests_after(label, lines):
    return [f"{match[1]} {match[2]}" for _, text in lines
            if (match := re.search(label + r": \S+/(\w+)/(\w+\(.*\))$", text))]


@cache
def develop_commits():
    log = git("log", "--first-parent", "--date=format-local:%Y-%m-%dT%H:%M:%SZ", "--format=%H %cd", "origin/develop").stdout
    return dict(line.split() for line in log.splitlines())


def tested_develop(run, lines):
    merge = next((match for _, text in lines if (match := re.search(r"HEAD is now at \w+ Merge \w{40} into (\w{40})$", text))), None)
    return develop_commits().get(merge[1] if merge else run["head_sha"])


def reached_develop(pull, merged):
    commits, commit = develop_commits(), pull["merge_commit_sha"]
    later = {commit, *git("rev-list", "--ancestry-path", f"{commit}..origin/develop").stdout.split()}
    if times := [time for commit, time in commits.items() if commit in later]:
        return min(times)
    parent = next((other for other in merged if other["head"]["ref"] == pull["base"]["ref"] and other["merged_at"] > pull["merged_at"]), None)
    return reached_develop(parent, merged) if parent else None


def flaky_fixes(pulls):
    merged = sorted((pull for pull in pulls if pull["merged_at"]), key=lambda pull: pull["merged_at"])
    return [{"pr": pull["number"], "merged": pull["merged_at"], "develop": reached_develop(pull, merged), "tests": re.findall(r"\b[A-Z]\w+(?:\.\w+)?", line)}
            for pull in merged if (pull["head"]["repo"] or {}).get("full_name") == REPOSITORY for line in FIXES_FLAKY.findall(pull["body"] or "")]


def annotations(job_id):
    found = json.loads(api(f"check-runs/{job_id}/annotations?per_page=100") or "[]")
    return [": ".join(filter(None, (note["title"], note["message"]))) for note in found if note["annotation_level"] != "notice"]


def errors(notes, lines):
    found = [note for note in notes if not note.startswith("Process completed with exit code")]
    for _, text in lines:
        if ERROR_LINE.search(text) and not NOT_AN_ERROR.search(text):
            assertion = re.search(r"\w+\.swift:\d+: .*", text)
            found.append(assertion[0] if assertion else text.strip())
    return list(dict.fromkeys(text[:LOG_WIDTH] for text in found))[:MOST_ERRORS]


def log_end(lines, step):
    if step:
        start, end = moment(step["started_at"]), moment(step["completed_at"])
        lines = [(time, text) for time, text in lines if start <= moment(time) <= end]
    texts = [text.rstrip() for _, text in lines]
    cleanup = texts.index("Post job cleanup.") if "Post job cleanup." in texts else len(texts)
    last = max((index for index, text in enumerate(texts) if text.startswith("##[error]")), default=cleanup - 1)
    return [text[:LOG_WIDTH] for text in texts[:last + 1] if text and not FASTLANE_CHANGELOG.match(text)][-LOG_LINES:]


def first_match(lines, steps, pattern):
    time = next((time for time, text in lines if re.search(pattern, text)), None)
    step = next((step for step in steps if time and moment(step["started_at"]) <= moment(time) <= moment(step["completed_at"])), None)
    return step["name"] if step else None, seconds(step["started_at"], time) if step else None


def slow_tests(lines, watched):
    tests = {}
    for _, text in lines:
        if match := re.match(r"\s*✔ (.+) \(([\d.]+) seconds\)", text):
            name = re.sub(r'" with \d+ test cases?$', "", match[1]).strip('"')
            tests[name] = max(tests.get(name, 0), float(match[2]))
    ordered = sorted(tests.items(), key=lambda test: -test[1])
    return ordered[:SLOW_TESTS] + [(name, time) for name, time in ordered[SLOW_TESTS:] if name in watched]


def tests_to_watch(times, history):
    slow = Counter(name for job in history for name, time in job.get("slow", []) if time >= SLOW_SECONDS)
    return set(times) | {name for name, runs in slow.items() if runs >= SLOW_RUNS_TO_WATCH}


def develop_test_times(times, history):
    watched, kept = tests_to_watch(times, history), {str(job["job"]) for job in history}
    times = {name: {job: time for job, time in times.get(name, {}).items() if job in kept} for name in sorted(watched)}
    for job in history:
        if job["branch"] == "develop" and job["event"] != "pull_request":
            for name, time in job.get("slow", []):
                if name in watched:
                    times[name][str(job["job"])] = time
    return {name: jobs for name, jobs in times.items() if jobs}


def git(*arguments):
    return subprocess.run(["git", *arguments], capture_output=True, text=True, env=os.environ | {"TZ": "UTC"})


def swift_files(folders):
    return [f"{folder}/*.swift" for folder in folders]


def matching_lines(pattern, commit, folders):
    found = git("grep", "-cE", pattern, commit, "--", *swift_files(folders)).stdout
    return sum(int(line.rsplit(":", 1)[1]) for line in found.splitlines())


def count_tests(commit):
    swift_testing = xctest = 0
    is_marked = False
    for line in git("grep", "-hE", TEST_OR_FUNCTION, commit, "--", *swift_files(TEST_SOURCES)).stdout.splitlines():
        if line.lstrip().startswith("//"):
            continue
        has_mark = re.search(r"(^|\s)@Test\b", line)
        function = re.search(r"\bfunc (\w+)(\(\))?", line)
        swift_testing += bool(has_mark)
        if function:
            xctest += function[1].startswith("test") and bool(function[2]) and not has_mark and not is_marked
            is_marked = False
        elif has_mark:
            is_marked = True
    return swift_testing, xctest


def current_branches(pulls):
    opened = {pull["head"]["ref"] for pull in pulls if pull["state"] == "open"}
    branches = git("for-each-ref", "--format=%(refname:lstrip=3)", "refs/remotes/origin").stdout.split()
    return [f"origin/{branch}" for branch in branches if branch == "develop" or branch.startswith("mission/") or branch in opened]


def is_gone(test, branches):
    words = re.findall(r"\w+", test.split("(")[0])
    return git("grep", "-qwF", "--all-match", *[part for word in words for part in ("-e", word)], *branches, "--", *TEST_SOURCES).returncode == 1


def test_places(commit, tests):
    places = {}
    for test in tests:
        suite, function = re.fullmatch(r"(?:(\w+) )?(\w+)\(.*\)|.*", test).groups()
        found = git("grep", "-nF", "-e", f'"{test}"', "-e", f"func {function or test}(", commit, "--", *TEST_SOURCES).stdout.splitlines()
        found = [place.split(":")[1:3] for place in found]
        in_suite = [place for place in found if suite and suite in place[0]]
        if len(candidates := in_suite or found) == 1:
            places[test] = "#L".join(candidates[0])
    return places


def code_size(commit):
    if git("cat-file", "-e", commit).returncode and git("fetch", "--quiet", "origin", commit).returncode:
        return None
    return {
        "tests": sum(count_tests(commit)),
        "sdk_lines": matching_lines("", commit, SDK_SOURCES),
        "test_lines": matching_lines("", commit, TEST_SOURCES),
    }


def tool_versions(lines):
    log = "\n".join(text for _, text in lines)
    return {name: match[1] for name, pattern in VERSIONS.items() if (match := re.search(pattern, log, re.MULTILINE))}


def unit_test_details(run, job, steps, lines, watched):
    build_step, to_compile = first_match(lines, steps, r"\bCompiling\b")
    test_step, to_test = first_match(lines, steps, r"^\s*[✔✖] ")
    size, crashed = code_size(run["head_sha"]), tests_after("Was running during a crash", lines)
    failed = [test for test in failed_tests(lines) if test not in crashed]
    slow = slow_tests(lines, watched) if job["conclusion"] == "success" else []
    return {
        "whole_step": test_step if test_step == build_step else None,
        "versions": tool_versions(lines),
        "to_compile": to_compile,
        "to_test": to_test if test_step != build_step else None,
        "size": size,
        "slow": slow,
        "failed_tests": failed,
        "crashed_tests": crashed,
        "passed_when_repeated": tests_after("Passed when repeated", lines),
        "failed_when_repeated": tests_after("Failed when repeated", lines),
        "develop": tested_develop(run, lines),
        "places": test_places(run["head_sha"], [name for name, _ in slow] + failed + crashed) if size else None,
    }


def record(run, job, pull=None, watched=frozenset()):
    workflow = Path(run["path"]).name
    notes = annotations(job["id"]) if job["conclusion"] != "success" else []
    stopped = job["conclusion"] == "cancelled" and any(STOPPED_BY_GITHUB.search(note) for note in notes)
    failed = stopped or job["conclusion"] in ("failure", "timed_out", "startup_failure")
    steps = [step for step in job["steps"] if step["started_at"] and step["completed_at"]]
    failed_step = next((step for step in steps if step["conclusion"] in ("failure", "timed_out", "cancelled")), None) if failed else None
    key = job_key(workflow, job["name"])
    is_unit_tests = key == NAMES["unitTests"]
    is_extended = key in NAMES["extended"]
    lines = log_lines(job["id"]) if steps and (is_unit_tests or is_extended or failed) else []
    result = {
        "run": run["id"],
        "attempt": job["run_attempt"],
        "job": job["id"],
        "workflow": workflow,
        "workflow_name": run["name"],
        "name": job["name"],
        "event": run["event"],
        "branch": branch_of(run),
        "sha": run["head_sha"][:12],
        "pr": pull["number"] if pull else None,
        "title": pull["title"] if pull else run["display_title"],
        "result": "timed_out" if stopped else job["conclusion"],
        "started": job["started_at"],
        "queue": max(0, seconds(job["created_at"], job["started_at"])),
        "seconds": seconds(job["started_at"], job["completed_at"]),
        "steps": [[step["name"], time] for step in steps if (time := seconds(step["started_at"], step["completed_at"]))],
        "release": next((match[1] for _, text in lines if (match := RELEASE_INPUT.match(text))), None) if workflow in RELEASE_WORKFLOWS else None,
        "failed_step": failed_step and failed_step["name"],
        "errors": errors(notes, lines) if failed else None,
        "log": log_end(lines, failed_step) if failed else None,
    }
    if is_unit_tests:
        result |= unit_test_details(run, job, steps, lines, watched)
    elif is_extended:
        tests = failed_tests(lines)
        result |= {"versions": tool_versions(lines), "failed_tests": tests, "places": test_places(run["head_sha"], tests)}
    return {key: value for key, value in result.items() if value not in (None, [], {})}


def finished_runs(since):
    start = date.fromisoformat(since)
    while start <= datetime.now(timezone.utc).date():
        end = start + timedelta(days=6)
        for run in pages(f"actions/runs?created={start}..{end}", "workflow_runs"):
            if (run["status"] == "completed" and run["path"].startswith(".github/workflows/")
                    and not SKIPPED_BRANCHES.search(run["head_branch"] or "")):
                yield run
        start = end + timedelta(days=1)


def records(run, known, pulls, watched):
    jobs, seen, pull = [], set(), pull_of(run, pulls)
    for job in sorted(pages(f"actions/runs/{run['id']}/jobs?filter=all", "jobs"), key=lambda job: job["run_attempt"]):
        ran = job["conclusion"] != "skipped" and (job["completed_at"] or "") > (job["started_at"] or "")
        carried_over = (job["name"], job["started_at"]) in seen
        seen.add((job["name"], job["started_at"]))
        if ran and not carried_over and (run["id"], job["run_attempt"]) not in known:
            jobs.append(record(run, job, pull, watched))
    return jobs


def main(path, since):
    saved = json.loads(Path(path).read_text()) if Path(path).exists() else {"jobs": []}
    history, times = saved["jobs"], saved.get("testTimes", {})
    watched = tests_to_watch(times, history)
    known = {(job["run"], job["attempt"]) for job in history}
    pulls = list(pages("pulls?state=all"))
    with ThreadPoolExecutor(8) as pool:
        runs = {run["id"]: run for run in finished_runs(since) if (run["id"], run["run_attempt"]) not in known}.values()
        added = [job for jobs in pool.map(lambda run: records(run, known, pulls, watched), runs) for job in jobs]
    oldest = (datetime.now(timezone.utc) - timedelta(days=KEPT_DAYS)).strftime("%Y-%m-%d")
    history = sorted((job for job in history + added if job["started"] >= oldest),
                     key=lambda job: (job["started"], job["job"]))
    times = develop_test_times(times, history)
    for job in [job for job in history if "slow" in job][:-RUNS_WITH_SLOW_TESTS]:
        del job["slow"]
        if not job.get("failed_tests") and not job.get("crashed_tests"):
            job.pop("places", None)
    fixes = flaky_fixes(pulls)
    tests = {test for job in history for test in job.get("failed_tests", [])} | {test for fix in fixes for test in fix["tests"]}
    branches = current_branches(pulls)
    tests_data = json.dumps({"testTimes": times, "flakyFixes": fixes, "goneTests": sorted(test for test in tests if is_gone(test, branches))}, ensure_ascii=False, separators=(",", ":"))
    updated = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    jobs = ",\n".join(json.dumps(job, ensure_ascii=False, separators=(",", ":")) for job in history)
    Path(path).write_text(f'{{"updated":"{updated}",{tests_data[1:-1]},"jobs":[\n{jobs}\n]}}\n')
    print(f"{len(added)} new jobs, {len(history)} in total")


if __name__ == "__main__":
    check_unit_test_name()
    recently = (datetime.now(timezone.utc) - timedelta(days=8)).strftime("%Y-%m-%d")
    main(sys.argv[1], (sys.argv[2] if len(sys.argv) > 2 else "") or recently)
