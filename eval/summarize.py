#!/usr/bin/env python3
"""Summarize the Midas activity log: outcomes, speed, and where it struggles."""
import json
import statistics
import sys
from collections import Counter, defaultdict
from pathlib import Path

path = Path(sys.argv[1]) if len(sys.argv) > 1 else Path.home() / "Library/Logs/Midas/activity.jsonl"
if not path.exists():
    sys.exit(f"No log at {path}. Run a few commands first.")

rows = []
for line in path.read_text(encoding="utf-8").splitlines():
    try:
        rows.append(json.loads(line))
    except json.JSONDecodeError:
        pass
if not rows:
    sys.exit("The log is empty.")

def pct(part, whole):
    return f"{100 * part / whole:.0f}%" if whole else "n/a"

total = len(rows)
outcomes = Counter(r.get("outcome", "?") for r in rows)
local = [r for r in rows if r.get("local")]
model = [r for r in rows if not r.get("local")]

print(f"Commands: {total}")
for name, count in outcomes.most_common():
    print(f"  {name:8} {count:4}  ({pct(count, total)})")
print(f"Handled locally (no model call): {len(local)} ({pct(len(local), total)})")

def timing(label, group):
    seconds = [r["seconds"] for r in group if isinstance(r.get("seconds"), (int, float))]
    if seconds:
        ordered = sorted(seconds)
        p90 = ordered[min(len(ordered) - 1, int(0.9 * len(ordered)))]
        print(f"{label}: median {statistics.median(seconds):.3f}s, p90 {p90:.3f}s")

def interactive(row):
    return row.get("outcome") != "check" and not row.get("command", "").startswith("Auto-pilot: ")

timing("Local commands", [row for row in local if interactive(row)])
timing("Model commands", [row for row in model if interactive(row)])
steps = [len(r.get("steps", [])) for r in model]
if steps:
    print(f"Tool calls per model command: median {statistics.median(steps):.0f}, max {max(steps)}")

by_app = defaultdict(Counter)
for r in rows:
    by_app[r.get("app", "?")][r.get("outcome", "?")] += 1
print("\nBy app (ok / total):")
for app, counts in sorted(by_app.items(), key=lambda item: -sum(item[1].values())):
    n = sum(counts.values())
    print(f"  {app:24} {counts.get('ok', 0):3} / {n:<3} ({pct(counts.get('ok', 0), n)})")

failures = [r for r in rows if r.get("outcome") == "error"]
if failures:
    print("\nLatest errors:")
    for r in failures[-8:]:
        print(f"  [{r.get('app', '?')}] {r.get('command', '')!r}: {str(r.get('message', ''))[:100]}")

print("\nNote: 'ok' means Midas finished without an error, not that the result was right.")
print("Use eval/commands.md to record whether each result was actually correct.")
