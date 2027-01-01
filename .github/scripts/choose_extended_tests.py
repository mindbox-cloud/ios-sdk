#!/usr/bin/env python3
import json
import os
import subprocess
from pathlib import Path

WORKFLOW = "extended-tests.yml"
CHECKS = [
    {"name": "Memory and Core Data", "plan": "MemoryAndCoreData", "night": "17 22 * * *"},
    {"name": "Saudi Arabia region", "plan": "SaudiArabia", "night": "17 22 * * *"},
    {"name": "ThreadSanitizer", "plan": "ThreadSanitizer", "night": "47 22 * * *", "before_release": True},
    {"name": "AddressSanitizer", "plan": "AddressSanitizer", "night": "17 23 * * *", "before_release": True},
    {"name": "Release configuration", "plan": "Mindbox", "configuration": "Release", "night": "47 23 * * *", "before_release": True},
    {"name": "iOS 18", "plan": "Mindbox", "image": "macos-15", "ios": "18.", "night": "17 0 * * *", "before_release": True},
]


def check_names():
    names = json.loads((Path(__file__).parents[1] / "pages/ci/names.json").read_text())["extended"]
    if {f"{WORKFLOW} / {check['name']}" for check in CHECKS} != set(names):
        raise SystemExit("The site does not know these tests: write their names to .github/pages/ci/names.json")


def api(path, query):
    command = ["gh", "api", "--paginate", f"repos/{os.environ['GITHUB_REPOSITORY']}/actions/{path}", "--jq", query]
    return subprocess.run(command, check=True, stdout=subprocess.PIPE, text=True).stdout.splitlines()


def finished_checks(commit):
    runs = api(f"workflows/{WORKFLOW}/runs?head_sha={commit}&per_page=100", ".workflow_runs[].id")
    finished = '.jobs[] | select(.conclusion == "success" or .conclusion == "failure") | .name'
    return {name for run in runs for name in api(f"runs/{run}/jobs?per_page=100", finished)}


def chosen_checks(event, cron, finished):
    if event == "pull_request":
        return [check for check in CHECKS if check.get("before_release")]
    if event != "schedule":
        return CHECKS
    tonight = [check for check in CHECKS if check["night"] == cron]
    if not tonight:
        raise SystemExit(f"No check runs at {cron}: the schedule of {WORKFLOW} and the hours in this script differ")
    return [check for check in tonight if check["name"] not in finished]


if __name__ == "__main__":
    check_names()
    event = os.environ["GITHUB_EVENT_NAME"]
    finished = finished_checks(os.environ["GITHUB_SHA"]) if event == "schedule" else set()
    checks = chosen_checks(event, os.environ["CRON"], finished)
    print("To run:", ", ".join(check["name"] for check in checks) or "nothing, develop did not change since the last run")
    with open(os.environ["GITHUB_OUTPUT"], "a") as output:
        print(f"checks={json.dumps(checks)}", file=output)
