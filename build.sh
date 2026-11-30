#!/bin/sh
# Builds the release binary and assembles an ad hoc signed app bundle.
set -e
cd "$(dirname "$0")"
swift build -c release
APP="build/TWSBatteryBar.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/TWSBatteryBar "$APP/Contents/MacOS/TWSBatteryBar"
cp Resources/Info.plist "$APP/Contents/Info.plist"
codesign -f -s - "$APP"
echo "Built $APP"
echo "Run it with: open $APP"
