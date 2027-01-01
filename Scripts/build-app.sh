#!/bin/zsh
# Builds Pilot.app into build/ and signs it. TCC trusts a signed bundle, never a bare binary (ADR 0001).
#   Scripts/build-app.sh            release build, signed by Scripts/sign-id.sh's pick (Developer ID, else "Pilot Release")
#   SIGN_ID="<identity>" Scripts/build-app.sh   another identity; SIGN_ID=- signs ad hoc
#   CONFIG=debug Scripts/build-app.sh
#   SPARKLE_ED_KEY=<generate_keys -p> Scripts/build-app.sh   a release that updates through Sparkle (SH6), naming no checkout
#   SPARKLE_FEED=<appcast url>        another appcast than Info.plist's SUFeedURL, for a test feed
#   PILOT_DEV=1 Scripts/build-app.sh  a release with no key and no updates, for agents' runs and run.sh; only
#                                     CONFIG=debug counts the checkout's commits (Q331)
# The bundle id: dev.banozz.pilot only for a release carrying SPARKLE_ED_KEY, the builds Sven's installed Pilot updates to
# (release.sh, Scripts/dev-feed publish), as its TCC grants, defaults and store hang on that id. Every other build (debug,
# PILOT_DEV without a key: run.sh, a slot's build, a launch probe, release.sh's upgrade probe) is dev.banozz.pilot.dev,
# claims no pilot:// link, service or file type and is never registered with LaunchServices, so no open, reopen or link
# of Sven's Pilot reaches it (incident 2026-12-07).
set -euo pipefail
ROOT=${0:a:h:h}
CONFIG=${CONFIG:-release}
APP="$ROOT/build/Pilot.app"
cd "$ROOT"
# One certificate signs every build, debug and release (SH3, notes §9), so TCC keeps Pilot's grants from build to build:
# Scripts/sign-id.sh's pick, the keychain's Developer ID identity as releases are signed (Q225), else "Pilot Release". No
# name is written here, and nothing falls back once the pick is made: a different signature would drop every grant.
# Checked first, before minutes of building.
ID=$("$ROOT/Scripts/sign-id.sh")
if [[ $ID != - ]] && ! security find-identity -v -p codesigning 2>/dev/null | grep -qF "\"$ID\""; then
  echo "no \"$ID\" code-signing identity in the keychain; set SIGN_ID to yours, or SIGN_ID=- for ad hoc (TCC asks again after every build)" >&2; exit 1
fi
# A release without Sparkle's key has no updates at all, so it needs the key or PILOT_DEV=1. The key is checked
# as PilotUpdates.isKey checks it (Foundation's base64 of 32 bytes), before anything builds.
if [[ -n ${SPARKLE_ED_KEY:-} ]]; then
  if [[ ! $SPARKLE_ED_KEY =~ '^[A-Za-z0-9+/]{43}=$' ]]; then echo "SPARKLE_ED_KEY is not generate_keys -p's public key (base64 of 32 bytes)" >&2; exit 1; fi
elif [[ $CONFIG == release && ${PILOT_DEV:-} != 1 ]]; then
  echo "a release build needs SPARKLE_ED_KEY (Sparkle updates) or PILOT_DEV=1 (a build of Sven's own, with no updates)" >&2; exit 1
fi
if [[ $CONFIG == release && -n ${SPARKLE_ED_KEY:-} ]]; then BUNDLE_ID=dev.banozz.pilot; else BUNDLE_ID=dev.banozz.pilot.dev; fi
# The build number is the commit count plus Packaging/build-number-base.txt (public-repo spec T5): the public history
# restarted the count, and Sparkle offers only a higher build. A base that is no whole number stops the build here.
BUILD_BASE=$(grep -v '^#' "$ROOT/Packaging/build-number-base.txt" 2>/dev/null || true)
[[ $BUILD_BASE == <-> ]] || { echo "error: Packaging/build-number-base.txt holds no whole number" >&2; exit 1; }
# Pilot and the PilotWebApp template. Release optimises for size (story 142): the main program is about a fifth smaller,
# and the launcher's fuzzy rank and the tap's layer decision timed the same as -O within a few nanoseconds a key. Passed
# here, not as Package.swift unsafeFlags: those left __text 3.4 MB bigger (25.3 against 21.9 MB, 2026-10-09). A release's
# programs export no symbols: nothing loads into them or looks one up by name (their dlsym calls are into system
# frameworks), and the export trie was 0.58 MB of the main program (2026-10-23).
BUILD_FLAGS=(${=SWIFTFLAGS:-}); [[ $CONFIG == release ]] && BUILD_FLAGS+=(-Xswiftc -Osize -Xlinker -no_exported_symbols)
# The table of function starts goes too (0.21 MB of the main program): it serves debuggers alone, and a crash log reads by the
# dSYM kept below.
[[ $CONFIG == release ]] && BUILD_FLAGS+=(-Xlinker -no_function_starts)
# Internalized at link: Swift keeps every public symbol of our own libraries alive, and the program is their only reader, so the
# linker may drop what nobody calls.
[[ $CONFIG == release ]] && BUILD_FLAGS+=(-Xswiftc -Xfrontend -Xswiftc -internalize-at-link)
# The terminal drop's libghostty, Sentry off (T11): seconds once built for this Mac, about 5 to 10 minutes the first time.
"$ROOT/Scripts/build-ghosttykit.sh"
# It ships beside the app, never in it (T76): the signed pack Pilot downloads on the first Hyper+T, and the pin Pilot compiles
# in (Sources/Pilot/Terminal/TerminalPackPin.swift). An ad-hoc Pilot has no certificate to check a pack against, so loads none.
PACKCACHE=
if [[ $ID != - ]]; then
  PACKCACHE=$(SIGN_ID=$ID "$ROOT/Scripts/build-terminal-pack.sh" | tee /dev/stderr | sed -n 's/^terminal pack cache: //p')
fi
swift build -c "$CONFIG" $BUILD_FLAGS
# The menu's file index (FileIndex), Cardinal's engine on stable Rust; release always, a debug walk is ten times slower.
cargo build --release --quiet --manifest-path "$ROOT/Helpers/pilot-files/Cargo.toml"
# Pilot's own dictation (story 194), WhisperKit and FluidAudio in a package of its own so Pilot's build never compiles them;
# FluidAudio's resource bundle stays behind, only its text to speech reads it. Release always,
# a debug decode is twice as slow. The Neural Engine keeps its compile of the model for one code signature: the same binary
# signed again kept it (2026-10-16), a changed one compiles again, which SpeechModel.prepareInBackground does a minute
# after launch.
DICTATE=$ROOT/Helpers/pilot-dictate
swift build -c release ${=SWIFTFLAGS:-} -Xswiftc -Osize -Xlinker -no_exported_symbols --package-path "$DICTATE" --product pilot-dictate
DICTATEBIN=$(swift build -c release --package-path "$DICTATE" --show-bin-path)
# Dictation's Pause media (MediaPause): a library /usr/bin/perl loads to pause and play what is playing; macOS 15.4 and
# later tell only Apple's own programs that (Helpers/pilot-media/pilot-media.m).
mkdir -p "$ROOT/.build/pilot-media"
# Its floor is Info.plist's LSMinimumSystemVersion: without the flag clang takes the building Mac's OS.
xcrun clang -fobjc-arc -Os -mmacosx-version-min=26.0 -dynamiclib -framework Foundation "$ROOT/Helpers/pilot-media/pilot-media.m" -o "$ROOT/.build/pilot-media/pilot-media.dylib"
BINDIR=$(swift build -c "$CONFIG" --show-bin-path)
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Helpers"
cp "$BINDIR/Pilot" "$APP/Contents/MacOS/Pilot"
cp "$BINDIR/PilotWebApp" "$APP/Contents/Helpers/PilotWebApp"  # the web-app template, stamped per site
cp "$BINDIR/PilotText" "$APP/Contents/Helpers/pilot-text"  # the clipboard's image text, Vision in a child (HelperText)
# The pilot command (ADR 0013), linked into ~/.local/bin from General. Helpers, not MacOS: on a case-insensitive disk
# Contents/MacOS/pilot is Pilot itself.
cp "$BINDIR/PilotCLI" "$APP/Contents/Helpers/pilot"
cp "$BINDIR/PilotMCP" "$APP/Contents/Helpers/pilot-mcp"  # Codex's one tool in Ask Pilot: one gated pilot call (AIChat.Agent.codexLock)
cp "$BINDIR/PilotSetupTool" "$APP/Contents/Helpers/pilot-setup"  # the whole setup as one file (YourSetup)
cp "$DICTATEBIN/pilot-dictate" "$APP/Contents/Helpers/pilot-dictate"  # Whisper while dictating (PilotDictation), Kokoro for Read aloud (KokoroSpeaker); the models are downloaded
cp "$ROOT/.build/pilot-media/pilot-media.dylib" "$APP/Contents/Helpers/"  # Pause media while dictating
cp "$ROOT/Helpers/pilot-media/pilot-media.pl" "$APP/Contents/Resources/"  # a script in Helpers is unsigned code: codesign refuses the bundle
cp "$ROOT/Packaging/pilot-agent-shell" "$APP/Contents/Helpers/pilot-agent-shell"  # the AI agents' shell gate: one plain pilot call (AIChat.Agent.environment)
# Sparkle 2 (SH6, PilotUpdates): its Autoupdate and Updater.app replace the app. The XPC services are for sandboxed apps
# only, the headers for building. SwiftPM's rpath to its own build folder goes, so the bundle loads the framework beside
# it, never a build's copy.
mkdir -p "$APP/Contents/Frameworks"
# Pilot is arm64 only, so the copy keeps only Sparkle's arm64 slices: about 1 MB of x86_64 never runs (T69).
ditto --arch arm64 "$BINDIR/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
for part in XPCServices Headers PrivateHeaders Modules; do
  rm -rf "$APP/Contents/Frameworks/Sparkle.framework/$part" "$APP/Contents/Frameworks/Sparkle.framework/Versions/B/$part"
done
if otool -l "$APP/Contents/MacOS/Pilot" | grep -qF "path $BINDIR/PackageFrameworks "; then
  install_name_tool -delete_rpath "$BINDIR/PackageFrameworks" "$APP/Contents/MacOS/Pilot"
fi
# A release ships its Swift programs stripped (card agent-bo-95423280): the symbol tables are half the main program and
# nothing reads them at run time. Their debug symbols stay beside the bundle, build/<name>.dSYM made from the very binary
# (same UUID, about 2 s), so a crash log still symbolicates (atos -o build/Pilot.dSYM/Contents/Resources/DWARF/Pilot).
if [[ $CONFIG == release ]]; then
  for name in Pilot PilotWebApp PilotText PilotCLI PilotMCP PilotSetupTool; do rm -rf "$ROOT/build/$name.dSYM"; dsymutil "$BINDIR/$name" -o "$ROOT/build/$name.dSYM"; done
  rm -rf "$ROOT/build/pilot-dictate.dSYM"; dsymutil "$DICTATEBIN/pilot-dictate" -o "$ROOT/build/pilot-dictate.dSYM"
  strip -u -r -T "$APP/Contents/MacOS/Pilot" "$APP/Contents/Helpers/PilotWebApp" "$APP/Contents/Helpers/pilot-text" "$APP/Contents/Helpers/pilot" \
    "$APP/Contents/Helpers/pilot-mcp" "$APP/Contents/Helpers/pilot-setup" "$APP/Contents/Helpers/pilot-dictate"
fi
cp "$ROOT/Helpers/pilot-files/target/release/pilot-files" "$APP/Contents/Helpers/pilot-files"
cp "$ROOT/Helpers/pilot-files/vendor/cardinal/LICENSE" "$APP/Contents/Resources/Cardinal-LICENSE.txt"  # MIT keeps its notice
cp "$ROOT/Helpers/pilot-files/vendor/cardinal/NOTICE" "$APP/Contents/Resources/Cardinal-NOTICE.txt"  # what was vendored and changed
# The file index's crates.io crates, each with its copyright lines and licence texts from the cargo registry (General ›
# About, Acknowledgements); a crate with no text found fails the build.
python3 -I "$ROOT/Scripts/rust-licenses.py" "$ROOT/Helpers/pilot-files/Cargo.toml" >"$APP/Contents/Resources/Rust-crates-LICENSES.txt"
cp "$DICTATE/WhisperKit-LICENSE.txt" "$APP/Contents/Resources/WhisperKit-LICENSE.txt"  # MIT keeps its notice (pilot-dictate)
cp "$DICTATE/FluidAudio-LICENSE.txt" "$APP/Contents/Resources/FluidAudio-LICENSE.txt"  # Apache 2.0 keeps its licence (pilot-dictate, Parakeet)
cp "$ROOT/Packaging/WhisperKit-NOTICES.txt" "$ROOT/Packaging/FluidAudio-NOTICES.txt" "$APP/Contents/Resources/"  # their third-party notices, at the pinned tags
# The models Pilot downloads on a click, never bundled: each one's credit and licence (Parakeet's CC BY 4.0 asks for it).
cp "$ROOT/Packaging/Whisper-LICENSE.txt" "$ROOT/Packaging/Parakeet-LICENSE.txt" "$ROOT/Packaging/Kokoro-LICENSE.txt" \
  "$APP/Contents/Resources/"
cp "$ROOT/Packaging/Info.plist" "$APP/Contents/Info.plist"
# The app icon (SH22, Sven's pick Q342): an Icon Composer document, compiled to Assets.car (the Liquid Glass renditions,
# light, dark, tinted and clear) and AppIcon.icns; Info.plist names both AppIcon.
xcrun actool --compile "$APP/Contents/Resources" --platform macosx --minimum-deployment-target 26.0 --app-icon AppIcon \
  --output-partial-info-plist "$ROOT/.build/AppIcon-partial.plist" --errors --warnings "$ROOT/Packaging/AppIcon.icon" >/dev/null
/usr/libexec/PlistBuddy -c "Add :PilotBuildConfiguration string $CONFIG" "$APP/Contents/Info.plist"  # LeanBudgetTests judges only release
# The build number counts up with every commit on main, from the base (Sparkle compares it); two builds of one commit share it.
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(( $(git -C "$ROOT" rev-list --count HEAD) + BUILD_BASE ))" "$APP/Contents/Info.plist"
# The version people read (About, the DMG's name): Scripts/release.sh sets PILOT_VERSION, other builds keep Info.plist's.
[[ -n ${PILOT_VERSION:-} ]] && /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $PILOT_VERSION" "$APP/Contents/Info.plist"
# General's update state (PilotUpdates): the commit this bundle is built from, then its route. SPARKLE_ED_KEY (checked at
# the top) replaces Info.plist's placeholder key: Sparkle's route. A debug build alone names the checkout its Check for
# updates counts from (Q331; a release has no such route): the main checkout that owns the git dir, never a linked
# worktree, since a build from a scratch worktree in /tmp would record a folder a reboot wipes.
PLIST=(-c "Add :PilotCommit string $(git -C "$ROOT" rev-parse HEAD)")
# A test build (PILOT_DEV) reads the extension and theme catalogue from the branch it is built from while that branch is
# on GitHub, so it lists the branch's own entries (ExtensionCatalogue.branch); main, a detached HEAD, a branch not pushed
# and a release build read main.
if [[ ${PILOT_DEV:-} == 1 ]]; then
  BRANCH=$(git -C "$ROOT" symbolic-ref --short -q HEAD || true)
  if [[ -n $BRANCH && $BRANCH != main ]] && git -C "$ROOT" rev-parse --verify -q "refs/remotes/origin/$BRANCH" >/dev/null; then
    PLIST+=(-c "Add :PilotCatalogueBranch string $BRANCH")
    echo "catalogue: this build reads github.com/banozz0/pilot/tree/$BRANCH/catalogue"
  fi
fi
# A build of Sven's own (PILOT_DEV or debug) takes the agents' seams, PILOT_STORE first (PilotStore); a release refuses them.
[[ ${PILOT_DEV:-} == 1 || $CONFIG == debug ]] && PLIST+=(-c "Add :PilotDevBuild bool true")
[[ -n ${SPARKLE_FEED:-} ]] && PLIST+=(-c "Set :SUFeedURL $SPARKLE_FEED")
[[ -n ${SPARKLE_ED_KEY:-} ]] && PLIST+=(-c "Set :SUPublicEDKey $SPARKLE_ED_KEY")
PLIST+=(-c "Set :CFBundleIdentifier $BUNDLE_ID" -c "Set :CFBundleURLTypes:0:CFBundleURLName $BUNDLE_ID")
[[ $BUNDLE_ID != dev.banozz.pilot ]] && PLIST+=(-c "Delete :CFBundleURLTypes" -c "Delete :NSServices" -c "Delete :CFBundleDocumentTypes")
[[ $CONFIG == debug ]] && PLIST+=(-c "Add :PilotSource string $(dirname "$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir)")")
# The terminal pack goes in build/ beside the bundle, the release asset release.sh hands on. A build of Sven's own (debug or
# PILOT_DEV) fetches it from build-terminal-pack.sh's cache in the repo's git common dir, which outlives this checkout and
# its build folder, since no release page holds it yet; the pin checks those bytes as it checks a download's.
PACK=(${ROOT}/.build/terminal-pack/PilotTerminal-*.zip(N))
if [[ $ID != - && -n ${PACK:-} ]]; then
  cp "$PACK[1]" "$ROOT/build/"
  if [[ $CONFIG == debug || ${PILOT_DEV:-} == 1 ]]; then
    [[ -f $PACKCACHE/${PACK[1]:t} ]] || { echo "error: ${PACK[1]:t} is not in build-terminal-pack.sh's cache ($PACKCACHE)" >&2; exit 1; }
    PLIST+=(-c "Add :PilotTerminalURL string $(python3 -I -c 'import pathlib, sys; print(pathlib.Path(sys.argv[1]).as_uri())' "$PACKCACHE/${PACK[1]:t}")")
  fi
fi
/usr/libexec/PlistBuddy "${PLIST[@]}" "$APP/Contents/Info.plist"
cp "$ROOT/Packaging/drive-catalogue.json" "$APP/Contents/Resources/"  # the drive catalogue (DriveModule.catalogue)
cp "$ROOT/Packaging/setup-items.json" "$APP/Contents/Resources/"  # what of a setup goes along to another Mac (pilot-setup)
cp "$ROOT/Packaging/themes.json" "$APP/Contents/Resources/"  # Omarchy's theme palettes (OmarchyThemes)
cp -R "$ROOT/Packaging/ThemePacks" "$APP/Contents/Resources/ThemePacks"  # immutable local factory packs and asset provenance
cp -R "$ROOT/Packaging/Cursors" "$APP/Contents/Resources/Cursors"  # the cursor sets' grey atlases (lossless WebP) and palettes (CursorSets, P84)
cp "$ROOT/Packaging/Omarchy-LICENSE.txt" "$APP/Contents/Resources/Omarchy-LICENSE.txt"  # MIT keeps its notice
cp "$ROOT/Packaging/Theme-palettes-LICENSES.txt" "$APP/Contents/Resources/Theme-palettes-LICENSES.txt"  # MIT and Apache-2.0 keep their notices (theme packs' palettes)
cp "$ROOT/Packaging/NotificationNanny-LICENSE.txt" "$APP/Contents/Resources/NotificationNanny-LICENSE.txt"  # MIT keeps its notice
cp "$ROOT/Packaging/emoji.json" "$APP/Contents/Resources/"  # gemoji's emoji names and keywords, CLDR's and our own (EmojiSearch)
cp "$ROOT/Packaging/gemoji-LICENSE.txt" "$APP/Contents/Resources/gemoji-LICENSE.txt"  # MIT keeps its notice
cp "$ROOT/Packaging/CLDR-LICENSE.txt" "$APP/Contents/Resources/CLDR-LICENSE.txt"  # Unicode License v3 keeps its notice (emoji.json's words)
cp "$ROOT/Packaging/CodexBar-LICENSE.txt" "$APP/Contents/Resources/CodexBar-LICENSE.txt"  # MIT keeps its notice (ExtensionGaugeIcon's Claude mark)
cp "$ROOT/Packaging/Sparkle-LICENSE.txt" "$APP/Contents/Resources/Sparkle-LICENSE.txt"  # MIT, with bsdiff's and sais-lite's notices (updates)
cp "$ROOT/Packaging/AeroSpace-LICENSE.txt" "$APP/Contents/Resources/AeroSpace-LICENSE.txt"  # MIT keeps its notice (PilotTiler, the lifted engine)
cp "$ROOT/Packaging/Snapzy-LICENSE.txt" "$APP/Contents/Resources/Snapzy-LICENSE.txt"  # BSD-3 keeps its notice (the capture backdrop's blurs and ratio math)
# The terminal drop's Ghostty resources: terminfo for TERM=xterm-ghostty and shell integration, no bundled themes
# (build-ghosttykit.sh). libghostty finds them
# from its executable (Contents/Resources/terminfo/78/xterm-ghostty), so Pilot needs no Ghostty.app.
cp -R "$ROOT/.build/ghosttykit/resources/ghostty" "$ROOT/.build/ghosttykit/resources/terminfo" "$APP/Contents/Resources/"
cp "$ROOT/.build/ghosttykit/Ghostty-LICENSE.txt" "$APP/Contents/Resources/Ghostty-LICENSE.txt"  # MIT keeps its notice (libghostty)
cp "$ROOT/Packaging/Ghostty-THIRD-PARTY.txt" "$APP/Contents/Resources/"  # the libraries and fonts libghostty links, each one's licence
cp -R "$ROOT/Packaging/Fonts" "$APP/Contents/Resources/Fonts"  # the themes' display faces, OFL, each licence beside it (DisplayFaces)
cp -R "$ROOT/Packaging/provider-icons" "$APP/Contents/Resources/provider-icons"  # the AI providers' pictures, 64 px (AIPage.icon, CatalogueIcons)
cp -R "$ROOT/Packaging/webapp-icons" "$APP/Contents/Resources/webapp-icons"  # the recommended web apps' own icons, 128 px (WebAppIdea, Scripts/webapp-icons.swift)
# The folder designs Pilot draws (FolderDesigns, P54): each one's 256 px preview HEIC and 64 px PNG, and plain's 1024 px
# HEIC; every other design's 1024 px art downloads the first time it is applied, checked against FolderArtPins.swift
# (FolderArt), so the pins must match the art in this checkout.
python3 -I "$ROOT/Scripts/folder-art-pins.py" --check
cp -R "$ROOT/Packaging/folder-designs" "$APP/Contents/Resources/folder-designs"
(cd "$APP/Contents/Resources/folder-designs" && python3 -I "$ROOT/Scripts/folder-art-pins.py" --remote | xargs rm)
cp -R "$ROOT/Packaging/ext-template" "$APP/Contents/Resources/ext-template"  # pilot ext new's templates, one folder per mode (ExtensionTemplate)
cp "$ROOT/Packaging/pilot-agent.md" "$APP/Contents/Resources/"  # the AI helper's system prompt (AIChat.Agent, AISettings.agent)
cp -R "$ROOT/Packaging/skills" "$APP/Contents/Resources/skills"  # the AI's skills: the Skills list, pilot guide <topic>, /extension's prompt (AISkills)
cp -R "$ROOT/Packaging/widgets" "$APP/Contents/Resources/widgets"  # the desk widgets' look kit (kit/) and the six desk-* widget folders, each with its own copy of the kit (ADR 0016)
echo -n 'APPL????' > "$APP/Contents/PkgInfo"
# A Developer ID identity signs what notarization accepts (release.sh): the hardened runtime and a secure timestamp on
# every piece, and the entitlements below. The self-signed "Pilot Release" and ad hoc builds keep neither: a certificate
# with no Team ID fails the hardened runtime's library validation on the terminal pack Pilot dlopens (TerminalPack).
# The grants the hardened runtime withholds unless entitled, each traced to the code that needs it (2026-11-14):
#   Pilot.app (Packaging/Pilot.entitlements)
#     automation.apple-events           the System Events calls (sleep, restart, dark mode) run in a child osascript, and
#                                       TCC checks the app responsible for it
#     device.audio-input                Captures' Microphone sound (Recorder) and the microphone ask (PilotDictation, pilot permit);
#                                       the dock visualizer's process tap (DockAudio) is read as an aggregate device's input
#                                       too, and needs no grant of its own: Apple's tap sample asks only for Info.plist's
#                                       NSAudioCaptureUsageDescription (System Audio Recording Only)
#     device.camera                     the recording toolbar's camera bubble and Camera only (CameraStage); Info.plist's
#                                       NSCameraUseContinuityCameraDeviceType lists an iPhone as a camera
#     personal-information.calendars   the clock's events and reminders (ClockCalendar's EventKit; it covers reminders too)
#     personal-information.location    Wi-Fi network names in Setup (CoreWLANSystem's CLLocationManager)
#   pilot-dictate (Packaging/pilot-dictate.entitlements)
#     device.audio-input                it opens the microphone itself (AVAudioEngine's input) while dictating
# None asked for: JIT and unsigned memory (WebKit's JIT runs in its own WebContent processes; no JavaScriptCore in
# process), library validation off (every dlopen is a system framework or the pack, signed by this same team), DYLD
# variables (none read; MallocSpaceEfficient is libmalloc's, which reads it under the hardened runtime too). Sparkle's
# Autoupdate and Updater.app, the Python extensions' /usr/bin/python3 children and the web-app template need nothing: a
# stamped web app is signed again without the runtime (WebAppStamper). Local Network needs no entitlement on macOS, only
# Info.plist's NSLocalNetworkUsageDescription: macOS counts an extension's child as Pilot for it (TN3179; Network's Devices).
SIGN=(--force --sign "$ID")
ENTITLE=() DICTATE_ENTITLE=()
if [[ $ID == "Developer ID Application:"* ]]; then
  SIGN+=(--options runtime --timestamp)
  ENTITLE=(--entitlements "$ROOT/Packaging/Pilot.entitlements")
  DICTATE_ENTITLE=(--entitlements "$ROOT/Packaging/pilot-dictate.entitlements")
fi
codesign $SIGN --identifier dev.banozz.pilot.webapp "$APP/Contents/Helpers/PilotWebApp"
codesign $SIGN --identifier dev.banozz.pilot.files "$APP/Contents/Helpers/pilot-files"
codesign $SIGN --identifier dev.banozz.pilot.text "$APP/Contents/Helpers/pilot-text"
codesign $SIGN $DICTATE_ENTITLE --identifier dev.banozz.pilot.dictate "$APP/Contents/Helpers/pilot-dictate"
codesign $SIGN --identifier dev.banozz.pilot.cli "$APP/Contents/Helpers/pilot"
codesign $SIGN --identifier dev.banozz.pilot.mcp "$APP/Contents/Helpers/pilot-mcp"
codesign $SIGN --identifier dev.banozz.pilot.setup "$APP/Contents/Helpers/pilot-setup"
codesign $SIGN --identifier dev.banozz.pilot.agent-shell "$APP/Contents/Helpers/pilot-agent-shell"
codesign $SIGN --identifier dev.banozz.pilot.media "$APP/Contents/Helpers/pilot-media.dylib"
# Sparkle inside out, in its own documented order: the installer, its progress app, then the framework.
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"
codesign $SIGN "$SPARKLE/Versions/B/Autoupdate"
codesign $SIGN "$SPARKLE/Versions/B/Updater.app"
codesign $SIGN "$SPARKLE"
codesign $SIGN $ENTITLE --identifier "$BUNDLE_ID" "$APP"
codesign --verify --strict --deep "$APP"  # a broken signature fails the build
if [[ $ID != - && $BUNDLE_ID == dev.banozz.pilot ]]; then
  /System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/LaunchServices.framework/Versions/A/Support/lsregister -f "$APP" >/dev/null 2>&1 || true
fi
echo "built $APP (signed: $ID, bundle id $BUNDLE_ID)"
# The lean budgets (SPEC story 142): a release bundle over its size budget fails the build, after it is built.
if [[ $CONFIG == release ]]; then "$ROOT/Scripts/lean-check.py" size --app "$APP"; fi
