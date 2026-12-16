#!/bin/zsh
# Builds build/Hyper Key Test.app (OUT=<folder> for another place) (Tests/KeyTest): a window with its own password field that makes Command, Option and
# Control Hyper through Pilot's own code for the length of the test. It never opens it: opened, it changes this Mac's key
# mapping until it closes. A debug build, as it reaches into Pilot's module.
set -euo pipefail
ROOT=${0:a:h:h}
APP="${OUT:-$ROOT/build}/Hyper Key Test.app"
cd "$ROOT"
ID=$("$ROOT/Scripts/sign-id.sh")
swift build --build-tests -j 4
BIN=$(swift build --show-bin-path)
PILOT=("$BIN"/ExecutableModules/Pilot-*-testable.o(N))
(( ${#PILOT} == 1 )) || { echo "error: ${#PILOT} copies of Pilot's objects in $BIN/ExecutableModules; empty it and run this again" >&2; exit 1; }
PILOT_KEY_TEST=${PILOT[1]} swift build --product HyperKeyTest -j 4
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Frameworks"
cp "$BIN/HyperKeyTest" "$APP/Contents/MacOS/Hyper Key Test"
ditto "$BIN/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"  # Pilot's module links it
cat >"$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>dev.banozz.pilot.keytest</string>
  <key>CFBundleName</key><string>Hyper Key Test</string>
  <key>CFBundleExecutable</key><string>Hyper Key Test</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign --force --sign "$ID" "$APP/Contents/Frameworks/Sparkle.framework"
codesign --force --sign "$ID" "$APP"
codesign --verify --strict "$APP"
echo "built: $APP (not opened)"
