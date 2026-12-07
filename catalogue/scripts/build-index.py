#!/usr/bin/env python3
"""Write index.json, the catalogue Pilot reads, from every extensions/<id>/, themes/<id>/ and widgets/<id>/ folder.

Run after every change to an extension, a theme or a widget. scripts/check.py fails when index.json is stale.

Schema 2: {"schema": 2, "extensions": [...], "themes": [...]}. Each entry lists every file with its path (inside its
folder, catalogue/<kind>/<id>/), sha256, size and executable bit. An extension entry is schema 1's unchanged. A theme
pack's manifest has no version (ThemePack.decode refuses unknown keys), so a theme entry carries `digest`, the sha256
of its file list, which changes whenever any file does: that is what an update compares. A theme entry carries
`author`, a GitHub handle, when the pack's PROVENANCE.md has a `Pack by: @handle` line (Pilot's gallery shows it, and
From others lists it); a pack without one is Pilot's own.

Widgets (2026-12-07, Q512) are a third key, `widgets`, under the same schema 2: a Pilot that reads schema 2 without
widgets (1.4.5 and older) skips a key it does not know, so the extensions and themes it lists are unchanged. A widget
entry is what its card shows before anything is fetched (its widget.json's id, title, icon, version, description, draw,
where its data comes from, its sites and its settings' names) and every file, as an extension's.
"""
import hashlib
import json
import os
import re
import stat
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
EXTENSIONS = ROOT / "extensions"
THEMES = ROOT / "themes"
WIDGETS = ROOT / "widgets"
INDEX = ROOT / "index.json"
SCHEMA = 2


def files(folder):
    """Every file Pilot installs from `folder`: regular files, hidden ones and Python caches left out, by path."""
    found = []
    for dirpath, dirnames, filenames in os.walk(folder):
        dirnames[:] = sorted(d for d in dirnames if not d.startswith(".") and d != "__pycache__")
        for name in filenames:
            if name.startswith(".") or name.endswith(".pyc"):
                continue
            path = Path(dirpath) / name
            if not path.is_file() or path.is_symlink():
                continue
            data = path.read_bytes()
            found.append({
                "path": path.relative_to(folder).as_posix(),
                "sha256": hashlib.sha256(data).hexdigest(),
                "size": len(data),
                "executable": bool(path.stat().st_mode & stat.S_IXUSR),
            })
    return sorted(found, key=lambda f: f["path"])


def entry(folder):
    """One extension's index entry, read from its manifest."""
    manifest = json.loads((folder / "extension.json").read_text(encoding="utf-8"))
    permissions = manifest.get("permissions") or {}
    return {
        "id": manifest["id"],
        "title": manifest["title"],
        "icon": manifest.get("icon"),
        "version": manifest["version"],
        "description": manifest["description"],
        "examples": list(manifest.get("examples") or []),
        "requires": list(manifest.get("requires") or []),
        "commands": [{"name": c["name"], "title": c["title"], "mode": c["mode"]}
                     for c in manifest["commands"] if not c.get("hidden")],
        "permissions": {
            "network": list(permissions.get("network") or []),
            "clipboard": bool(permissions.get("clipboard", False)),
            "files": list(permissions.get("files") or []),
            "actions": list(permissions.get("actions") or []),
        },
        "files": files(folder),
    }


# A PROVENANCE.md line naming who made a theme pack: `Pack by: @handle`, as a list item or not. check.py refuses a
# second one or a handle GitHub would not take.
PACK_BY = re.compile(r"^[ \t]*(?:[-*][ \t]+)?Pack by:[ \t]*@(\S*)[ \t]*$", re.M)
HANDLE = re.compile(r"[A-Za-z0-9](?:[A-Za-z0-9]|-(?=[A-Za-z0-9])){0,38}\Z")


def pack_by(folder):
    """The handles on the `Pack by:` lines of a theme pack's PROVENANCE.md, in order; none for Pilot's own."""
    try:
        return PACK_BY.findall((folder / "PROVENANCE.md").read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return []


def theme_entry(folder):
    """One theme pack's index entry, read from its manifest: what a catalogue card shows before anything is downloaded."""
    manifest = json.loads((folder / "manifest.json").read_text(encoding="utf-8"))
    listing = files(folder)
    entry = {
        "id": manifest["id"],
        "title": manifest["title"],
        "dark": manifest["dark"],
        "styles": list(manifest.get("styles") or []),
        "palette": manifest["palette"],
        "preview": manifest.get("preview"),
        "digest": hashlib.sha256("".join("%s %s\n" % (f["path"], f["sha256"]) for f in listing).encode("utf-8")).hexdigest(),
        "files": listing,
    }
    authors = pack_by(folder)
    if authors:
        entry["author"] = authors[0]
    return entry


def widget_data(data):
    """Where a widget's data comes from, as its card says it: {"command": true, "every": n}, {"reading": [...]},
    {"setting": name}, or {} for none. The command's words are not listed: the install question reads them from the
    files the index pins."""
    if not isinstance(data, dict):
        return {}
    if "command" in data:
        return {"command": True, "every": data.get("every")}
    if "reading" in data:
        reading = data["reading"]
        return {"reading": reading if isinstance(reading, list) else [reading]}
    if "setting" in data:
        return {"setting": data["setting"]}
    return {}


def widget_entry(folder):
    """One widget's index entry, read from its widget.json."""
    manifest = json.loads((folder / "widget.json").read_text(encoding="utf-8"))
    return {
        "id": manifest["id"],
        "title": manifest["title"],
        "icon": manifest.get("icon"),
        "version": manifest["version"],
        "description": manifest["description"],
        "draw": manifest.get("draw") or "blocks",
        "data": widget_data(manifest.get("data")),
        "hosts": list(manifest.get("hosts") or []),
        "settings": [s["name"] for s in manifest.get("settings") or [] if isinstance(s, dict) and "name" in s],
        "files": files(folder),
    }


def folders(kind=EXTENSIONS):
    """The pack folders of one kind (EXTENSIONS, THEMES or WIDGETS), by name; hidden ones left out."""
    if not kind.is_dir():
        return []
    return sorted(p for p in kind.iterdir() if p.is_dir() and not p.is_symlink() and not p.name.startswith("."))


def listed(folder):
    """Whether the catalogue offers `folder`: one whose manifest says `"unlisted": true` stays on Sven's Mac only, never in
    index.json (Video downloader, Q470). Pilot ignores the key; it is installed from its folder."""
    try:
        return json.loads((folder / "extension.json").read_text(encoding="utf-8")).get("unlisted") is not True
    except (OSError, ValueError, AttributeError):
        return True


def build():
    return {"schema": SCHEMA, "extensions": [entry(f) for f in folders() if listed(f)],
            "themes": [theme_entry(f) for f in folders(THEMES)],
            "widgets": [widget_entry(f) for f in folders(WIDGETS)]}


def render(index):
    return json.dumps(index, indent=2, ensure_ascii=False) + "\n"


def plural(count, word):
    return "%d %s%s" % (count, word, "" if count == 1 else "s")


def main():
    index = build()
    INDEX.write_text(render(index), encoding="utf-8")
    print("index.json: %s, %s, %s" % (plural(len(index["extensions"]), "extension"), plural(len(index["themes"]), "theme"),
                                      plural(len(index["widgets"]), "widget")))


if __name__ == "__main__":
    sys.exit(main())
