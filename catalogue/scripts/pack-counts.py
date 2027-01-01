#!/usr/bin/env python3
"""How many times each theme pack was downloaded: GitHub's download count of its archives on the `theme-packs` release
of banozz0/pilot (one asset per version, publish-packs.py), summed per theme, for every theme in index.json (0 for one
never downloaded). Read only: `gh api` GETs, nothing written. Not counted anywhere: Gets by Pilots older than the
archives, and the pictures an Apply of one of Pilot's own palette-only packs fetches (ShippedWallpapers), both raw
files. The count can come out low: a Get asks for the files too, and ends the archive when they are there first (Q942).
A rest on a tile's Get for 300 ms counts, as it asks for the archive ahead of the click (T13).

  python3 scripts/pack-counts.py          one line a theme, most downloaded first
  python3 scripts/pack-counts.py --json   {id: count}
"""
import importlib.util
import json
import re
import sys
from pathlib import Path

spec = importlib.util.spec_from_file_location("publish_packs", Path(__file__).resolve().parent / "publish-packs.py")
publish = importlib.util.module_from_spec(spec)
spec.loader.exec_module(publish)


def main(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    ids = [t["id"] for t in json.loads(publish.build_index.INDEX.read_text(encoding="utf-8"))["themes"]]
    release = publish.assets()
    total = {}
    for asset in (release or {}).values():
        # archive_name's form: <id>-<digest 12>.tar, one asset per version of a pack.
        named = re.fullmatch(r"(.+)-[0-9a-f]{12}\.tar", asset["name"])
        if named:
            total[named.group(1)] = total.get(named.group(1), 0) + asset["download_count"]
    rows = {id: total.get(id, 0) for id in ids}
    if "--json" in argv:
        print(json.dumps(rows, indent=2))
        return 0
    if release is None:
        print("no %s release yet: every count is 0" % publish.build_index.RELEASE)
    for id, count in sorted(rows.items(), key=lambda row: (-row[1], row[0])):
        print("%-14s %d" % (id, count))
    print("%-14s %d" % ("all", sum(rows.values())))
    return 0


if __name__ == "__main__":
    sys.exit(main())
