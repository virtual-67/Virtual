#!/bin/bash
# Install the official Microsoft WebView2 bootstrapper in this prefix only.
# Never use global process-name kills: other rooms may be running Edge.
set -euo pipefail
ROOT="${WINMAC_ROOT:?}"
RUNTIME="${WINMAC_RUNTIME:?}"
: "${WINEPREFIX:?}"
CACHE="$ROOT/thirdparty/managed/webview2"
mkdir -p "$CACHE"
INSTALLER="$CACHE/MicrosoftEdgeWebview2Setup.exe"
if [ ! -s "$INSTALLER" ]; then
    PART="$(mktemp "$CACHE/.bootstrapper.XXXXXX")"
    trap 'rm -f "$PART"' EXIT
    /usr/bin/curl --fail --location --proto '=https' --tlsv1.2 --retry 3 --connect-timeout 20 \
        'https://go.microsoft.com/fwlink/p/?LinkId=2124703' --output "$PART"
    mv "$PART" "$INSTALLER"
    trap - EXIT
fi
"$RUNTIME/bin/virtual" "$INSTALLER" /silent /install
FOUND=0
for base in "$WINEPREFIX/drive_c/Program Files (x86)/Microsoft/EdgeWebView/Application" \
            "$WINEPREFIX/drive_c/Program Files/Microsoft/EdgeWebView/Application"; do
    for exe in "$base"/*/msedgewebview2.exe; do
        [ ! -f "$exe" ] || FOUND=1
    done
done
[ "$FOUND" = 1 ] || { echo 'WebView2 wurde nicht vollständig installiert.' >&2; exit 1; }
# Updaters are local Windows services; stopping one never touches another prefix.
"$RUNTIME/bin/virtual" sc stop edgeupdate >/dev/null 2>&1 || true
"$RUNTIME/bin/virtual" sc config edgeupdate start= demand >/dev/null 2>&1 || true
