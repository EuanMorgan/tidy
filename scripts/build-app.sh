#!/bin/zsh
# Builds build/Tidy.app. With --install, also copies it to /Applications.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release
app=build/Tidy.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/Tidy" "$app/Contents/MacOS/Tidy"

iconset=$(mktemp -d)/AppIcon.iconset
swift scripts/make-icon.swift "$iconset"
iconutil -c icns "$iconset" -o "$app/Contents/Resources/AppIcon.icns"

cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Tidy</string>
    <key>CFBundleDisplayName</key><string>Tidy</string>
    <key>CFBundleIdentifier</key><string>dev.tidy.Tidy</string>
    <key>CFBundleExecutable</key><string>Tidy</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleVersion</key><string>$(git rev-list --count HEAD 2>/dev/null || echo 1)</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>LSMinimumSystemVersion</key><string>26.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST

# macOS ties Full Disk Access to the signature. The certificate from scripts/make-signing-cert.sh keeps it the
# same across builds, where an ad-hoc signature changes with each one and loses the access.
identity="Tidy Local Signing"
security find-certificate -c "$identity" >/dev/null 2>&1 || identity=-
codesign --force --sign "$identity" "$app"
echo "Built $app"

if [[ "${1:-}" == "--install" ]]; then
    rm -rf /Applications/Tidy.app
    cp -R "$app" /Applications/Tidy.app
    echo "Installed /Applications/Tidy.app"
    # launchd pins a loaded agent to the binary it first started, so a new build only runs after a reload.
    agent="gui/$(id -u)/dev.tidy.Tidy.login"
    if launchctl print "$agent" >/dev/null 2>&1; then
        launchctl bootout "$agent"
        # bootout returns before the agent is gone, and bootstrap fails while it is still there.
        while launchctl print "$agent" >/dev/null 2>&1; do sleep 0.2; done
        launchctl bootstrap "gui/$(id -u)" ~/Library/LaunchAgents/dev.tidy.Tidy.login.plist
        echo "Restarted the login copy"
    fi
fi
