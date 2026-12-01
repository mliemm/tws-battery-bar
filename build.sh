#!/bin/sh
# Builds the release binary and assembles a signed app bundle.
# A stable signing identity keeps the Bluetooth and notification grants
# across rebuilds; ad hoc signatures change every build and reset them.
set -e
cd "$(dirname "$0")"
swift build -c release
APP="build/TWSBatteryBar.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/TWSBatteryBar "$APP/Contents/MacOS/TWSBatteryBar"
cp Resources/Info.plist "$APP/Contents/Info.plist"
IDENTITY="${CODESIGN_IDENTITY:-}"
if [ -z "$IDENTITY" ]; then
    IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Apple Development[^"]*\)"/\1/p' | head -n 1)
fi
if [ -z "$IDENTITY" ]; then
    IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(.*\)"/\1/p' | head -n 1)
fi
if [ -n "$IDENTITY" ]; then
    codesign -f -s "$IDENTITY" "$APP"
    echo "Signed with: $IDENTITY"
else
    codesign -f -s - "$APP"
    echo "Signed ad hoc, permissions reset on every rebuild"
fi
echo "Built $APP"
echo "Run it with: open $APP"
