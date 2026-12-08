#!/bin/zsh
# Builds and (re)launches Pilot.app, streaming its log. Ctrl+C stops the stream, not the app.
set -euo pipefail
ROOT=${0:a:h:h}
# A release with no update feed, under the dev id dev.banozz.pilot.dev (build-app.sh): its own grants and defaults, and no
# pilot:// links. CONFIG=debug counts the checkout's commits.
PILOT_DEV=1 "$ROOT/Scripts/build-app.sh"
pkill -x Pilot 2>/dev/null && sleep 0.5 || true
open -n "$ROOT/build/Pilot.app"
echo "Pilot launched. Log follows (also: log stream --predicate 'subsystem == \"dev.banozz.pilot\"')."
exec log stream --level info --predicate 'subsystem == "dev.banozz.pilot"' --style compact
