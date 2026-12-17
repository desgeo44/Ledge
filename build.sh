#!/bin/bash
# Builds Ledge.app from Sources/Ledge, installs it in /Applications and opens it.
#   ./build.sh --dmg   builds it for Apple silicon and Intel and packs it into .build/Ledge.dmg for a
#                      release instead: a disk image with the app and an Applications folder to drag it
#                      onto. Nothing is installed.
# Requires Xcode or the Command Line Tools.
set -e
cd "$(dirname "$0")"
DMG=0; [ "$1" = "--dmg" ] && DMG=1

# Close any running copy first, otherwise "open" would just reuse the old one.
[ $DMG = 0 ] && { pkill -x Ledge 2>/dev/null || true; }

# Built in a hidden folder, so Spotlight only finds the installed copy.
APP=".build/Ledge.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

# Swift 6 language mode (strict concurrency checks). The target matches LSMinimumSystemVersion below.
# A release is built for both kinds of Mac and joined into one universal binary.
if [ $DMG = 1 ]; then
    for ARCH in arm64 x86_64; do
        swiftc -O -swift-version 6 -target "$ARCH-apple-macos13.0" \
            Sources/Ledge/*.swift -o ".build/Ledge-$ARCH"
    done
    lipo -create .build/Ledge-arm64 .build/Ledge-x86_64 -output "$APP/Contents/MacOS/Ledge"
    rm .build/Ledge-arm64 .build/Ledge-x86_64
else
    swiftc -O -swift-version 6 -target "$(uname -m)-apple-macos13.0" \
        Sources/Ledge/*.swift -o "$APP/Contents/MacOS/Ledge"
fi

# The app icons are drawn by Icon/make-icon.swift; each is only redrawn when its .icns is missing.
if [ ! -f Icon/AppIcon.icns ]; then swift Icon/make-icon.swift; fi
if [ ! -f Icon/AppIcon-Dark.icns ]; then APPEARANCE=dark swift Icon/make-icon.swift; fi
cp Icon/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# The dark-mode icon. The app shows it by itself (About Ledge > App icon).
cp Icon/AppIcon-Dark.icns "$APP/Contents/Resources/AppIcon-Dark.icns"

cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Ledge</string>
    <key>CFBundleDisplayName</key><string>Ledge</string>
    <key>CFBundleIdentifier</key><string>app.ledge.Ledge</string>
    <key>CFBundleExecutable</key><string>Ledge</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.music</string>
    <key>LSUIElement</key><true/>
    <key>NSAppleEventsUsageDescription</key>
    <string>Ledge reads the current track and controls playback in Spotify.</string>
    <key>NSAudioCaptureUsageDescription</key>
    <string>Ledge listens to Spotify's audio so the equalizer bars follow the music.</string>
</dict>
</plist>
EOF

# Signing. A throwaway ("ad-hoc") signature changes with every build, so macOS would treat each
# build as a new app and ask for its permissions again. Instead the app is signed with a local,
# self-made certificate that stays the same. It lives in its own keychain in .signing/ (not your
# login keychain) and is created on the first build.
KEYCHAIN="$PWD/.signing/Ledge.keychain-db"
KEYCHAIN_PASS="ledge-local-signing"
IDENTITY="Ledge Local Signing"
if [ ! -f "$KEYCHAIN" ]; then
    echo "Creating the local signing certificate (one time)…"
    mkdir -p .signing
    TMP="$(mktemp -d)"
    openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj "/CN=$IDENTITY" \
        -addext "keyUsage=critical,digitalSignature" -addext "extendedKeyUsage=critical,codeSigning" \
        -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
    openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -name "$IDENTITY" \
        -out "$TMP/identity.p12" -passout pass:ledge 2>/dev/null
    security create-keychain -p "$KEYCHAIN_PASS" "$KEYCHAIN"
    security set-keychain-settings "$KEYCHAIN"   # don't auto-lock
    security import "$TMP/identity.p12" -k "$KEYCHAIN" -P ledge -T /usr/bin/codesign >/dev/null
    security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KEYCHAIN_PASS" "$KEYCHAIN" >/dev/null
    rm -rf "$TMP"
fi
security unlock-keychain -p "$KEYCHAIN_PASS" "$KEYCHAIN"
if codesign --force --sign "$IDENTITY" --keychain "$KEYCHAIN" "$APP" 2>/dev/null; then
    echo "Signed with the local certificate"
else
    echo "Local certificate didn't work; using a throwaway signature (permissions may be asked again)"
    codesign --force --sign - "$APP"
fi

echo "Built $APP"

# A release: the disk image. It opens as a small window, like the About window: the app on the left,
# Applications on the right, a chevron between them and "Drag Ledge onto Applications" under them,
# on the About window's light colours (Finder can't switch a disk image's background with the system's
# appearance, and draws the icons' names in black, so it's always light). Finder lays the window out (the first run asks to let this Terminal control Finder). It isn't notarized (that
# needs a paid Apple Developer account), so macOS asks people to allow it in Privacy & Security the
# first time; the website's install guide walks through that.
if [ $DMG = 1 ]; then
    WORK="$(mktemp -d)"
    swift Icon/make-dmg-background.swift "$WORK" >/dev/null
    rm -f .build/Ledge.dmg "$WORK/rw.dmg"
    hdiutil detach /Volumes/Ledge -quiet 2>/dev/null || true
    hdiutil create -size 40m -fs HFS+ -volname Ledge -type UDIF "$WORK/rw.dmg" >/dev/null
    hdiutil attach "$WORK/rw.dmg" -noautoopen >/dev/null
    VOL=/Volumes/Ledge
    cp -R "$APP" "$VOL/"
    ln -s /Applications "$VOL/Applications"
    mkdir "$VOL/.background"
    tiffutil -cathidpicheck "$WORK/dmg-background.png" "$WORK/dmg-background@2x.png" \
        -out "$VOL/.background/background.tiff" 2>/dev/null
    # The disk shows the app icon in the window's title and on the desktop.
    cp Icon/AppIcon.icns "$VOL/.VolumeIcon.icns"
    SetFile -a C "$VOL"
    # 560 × 320 points inside; Finder's bounds include the title bar.
    osascript <<'APPLESCRIPT'
tell application "Finder"
    tell disk "Ledge"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set bounds of container window to {200, 120, 760, 468}
        set opts to icon view options of container window
        set arrangement of opts to not arranged
        set icon size of opts to 112
        set text size of opts to 13
        set background picture of opts to file ".background:background.tiff"
        set position of item "Ledge.app" of container window to {150, 136}
        set position of item "Applications" of container window to {410, 136}
        update without registering applications
        delay 1
        close
    end tell
end tell
APPLESCRIPT
    sync
    rm -rf "$VOL/.fseventsd"
    hdiutil detach "$VOL" -quiet
    hdiutil convert "$WORK/rw.dmg" -format UDZO -imagekey zlib-level=9 -o .build/Ledge.dmg >/dev/null
    rm -rf "$WORK"
    echo "Made .build/Ledge.dmg"
    exit 0
fi


# Install into /Applications (where the launcher looks) and open it from there. An existing install is
# updated in place rather than deleted and replaced: the launcher drops an app whose bundle is deleted
# and can take a long time to notice the new one. The build folder is removed afterwards, so there's
# only ever one Ledge.app. The custom-icon file the app writes into its bundle is kept.
INSTALLED="/Applications/Ledge.app"
if [ -d "$INSTALLED" ]; then
    rsync -a --delete --exclude $'/Icon\r' "$APP/" "$INSTALLED/"
    rm -rf "$APP"
    touch "$INSTALLED"
else
    mv "$APP" "$INSTALLED"
fi
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$INSTALLED" 2>/dev/null || true
echo "Installed $INSTALLED"
open "$INSTALLED"
