#!/usr/bin/env python3
import functools
import re
import shutil
import subprocess
import sys
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor
from html.parser import HTMLParser
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from threading import Thread

# What the page draws only with data: a table without rows and a chart without runs say so in words.
DRAWN = {
    "": ["api .value", "coverage .value", "ci .value", "releases .value"],
    "ci/#tests": ["tiles .card", "durations circle", "growth circle", "steps rect"],
    "ci/#health": ["progress-tiles .card", "progress rect", "slowest td"],
    "ci/#jobs": ["job-list td"],
    "releases/": ["menu a", "version .card"],
    "releases/#compare": ["version circle", "version td"],
    "releases/#2.17.0": ["version .card", "version li"],
    "releases/#2.16.0-rc": ["version .card", "version li"],
    "coverage/": ["tiles .card", "trend circle", "folders td"],
}
DRAWN_FOR_MISSION = ["version .card"]
NOT_LOADED = ("Loading…", "did not load")
BROWSERS = ("google-chrome", "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
BROWSER_SECONDS = 30
ATTEMPTS = 3
SECONDS_BETWEEN_ATTEMPTS = 20
VOID_TAGS = {"br", "col", "hr", "img", "input", "link", "meta", "wbr"}


class Page(HTMLParser):
    def __init__(self, text):
        super().__init__()
        self.open, self.drawn, self.updated, self.missions = [], set(), "", []
        self.feed(text)

    def handle_starttag(self, tag, attributes):
        attributes = dict(attributes)
        names = [tag, *(f".{style}" for style in (attributes.get("class") or "").split())]
        self.drawn |= {f"{block} {name}" for block in self.open if block for name in names}
        if (attributes.get("href") or "").startswith("#mission"):
            self.missions.append(attributes["href"])
        if tag not in VOID_TAGS:
            self.open.append(attributes.get("id"))

    def handle_endtag(self, tag):
        if tag not in VOID_TAGS:
            self.open.pop()

    def handle_data(self, text):
        if "updated" in self.open:
            self.updated += text


class SilentHandler(SimpleHTTPRequestHandler):
    def log_message(self, *_):
        pass


def open_page(browser, address, expected):
    with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as profile:
        try:
            opened = subprocess.run(
                [browser, "--headless=new", "--use-mock-keychain", f"--user-data-dir={profile}", "--enable-logging=stderr", "--virtual-time-budget=15000", "--dump-dom", address],
                capture_output=True, text=True, timeout=BROWSER_SECONDS)
        except subprocess.TimeoutExpired:
            return [f"the browser did not finish in {BROWSER_SECONDS} seconds"], []
    page = Page(opened.stdout)
    problems = re.findall(r'CONSOLE[^\]]*\] (.+)', opened.stderr)
    problems += [page.updated.strip()] if any(words in page.updated for words in NOT_LOADED) else []
    empty = dict.fromkeys(block.split()[0] for block in expected if block not in page.drawn)
    return problems + [f"no data in {block}" for block in empty], page.missions


def check(browser, site, pages):
    def check_page(path):
        for attempt in range(ATTEMPTS):
            if attempt:
                time.sleep(SECONDS_BETWEEN_ATTEMPTS)
            problems, missions = open_page(browser, site + path, pages[path])
            if not problems:
                break
        print(f"/{path}: {'failed' if problems else 'ok'}", flush=True)
        for problem in problems:
            print(f"::error title=Page /{path}::{problem}", flush=True)
        return bool(problems), missions

    with ThreadPoolExecutor(3) as pool:
        return list(pool.map(check_page, pages))


def main(folder):
    browser = next(filter(None, map(shutil.which, BROWSERS)))
    server = ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(SilentHandler, directory=folder))
    Thread(target=server.serve_forever, daemon=True).start()
    site = f"http://127.0.0.1:{server.server_port}/"
    checked = check(browser, site, DRAWN)
    missions = {f"releases/{address}": DRAWN_FOR_MISSION for _, addresses in checked for address in addresses}
    checked += check(browser, site, missions)
    return any(failed for failed, _ in checked)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
