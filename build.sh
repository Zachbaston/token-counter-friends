#!/bin/bash
# Builds Token Counter Friends, installs it to ~/Applications and starts it.
set -euo pipefail
cd "$(dirname "$0")"

APP="$HOME/Applications/Token Counter Friends.app"
BUNDLE_ID="com.local.token-counter-friends"

if [ "$(sw_vers -productVersion | cut -d. -f1)" -lt 14 ]; then
    echo "Token Counter Friends needs macOS 14 or later." >&2
    exit 1
fi
if ! xcrun --find swiftc >/dev/null 2>&1; then
    echo "Apple's command line tools are missing. Run: xcode-select --install" >&2
    echo "When that finishes, run ./build.sh again." >&2
    exit 1
fi

echo "Building. The first time takes a few minutes."
source swift-flags.sh
swiftc "${SWIFT_FLAGS[@]}" -O -parse-as-library Sources/*.swift -o build/TokenFriends

ICONSET=build/AppIcon.iconset
rm -rf "$ICONSET"
mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
    double=$((size * 2))
    sips -z "$size" "$size" Assets/icon.png --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    sips -z "$double" "$double" Assets/icon.png --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o build/AppIcon.icns

# With Open at Login on, launchd runs the app and restarts it if it dies, so stop it through
# launchd too, or it would relaunch the old copy mid-install.
AGENT="$HOME/Library/LaunchAgents/$BUNDLE_ID.plist"
DOMAIN="gui/$(id -u)"
launchctl bootout "$DOMAIN/$BUNDLE_ID" 2>/dev/null || true
pkill -x TokenFriends 2>/dev/null || true

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp build/TokenFriends "$APP/Contents/MacOS/TokenFriends"
cp build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Token Counter Friends</string>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleExecutable</key><string>TokenFriends</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSUIElement</key><true/>
    <key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
    <key>NSAppleEventsUsageDescription</key><string>Clicking a session in the list brings its Terminal tab to the front.</string>
</dict>
</plist>
EOF
codesign --force --sign - "$APP"

# Replacing the bundle leaves its old icon cached until macOS is told to look again.
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP"

if [ -f "$AGENT" ]; then
    launchctl bootstrap "$DOMAIN" "$AGENT"
    echo "Installed and started through launchd: $APP"
else
    open "$APP"
    echo "Installed and started: $APP"
fi
