#!/bin/bash
# Builds "Server Monitor 2027.app" (arm64 + x86_64) into build/.
# --original also takes the images and texts from legacy/Server Monitor.app, for your own use only: they belong to Apple.
set -euo pipefail
cd "$(dirname "$0")/.."
LEGACY="legacy/Server Monitor.app/Contents"
APP="build/Server Monitor 2027.app"
ORIGINAL=""
if [ "${1:-}" = "--original" ]; then
  ORIGINAL=1
  [ -d "$LEGACY" ] || { echo "Original application not found: $LEGACY" >&2; exit 1; }
fi

for arch in arm64 x86_64; do
  swift build -c release --product ServerMonitor --triple "$arch-apple-macosx11.0" --scratch-path ".build/$arch"
done
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Resources/Mock"
lipo -create -output "$APP/Contents/MacOS/Server Monitor 2027" \
  "$(swift build -c release --triple arm64-apple-macosx11.0 --scratch-path .build/arm64 --show-bin-path)/ServerMonitor" \
  "$(swift build -c release --triple x86_64-apple-macosx11.0 --scratch-path .build/x86_64 --show-bin-path)/ServerMonitor"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
if [ -n "$ORIGINAL" ]; then
  mkdir "$APP/Contents/Resources/Original"
  cp "$LEGACY"/Resources/*.png "$LEGACY/Resources/English.lproj/Localizable.strings" "$LEGACY/Resources/English.lproj/Responses.strings" \
     "$LEGACY/Frameworks/PlatformHardwareManagementApp.framework/Versions/A/Resources/English.lproj/PlatformHardwareManagement-IPMI.plist" \
     "$APP/Contents/Resources/Original/"
fi
cp Tests/LOMKitTests/Fixtures/{sdr.bin,poll.out,poll.err,sel.csv} "$APP/Contents/Resources/Mock/"
bash scripts/build_lomsetup.sh
cp -R "build/Configure Lights-Out Management.app" "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Server Monitor 2027</string>
<key>CFBundleIdentifier</key><string>local.servermonitor2027</string>
<key>CFBundleName</key><string>Server Monitor 2027</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>${VERSION:-0.11}</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleIconFile</key><string>AppIcon.icns</string>
<key>LSMinimumSystemVersion</key><string>11.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>NSLocalNetworkUsageDescription</key><string>Server Monitor asks the LOMs of your servers for their state and finds new ones.</string>
<key>NSBonjourServices</key><array><string>_xservelom._udp</string></array>
</dict></plist>
P
codesign --force --sign - "$APP"
echo "Built: $APP ($(lipo -archs "$APP/Contents/MacOS/Server Monitor 2027"))"
