#!/usr/bin/env python3
import functools
import re
import shutil
import subprocess
import sys
import tempfile
import time
from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor
from html.parser import HTMLParser
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from threading import Thread

BLOCKS_WITH_DATA = {
    "": ["api .value", "coverage .value", "ci .value", "releases .value"],
    "ci/#tests": ["tiles", "durations", "steps"],
    "ci/#health": ["progress-tiles", "progress", "slowest"],
    "ci/#jobs": ["job-list"],
    "releases/": ["menu", "version"],
    "releases/#compare": ["menu", "version"],
    "coverage/": ["tiles", "trend", "folders", "since"],
}
NOT_LOADED = ("Loading…", "did not load")
BROWSERS = ("google-chrome", "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
ATTEMPTS = 3
SECONDS_BETWEEN_ATTEMPTS = 20
VOID_TAGS = {"br", "col", "hr", "img", "input", "link", "meta", "wbr"}


class PageText(HTMLParser):
    def __init__(self, page):
        super().__init__()
        self.open, self.text = [], defaultdict(str)
        self.feed(page)

    def handle_starttag(self, tag, attributes):
        if tag not in VOID_TAGS:
            attributes = dict(attributes)
            self.open.append((tag, attributes.get("id"), (attributes.get("class") or "").split()))

    def handle_endtag(self, tag):
        if tag not in VOID_TAGS:
            self.open.pop()

    def handle_data(self, text):
        block = None
        for _, name, classes in self.open:
            block = name or block
            if name:
                self.text[name] += text
            for style in classes:
                self.text[f"{block} .{style}"] += text


class SilentHandler(SimpleHTTPRequestHandler):
    def log_message(self, *_):
        pass


def find_problems(browser, address, blocks):
    with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as profile:
        try:
            opened = subprocess.run(
                [browser, "--headless=new", "--use-mock-keychain", f"--user-data-dir={profile}", "--enable-logging=stderr", "--virtual-time-budget=15000", "--dump-dom", address],
                capture_output=True, text=True, timeout=90)
        except subprocess.TimeoutExpired:
            return ["the browser did not finish in 90 seconds"]
    text = PageText(opened.stdout).text
    found = re.findall(r'CONSOLE[^\]]*\] (.+)', opened.stderr)
    found += [text["updated"].strip()] if any(words in text["updated"] for words in NOT_LOADED) else []
    return found + [f"no data in {block}" for block in blocks if not text[block].strip()]


def check(browser, site, page):
    for attempt in range(ATTEMPTS):
        if attempt:
            time.sleep(SECONDS_BETWEEN_ATTEMPTS)
        found = find_problems(browser, site + page, BLOCKS_WITH_DATA[page])
        if not found:
            break
    return page, found


def main(folder):
    browser = next(filter(None, map(shutil.which, BROWSERS)))
    server = ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(SilentHandler, directory=folder))
    Thread(target=server.serve_forever, daemon=True).start()
    site = f"http://127.0.0.1:{server.server_port}/"
    with ThreadPoolExecutor(3) as pool:
        checked = list(pool.map(lambda page: check(browser, site, page), BLOCKS_WITH_DATA))
    for page, found in checked:
        print(f"/{page}: {'failed' if found else 'ok'}")
        for problem in found:
            print(f"::error title=Page /{page}::{problem}")
    return any(found for _, found in checked)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
