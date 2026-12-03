#!/usr/bin/env python3
"""Builds Resources/autoeq.json from a checkout of https://github.com/jaakkopasanen/AutoEq (MIT).

Fetch only what is needed (a few MB instead of the multi-GB repo):

    git clone --depth 1 --filter=blob:none --no-checkout https://github.com/jaakkopasanen/AutoEq.git /tmp/autoeq
    cd /tmp/autoeq && git sparse-checkout set --no-cone '/LICENSE' '/results/INDEX.md' '/results/**/*ParametricEQ.txt' && git checkout

Then:

    python3 scripts/build_autoeq_db.py /tmp/autoeq

For each model, results/INDEX.md lists measurements in AutoEQ's order of preference; the first is kept.
"""
import json
import re
import shutil
import sys
from pathlib import Path
from urllib.parse import unquote

LINE = re.compile(r"^- \[(?P<name>.+?)\]\(\./(?P<path>[^)]+(?:\([^)]*\)[^)]*)*)\) by (?P<source>.+?)(?: on .+)?$")
PREAMP = re.compile(r"^Preamp:\s*(-?[\d.]+)\s*dB")
FILTER = re.compile(r"^Filter \d+:\s*ON\s+(PK|LSC|HSC)\s+Fc\s+([\d.]+)\s*Hz\s+Gain\s+(-?[\d.]+)\s*dB\s+Q\s+([\d.]+)")


def parse(file: Path):
    preamp, filters = 0.0, []
    for line in file.read_text(encoding="utf-8").splitlines():
        if m := PREAMP.match(line):
            preamp = float(m[1])
        elif m := FILTER.match(line):
            filters.append([m[1], float(m[2]), float(m[3]), float(m[4])])
    return preamp, filters


def main(repo: Path, project: Path):
    results = (repo / "results").resolve()
    entries, seen, missing = [], set(), 0
    for line in (results / "INDEX.md").read_text(encoding="utf-8").splitlines():
        m = LINE.match(line.strip())
        if not m or m["name"] in seen:
            continue
        folder = (results / unquote(m["path"])).resolve()
        if not folder.is_relative_to(results):
            continue
        file = (folder / f"{folder.name} ParametricEQ.txt").resolve()
        if not file.is_relative_to(results) or not file.exists():
            missing += 1
            continue
        preamp, filters = parse(file)
        if not filters:
            continue
        seen.add(m["name"])
        entries.append({"n": m["name"], "s": m["source"].strip(), "p": preamp, "f": filters})

    entries.sort(key=lambda e: e["n"].lower())
    out = project / "Resources" / "autoeq.json"
    out.write_text(json.dumps(entries, separators=(",", ":")), encoding="utf-8")
    shutil.copyfile(repo / "LICENSE", project / "Resources" / "AutoEQ-LICENSE.txt")
    print(f"Wrote {len(entries)} models to {out} ({out.stat().st_size // 1024} KB); {missing} index entries had no file")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    main(Path(sys.argv[1]), Path(__file__).resolve().parent.parent)
