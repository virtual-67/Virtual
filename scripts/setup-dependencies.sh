#!/bin/bash
# Invoked only for components detected in the selected executable/runtimeconfig.
# Winetricks supplies upstream recipes and checksums; its auto-update and GUI are off.
set -euo pipefail
ROOT="${WINMAC_ROOT:-$HOME/WinMac_Virtual}"
ASSETS="${WINMAC_ASSETS_ROOT:-$ROOT}"
RUNTIME="${WINMAC_RUNTIME:-$ROOT/runtime}"
: "${WINEPREFIX:?Windows room is required}"
export PATH="$RUNTIME/tools/bin:/usr/bin:/bin:/usr/sbin:/sbin"
export WINE="$RUNTIME/bin/virtual" WINE64="$RUNTIME/bin/virtual"
export WINESERVER="$RUNTIME/bin/virtualserver" WINEBOOT="$RUNTIME/bin/virtualboot"
export W_CACHE="$ROOT/thirdparty/managed/winetricks"
export XDG_CONFIG_HOME="$ROOT/config" WINETRICKS_LATEST_VERSION_CHECK=disabled
export WINEDEBUG=-all
mkdir -p "$W_CACHE" "$WINEPREFIX/.virtual/components"

# .NET 3.5 SP1 ist vollständig da (Dateien aus 2.0, 3.0 und 3.5, 32 und 64 Bit).
dotnet35_present() {
    local net="$WINEPREFIX/drive_c/windows/Microsoft.NET"
    [ -f "$net/Framework/v3.5/msbuild.exe.config" ] &&
        [ -f "$net/Framework/v2.0.50727/mscorwks.dll" ] &&
        [ -f "$net/Framework64/v2.0.50727/mscorwks.dll" ]
}

# Winetricks merkt sich ein Rezept nur, wenn es ohne Fehler bis zum Ende läuft.
remember_winetricks_verb() {
    grep -qx "$1" "$WINEPREFIX/winetricks.log" 2>/dev/null || printf '%s\n' "$1" >> "$WINEPREFIX/winetricks.log"
}

current_winver() {
    # Ausgabe in eine Datei, nie in eine Pipe: Wine-Dienste halten Pipes offen.
    # Wine schreibt die Version je nach Konsole auf stdout oder stderr.
    local file
    file="$(mktemp -t virtual-winver)"
    "$WINE" winecfg /v </dev/null >"$file" 2>&1 || true
    tr -d '\r' <"$file" | grep -E '^(win|vista|nt)[0-9a-z]*$' | tail -1 || true
    rm -f "$file"
}

# Viele Rezepte stellen den Raum vorübergehend auf eine ältere Windows-Version (etwa XP)
# und erst ganz am Ende zurück. Bricht eines ab, bliebe der Raum darauf stehen, und
# Steam und viele andere Programme starten dann nicht mehr. Deshalb immer zurückstellen.
run_winetricks() {
    local winver status=0
    winver="$(current_winver)"
    /bin/sh "$RUNTIME/tools/winetricks" --unattended "$1" || status=$?
    if [ -n "$winver" ] && [ "$(current_winver)" != "$winver" ]; then
        echo "    Stelle den Raum wieder auf $winver."
        "$WINE" winecfg /v "$winver" </dev/null >/dev/null 2>&1 || true
        "$WINESERVER" -w
    fi
    return "$status"
}

install_dotnet35sp1() {
    if dotnet35_present; then
        echo "    .NET 3.5 SP1 ist schon installiert."
        remember_winetricks_verb dotnet35sp1
        return 0
    fi
    local status=0
    run_winetricks dotnet35sp1 || status=$?
    # Der Installer räumt seinen eigenen Link mitunter selbst weg; dann scheitert erst
    # der Aufräumschritt des Rezepts, obwohl .NET 3.5 vollständig installiert wurde.
    # Ohne Eintrag in winetricks.log würde jeder weitere Lauf neu installieren und
    # am schon vorhandenen Produkt scheitern (MSI 1627).
    if dotnet35_present; then
        [ "$status" -eq 0 ] || echo "    Das Rezept meldete $status, .NET 3.5 SP1 ist aber vollständig installiert."
        remember_winetricks_verb dotnet35sp1
        return 0
    fi
    return "$((status == 0 ? 1 : status))"
}

for component in "$@"; do
    case "$component" in
        7zip|dotnet35sp1|webview2|vcrun2005|vcrun2008|vcrun2010|vcrun2012|vcrun2013|vcrun2026|mfc42|vb6run) ;;
        d3dcompiler_43|d3dcompiler_47|d3dx9|d3dx10|d3dx10_43|d3dx11_42|d3dx11_43|physx|msxml4|msxml6|openal|xna40) ;;
        dotnet*)
            [[ "$component" =~ ^dotnet(desktop)?(6|7|8|9|10)-(x86|x64)(@[0-9]+\.[0-9]+\.[0-9]+)?$ ]] || exit 1
            ;;
        *) echo "Unbekannte Windows-Komponente: $component" >&2; exit 1 ;;
    esac
    MARKER="$WINEPREFIX/.virtual/components/$component"
    [ ! -f "$MARKER" ] || continue
    echo "==> Richte Windows-Komponente ein: $component"
    case "$component" in
        dotnet35sp1)
            install_dotnet35sp1
            ;;
        webview2)
            /bin/bash "$ASSETS/scripts/setup-webview2.sh"
            ;;
        dotnet*)
            PY="$RUNTIME/sspi/python/bin/python3"
            [ -x "$PY" ] || PY="$RUNTIME/sspi/venv/bin/python"
            "$PY" -I "$ASSETS/scripts/install-dotnet-runtime.py" "$component"
            ;;
        *)
            [ -x "$RUNTIME/tools/winetricks" ] || { echo "Komponenten-Unterstützung fehlt im App-Paket." >&2; exit 1; }
            run_winetricks "$component"
            ;;
    esac
    printf '%s\n' "$component" > "$MARKER.tmp"
    mv "$MARKER.tmp" "$MARKER"
done
