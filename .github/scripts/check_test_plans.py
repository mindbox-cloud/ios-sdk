#!/usr/bin/env python3
import json
import subprocess
from pathlib import Path


def test_targets_of_project():
    command = ["plutil", "-convert", "json", "-o", "-", "Mindbox.xcodeproj/project.pbxproj"]
    objects = json.loads(subprocess.run(command, check=True, stdout=subprocess.PIPE).stdout)["objects"].values()
    return {item["name"] for item in objects if item.get("productType") == "com.apple.product-type.bundle.unit-test"}


def test_targets_of_plan(plan):
    targets = json.loads(plan.read_text())["testTargets"]
    return {item["target"]["name"] for item in targets if item.get("enabled", True)}


if __name__ == "__main__":
    expected = test_targets_of_project()
    plans = sorted(Path("TestPlans").glob("*.xctestplan"))
    missing = {plan.name: expected - test_targets_of_plan(plan) for plan in plans}
    for plan, targets in missing.items():
        if targets:
            print(f"::error file=TestPlans/{plan}::Does not run {', '.join(sorted(targets))}")
    if not expected or not plans or any(missing.values()):
        raise SystemExit(1)
    print(f"{len(plans)} test plans run {', '.join(sorted(expected))}")
