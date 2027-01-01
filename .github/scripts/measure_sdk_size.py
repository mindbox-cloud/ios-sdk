#!/usr/bin/env python3
"""What the SDK adds to an app: an app with the SDK minus the same app without it."""
import io
import json
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import time
import zipfile
from pathlib import Path

PROJECT = Path(__file__).resolve().parent.parent / "sdk-size"
TARGETS = {"without": "WithoutSDK", "app": "WithSDK", "extension": "WithNotifications"}
ATTEMPTS = 3
DEVELOP = "develop"
SDK_PATHS = ("Package.swift", "Mindbox", "MindboxLogger", "MindboxNotifications", "MindboxShared", "SDKVersionProvider")


def run(*command):
    return subprocess.run(command, check=True, capture_output=True).stdout


def size_of(app):
    files = [path for path in sorted(app.rglob("*")) if path.is_file()]
    archive = io.BytesIO()
    with zipfile.ZipFile(archive, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as compressed:
        for path in files:
            compressed.write(path, path.relative_to(app))
    return {"installed": sum(path.stat().st_size for path in files), "compressed": len(archive.getvalue())}


def measure(ref):
    with tempfile.TemporaryDirectory() as folder:
        project = Path(folder) / "sdk-size"
        shutil.copytree(PROJECT, project)
        with tarfile.open(fileobj=io.BytesIO(run("git", "archive", ref))) as source:
            source.extractall(project / "sdk", filter="data")
        products = project / "products"
        run("xcodebuild", "build", "-project", str(project / "SdkSize.xcodeproj"), "-alltargets", "-configuration", "Release",
            "-sdk", "iphoneos", "COMPILER_INDEX_STORE_ENABLE=NO", f"SYMROOT={products}", f"OBJROOT={project / 'objects'}")
        sizes = {name: size_of(products / "Release-iphoneos" / f"{target}.app") for name, target in TARGETS.items()}
        without = sizes.pop("without")
        return {name: {key: size[key] - without[key] for key in size} for name, size in sizes.items()}


def missing(saved, releases, xcode, develop):
    """Versions to measure, the newest first. A version and the one before it need the same Xcode, otherwise their difference says nothing."""
    def measured(ref):
        return {name for name, size in saved.get(ref, {}).items() if "app" in size and (ref != DEVELOP or size["sha"] == develop)}

    def can_be_tried(ref):
        size = saved.get(ref, {}).get(xcode, {})
        return xcode not in measured(ref) and (size.get("failed", 0) < ATTEMPTS or size.get("sha", develop) != develop)

    upcoming = releases["next"]
    pairs = [(version, upcoming["previous"]) for version in [DEVELOP, *(candidate["tag"] for candidate in upcoming["candidates"])]]
    pairs += [(release["version"], release["previous"]) for release in releases["releases"]]
    waiting = [ref for version, previous in pairs if not measured(version) & measured(previous) for ref in (version, previous) if can_be_tried(ref)]
    return list(dict.fromkeys(waiting))


def main(path, releases, minutes):
    saved = json.loads(path.read_text()) if path.exists() else {}
    xcode, deadline = re.search(r"Xcode (\S+)", run("xcodebuild", "-version").decode())[1], time.monotonic() + minutes * 60
    develop = run("git", "log", "-1", "--format=%H", "origin/develop", "--", *SDK_PATHS).decode().strip()
    waiting = missing(saved, releases, xcode, develop)
    while waiting and time.monotonic() < deadline:
        ref = waiting.pop(0)
        known = saved.setdefault(ref, {})
        try:
            size = measure(develop if ref == DEVELOP else ref)
            print(f"{ref}: {size['app']['installed'] / 1e6:.2f} MB", flush=True)
        except subprocess.CalledProcessError as error:
            output = (error.stdout + error.stderr).decode(errors="replace").strip()
            reasons = re.findall(r".*error: .*", output)[:2] or output.splitlines()[-2:]
            print(f"{ref} is not measured with Xcode {xcode}: {' '.join(reasons)}", flush=True)
            before = known.get(xcode, {})
            size = {"failed": before.get("failed", 0) + 1 if before.get("sha", develop) == develop else 1}
        if ref == DEVELOP:
            known.clear()
            size["sha"] = develop
        known[xcode] = size
        path.write_text(json.dumps(saved, indent=1) + "\n")
    print(f"Left for the next night: {', '.join(waiting) or 'nothing'}")


if __name__ == "__main__":
    main(Path(sys.argv[1]), json.loads(Path(sys.argv[2]).read_text()), float(sys.argv[3]))
