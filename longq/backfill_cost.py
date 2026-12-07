#!/usr/bin/env python3
"""Operator #5102 (standing): always report what a full pitch backfill would cost, plus the worst songs.
Mac-only (reads the local UltraStar library). build_report.py shows line() on every report rebuild.
  backfill_cost.py            print cost + worst 10     backfill_cost.py --test   self-check
"""
import csv, glob, json, os, statistics, sys

HOME = os.path.expanduser('~')
AUDIT = HOME + '/.local/share/usdx_ai/backfill_all'
SONGS = HOME + '/Library/Application Support/UltraStarDeluxe2026.2.0/songs'


def cost(scored, charts):
    """(folders, unchecked folders, hours for unchecked, hours for all) at the measured seconds per chart."""
    sec = statistics.mean(r['s'] for r in scored if r.get('s'))
    folders = {os.path.dirname(p) for p in charts}
    todo = folders - {os.path.dirname(r['chart']) for r in scored}
    return len(folders), len(todo), len(todo) * sec / 3600, len(folders) * sec / 3600


def line():
    with open(AUDIT + '/score.jsonl') as f:
        scored = [json.loads(x) for x in f]
    n, todo, h_todo, h_all = cost(scored, glob.glob(glob.escape(SONGS) + '/**/*.txt', recursive=True))
    return (f'Full pitch check cost: {todo} of {n} song folders never checked = {h_todo:.0f} worker-hours; '
            f'redoing all {n} = {h_all:.0f} worker-hours. $0, runs on this Mac.')


def worst(k=10):
    with open(AUDIT + '/audit.csv', errors='replace') as f:
        rows = [r for r in csv.DictReader(f) if os.path.exists(r['source'])]
    return sorted(rows, key=lambda r: -float(r['pitch_off_conf_pct'] or 0))[:k]


if __name__ == '__main__':
    if '--test' in sys.argv:
        got = cost([{'chart': '/s/a/a.txt', 's': 3600}], ['/s/a/a.txt', '/s/a/romaji.txt', '/s/b/b.txt'])
        assert got == (2, 1, 1.0, 2.0), got
        print('PASS')
    else:
        print(line())
        for r in worst():
            print(f"  {r['pitch_off_conf_pct']:>5}% ({r['pitch_off_conf']} notes off)  {r['artist']} - {r['title']}")
