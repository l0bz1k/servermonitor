#!/bin/bash
# Builds "Configure Lights-Out Management.app" (Intel from OS X 10.9, Apple silicon from macOS 11) into build/.
# LOM_TEST=1 also builds build/lomsetup-test, which sends the same requests to a LOM on the network.
set -euo pipefail
cd "$(dirname "$0")/.."
APP="build/Configure Lights-Out Management.app"
FLAGS=(-arch x86_64 -arch arm64 -mmacosx-version-min=10.9 -O2 -fno-objc-arc -U_FORTIFY_SOURCE -D_FORTIFY_SOURCE=0 -Wall -Wextra -Wno-unused-parameter -Wno-deprecated-declarations
  -framework Cocoa -framework IOKit -framework Security)
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
clang "${FLAGS[@]}" LOMSetup/main.m LOMSetup/lom.c -o "$APP/Contents/MacOS/lomsetup" 2>&1 | { grep -v 'ld: warning' || true; }
[ -z "${LOM_TEST:-}" ] || clang "${FLAGS[@]}" -DLOM_TEST_IPMITOOL LOMSetup/main.m LOMSetup/lom.c -o build/lomsetup-test 2>&1 | { grep -v 'ld: warning' || true; }
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>lomsetup</string>
<key>CFBundleIdentifier</key><string>local.servermonitor2027.lomsetup</string>
<key>CFBundleName</key><string>Configure LOM</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleIconFile</key><string>AppIcon.icns</string>
<key>LSMinimumSystemVersion</key><string>10.9</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSRequiresAquaSystemAppearance</key><true/>
<key>NSPrincipalClass</key><string>NSApplication</string>
</dict></plist>
P
codesign --force --sign - "$APP"
echo "Built: $APP ($(lipo -archs "$APP/Contents/MacOS/lomsetup"))"
