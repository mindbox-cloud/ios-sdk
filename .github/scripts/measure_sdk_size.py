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
from collections import Counter, defaultdict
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


def linked_symbols(link_map):
    """The symbols of a binary that take space: the object file each came from, its name and its size."""
    objects, section, found = {}, "", []
    for line in link_map.read_text(errors="replace").splitlines():
        if heading := re.match(r"# (Object files|Sections|Symbols|Dead Stripped Symbols):", line):
            section = heading[1]
        elif section == "Object files" and (named := re.match(r"\[ *(\d+)\] (.+)", line)):
            objects[named[1]] = named[2]
        elif section == "Symbols" and (symbol := re.match(r"0x\w+\t0x(\w+)\t\[ *(\d+)\] (.*)", line)):
            found.append((objects[symbol[2]], symbol[3], int(symbol[1], 16)))
    return found


def parts_of(app, target, objects):
    """Bytes of every source file in the app. A module comes into it as one object, its own link map knows the file of each symbol."""
    parts = defaultdict(Counter)
    files = {}
    for path, symbol, size in linked_symbols(next(objects.rglob(f"{target}-LinkMap-*.txt"))):
        if not path.endswith(f"Release-iphoneos/{Path(path).name}") or not path.endswith(".o"):
            continue
        module = Path(path).stem
        if module not in files:
            files[module] = {name: Path(source).stem for link_map in objects.rglob(f"{module}-LinkMap-*.txt") for source, name, _ in linked_symbols(link_map)}
        parts[module][files[module].get(symbol, "")] += size
    for framework in app.glob("Frameworks/*.framework"):
        parts[framework.stem][framework.name] = sum(path.stat().st_size for path in framework.rglob("*") if path.is_file())
    return {module: dict(sorted(sizes.items())) for module, sizes in sorted(parts.items())}


def measure(ref):
    with tempfile.TemporaryDirectory() as folder:
        project = Path(folder) / "sdk-size"
        shutil.copytree(PROJECT, project)
        with tarfile.open(fileobj=io.BytesIO(run("git", "archive", ref))) as source:
            source.extractall(project / "sdk", filter="data")
        products = project / "products"
        run("xcodebuild", "build", "-project", str(project / "SdkSize.xcodeproj"), "-alltargets", "-configuration", "Release",
            "-sdk", "iphoneos", "COMPILER_INDEX_STORE_ENABLE=NO", "LD_GENERATE_MAP_FILE=YES", f"SYMROOT={products}", f"OBJROOT={project / 'objects'}")
        apps = {name: products / "Release-iphoneos" / f"{target}.app" for name, target in TARGETS.items()}
        sizes = {name: size_of(app) for name, app in apps.items()}
        without = sizes.pop("without")
        return {name: {key: size[key] - without[key] for key in size} for name, size in sizes.items()}, {name: parts_of(apps[name], TARGETS[name], project / "objects") for name in sizes}


def missing(saved, parts, releases, xcode, develop):
    """Versions to measure, the newest first. A version and the one before it need the same Xcode, otherwise their difference says nothing."""
    def measured(ref):
        return {name for name, size in saved.get(ref, {}).items() if "app" in size and name in parts.get(ref, {}) and (ref != DEVELOP or size["sha"] == develop)}

    def can_be_tried(ref):
        size = saved.get(ref, {}).get(xcode, {})
        return xcode not in measured(ref) and (size.get("failed", 0) < ATTEMPTS or size.get("sha", develop) != develop)

    upcoming = releases["next"]
    pairs = [(version, upcoming["previous"]) for version in [DEVELOP, *(candidate["tag"] for candidate in upcoming["candidates"])]]
    pairs += [(release["version"], release["previous"]) for release in releases["releases"]]
    waiting = [ref for version, previous in pairs if not measured(version) & measured(previous) for ref in (version, previous) if can_be_tried(ref)]
    return list(dict.fromkeys(waiting))


def main(path, parts_path, releases, minutes):
    saved, parts = (json.loads(file.read_text()) if file.exists() else {} for file in (path, parts_path))
    xcode, deadline = re.search(r"Xcode (\S+)", run("xcodebuild", "-version").decode())[1], time.monotonic() + minutes * 60
    develop = run("git", "log", "-1", "--format=%H", "origin/develop", "--", *SDK_PATHS).decode().strip()
    waiting = missing(saved, parts, releases, xcode, develop)
    while waiting and time.monotonic() < deadline:
        ref = waiting.pop(0)
        known = saved.setdefault(ref, {})
        try:
            size, by_file = measure(develop if ref == DEVELOP else ref)
            print(f"{ref}: {size['app']['installed'] / 1e6:.2f} MB", flush=True)
        except subprocess.CalledProcessError as error:
            output = (error.stdout + error.stderr).decode(errors="replace").strip()
            reasons = re.findall(r".*error: .*", output)[:2] or output.splitlines()[-2:]
            print(f"{ref} is not measured with Xcode {xcode}: {' '.join(reasons)}", flush=True)
            before = known.get(xcode, {})
            size, by_file = {"failed": before.get("failed", 0) + 1 if before.get("sha", develop) == develop else 1}, None
        if ref == DEVELOP:
            if by_file or any(size["sha"] != develop for size in known.values()):
                known.clear()
                parts.pop(ref, None)
            size["sha"] = develop
        if by_file or "app" not in known.get(xcode, {}):
            known[xcode] = size
        if by_file:
            parts.setdefault(ref, {})[xcode] = by_file
        path.write_text(json.dumps(saved, indent=1) + "\n")
        parts_path.write_text(json.dumps(parts, separators=(",", ":")) + "\n")
    print(f"Left for the next night: {', '.join(waiting) or 'nothing'}")


if __name__ == "__main__":
    main(Path(sys.argv[1]), Path(sys.argv[2]), json.loads(Path(sys.argv[3]).read_text()), float(sys.argv[4]))
