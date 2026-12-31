#!/usr/bin/env python3
import csv
import html
import json
import math
import os
import subprocess
import sys
from datetime import datetime, timezone

HISTORY_LIMIT = 1000


def pct(value):
    return f"{value * 100:.1f}%"


def bar(value):
    color = "green" if value >= 0.7 else "orange" if value >= 0.4 else "bad"
    return f'<div class="track"><div style="background:var(--{color});width:{value * 100:.1f}%"></div></div>'


def tile(name, value, lines):
    return (f'<div class="card"><div class="small">{html.escape(name)}</div><div class="value">{pct(value)}</div>'
            f'{bar(value)}<div class="small">{lines} lines</div></div>')


def day(point):
    return datetime.fromisoformat(point["ts"]).strftime("%-d %b %Y")


def load_history(path):
    if not path or not os.path.exists(path):
        return []
    try:
        history = json.load(open(path))
        if not isinstance(history, list):
            return []
    except (json.JSONDecodeError, OSError):
        return []
    return history


def repo_relative(path, repo):
    workspace = os.environ.get("GITHUB_WORKSPACE")
    if workspace and path.startswith(workspace + "/"):
        return path[len(workspace) + 1:]
    marker = f"/{repo.rsplit('/', 1)[-1]}/"
    idx = path.rfind(marker)
    return path[idx + len(marker):] if idx >= 0 else None


def trend_svg(history):
    history = history[-90:]
    if len(history) < 2:
        return "<p>Trend appears after the second deploy.</p>"
    points = [p["coverage"] for p in history]
    low, high = math.floor(min(points) / 10) * 10, math.ceil(max(points) / 10) * 10
    left, top, width, height = 44, 8, 946, 150
    y = lambda value: top + (high - value) / max(high - low, 1) * height
    grid = "".join(f'<line x1="{left}" x2="{left + width}" y1="{y(v):.1f}" y2="{y(v):.1f}" stroke="var(--grid)"/>'
                   f'<text x="{left - 8}" y="{y(v) + 4:.1f}" text-anchor="end">{v}%</text>' for v in range(low, high + 1, 10))
    line = " ".join(f"{left + i * width / (len(points) - 1):.1f},{y(v):.1f}" for i, v in enumerate(points))
    return (f'<svg viewBox="0 0 {left + width + 10} {top + height + 28}">{grid}'
            f'<polyline fill="none" stroke="var(--blue)" stroke-width="2" points="{line}"/>'
            f'<text x="{left}" y="{top + height + 22}">{day(history[0])}</text>'
            f'<text x="{left + width}" y="{top + height + 22}" text-anchor="end">{day(history[-1])}</text></svg>')


def most_uncovered_first(file):
    return file["coveredLines"] - file["executableLines"], file["lineCoverage"]


def write_csv(path, targets, repo):
    with open(path, "w", newline="") as f:
        writer = csv.writer(f)
        writer.writerow(["target", "file", "path", "executable_lines",
                         "covered_lines", "uncovered_lines", "line_coverage_percent"])
        for t in targets:
            for fl in t.get("files", []):
                writer.writerow([
                    t["name"], fl["name"],
                    repo_relative(fl.get("path", ""), repo) or fl.get("path", ""),
                    fl["executableLines"], fl["coveredLines"],
                    fl["executableLines"] - fl["coveredLines"],
                    round(fl["lineCoverage"] * 100, 2),
                ])


def main():
    xcresult, outdir = sys.argv[1], sys.argv[2]
    previous_history = sys.argv[3] if len(sys.argv) > 3 else None
    repo = os.environ.get("GITHUB_REPOSITORY", "mindbox-cloud/ios-sdk")
    branch = os.environ.get("GITHUB_REF_NAME", "local")
    sha = os.environ.get("GITHUB_SHA", "local")[:9]
    now = datetime.now(timezone.utc)
    date = now.strftime("%Y-%m-%d %H:%M UTC")
    iso = now.isoformat(timespec="seconds")

    report = json.loads(subprocess.run(
        ["xcrun", "xccov", "view", "--report", "--json", xcresult],
        check=True, capture_output=True).stdout)
    targets = [t for t in report["targets"] if not t["name"].endswith(".xctest")]
    executable = sum(t["executableLines"] for t in targets)
    covered = sum(t["coveredLines"] for t in targets)
    overall = covered / executable if executable else 0.0

    history = load_history(previous_history)
    if not history or history[-1].get("sha") != sha:
        history.append({
            "date": date,
            "ts": iso,
            "branch": branch,
            "sha": sha,
            "coverage": round(overall * 100, 2),
            "targets": {t["name"]: round(t["lineCoverage"] * 100, 2) for t in targets},
        })
    history = history[-HISTORY_LIMIT:]

    tiles = tile("All code", overall, f"{covered:,} of {executable:,}") + "".join(
        tile(t["name"].removesuffix(".framework"), t["lineCoverage"], f"{t['coveredLines']:,} of {t['executableLines']:,}")
        for t in targets)

    file_sections = []
    for t in targets:
        rows = []
        for f in sorted(t.get("files", []), key=most_uncovered_first):
            name = html.escape(f["name"])
            rel = repo_relative(f.get("path", ""), repo)
            cell = (f'<a href="https://github.com/{repo}/blob/{sha}/{html.escape(rel)}">{name}</a>'
                    if rel else name)
            rows.append(
                f'<tr data-file="{name.lower()}"><td title="{html.escape(f.get("path", ""))}">{cell}</td>'
                f"<td class=\"number\"><b>{f['executableLines'] - f['coveredLines']}</b></td>"
                f"<td class=\"number\">{pct(f['lineCoverage'])}</td><td>{bar(f['lineCoverage'])}</td>"
                f"<td class=\"number\">{f['coveredLines']}/{f['executableLines']}</td></tr>")
        file_sections.append(
            f"<details class=\"group\"><summary><b>{html.escape(t['name'].removesuffix('.framework'))}</b>, {pct(t['lineCoverage'])}, "
            f"{len(t.get('files', []))} files</summary><div class=\"scroll\"><table><thead><tr><th>File</th><th class=\"number\">Uncovered</th>"
            f"<th class=\"number\">Coverage</th><th></th><th class=\"number\">Lines</th></tr></thead><tbody>{''.join(rows)}</tbody></table></div></details>")

    history_rows = "".join(
        f"<tr><td><span class=\"ts\" data-ts=\"{html.escape(p.get('ts', ''))}\">{html.escape(p['date'])}</span></td>"
        f"<td><a href=\"https://github.com/{repo}/commit/{html.escape(p['sha'])}\">{html.escape(p['sha'])}</a></td>"
        f"<td class=\"number\">{p['coverage']:.2f}%</td></tr>"
        for p in reversed(history[-30:]))

    page = f"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Test coverage · Mindbox iOS SDK</title>
<link rel="stylesheet" href="../site.css">
</head>
<body>
<main>
<script src="../site.js"></script>
<div class="head">
<div><h1>Test coverage</h1><p>{branch} at <a href="https://github.com/{repo}/commit/{sha}">{sha}</a>, <span class="ts" data-ts="{iso}">{date}</span>. The tests themselves are not counted.</p></div>
<p class="export">Export: <a href="coverage.csv" download="coverage-{sha}.csv">files CSV</a> · <a href="history.json" download="history-{sha}.json">trend JSON</a></p>
</div>
<div class="tiles{'' if (len(targets) + 1) % 4 else ' four'}">{tiles}</div>
<div class="card"><h2>Trend</h2><p>Coverage after each of the last {min(len(history), 90)} deploys.</p>{trend_svg(history)}</div>
<div class="card"><h2>Files</h2><p>The most uncovered lines first.</p>
<div class="tools"><input id="q" type="search" placeholder="Filter files&hellip;" oninput="filterFiles(this.value)"><button onclick="setAll(true)">Expand all</button><button onclick="setAll(false)">Collapse all</button></div>
{''.join(file_sections)}</div>
<div class="card"><h2>Recent deploys</h2><div class="scroll"><table><thead><tr><th>Date</th><th>Commit</th><th class="number">Coverage</th></tr></thead><tbody>{history_rows}</tbody></table></div></div>
</main>
<script>
function setAll(open) {{
  document.querySelectorAll('details').forEach(d => d.open = open);
}}
document.querySelectorAll('.ts[data-ts]').forEach(el => {{
  const d = new Date(el.dataset.ts);
  if (!isNaN(d)) {{ el.title = el.textContent + ' (UTC)'; el.textContent = d.toLocaleString('en-GB', {{ dateStyle: 'medium', timeStyle: 'short' }}); }}
}});
function filterFiles(query) {{
  const q = query.trim().toLowerCase();
  if (q) setAll(true);
  document.querySelectorAll('tr[data-file]').forEach(row => {{
    row.style.display = row.dataset.file.includes(q) ? '' : 'none';
  }});
}}
</script>
</body></html>
"""
    os.makedirs(outdir, exist_ok=True)
    with open(os.path.join(outdir, "index.html"), "w") as f:
        f.write(page)
    with open(os.path.join(outdir, "history.json"), "w") as f:
        json.dump(history, f, indent=1)
    write_csv(os.path.join(outdir, "coverage.csv"), targets, repo)
    print(f"coverage site: {pct(overall)} overall, {len(targets)} targets, "
          f"{len(history)} history points -> {outdir}/")


if __name__ == "__main__":
    main()
