#!/bin/sh
# Builds the app, installs it to /Applications and launches it.
set -e
cd "$(dirname "$0")"
./build.sh
DEST="/Applications/TWSBatteryBar.app"
for pid in $(pgrep -f "TWSBatteryBar.app/Contents/MacOS/TWSBatteryBar"); do
    kill "$pid" 2>/dev/null || true
done
sleep 1
rm -rf "$DEST"
ditto build/TWSBatteryBar.app "$DEST"
open "$DEST"
echo "Installed $DEST"
