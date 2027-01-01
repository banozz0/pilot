#!/usr/bin/env python3
"""Write index.json, the catalogue Pilot reads, from every extensions/<id>/, themes/<id>/ and widgets/<id>/ folder.

Run after every change to an extension, a theme or a widget. scripts/check.py fails when index.json is stale.

Schema 2: {"schema": 2, "extensions": [...], "themes": [...]}. Each entry lists every file with its path (inside its
folder, catalogue/<kind>/<id>/), sha256, size and executable bit. An extension entry is schema 1's unchanged. A theme
pack's manifest has no version (ThemePack.decode refuses unknown keys), so a theme entry carries `digest`, the sha256
of its file list, which changes whenever any file does: that is what an update compares. A theme entry carries
`author`, a GitHub handle, when the pack's PROVENANCE.md has a `Pack by: @handle` line (Pilot's gallery shows it, and
From others lists it); a pack without one is Pilot's own.

A theme entry carries `archive` ({name, size, sha256}) once publish-packs.py has put the pack's archive on the
`theme-packs` release of banozz0/pilot (speed spec T36, Q720): Pilot asks for that one file, which GitHub counts, and
for the pack's files at once, and keeps whichever way has them all first (Q942); an older Pilot takes the archive
first, or skips the key and reads the files one by one. Both fall back on the files when the archive fails its checks. Only the name uploaded comes from index.json itself; the archive is built from the pack every
run, and named while its name still carries the pack's digest, so an index never names an asset not uploaded, and one
whose bytes moved is stale to check.py.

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


def theme_entry(folder, uploaded=None):
    """One theme pack's index entry, read from its manifest: what a catalogue card shows before anything is downloaded;
    its archive while `uploaded` (archive names by id) holds this version's."""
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
    if (uploaded or {}).get(entry["id"]) == archive_name(entry):
        entry["archive"] = archive_entry(folder, entry)
    return entry


RELEASE = "theme-packs"


def archive_name(entry):
    """The release asset a theme entry's archive is uploaded as: its id and digest, so each version of a pack is a file
    of its own (GitHub resets an asset's download count when it is replaced)."""
    return "%s-%s.tar" % (entry["id"], entry["digest"][:12])


def archive_order(entry):
    """The pack's files in its archive's order: the manifest, then the pictures an Apply plan shows first (the first wide
    wallpaper, the first tall one, the card), the other wallpapers, then the rest, each in index order, so a reader can
    apply at the first pictures while the rest still come (speed spec T34)."""
    paths = [f["path"] for f in entry["files"]]
    walls = [p for p in paths if p.startswith("wallpapers/")]
    first = ["manifest.json"] + [p for p in walls if "-tall" not in p][:1] + [p for p in walls if "-tall" in p][:1]
    order = []
    for path in first + [entry.get("preview")] + walls + paths:
        if path in paths and path not in order:
            order.append(path)
    return order


def tar_header(path, size):
    """One POSIX (ustar) header: a regular file, mode 0644, owner and group 0, dated 0, no names."""
    name = path.encode("utf-8")
    if len(name) > 100:
        raise ValueError("%s: longer than a tar header's 100 bytes" % path)
    header = bytearray(512)
    for offset, value in ((0, name), (100, b"0000644\0"), (108, b"0000000\0"), (116, b"0000000\0"),
                          (124, b"%011o\0" % size), (136, b"00000000000\0"), (148, b" " * 8), (156, b"0"),
                          (257, b"ustar\0"), (263, b"00")):
        header[offset:offset + len(value)] = value
    header[148:156] = b"%06o\0 " % sum(header)
    return bytes(header)


def pack_archive(folder, entry):
    """A theme pack's archive: an uncompressed tar, its members in archive_order, the same bytes every run
    (Pilot's PackArchive reads exactly this). Its pictures are HEIC, compressed already."""
    out = bytearray()
    for path in archive_order(entry):
        data = (folder / path).read_bytes()
        out += tar_header(path, len(data)) + data + bytes(-len(data) % 512)
    return bytes(out + bytes(1024))


def archive_entry(folder, entry):
    """The archive a theme entry names once it is uploaded, built now."""
    data = pack_archive(folder, entry)
    return {"name": archive_name(entry), "size": len(data), "sha256": hashlib.sha256(data).hexdigest()}


def uploaded_archives():
    """The archive name each theme's entry in index.json carries now, by theme id: publish-packs.py names one once it
    is on the release."""
    try:
        themes = json.loads(INDEX.read_text(encoding="utf-8"))["themes"]
        return {t["id"]: t["archive"]["name"] for t in themes if isinstance(t.get("archive"), dict)}
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        return {}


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


def build(uploaded=None):
    """The index; a theme's archive named when `uploaded` (archive names by id; index.json's own by default) holds it."""
    uploaded = uploaded_archives() if uploaded is None else uploaded
    return {"schema": SCHEMA, "extensions": [entry(f) for f in folders() if listed(f)],
            "themes": [theme_entry(f, uploaded) for f in folders(THEMES)],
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
