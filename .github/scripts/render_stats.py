"""Fetch the public community totals and render them as an SVG for the README."""
import json
import os
import sys
import urllib.request
from datetime import datetime, timezone
from pathlib import Path


def fetch_totals():
    columns = "total_reviewed,total_deleted,total_bytes_freed"
    request = urllib.request.Request(
        f"{os.environ['SUPABASE_URL'].rstrip('/')}/rest/v1/aggregate_metrics_summary?select={columns}",
        headers={"apikey": os.environ["SUPABASE_ANON_KEY"]},
    )
    with urllib.request.urlopen(request, timeout=30) as response:
        rows = json.load(response)
    if len(rows) != 1:
        sys.exit(f"Expected one summary row, got {len(rows)}")
    return {key: int(rows[0][key]) for key in columns.split(",")}


def format_bytes(count):
    for unit, size in (("TB", 10**12), ("GB", 10**9), ("MB", 10**6)):
        if count >= size:
            return f"{count / size:,.1f} {unit}"
    return f"{count / 10**6:.0f} MB"


def render(totals, date):
    stats = [
        (f"{totals['total_reviewed']:,}", "photos & videos reviewed"),
        (f"{totals['total_deleted']:,}", "deleted"),
        (format_bytes(totals["total_bytes_freed"]), "freed up"),
    ]
    cells = "".join(
        f'<text class="value" x="{120 + 240 * index}" y="58">{value}</text>'
        f'<text class="label" x="{120 + 240 * index}" y="84">{label.replace("&", "&amp;")}</text>'
        for index, (value, label) in enumerate(stats)
    )
    summary = ", ".join(f"{value} {label}" for value, label in stats).replace("&", "&amp;")
    return f"""<svg xmlns="http://www.w3.org/2000/svg" width="720" height="130" viewBox="0 0 720 130" role="img" aria-label="{summary}">
<style>
text {{ font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif; text-anchor: middle; }}
.value {{ font-size: 34px; font-weight: 700; fill: #2f6bea; }}
.label {{ font-size: 14px; fill: #59636e; }}
.date {{ font-size: 11px; fill: #818b98; }}
@media (prefers-color-scheme: dark) {{ .value {{ fill: #7aa5ff; }} .label {{ fill: #9198a1; }} }}
</style>
{cells}
<text class="date" x="360" y="116">Shared voluntarily by PhotoSoap users · updated {date}</text>
</svg>
"""


if __name__ == "__main__":
    output = Path(sys.argv[1])
    output.mkdir(parents=True, exist_ok=True)
    totals = fetch_totals()
    date = datetime.now(timezone.utc).date().isoformat()
    (output / "stats.svg").write_text(render(totals, date), encoding="utf-8")
    (output / "stats.json").write_text(json.dumps({**totals, "updated": date}, indent=2) + "\n", encoding="utf-8")
