#!/usr/bin/env python3
"""Put each theme pack's archive on the `theme-packs` release of banozz0/pilot and name it in index.json (speed spec T36,
Sven's yes Q720), so GitHub counts each pack's downloads (scripts/pack-counts.py reads the counts).

  python3 scripts/publish-packs.py --dry-run     what it would upload; nothing written or sent
  python3 scripts/publish-packs.py               creates the release when there is none, uploads each missing archive,
                                                 then writes index.json naming every archive the release holds
  python3 scripts/publish-packs.py --out DIR [id ...]
                                                 writes the archives into DIR/releases/theme-packs/ (a catalogue folder
                                                 Pilot reads, for tests) and prints their entries; nothing sent

Each archive is `<id>-<digest 12>.tar`, build-index.py's pack_archive: a new version of a pack is a new file. An asset
already there is never replaced (GitHub would reset its count) nor deleted. The release is created with
--latest=false: Pilot's update feed and the site's download link read the latest release. Needs gh, signed in.
"""
import argparse
import importlib.util
import json
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location("build_index", ROOT / "scripts" / "build-index.py")
build_index = importlib.util.module_from_spec(spec)
spec.loader.exec_module(build_index)
REPO = "banozz0/pilot"


def gh(*args, missing=False):
    """gh's output; None when `missing` and GitHub answered Not Found."""
    run = subprocess.run(["gh", *args], capture_output=True, text=True)
    if run.returncode != 0:
        if missing and "Not Found" in run.stderr + run.stdout:
            return None
        raise SystemExit("gh %s: %s" % (" ".join(args[:3]), (run.stderr or run.stdout).strip()))
    return run.stdout


def assets():
    """The release's assets by name ({name, size, digest, download_count}), or None when there is no release yet."""
    found = gh("api", "repos/%s/releases/tags/%s" % (REPO, build_index.RELEASE), missing=True)
    if found is None:
        return None
    lines = gh("api", "--paginate", "repos/%s/releases/%s/assets?per_page=100" % (REPO, json.loads(found)["id"]),
               "--jq", ".[] | {name, size, digest, download_count}").splitlines()
    return {a["name"]: a for a in map(json.loads, lines)}


def same(entry, asset):
    """Whether `asset` on the release is `entry`'s archive: its size, and its sha256 where GitHub gives one."""
    return asset["size"] == entry["size"] and asset.get("digest") in (None, "sha256:" + entry["sha256"])


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--out", type=Path)
    parser.add_argument("ids", nargs="*")
    args = parser.parse_args(argv)
    themes = [t for t in build_index.build({})["themes"] if not args.ids or t["id"] in args.ids]
    folder = {t["id"]: build_index.THEMES / t["id"] for t in themes}
    packs = {t["id"]: (t, build_index.archive_entry(folder[t["id"]], t)) for t in themes}
    if args.out:
        out = args.out / "releases" / build_index.RELEASE
        out.mkdir(parents=True, exist_ok=True)
        for id, (theme, entry) in packs.items():
            (out / entry["name"]).write_bytes(build_index.pack_archive(folder[id], theme))
        print(json.dumps({id: entry for id, (_, entry) in packs.items()}, indent=2))
        return 0
    release = assets()
    there = release or {}
    clash = [e["name"] for _, e in packs.values() if e["name"] in there and not same(e, there[e["name"]])]
    if clash:
        raise SystemExit("on the release with other bytes (an upload cut short?), never replaced: %s. Removing an asset takes "
                         "Sven's yes; then run this again." % ", ".join(clash))
    missing = [id for id, (_, e) in packs.items() if e["name"] not in there]
    print("%d archives, %d on the release, %d to upload (%.1f MB)%s" % (len(packs), len(packs) - len(missing), len(missing),
          sum(packs[id][1]["size"] for id in missing) / 1e6, ", a release to create first" if release is None else ""))
    if args.dry_run:
        for id in missing:
            print("  %s %d" % (packs[id][1]["name"], packs[id][1]["size"]))
        return 0
    if release is None:
        gh("release", "create", build_index.RELEASE, "--repo", REPO, "--target", "main", "--latest=false",
           "--title", "Theme packs", "--notes", "Each theme pack in Pilot's catalogue as one archive, a file for each version "
           "(<id>-<digest>.tar). Pilot's Get fetches these; catalogue/index.json names each with its size and sha256.")
    with tempfile.TemporaryDirectory() as temp:
        for id in missing:
            theme, entry = packs[id]
            path = Path(temp) / entry["name"]
            path.write_bytes(build_index.pack_archive(folder[id], theme))
            gh("release", "upload", build_index.RELEASE, str(path), "--repo", REPO)
            print("  uploaded %s" % entry["name"])
    there = assets() or {}
    on = {id: e["name"] for id, (_, e) in packs.items() if e["name"] in there and same(e, there[e["name"]])}
    index = build_index.build(dict(build_index.uploaded_archives(), **on))
    build_index.INDEX.write_text(build_index.render(index), encoding="utf-8")
    print("index.json: %d of %d themes name their archive" % (sum("archive" in t for t in index["themes"]), len(index["themes"])))
    return 0


if __name__ == "__main__":
    sys.exit(main())
