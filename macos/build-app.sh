#!/bin/bash
# Build "X50 Editor.app" (native, arm64/x86_64 per host) from the SwiftPM package. Needs only the Command Line Tools.
# Output: macos/dist/X50 Editor.app  — ad-hoc signed; on first launch right-click ▸ Open (no Developer ID).
set -euo pipefail
cd "$(dirname "$0")/X50Core"
VERSION="${X50_VERSION:-1.0.0}"
swift build -c release --product X50Editor
BIN="$(swift build -c release --product X50Editor --show-bin-path)"
APP="../dist/X50 Editor.app"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/X50Editor" "$APP/Contents/MacOS/X50Editor"
cp ../icon/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp Sources/X50Core/Resources/spec.json Sources/X50Core/Resources/effects.json "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
 <key>CFBundleName</key><string>X50 Editor</string>
 <key>CFBundleDisplayName</key><string>X50 Editor</string>
 <key>CFBundleIdentifier</key><string>org.x50editor.app</string>
 <key>CFBundleIconFile</key><string>AppIcon</string>
 <key>CFBundleExecutable</key><string>X50Editor</string>
 <key>CFBundlePackageType</key><string>APPL</string>
 <key>CFBundleShortVersionString</key><string>$VERSION</string>
 <key>CFBundleVersion</key><string>$VERSION</string>
 <key>LSMinimumSystemVersion</key><string>13.0</string>
 <key>NSHighResolutionCapable</key><true/>
 <key>NSPrincipalClass</key><string>NSApplication</string>
 <key>NSHumanReadableCopyright</key><string>MIT licensed. Not affiliated with Korg Inc.</string>
</dict></plist>
PLIST
codesign --force --deep --sign - "$APP" 2>&1 | tail -1 || true
echo "Built: $(cd "$(dirname "$APP")" && pwd)/$(basename "$APP")"
