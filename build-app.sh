#!/bin/bash
# Baut die native Launcher-App "Virtual.app".
# Benötigt nur die Command Line Tools (swift). Kein Xcode-Projekt nötig.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
APPDIR="$ROOT/app"
NAME="Virtual"
BUNDLE="${WINMAC_APP_BUNDLE:-$ROOT/build/$NAME.app}"
CONTENTS="$BUNDLE/Contents"
# Version aus VERSION (WINMAC_VERSION überschreibt, z. B. zum Testen des Auto-Updaters).
VERSION="${WINMAC_VERSION:-$(cat "$ROOT/VERSION" 2>/dev/null || echo 0.0.0)}"
BUILD_NUMBER="$(git -C "$ROOT" rev-list --count HEAD 2>/dev/null || echo 1)"

echo "==> Kompiliere (release)…"
( cd "$APPDIR" && swift build -c release )
BIN="$APPDIR/.build/release/Virtual"
[ -x "$BIN" ] || { echo "Build fehlgeschlagen: $BIN fehlt"; exit 1; }

echo "==> Baue App-Bundle…"
rm -rf "$BUNDLE"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources"
cp "$BIN" "$CONTENTS/MacOS/Virtual"
# SwiftPM trägt das Mindest-System (13.0) auch als SDK-Version ein. macOS 26+ zeigt solche Apps im
# Kompatibilitätsmodus ohne Liquid Glass – darum die echte SDK-Version eintragen (Mindest-System bleibt 13.0).
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version 2>/dev/null || true)"
if [ -n "$SDK_VERSION" ] && xcrun --find vtool >/dev/null 2>&1; then
    xcrun vtool -set-build-version macos 13.0 "$SDK_VERSION" -replace \
        -output "$CONTENTS/MacOS/Virtual.sdk" "$CONTENTS/MacOS/Virtual" \
        && mv "$CONTENTS/MacOS/Virtual.sdk" "$CONTENTS/MacOS/Virtual"
fi

# Icon, falls vorhanden
if [ -f "$ROOT/app/Resources/AppIcon.icns" ]; then
    cp "$ROOT/app/Resources/AppIcon.icns" "$CONTENTS/Resources/AppIcon.icns"
    ICON_KEY="<key>CFBundleIconFile</key><string>AppIcon</string>"
    # Liquid-Glass-Icon ab macOS 26 aus der Icon-Composer-Datei (braucht actool aus Xcode).
    # Ältere Systeme nehmen weiter AppIcon.icns (aus derselben Datei exportiert).
    ACTOOL_DEV="${DEVELOPER_DIR:-}"
    [ -z "$ACTOOL_DEV" ] && [ -d /Applications/Xcode.app/Contents/Developer ] && ACTOOL_DEV=/Applications/Xcode.app/Contents/Developer
    if [ -d "$ROOT/app/Resources/AppIcon.icon" ] && DEVELOPER_DIR="$ACTOOL_DEV" xcrun --find actool >/dev/null 2>&1; then
        ASSETS_TMP="$(mktemp -d)"
        # absolute Pfade: actool arbeitet über einen Hintergrunddienst mit eigenem Arbeitsordner
        if DEVELOPER_DIR="$ACTOOL_DEV" xcrun actool "$ROOT/app/Resources/AppIcon.icon" --compile "$ASSETS_TMP" \
               --platform macosx --minimum-deployment-target 13.0 --app-icon AppIcon \
               --output-partial-info-plist "$ASSETS_TMP/partial.plist" >/dev/null 2>&1 \
           && [ -f "$ASSETS_TMP/Assets.car" ]; then
            cp "$ASSETS_TMP/Assets.car" "$CONTENTS/Resources/Assets.car"
            ICON_KEY="$ICON_KEY<key>CFBundleIconName</key><string>AppIcon</string>"
        else
            echo "Hinweis: actool fehlgeschlagen, nur AppIcon.icns (ohne Liquid Glass)." >&2
        fi
        rm -rf "$ASSETS_TMP"
    fi
else
    ICON_KEY=""
fi

cat > "$CONTENTS/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>$NAME</string>
    <key>CFBundleDisplayName</key><string>$NAME</string>
    <key>CFBundleIdentifier</key><string>com.oezdek.virtual</string>
    <key>CFBundleDevelopmentRegion</key><string>de</string>
    <key>CFBundleLocalizations</key><array><string>de</string></array>
    <key>CFBundleExecutable</key><string>Virtual</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSHumanReadableCopyright</key><string>© 2026 Daniel Özdek · kostenlos, LGPL-2.1 oder später</string>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSMicrophoneUsageDescription</key><string>Windows-Programme in Virtual (Sprachchat, Videokonferenzen, Aufnahmen) möchten dein Mikrofon benutzen.</string>
    <key>NSCameraUsageDescription</key><string>Windows-Programme in Virtual (Videokonferenzen, Webcam-Apps) möchten deine Kamera benutzen.</string>
    <key>NSDownloadsFolderUsageDescription</key><string>Virtual übernimmt Apples Game Porting Toolkit (D3DMetal für Spiele) aus deinem Downloads-Ordner.</string>
    $ICON_KEY
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key><string>Windows-Programm</string>
            <key>CFBundleTypeRole</key><string>Shell</string>
            <key>LSHandlerRank</key><string>Alternate</string>
            <key>CFBundleTypeExtensions</key>
            <array><string>exe</string><string>msi</string><string>lnk</string></array>
            <key>LSItemContentTypes</key>
            <array>
                <string>com.microsoft.windows-executable</string>
                <string>com.microsoft.msi-installer</string>
            </array>
        </dict>
        <dict>
            <key>CFBundleTypeName</key><string>Windows-Zertifikat</string>
            <key>CFBundleTypeRole</key><string>Viewer</string>
            <key>LSHandlerRank</key><string>Alternate</string>
            <key>CFBundleTypeExtensions</key>
            <array><string>cer</string><string>crt</string><string>der</string><string>pem</string><string>p7b</string><string>p7c</string><string>pfx</string><string>p12</string></array>
        </dict>
        <dict>
            <key>CFBundleTypeName</key><string>Windows-Datei</string>
            <key>CFBundleTypeRole</key><string>Viewer</string>
            <key>LSHandlerRank</key><string>Alternate</string>
            <key>LSItemContentTypes</key><array><string>public.data</string></array>
        </dict>
    </array>
</dict>
</plist>
PLIST

# Windows-Helfer vor dem Signieren ins Bundle aufnehmen.
if command -v x86_64-w64-mingw32-gcc >/dev/null 2>&1; then
    x86_64-w64-mingw32-gcc -municode -O2 -s "$ROOT/app/Helpers/certimport.c" \
        -o "$CONTENTS/Resources/certimport.exe" -lcrypt32
    x86_64-w64-mingw32-gcc -municode -O2 -s "$ROOT/app/Helpers/program-runner.c" \
        -o "$CONTENTS/Resources/program-runner.exe" -lole32 -luuid
elif [ "${WINMAC_BUNDLE_ENGINE:-0}" = 1 ]; then
    echo "Release benötigt mingw-w64 für die Windows-Helfer." >&2
    exit 1
fi

# Spiele-Engine für Apples D3DMetal: ntdll.so ohne Patch 0028 (scripts/build-d3dmetal-ntdll.sh),
# passend zu genau einer Engine-ntdll (pairs-with). Virtual klont daraus beim Nutzer die Spiele-Engine.
if [ -f "$ROOT/runtime/d3dmetal/ntdll.so" ] && [ -f "$ROOT/runtime/d3dmetal/pairs-with" ]; then
    mkdir -p "$CONTENTS/Resources/D3DMetal"
    cp "$ROOT/runtime/d3dmetal/ntdll.so" "$ROOT/runtime/d3dmetal/pairs-with" "$CONTENTS/Resources/D3DMetal/"
elif [ "${WINMAC_REQUIRE_D3DMETAL:-0}" = 1 ]; then
    echo "Release braucht runtime/d3dmetal (scripts/build-d3dmetal-ntdll.sh)." >&2
    exit 1
fi

# Developer builds stay small; every public release includes its tested engine.
if [ "${WINMAC_BUNDLE_ENGINE:-0}" = 1 ]; then
    "$ROOT/scripts/package-engine.sh" "$CONTENTS/Resources/Engine"
fi

# Festes Zertifikat statt ad-hoc, damit macOS Freigaben über Neubauten und Updates behält.
SIGN_IDENTITY="$("$ROOT/scripts/sign-identity.sh")"
# Finder display metadata is not code and is rejected by codesign. Keep security
# attributes (including quarantine) intact; remove only the two disallowed forks.
xattr -dr com.apple.FinderInfo "$BUNDLE" >/dev/null 2>&1 || true
xattr -dr com.apple.ResourceFork "$BUNDLE" >/dev/null 2>&1 || true
if [ "$SIGN_IDENTITY" = "-" ]; then
    echo "   Kein Signier-Zertifikat gefunden: ad-hoc (macOS fragt Freigaben nach jedem Neubau neu ab)"
fi
if ! codesign --force --deep --sign "$SIGN_IDENTITY" "$BUNDLE" >/dev/null 2>&1; then
    if [ "${WINMAC_BUNDLE_ENGINE:-0}" = 1 ]; then echo "Release-Signierung fehlgeschlagen." >&2; exit 1; fi
    echo "   (Signatur übersprungen)"
fi

echo "==> Fertig: $BUNDLE  (Version $VERSION, Build $BUILD_NUMBER)"
echo "   Starten mit:  open \"$BUNDLE\""
