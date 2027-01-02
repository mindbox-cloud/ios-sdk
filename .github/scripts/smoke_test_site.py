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
from urllib.parse import unquote

# What the page draws only with data: a table without rows and a chart without runs say so in words.
DRAWN = {
    "": ["api .value", "coverage .value", "ci .value", "releases .value", "attention .summary"],
    "ci/": ["tabs a", "upkeep-list td"],
    "ci/?period=all#tests": ["durations circle", "shifts td", "growth circle", "steps rect"],
    "ci/?period=all#suite": ["progress-tiles .card", "progress rect"],
    "ci/?period=all#checks": ["check-list td", "extended-list td", "upkeep-list td", "waiting-tiles .card", "pushes rect", "push rect"],
    "ci/#delivery": ["delivery-tiles .card", "publishings rect", "publishing rect", "delivery-list td"],
    "ci/?period=all#jobs/linter_and_unit_tests.yml%20%2F%20SwiftLint": ["job-head h2=SwiftLint", "durations circle"],
    "releases/": ["menu a", "version .card"],
    "releases/#compare": ["version circle", "sizes td", "process td"],
    "releases/?stages=all#compare": ["process td"],
    "releases/#update/2.14.0/2.17.0": ["version h2=What an update brings", "version .notes"],
    "releases/#2.17.0": ["version h2=2.17.0", "version .card", "version li", "size-app td"],
    "releases/#2.11.0": ["version h2=2.11.0", "version .api"],
    "releases/#2.16.0-rc": ["version h2=2.16.0-rc", "version .card", "version li"],
    "releases/#search/webview": ["version h2", "version li"],
    "coverage/": ["tiles .card", "trend path", "folders td", "since-card .choice"],
    "coverage/?view=files": ["folders td"],
}
NOT_LOADED = ("Loading…", "did not load")
BROWSERS = ("google-chrome", "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
BROWSER_SECONDS = 30
ATTEMPTS = 3
SECONDS_BETWEEN_ATTEMPTS = 20
VOID_TAGS = {"br", "col", "hr", "img", "input", "link", "meta", "wbr"}


class Page(HTMLParser):
    def __init__(self, text):
        super().__init__()
        self.open, self.drawn, self.updated, self.missions, self.broken_links = [], set(), "", [], []
        self.feed(text)

    def handle_starttag(self, tag, attributes):
        attributes = dict(attributes)
        names = [tag, *(f".{style}" for style in (attributes.get("class") or "").split())]
        self.drawn |= {f"{block} {name}" for _, block in self.open if block for name in names}
        link = attributes.get("href") or ""
        if link.startswith("#mission"):
            self.missions.append(link)
        if "undefined" in link:
            self.broken_links.append(link)
        if tag not in VOID_TAGS:
            self.open.append((tag, attributes.get("id")))

    def handle_endtag(self, tag):
        if tag not in VOID_TAGS:
            self.open.pop()

    def handle_data(self, text):
        blocks = [block for _, block in self.open if block]
        if "updated" in blocks:
            self.updated += text
        if self.open and self.open[-1][0] == "h2":
            self.drawn |= {f"{block} h2={text.strip()}" for block in blocks}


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
    problems += [f"a link to {link}" for link in page.broken_links[:1]]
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
    missions = {f"releases/{address}": [f"version h2={unquote(address[1:])}", "version .card"] for _, addresses in checked for address in addresses}
    checked += check(browser, site, missions)
    return any(failed for failed, _ in checked)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
