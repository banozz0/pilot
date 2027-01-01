#!/bin/zsh
# A release a stranger downloads (SH4, notes §9): the signed release build in a DMG, the DMG signed, and its checksum.
#   Scripts/release.sh <version>     e.g. 0.2.0; writes build/Pilot-<version>.dmg, its .sha256, a copy as build/Pilot.dmg, build/updates/appcast.xml
#                                    and the terminal pack, build/PilotTerminal-<sha8>.zip (T76)
# It signs with Scripts/sign-id.sh's pick, as every build does: the keychain's one "Developer ID Application" identity, else
# the self-signed "Pilot Release"; SIGN_ID picks another. With Developer ID it notarizes
# too: the app, zipped, then the DMG, each through notarytool submit --wait with the keychain profile pilot-notary
# (NOTARY_PROFILE overrides it), each stapled, and checked with stapler and spctl as Gatekeeper sees a download (accepted,
# source=Notarized Developer ID). A rejected submission prints notarytool's log. Any other identity skips notarization, so
# spctl rejects that DMG and its first launch goes through Open Anyway (Q318).
# It never publishes, uploads or tags anything: putting the files on a release page is Sven's call.
# Sparkle's public key (SH5, SH6) is Pilot's own, printed by generate_keys on 2026-10-19, kept in Packaging/sparkle-public-key.txt (the
# commit guard reads a key in a script line as a credential, Q545); SPARKLE_ED_KEY overrides it. Of build-app.sh's inputs, PILOT_DEV, SPARKLE_FEED and
# CONFIG are pinned, so an exported one never ships a placeholder key, a test feed or a debug build; the GhosttyKit build's
# (GHOSTTY_TAG, GHOSTTYKIT_WORK, ZIG, GHOSTTY_LIB_DIR) still pass through.
# RELEASE_ANY_BRANCH=1 skips the main-branch check, for testing this script in a detached worktree only.
# RELEASE_SKIP_APPCAST=1 stops before the appcast, for testing notarization without generate_appcast reading Sparkle's
# private key from the login Keychain; such a run is no release.
# The upgrade check (setup-overhaul T42, Sven's Q120) stops a release that would break the settings it updates or that
# Sparkle would refuse. Two halves, either one failing stops it:
#  1. Settings: a dev build of this commit (PILOT_DEV=1, the release's own compile) runs --role=probe-exit with PILOT_STORE
#     on a copy of the last release's store, Tests/Fixtures/upgrade: it opens every store the Engine reads, migrating them,
#     and exits 0 before it starts anything (LaunchRole in Sources/Pilot/PilotApp.swift). A non-zero exit, a run past
#     60 s, an error it logs (but a default bind refused for the store's own), a store file it leaves unreadable, a bind
#     of the store's own it loses, or its sentinel outside the copy stops the release. The fixture's VERSION file must
#     be the public feed's newest version, so the check always starts from the settings users have now. The first
#     fixture is made up, stamped 1.4.5: a copy of Tests/Fixtures/binds-map/binds.json (a v3 bind file) and a few switches.
#  2. The signed app, never launched: codesign --verify --deep --strict, the notarization staple (a Developer ID release),
#     a version and build above the public feed's newest, and the appcast item's EdDSA signature (verify-feed below).
# A finished release saves the probed store's settings files (no token, socket or cache) and its VERSION as the next
# release's fixture; commit it once the release is published, or restore it (git checkout -- Tests/Fixtures/upgrade).
# RELEASE_UPGRADE_FIXTURE=<dir> probes that store instead and saves nothing, for testing the check.
# RELEASE_UPGRADE_SAVE=<new folder> saves the next fixture there instead, also in a RELEASE_SKIP_APPCAST=1 run, and
# never the tracked one: the save's own test.
#   Scripts/release.sh verify-feed <appcast.xml> <archive>   the appcast item for <archive>'s file name, its EdDSA
#                                    signature checked against Packaging/sparkle-public-key.txt (SPARKLE_ED_KEY overrides) as
#                                    Sparkle checks it; it reads a published release's appcast and DMG too.
# A finished release also keeps its debug symbols, which the next release build overwrites, so a crash report of a version
# people run can be read: RELEASE_SYMBOLS/<version>.zip, by default ~/Library/Application Support/pilot-release-symbols, the
# ten newest. They stay on this Mac. Read one: unzip it, then atos -o Pilot.dSYM/Contents/Resources/DWARF/Pilot -l <load address>.
#   Scripts/release.sh keep-symbols <version> [folder [uuid]]   keeps the symbols in <folder> (default build/) of its
#                                    Pilot.app, or of the Pilot with that UUID; run it again if a release warns they were not kept
set -euo pipefail
ROOT=${0:a:h:h}
export SPARKLE_ED_KEY=${SPARKLE_ED_KEY:-$(<"$ROOT/Packaging/sparkle-public-key.txt")}

# The appcast item whose enclosure names <archive>'s file and length, and its signature over the archive's bytes, checked
# with CryptoKit (the Swift toolchain the build needs) against the public key every Pilot trusts.
verify_feed() {
  local feed=$1 archive=$2 sig check verdict
  sig=$(python3 -I -c '
import os, sys, xml.etree.ElementTree as ET
S = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
name, size = os.path.basename(sys.argv[2]), str(os.path.getsize(sys.argv[2]))
hits = [e for e in ET.parse(sys.argv[1]).iter("enclosure") if e.get("url", "").rsplit("/", 1)[-1] == name]
if len(hits) != 1 or hits[0].get("length") != size or not hits[0].get(S + "edSignature"):
    sys.exit("no single signed item for %s (%s bytes) in %s" % (name, size, sys.argv[1]))
print(hits[0].get(S + "edSignature"))' "$feed" "$archive" 2>&1) || { echo "error: the update feed: $sig" >&2; return 1; }
  check=$(mktemp -d "${TMPDIR:-/tmp}/pilot-verify.XXXXXX")
  print -r -- 'import CryptoKit
import Foundation
let a = CommandLine.arguments
guard let key = Data(base64Encoded: a[1]), let sig = Data(base64Encoded: a[2]),
      let pub = try? Curve25519.Signing.PublicKey(rawRepresentation: key),
      let data = try? Data(contentsOf: URL(fileURLWithPath: a[3]), options: .mappedIfSafe) else { print("unreadable"); exit(0) }
print(pub.isValidSignature(sig, for: data) ? "valid" : "invalid")' >"$check/check.swift"
  verdict=$(/usr/bin/swift "$check/check.swift" "$SPARKLE_ED_KEY" "$sig" "$archive" 2>&1) || true
  rm -rf "$check"
  [[ $verdict == valid ]] || { echo "error: ${archive:t}'s EdDSA signature in ${feed:t} does not verify against the key Pilot trusts: $verdict" >&2; return 1; }
  echo "update feed: ${archive:t}'s EdDSA signature verifies against the key Pilot trusts"
}
if [[ ${1:-} == verify-feed ]]; then
  (( $# == 3 )) || { echo "usage: Scripts/release.sh verify-feed <appcast.xml> <archive>" >&2; exit 2; }
  verify_feed "$2" "$3"; exit
fi

# Keeps <folder>'s dSYMs as <version>.zip, once Pilot's is proven to be of the very binary people get (same UUID).
keep_symbols() {
  local version=$1 from=$2 app=${3:-} keep=${RELEASE_SYMBOLS:-$HOME/Library/Application Support/pilot-release-symbols} symbols stage name
  [[ $version =~ '^[0-9]+\.[0-9]+(\.[0-9]+)?$' ]] || { echo "error: '$version' is not a version like 1.9.0" >&2; return 1; }
  [[ -n $app ]] || app=$(dwarfdump --uuid "$from/Pilot.app/Contents/MacOS/Pilot" | awk '{print $2}')
  symbols=$(dwarfdump --uuid "$from/Pilot.dSYM" | awk '{print $2}')
  [[ -n $app && $app == $symbols ]] || { echo "error: $from/Pilot.dSYM ($symbols) is not of Pilot $version ($app)" >&2; return 1; }
  mkdir -p "$keep"
  stage=$(mktemp -d "$keep/.new.XXXXXX")
  {
    mkdir "$stage/$version"
    for name in Pilot PilotWebApp PilotText PilotCLI PilotMCP PilotSetupTool pilot-dictate; do ditto "$from/$name.dSYM" "$stage/$version/$name.dSYM" || return 1; done
    ditto -c -k --keepParent "$stage/$version" "$stage/$version.zip" || return 1
    mv -f "$stage/$version.zip" "$keep/$version.zip" || return 1
  } always { rm -rf "$stage" }
  # Plain files named <version>.zip right in this folder, newest version first; the eleventh and older go.
  local -a kept=("$keep"/<->.<->(|.<->).zip(N.nOn))
  (( $#kept > 10 )) && rm -f -- "${(@)kept[11,-1]}"
  echo "symbols kept: $keep/$version.zip ($(du -h "$keep/$version.zip" | cut -f1)), $(( $#kept > 10 ? 10 : $#kept )) versions there"
}
if [[ ${1:-} == keep-symbols ]]; then
  (( $# >= 2 && $# <= 4 )) || { echo "usage: Scripts/release.sh keep-symbols <version> [folder [uuid]]" >&2; exit 2; }
  keep_symbols "$2" "${3:-$ROOT/build}" "${4:-}"; exit
fi

VERSION=${1:?usage: Scripts/release.sh <version>}
OUT=$ROOT/build
DMG=$OUT/Pilot-$VERSION.dmg
ID=$("$ROOT/Scripts/sign-id.sh")
echo "signing with: $ID"
NOTARY=0; [[ $ID == "Developer ID Application:"* ]] && NOTARY=1
PROFILE=${NOTARY_PROFILE:-pilot-notary}
[[ $VERSION =~ '^[0-9]+\.[0-9]+(\.[0-9]+)?$' ]] || { echo "error: $VERSION is not a version like 0.2.0" >&2; exit 1; }
# Checked before minutes of building. Main and a clean tree: the DMG holds exactly a commit on main, and PilotCommit
# names it. Not shallow: CFBundleVersion is git rev-list --count HEAD plus the base (build-app.sh), and a shallow clone counts from 1 (Moody, SH3).
if [[ ${RELEASE_ANY_BRANCH:-} != 1 && $(git -C "$ROOT" symbolic-ref --quiet --short HEAD) != main ]]; then
  echo "error: not on main; a release is built from main" >&2; exit 1
fi
if [[ -n $(git -C "$ROOT" status --porcelain) ]]; then
  echo "error: the tree has uncommitted changes; a release is built from a commit:" >&2; git -C "$ROOT" status --short >&2; exit 1
fi
if [[ $(git -C "$ROOT" rev-parse --is-shallow-repository) == true ]]; then
  echo "error: shallow clone; its build number would be wrong (git fetch --unshallow)" >&2; exit 1
fi
# The folder designs' full-size art downloads from this very commit on GitHub (FolderArt), so it must be pushed: one file
# answering proves the commit's tree is served.
ART=$(python3 -I "$ROOT/Scripts/folder-art-pins.py" --remote | head -1)
ARTURL=https://raw.githubusercontent.com/banozz0/pilot/$(git -C "$ROOT" rev-parse HEAD)/Packaging/folder-designs/$ART
curl -sfIo /dev/null "$ARTURL" || { echo "error: $ARTURL does not answer; push this commit to GitHub before releasing" >&2; exit 1; }
command -v dmgbuild >/dev/null || { echo "error: dmgbuild is missing; install it with: uv tool install dmgbuild" >&2; exit 1; }
if (( NOTARY )) && ! xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1; then
  echo "error: notarytool cannot use the keychain profile $PROFILE; store it with: xcrun notarytool store-credentials $PROFILE" >&2; exit 1
fi
STAGE=$(mktemp -d "${TMPDIR:-/tmp}/pilot-release.XXXXXX")
MNT=$STAGE/mnt
trap '[[ -d $MNT ]] && hdiutil detach -quiet "$MNT" 2>/dev/null; rm -rf "$STAGE"' EXIT
# Apple's notary service on one file: waits for its verdict, keeps its log, and stops the release on anything but Accepted,
# printing the log. An accepted one still prints the log's issues (warnings that do not reject it).
notarize() {
  local out id state log
  out=$(xcrun notarytool submit "$1" --keychain-profile "$PROFILE" --wait --output-format json 2>&1) || true
  id=$(python3 -I -c 'import json, sys; print(json.loads(sys.argv[1]).get("id", ""))' "$out" 2>/dev/null || true)
  state=$(python3 -I -c 'import json, sys; print(json.loads(sys.argv[1]).get("status", ""))' "$out" 2>/dev/null || true)
  [[ -n $id ]] || { echo "error: notarytool submit of ${1:t} failed: $out" >&2; exit 1; }
  log=$STAGE/notary-$id.json
  xcrun notarytool log "$id" --keychain-profile "$PROFILE" "$log" >/dev/null 2>&1 || true
  echo "notarized ${1:t}: $state (submission $id)"
  if [[ $state != Accepted ]]; then
    echo "error: Apple's notary service did not accept ${1:t}; its log:" >&2; cat "$log" >&2 2>/dev/null || true; exit 1
  fi
  python3 -I -c 'import json, sys; [print("notary issue:", i.get("path"), "-", i.get("message")) for i in json.load(open(sys.argv[1])).get("issues") or []]' "$log" 2>/dev/null || true
}

# The upgrade check's public side, read before minutes of building: the public feed's newest version and build, which this
# release must pass, or Sparkle never offers it.
PUBLIC=$(curl -fsSL --max-time 30 "$(/usr/libexec/PlistBuddy -c "Print :SUFeedURL" "$ROOT/Packaging/Info.plist")" | python3 -I -c '
import sys, xml.etree.ElementTree as ET
S = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
items = [(int(i.findtext(S + "version")), i.findtext(S + "shortVersionString")) for i in ET.parse(sys.stdin).iter("item")]
build, short = max(items)
print(build, short)') || { echo "error: the public feed could not be read; the upgrade check needs its newest version" >&2; exit 1; }
PUBLIC_BUILD=${PUBLIC%% *} PUBLIC_VERSION=${PUBLIC#* }
python3 -I -c 'import sys; a, b = ([int(x) for x in v.split(".")] for v in sys.argv[1:]); sys.exit(a <= b)' "$VERSION" "$PUBLIC_VERSION" \
  || { echo "error: $VERSION is not above the public $PUBLIC_VERSION; Sparkle offers a higher version only" >&2; exit 1; }
echo "upgrade check: public feed's newest is $PUBLIC_VERSION, build $PUBLIC_BUILD"

# The upgrade check's settings half, before the release build: the dev build shares its compile, then build/Pilot.app is
# the release's again. The probe's own environment drops every seam it does not take, so only the copy is its store.
TRACKED=$ROOT/Tests/Fixtures/upgrade FIXTURE=${RELEASE_UPGRADE_FIXTURE:-$ROOT/Tests/Fixtures/upgrade} SAVE=${RELEASE_UPGRADE_SAVE:-}
[[ -z $SAVE || ! -e $SAVE ]] || { echo "error: RELEASE_UPGRADE_SAVE=$SAVE exists; name a new folder" >&2; exit 1; }
[[ -f $FIXTURE/defaults.plist && -d $FIXTURE/support ]] \
  || { echo "error: no upgrade fixture at $FIXTURE (defaults.plist and support/, the last release's store)" >&2; exit 1; }
FIXTURE_VERSION=$(cat "$FIXTURE/VERSION" 2>/dev/null || print -n none)
[[ $FIXTURE_VERSION == $PUBLIC_VERSION ]] || { echo "error: the upgrade fixture at $FIXTURE is v$FIXTURE_VERSION's store, not the public" \
  "$PUBLIC_VERSION's: a release saved it and was not published; restore it with git checkout -- Tests/Fixtures/upgrade" >&2; exit 1; }
env -u SPARKLE_FEED -u SPARKLE_ED_KEY CONFIG=release PILOT_DEV=1 PILOT_VERSION=$VERSION SIGN_ID=$ID "$ROOT/Scripts/build-app.sh"
mkdir "$STAGE/probe" && mv "$OUT/Pilot.app" "$STAGE/probe/Pilot.app"
# A Pilot without the role would launch whole beside the running one, taking the keyboard, Dock and windows: never run it.
grep -qa 'probe-exit' "$STAGE/probe/Pilot.app/Contents/MacOS/Pilot" \
  || { echo "error: this build has no --role=probe-exit; the upgrade probe would launch a whole Pilot, so it is not run" >&2; exit 1; }
STORE=$STAGE/store SENTINEL=release.upgrade.$RANDOM$RANDOM
ditto "$FIXTURE" "$STORE"
SINCE=$(date '+%Y-%m-%d %H:%M:%S')
env -u CFFIXED_USER_HOME -u PILOT_LAUNCH_PROBE -u PILOT_SOCKET -u PILOT_SANDBOX PILOT_STORE=$STORE PILOT_STORE_SENTINEL=$SENTINEL \
  "$STAGE/probe/Pilot.app/Contents/MacOS/Pilot" --role=probe-exit >"$STAGE/probe.log" 2>&1 &
PROBE=$!
for _ in {1..600}; do kill -0 $PROBE 2>/dev/null || break; sleep 0.1; done
if kill -0 $PROBE 2>/dev/null; then
  kill -9 $PROBE; echo "error: the upgrade probe ran past 60 s; probe-exit should open the stores and exit" >&2; exit 1
fi
CODE=0; wait $PROBE || CODE=$?
(( CODE == 0 )) || { echo "error: the upgrade probe exited $CODE on $FIXTURE:" >&2; cat "$STAGE/probe.log" >&2; exit 1; }
# Its log read back whole. One error is the upgrade working: a new default bind on a key the store's own bind holds is
# refused, and theirs stays. A log without the probe's bind load from its store was not read, and stops the release too.
PROBE_LOG=$(/usr/bin/log show --start "$SINCE" --style compact --predicate "subsystem == \"dev.banozz.pilot\" AND processID == $PROBE") || true
PROBE_ERRORS=$(grep -E '^[0-9-]+ [0-9:.]+ +[EF] ' <<<"$PROBE_LOG" | grep -vE '\] binds: [^ ]+ on .+ refused, [^ ]+ holds it$' || true)
[[ -z $PROBE_ERRORS ]] || { echo "error: the upgrade probe logged errors on $FIXTURE's store:" >&2; print -r -- "$PROBE_ERRORS" >&2; exit 1; }
grep -qE '\] binds: [0-9]+ loaded from .*/store/support/binds\.json' <<<"$PROBE_LOG" \
  || { echo "error: the upgrade probe's log has no bind load from its store, so its errors were not read" >&2; exit 1; }
[[ $(/usr/bin/defaults read "$STORE/defaults.plist" "$SENTINEL" 2>/dev/null) == 1 ]] \
  || { echo "error: the upgrade probe's sentinel is not in its store; it did not use PILOT_STORE" >&2; exit 1; }
if /usr/bin/defaults read dev.banozz.pilot "$SENTINEL" >/dev/null 2>&1; then
  echo "error: the upgrade probe wrote its sentinel to the real dev.banozz.pilot defaults" >&2; exit 1
fi
# The settings files: defaults.plist and support's JSON and plists outside Caches. Each must read, they are all the fixture
# save keeps (a token, a socket or a cache never reaches the public repo), and every bind the store set itself (custom)
# must still be on its key: a refused default is fine, a refused own bind is the upgrade losing it.
python3 -I -c '
import json, pathlib, plistlib, sys
store, fixture, out = (pathlib.Path(a) for a in sys.argv[1:4])
files = ["defaults.plist"] + sorted(str(f.relative_to(store)) for f in (store / "support").rglob("*")
                                    if f.suffix in (".json", ".plist") and "Caches" not in f.relative_to(store).parts)
for name in files:
    (plistlib.loads if name.endswith(".plist") else json.loads)((store / name).read_bytes())
binds = lambda d: {(r["action"], json.dumps(r["trigger"], sort_keys=True)) for r in json.loads((d / "support/binds.json").read_bytes())["binds"] if r["custom"]}
if (fixture / "support/binds.json").exists():
    lost = binds(fixture) - binds(store)
    rows = json.loads((store / "support/binds.json").read_bytes())["binds"]
    on = lambda a: next((json.dumps(r["trigger"], sort_keys=True) for r in rows if r["action"] == a and r["trigger"]), "no key")
    holder = lambda t: next((r["action"] for r in rows if json.dumps(r["trigger"], sort_keys=True) == t), "nothing")
    if lost: sys.exit("own binds lost: " + "; ".join("%s was on %s, now on %s; that key runs %s" % (a, t, on(a), holder(t)) for a, t in sorted(lost)))
out.write_text("\n".join(files) + "\n")' "$STORE" "$FIXTURE" "$STAGE/store-files" 2>&1 \
  || { echo "error: the upgrade probe left its store unreadable or lost binds in $STORE" >&2; exit 1; }
echo "upgrade check: settings half passed: probe-exit opened $FIXTURE's (v$FIXTURE_VERSION) store and exited 0, no store errors logged"
# The next fixture: the probed store's settings files (store-files) without the sentinel, and this release's VERSION, made
# whole in the stage before <dest> is replaced.
save_fixture() {
  python3 -I -c '
import pathlib, plistlib, shutil, sys
store, nxt, files, key, version = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]), pathlib.Path(sys.argv[3]), sys.argv[4], sys.argv[5]
for name in files.read_text().splitlines():
    (nxt / name).parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(store / name, nxt / name)
p = nxt / "defaults.plist"
d = plistlib.loads(p.read_bytes()); d.pop(key, None); p.write_bytes(plistlib.dumps(d, fmt=plistlib.FMT_XML))
(nxt / "VERSION").write_text(version + "\n")' "$STORE" "$STAGE/next-fixture" "$STAGE/store-files" "$SENTINEL" "$VERSION"
  [[ $1 == $TRACKED ]] && rm -rf "$TRACKED"
  ditto "$STAGE/next-fixture" "$1"
  echo "upgrade fixture: v$VERSION's store saved to $1: $(cd "$1" && find . -type f | sort | tr '\n' ' ')"
}

env -u PILOT_DEV -u SPARKLE_FEED CONFIG=release PILOT_VERSION=$VERSION SIGN_ID=$ID "$ROOT/Scripts/build-app.sh"
APP=$OUT/Pilot.app
[[ $(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist") == $VERSION ]] \
  || { echo "error: build-app.sh did not set version $VERSION" >&2; exit 1; }
# The signed half: the bundle as built (build-app.sh's codesign --verify --deep --strict, again on the DMG's copy below),
# never launched, and a build number Sparkle offers over the public one.
BUILD=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$APP/Contents/Info.plist")
(( BUILD > PUBLIC_BUILD )) || { echo "error: build $BUILD is not above the public build $PUBLIC_BUILD; Sparkle would not offer it" >&2; exit 1; }

# The terminal pack (T76), checked before the DMG: each Pilot fetches releases/download/v<its version>/<its pin's file>,
# never latest, so every release carries the pack its Pilot pins, an unchanged one copied forward with its hash
# (build-terminal-pack.sh's cache). A pin the build had to rewrite is not in the commit this release names: commit it and
# release again. Only the pin is checked: the lean ratchet may lower a budget in this same build (Scripts/lean-budgets.json).
# A release fetches from its release page alone: the build-folder URL a build of Sven's own carries must be absent.
PIN=$ROOT/Sources/Pilot/Terminal/TerminalPackPin.swift
git -C "$ROOT" diff --quiet HEAD -- "$PIN" || { echo "error: the build wrote a new terminal pack pin; commit $PIN and release again" >&2; exit 1; }
PACK=$OUT/$(sed -nE 's/.*file: "([^"]+)".*/\1/p' "$PIN")
[[ -f $PACK && $(shasum -a 256 "$PACK" | cut -d' ' -f1) == $(sed -nE 's/.* sha256: "([0-9a-f]+)".*/\1/p' "$PIN") ]] \
  || { echo "error: $PACK is missing or does not match the pin Pilot was built with" >&2; exit 1; }
if /usr/libexec/PlistBuddy -c "Print :PilotTerminalURL" "$APP/Contents/Info.plist" >/dev/null 2>&1; then
  echo "error: the bundle names a PilotTerminalURL; a release fetches its terminal from its release page" >&2; exit 1
fi

# Notarized and stapled before it goes in the DMG, which mounts read-only: the ticket then rides inside the app, so a
# copy dragged to Applications opens offline too.
if (( NOTARY )); then
  ditto -c -k --keepParent "$APP" "$STAGE/Pilot.zip"
  notarize "$STAGE/Pilot.zip"
  xcrun stapler staple -q "$APP"
  xcrun stapler validate -q "$APP"
fi

# The DMG: the app and a link to Applications to drag it onto, in the install window drawn in Packaging/dmg (SH24).
# dmgbuild lays that window out without Finder (Scripts/dmg-settings.py) and copies the app with ditto, which keeps the
# extended attributes that hold pilot-agent-shell's signature (a script signs into xattrs, notes §1).
dmgbuild -s "$ROOT/Scripts/dmg-settings.py" -D app="$APP" -D root="$ROOT" Pilot "$DMG" >"$STAGE/dmgbuild.log" 2>&1 \
  || { cat "$STAGE/dmgbuild.log" >&2; exit 1; }
STAMP=(); (( NOTARY )) && STAMP=(--timestamp)
codesign --force --sign "$ID" $STAMP --identifier dev.banozz.pilot.dmg "$DMG"
# The DMG's own submission and staple come before its checksum and the appcast's signature: stapling rewrites its bytes.
if (( NOTARY )); then
  notarize "$DMG"
  xcrun stapler staple -q "$DMG"
  xcrun stapler validate -q "$DMG"
fi

# Checked as a stranger gets it: the image is whole, and the app inside still verifies with every helper's signature.
hdiutil verify -quiet "$DMG"
codesign --verify --strict "$DMG"
mkdir "$MNT"
hdiutil attach -quiet -readonly -nobrowse -noautoopen -mountpoint "$MNT" "$DMG"
codesign --verify --strict --deep "$MNT/Pilot.app"
SHIPPED=$(dwarfdump --uuid "$MNT/Pilot.app/Contents/MacOS/Pilot" | awk '{print $2}')  # whose debug symbols are kept below
STAPLE="no staple: signed with $ID, not a Developer ID (Q318)"
if (( NOTARY )); then
  xcrun stapler validate -q "$MNT/Pilot.app"
  spctl -a -t open --context context:primary-signature -v "$DMG"
  spctl -a -vv "$MNT/Pilot.app"
  STAPLE="staple valid"
fi
echo "upgrade check: signed half passed: codesign --deep --strict, build $BUILD over the public $PUBLIC_BUILD, $STAPLE"
hdiutil detach -quiet "$MNT" && rmdir "$MNT"

# shasum -a 256 -c Pilot-<version>.dmg.sha256, run beside the download, checks it.
(cd "$OUT" && shasum -a 256 "${DMG:t}" >"${DMG:t}.sha256")
echo "released $DMG ($(du -h "$DMG" | cut -f1), signed: $ID, build $BUILD)"
echo "checksum $DMG.sha256"
# The site's Download button asks for releases/latest/download/Pilot.dmg (SH13): attach this copy and its checksum too.
cp "$DMG" "$OUT/Pilot.dmg"
(cd "$OUT" && shasum -a 256 Pilot.dmg >Pilot.dmg.sha256)
echo "unversioned $OUT/Pilot.dmg and Pilot.dmg.sha256"

if [[ ${RELEASE_SKIP_APPCAST:-} == 1 ]]; then
  [[ -n $SAVE ]] && save_fixture "$SAVE"
  echo "RELEASE_SKIP_APPCAST=1: stopped before the appcast; this is a test run, not a release"; exit 0
fi

# The appcast (SH7): generate_appcast signs the DMG with Sparkle's private key from the login Keychain (SH5) and writes
# its item, sparkle:version from CFBundleVersion and sparkle:minimumSystemVersion from LSMinimumSystemVersion (26.0).
# The feed is releases/latest's appcast.xml (Q431), so it lists this release alone: build/updates starts empty each
# time, since an earlier DMG or appcast.xml there would become an item under this tag's URL, and the unversioned
# Pilot.dmg would be a second archive of one build, which generate_appcast refuses.
UPDATES=$OUT/updates
rm -rf "$UPDATES" && mkdir "$UPDATES"
cp "$DMG" "$UPDATES/"
"$ROOT/.build/artifacts/sparkle/Sparkle/bin/generate_appcast" \
  --download-url-prefix "https://github.com/banozz0/pilot/releases/download/v$VERSION/" "$UPDATES"
# A Keychain key that is not SUPublicEDKey's only warns and leaves the item unsigned, which every Pilot refuses: the
# upgrade check reads the item back and verifies its signature over the DMG with the key every Pilot trusts.
verify_feed "$UPDATES/appcast.xml" "$UPDATES/${DMG:t}" || exit 1
echo "appcast $UPDATES/appcast.xml (attach it to the v$VERSION release with the DMG)"

# Both halves passed: this release's probed store is the next one's fixture; a fixture from RELEASE_UPGRADE_FIXTURE is a
# test's, saved only where RELEASE_UPGRADE_SAVE names.
if [[ -n $SAVE ]]; then
  save_fixture "$SAVE"
elif [[ -z ${RELEASE_UPGRADE_FIXTURE:-} ]]; then
  save_fixture "$TRACKED"
  echo "upgrade fixture: commit Tests/Fixtures/upgrade once v$VERSION is published; if it is not, git checkout -- Tests/Fixtures/upgrade"
fi

# Last and never fatal: the release is whole without it, and a failed run could not simply be started again. A child
# process, so that a failure in it stops it there.
if [[ -z ${RELEASE_UPGRADE_FIXTURE:-} ]]; then
  "$ROOT/Scripts/release.sh" keep-symbols "$VERSION" "$OUT" "$SHIPPED" \
    || echo "warning: v$VERSION's debug symbols were not kept; run Scripts/release.sh keep-symbols $VERSION '$OUT' $SHIPPED before the next build" >&2
fi

echo "terminal pack $PACK (attach it to the v$VERSION release with the DMG)"
