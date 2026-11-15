#!/bin/bash
# Richtet die Windows-Umgebung (Prefix) beim Erststart ein.
# Wird von der Launcher-App (PrefixSetup) aufgerufen, kann aber auch direkt laufen.
#
#   scripts/init-prefix.sh [windows-version]      z. B. win10 (Vorgabe)
#
# Exitcode 0 nur, wenn der Prefix angelegt ist und die Registry-Werte nachgelesen
# stimmen. Ein gescheiterter (optionaler) .NET-Installer wird gemeldet, ist aber kein Fehler.
set -uo pipefail

ROOT="${WINMAC_ROOT:-$HOME/WinMac_Virtual}"
ASSETS="${WINMAC_ASSETS_ROOT:-$ROOT}"
RUNTIME="${WINMAC_RUNTIME:-$ROOT/runtime}"
export WINEPREFIX="${WINEPREFIX:-$ROOT/prefix}"
VERSION="${1:-win10}"
BIN="$RUNTIME/bin"

[ -x "$BIN/virtual" ] || { echo "Keine Runtime unter $BIN – zuerst Runtime bauen."; exit 1; }

# One common system profile, including for existing rooms. The internal pass is
# used only while building/migrating that profile and cannot select capabilities.
if [ "${VIRTUAL_BASE_INTERNAL:-0}" != 1 ]; then
    PY="$RUNTIME/sspi/python/bin/python3"
    [ -x "$PY" ] || PY="$RUNTIME/sspi/venv/bin/python"
    [ -x "$PY" ] || { echo "Python-Unterstützung fehlt in der Windows-Engine." >&2; exit 1; }
    exec "$PY" -I "$ASSETS/scripts/prepare-room.py"
fi

fail() { echo "==> FEHLER: $*"; exit 1; }

# Wine-Ausgabe eingerückt zeigen – über eine Datei, nicht über eine Pipe: Von Wine
# gestartete Dienste (services.exe, winedevice.exe) erben die Pipe und halten sie offen,
# solange der Prefix benutzt wird; sed würde bis dahin auf EOF warten.
run_logged() {
    local log status
    log="$(mktemp "${TMPDIR:-/tmp}/winmac-init.XXXXXX")" || return 1
    "$@" >"$log" 2>&1
    status=$?
    sed 's/^/    /' "$log"
    rm -f "$log"
    return "$status"
}

# Wartet begrenzt auf das Ende des Wineservers dieses Prefixes. Läuft im selben
# Prefix noch ein anderes Windows-Programm, endet der Server nicht von selbst –
# dann nicht ewig blockieren (und das Programm auch nicht beenden).
BUSY=0
wait_server() { # $1 Sekunden
    [ "$BUSY" = 0 ] || return 0
    command -v perl >/dev/null 2>&1 || return 0
    perl -e 'alarm shift; exec @ARGV; die "exec: $!\n"' "$1" "$BIN/virtualserver" -w 2>/dev/null
    [ $? = 142 ] || return 0   # 142 = SIGALRM, also Zeitlimit erreicht
    BUSY=1
    echo "    Hinweis: Im Prefix läuft noch ein anderes Windows-Programm – warte nicht weiter."
    echo "    Die Einstellungen gelten trotzdem; Wine speichert sie, sobald es beendet ist."
}

echo "==> Prefix: $WINEPREFIX"
echo "==> Windows-Version: $VERSION"

echo "==> Lege Windows-Umgebung an (virtualboot)…"
run_logged "$BIN/virtualboot" -i || fail "virtualboot ist gescheitert (Exitcode $?)."
[ -d "$WINEPREFIX/drive_c/windows/system32" ] || fail "Prefix unvollständig: drive_c/windows/system32 fehlt."

# wineboot arbeitet nach dem Rückkehren teils noch im Hintergrund weiter.
wait_server 30

# Wine Gecko (eingebauter Internet Explorer/mshtml: Hilfe-Fenster, Installer, Launcher und
# WebBrowser-Steuerelemente). Neue Räume bekommen ihn von wineboot; bestehende hier.
GECKO_DIR="$RUNTIME/wine-build/share/wine/gecko"
for pair in "x86_64:system32" "x86:syswow64"; do
    arch="${pair%%:*}" sys="$WINEPREFIX/drive_c/windows/${pair#*:}"
    msi="$(ls "$GECKO_DIR"/wine-gecko-*-"$arch".msi 2>/dev/null | tail -1)"
    [ -n "$msi" ] && [ -d "$sys" ] || continue
    version="$(basename "$msi" | sed -E 's/^wine-gecko-(.*)-'"$arch"'\.msi$/\1/')"
    [ -d "$sys/gecko/$version" ] && continue
    echo "==> Installiere Wine Gecko $version ($arch)…"
    # msiexec braucht einen Windows-Pfad; Z: ist die Mac-Wurzel (ohne winepath, keine Pipe zu Wine).
    run_logged "$BIN/virtual" msiexec /i "Z:${msi//\//\\}" /qn || echo "    Hinweis: Wine Gecko ($arch) ließ sich nicht installieren."
done
wait_server 30

# Module, die eine neuere Runtime mitbringt (winegstreamer für Video), legt Wine nur
# beim Anlegen eines Raums nach system32. In bestehende Räume nur die fehlenden
# übernehmen – vorhandene Dateien (auch native wie .NET) bleiben unberührt –
# und neu übernommene Module registrieren (COM-Klassen wie Medien-Decoder).
WINE_LIB="$RUNTIME/wine-build/lib/wine"
ADDED64=() ADDED32=()
for pair in "x86_64-windows:system32" "i386-windows:syswow64"; do
    arch="${pair%%:*}" sys="$WINEPREFIX/drive_c/windows/${pair#*:}"
    [ -d "$WINE_LIB/$arch" ] && [ -d "$sys" ] || continue
    # Nur Module, die Virtual nach dem ersten Release ergänzt hat; andere legt Wine
    # bewusst woanders ab (z. B. mscorwks, wbem, speech).
    for name in winegstreamer.dll; do
        dll="$WINE_LIB/$arch/$name"
        [ -f "$dll" ] && [ ! -e "$sys/$name" ] || continue
        cp "$dll" "$sys/$name" || continue
        if [ "$arch" = x86_64-windows ]; then ADDED64+=("$name"); else ADDED32+=("$name"); fi
    done
done
if [ "${#ADDED64[@]}" -gt 0 ] || [ "${#ADDED32[@]}" -gt 0 ]; then
    echo "==> Neue Wine-Module übernommen: ${ADDED64[*]:-} ${ADDED32[*]:-}"
    for name in "${ADDED64[@]:-}"; do
        [ -n "$name" ] && "$BIN/virtual" regsvr32 /s "$name" >/dev/null 2>&1
    done
    for name in "${ADDED32[@]:-}"; do
        [ -n "$name" ] && "$BIN/virtual" 'C:\windows\syswow64\regsvr32.exe' /s "$name" >/dev/null 2>&1
    done
    wait_server 30
fi

# Windows-System-ICU (icu.dll + Weiterleitungen icuuc/icuin, scripts/build-icu.sh), wie
# sie Windows 10 seit 1903 hat. Ersetzt nur fehlende Dateien und Wine-Platzhalter (ältere
# Wine-Versionen legten ein icu.dll ohne Daten an); echte DLLs eines Raums bleiben.
is_wine_placeholder() { [ "$(dd if="$1" bs=1 skip=64 count=16 2>/dev/null)" = "Wine builtin DLL" ]; }
ICU_LIB="$RUNTIME/wine-build/lib/icu"
for pair in "x86_64-windows:system32" "i386-windows:syswow64"; do
    arch="${pair%%:*}" sys="$WINEPREFIX/drive_c/windows/${pair#*:}"
    [ -d "$ICU_LIB/$arch" ] && [ -d "$sys" ] || continue
    for name in icu.dll icuuc.dll icuin.dll; do
        [ -f "$ICU_LIB/$arch/$name" ] || continue
        [ ! -e "$sys/$name" ] || is_wine_placeholder "$sys/$name" || continue
        rm -f "$sys/$name"
        cp -c "$ICU_LIB/$arch/$name" "$sys/$name" 2>/dev/null || cp "$ICU_LIB/$arch/$name" "$sys/$name"
    done
done

# Windows-Desktop wie bei CrossOver: eigener Ordner im Raum, der Mac-Schreibtisch nur als
# „My Mac Desktop“ darin. Ältere Räume zeigen direkt auf ~/Desktop – dort landeten sonst
# die .lnk-Verknüpfungen jedes Installers. Vorhandene Dateien bleiben, wo sie sind.
for desktop in "$WINEPREFIX"/drive_c/users/*/Desktop; do
    [ -L "$desktop" ] || continue
    target="$(readlink "$desktop")"
    case "$target" in "$WINEPREFIX"/*) continue ;; esac
    rm "$desktop" && mkdir "$desktop" && ln -s "$target" "$desktop/My Mac Desktop"
    echo "==> Desktop eigenständig: ${desktop#"$WINEPREFIX"/}"
done
# winemenubuilder legt Linux-.desktop-Dateien auf den Mac-Schreibtisch; Virtual findet
# Programme selbst über die Verknüpfungen im Raum.
"$BIN/virtual" reg add 'HKCU\Software\Wine\DllOverrides' /v winemenubuilder.exe /t REG_SZ /d "" /f >/dev/null 2>&1 ||
    echo "    winemenubuilder konnte nicht abgeschaltet werden."
# Infobereich-Zustand wie unter Windows (leere Liste). Ältere Squirrel-Installer
# (Discord, Slack …) lesen IconStreams ohne Null-Prüfung und brechen sonst ab.
TRAY='HKCU\Software\Classes\Local Settings\Software\Microsoft\Windows\CurrentVersion\TrayNotify'
# Exitcode 1 heißt hier nur „fehlt noch“.
if ! WINMAC_EXPECT_NONZERO=1 "$BIN/virtual" reg query "$TRAY" /v IconStreams >/dev/null 2>&1; then
    "$BIN/virtual" reg add "$TRAY" /v IconStreams /t REG_BINARY /d 1400000007000000010001000000000014000000 /f >/dev/null 2>&1 ||
        echo "    TrayNotify konnte nicht angelegt werden."
fi

echo "==> Setze Version und Fingerprint-Registry (Windows 10 Pro / Build 19045)…"
EXPECTED=()   # "Schlüssel|name Typ Wert", so wie reg query es (normalisiert) ausgibt
set_reg() { # $1 Schlüssel, $2 Name, $3 Wert, $4 Typ
    local type="${4:-REG_SZ}" shown="$3"
    [ "$type" = REG_DWORD ] && shown="$(printf '0x%x' "$3")"
    "$BIN/virtual" reg add "$1" /v "$2" /t "$type" /d "$3" /f >/dev/null 2>&1 ||
        echo "    $2 konnte nicht gesetzt werden."
    # Namen sind case-insensitiv: Wine hat z. B. schon „EditionId“ und behält diese Schreibweise.
    EXPECTED+=("$1|$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]') $type $shown")
}

set_reg 'HKCU\Software\Wine' Version "$VERSION"
NTKEY='HKLM\Software\Microsoft\Windows NT\CurrentVersion'
set_reg "$NTKEY" CurrentVersion "10.0"
set_reg "$NTKEY" CurrentBuild "19045"
set_reg "$NTKEY" CurrentBuildNumber "19045"
set_reg "$NTKEY" ProductName "Windows 10 Pro"
set_reg "$NTKEY" DisplayVersion "22H2"
set_reg "$NTKEY" EditionID "Professional"
set_reg "$NTKEY" ReleaseId "2009"
set_reg "$NTKEY" CurrentMajorVersionNumber "10" REG_DWORD
set_reg "$NTKEY" CurrentMinorVersionNumber "0" REG_DWORD

# Nachlesen: Ein Exitcode 0 von reg add allein beweist nicht, dass der Wert steht.
echo "==> Prüfe Registry…"
missing=0
for key in 'HKCU\Software\Wine' "$NTKEY"; do
    query_log="$(mktemp "${TMPDIR:-/tmp}/winmac-reg.XXXXXX")" || fail "Temporäres Registry-Protokoll fehlt."
    "$BIN/virtual" reg query "$key" >"$query_log" 2>/dev/null || { rm -f "$query_log"; fail "Registry nicht lesbar: $key"; }
    values="$(tr -d '\r' <"$query_log" | awk '{ $1 = tolower($1); print }')"
    rm -f "$query_log"
    for entry in "${EXPECTED[@]}"; do
        [ "${entry%%|*}" = "$key" ] || continue
        grep -Fqx -- "${entry#*|}" <<<"$values" && continue
        echo "    fehlt oder falsch: $key → ${entry#*|}"
        missing=$((missing + 1))
    done
done
[ "$missing" = 0 ] || fail "$missing Registry-Werte stimmen nicht."

# Ein frischer Wine-Prefix kann den Windows-Cursor-Schlüssel ganz auslassen.
# Leere Cursorpfade wählen die tatsächlich eingebauten Systemcursor. Vorhandene
# Benutzerschemata bleiben erhalten; keine anwendungsspezifische Prüfung wird geändert.
cursor_query="$(mktemp "${TMPDIR:-/tmp}/virtual-cursor-query.XXXXXX")" || fail "Cursor-Konfiguration nicht lesbar."
if ! "$BIN/virtual" reg query 'HKCU\Control Panel' >"$cursor_query" 2>&1; then
    rm -f "$cursor_query"
    fail "Windows-Systemeinstellungen sind nicht lesbar."
fi
if ! tr -d '\r' <"$cursor_query" | grep -Fxiq 'HKEY_CURRENT_USER\Control Panel\Cursors'; then
    cursor_reg="$(mktemp "${TMPDIR:-/tmp}/virtual-cursors.XXXXXX")" || fail "Cursor-Konfiguration nicht anlegbar."
    cat >"$cursor_reg" <<'REG'
REGEDIT4

[HKEY_CURRENT_USER\Control Panel\Cursors]
@="Windows Default"
"Scheme Source"=dword:00000000
"AppStarting"=""
"Arrow"=""
"Crosshair"=""
"Hand"=""
"Help"=""
"IBeam"=""
"No"=""
"NWPen"=""
"Person"=""
"Pin"=""
"SizeAll"=""
"SizeNESW"=""
"SizeNS"=""
"SizeNWSE"=""
"SizeWE"=""
"UpArrow"=""
"Wait"=""
REG
    "$BIN/virtual" regedit /s "$cursor_reg" >"$cursor_reg.log" 2>&1
    cursor_status=$?
    rm -f "$cursor_reg" "$cursor_reg.log"
    [ "$cursor_status" = 0 ] || fail "Windows-Standardcursor konnten nicht eingerichtet werden."
elif "$BIN/virtual" reg query 'HKCU\Control Panel\Cursors' /ve 2>/dev/null \
        | grep -Eq 'REG_SZ[[:space:]]+\(value not set\)|REG_SZ[[:space:]]*$'; then
    # Schlüssel vorhanden, aber ohne Standardwert (ältere Prefixe). Echtes Windows
    # hat dort immer einen. Nur den Standardwert setzen; eigene Cursorpfade bleiben.
    "$BIN/virtual" reg add 'HKCU\Control Panel\Cursors' /ve /d "Windows Default" /f >/dev/null 2>&1 \
        || fail "Windows-Standardcursor konnten nicht eingerichtet werden."
fi

rm -f "$cursor_query"

# WinForms (InputLanguage.LayoutName) öffnet "Keyboard Layouts\<Sprache>" ohne Prüfung:
# fehlt der Schlüssel, stürzt jeder .NET-Framework-Client beim Start ab (z. B. SEB 3.10).
# Welche Sprache gefragt wird, hängt von Mac-Layout und Region ab – deshalb alle
# Standard-Layouts. Vorhandene Namen bleiben. Ein Export und ein Import statt zweier
# Wine-Aufrufe pro Layout; Dateien statt Pipes (Wine-Dienste halten Pipes offen).
layouts_export="$(mktemp -t virtual-kbd-export)"
layouts_import="$(mktemp -t virtual-kbd-import)"
WINMAC_EXPECT_NONZERO=1 "$BIN/virtual" reg export 'HKLM\SYSTEM\CurrentControlSet\Control\Keyboard Layouts' \
    "Z:${layouts_export//\//\\}" /y >/dev/null 2>&1 || true
named_layouts="$( { iconv -f UTF-16 -t UTF-8 "$layouts_export" 2>/dev/null || cat "$layouts_export"; } | tr -d '\r' | awk '
    /^\[/ { key = tolower($0); sub(/.*\\/, "", key); sub(/\]$/, "", key); next }
    /^"Layout Text"=/ && key != "" { print key }')"
{
    printf 'Windows Registry Editor Version 5.00\r\n\r\n'
    while IFS='|' read -r klid name; do
        [ -n "$klid" ] || continue
        case $'\n'"$named_layouts"$'\n' in *$'\n'"$klid"$'\n'*) continue ;; esac
        printf '[HKEY_LOCAL_MACHINE\\SYSTEM\\CurrentControlSet\\Control\\Keyboard Layouts\\%s]\r\n"Layout Text"="%s"\r\n\r\n' "$klid" "$name"
    done <<'LAYOUTS'
00000401|Arabic (Saudi Arabia)
00000402|Bulgarian (Bulgaria)
00000404|Chinese, Traditional (Taiwan)
00000405|Czech (Czechia)
00000406|Danish (Denmark)
00000407|German (Germany)
00000408|Greek (Greece)
00000409|English (United States)
0000040a|Spanish (Spain, Traditional Sort)
0000040b|Finnish (Finland)
0000040c|French (France)
0000040d|Hebrew (Israel)
0000040e|Hungarian (Hungary)
0000040f|Icelandic (Iceland)
00000410|Italian (Italy)
00000411|Japanese (Japan)
00000412|Korean (South Korea)
00000413|Dutch (Netherlands)
00000414|Norwegian Bokmål (Norway)
00000415|Polish (Poland)
00000416|Portuguese (Brazil)
00000418|Romanian (Romania)
00000419|Russian (Russia)
0000041a|Croatian (Croatia)
0000041b|Slovak (Slovakia)
0000041c|Albanian (Albania)
0000041d|Swedish (Sweden)
0000041e|Thai (Thailand)
0000041f|Turkish (Türkiye)
00000420|Urdu (Pakistan)
00000422|Ukrainian (Ukraine)
00000423|Belarusian (Belarus)
00000424|Slovenian (Slovenia)
00000425|Estonian (Estonia)
00000426|Latvian (Latvia)
00000427|Lithuanian (Lithuania)
00000428|Tajik (Cyrillic, Tajikistan)
00000429|Persian (Iran)
0000042a|Vietnamese (Vietnam)
0000042b|Armenian (Armenia)
0000042c|Azerbaijani (Latin, Azerbaijan)
0000042e|Upper Sorbian (Germany)
0000042f|Macedonian (North Macedonia)
00000432|Tswana (South Africa)
00000437|Georgian (Georgia)
00000438|Faroese (Faroe Islands)
00000439|Hindi (India)
0000043a|Maltese (Malta)
0000043b|North Sámi (Norway)
0000043f|Kazakh (Kazakhstan)
00000440|Kyrgyz (Kyrgyzstan)
00000442|Turkmen (Turkmenistan)
00000444|Tatar (Russia)
00000445|Bangla (India)
00000446|Punjabi (India)
00000447|Gujarati (India)
00000448|Odia (India)
00000449|Tamil (India)
0000044a|Telugu (India)
0000044b|Kannada (India)
0000044c|Malayalam (India)
0000044d|Assamese (India)
0000044e|Marathi (India)
00000450|Mongolian (Mongolia)
00000451|Tibetan (China mainland)
00000452|Welsh (United Kingdom)
00000453|Khmer (Cambodia)
00000454|Lao (Laos)
0000045a|Assyrian (Syria)
0000045b|Sinhala (Sri Lanka)
0000045c|Cherokee (Cherokee, United States)
00000461|Nepali (Nepal)
00000463|Pashto (Afghanistan)
00000465|Dhivehi (Maldives)
00000468|Hausa (Latin, Nigeria)
0000046a|Yoruba (Nigeria)
0000046c|Northern Sotho (South Africa)
0000046d|Bashkir (Russia)
0000046e|Luxembourgish (Luxembourg)
0000046f|Kalaallisut (Greenland)
00000470|Igbo (Nigeria)
00000474|Guarani (Paraguay)
00000475|Hawaiian (United States)
00000480|Uyghur (China mainland)
00000481|Māori (New Zealand)
00000485|Sakha (Russia)
00000488|Wolof (Senegal)
00000492|Kurdish, Sorani (Arabic, Iraq)
00000804|Chinese (China mainland)
00000807|German (Switzerland)
00000809|English (United Kingdom)
0000080a|Spanish (Mexico)
0000080c|French (Belgium)
00000813|Dutch (Belgium)
00000816|Portuguese (Portugal)
0000081a|Serbian (Latin, Serbia)
0000082c|Azerbaijani (Cyrillic, Azerbaijan)
0000083b|North Sámi (Sweden)
00000843|Uzbek (Cyrillic, Uzbekistan)
00000850|Mongolian (Mongolian, China mainland)
0000085d|Inuktitut (Latin, Canada)
0000085f|Central Atlas Tamazight (Latin, Algeria)
00000c04|Chinese, Traditional (Hong Kong)
00000c0c|French (Canada)
00000c1a|Serbian (Cyrillic, Serbia)
00001004|Chinese, Simplified (Singapore)
00001009|English (Canada)
0000100c|French (Switzerland)
0000105f|Central Atlas Tamazight (Tifinagh, Morocco)
00001404|Chinese, Traditional (Macao)
00001809|English (Ireland)
0000201a|Bosnian (Cyrillic, Bosnia & Herzegovina)
00004009|English (India)
LAYOUTS
} | iconv -f UTF-8 -t UTF-16LE > "$layouts_import.body"
{ printf '\xff\xfe'; cat "$layouts_import.body"; } > "$layouts_import"
"$BIN/virtual" regedit /s "Z:${layouts_import//\//\\}" >/dev/null 2>&1
layouts_status=$?
rm -f "$layouts_export" "$layouts_import" "$layouts_import.body"
[ "$layouts_status" = 0 ] || fail "Tastaturlayouts konnten nicht eingerichtet werden."
"$BIN/virtual" reg query 'HKLM\SYSTEM\CurrentControlSet\Control\Keyboard Layouts\00000409' /v 'Layout Text' >/dev/null 2>&1 \
    || fail "Tastaturlayouts sind nicht lesbar."

# .NET: nur anbieten, wenn eine Datei bereitliegt (kein Zwang, kein Download hier).
DOTNET="${WINMAC_DOTNET:-$HOME/Downloads/dotnet-desktop.exe}"
DOTNET_FAILED=0
# Do not guess or run an unrelated installer found in the user's Downloads.
if [ -n "${WINMAC_DOTNET:-}" ] && [ -f "$DOTNET" ]; then
    echo "==> Installiere .NET Desktop Runtime ($DOTNET)…"
    run_logged "$BIN/virtual" "$DOTNET" /install /quiet /norestart
    status=$?
    if [ "$status" != 0 ]; then
        DOTNET_FAILED=1
        echo "    Hinweis: Der .NET-Installer meldete Exitcode $status – .NET fehlt eventuell."
    fi
else
    echo "==> Wine Mono ist die Standard-.NET-Laufzeit; vorhandenes Microsoft .NET bleibt erhalten."
fi

# DirectX 10/11 über DXVK (DXMT pro Raum mit setup-graphics.sh --dxmt). Ohne das scheitert in einem
# neuen Raum schon D3D11CreateDevice (z. B. Epic Games Launcher stürzt sofort ab).
# Nur aus den bereits geladenen Paketen, kein Download hier; schlägt es fehl, bleibt
# der Raum bei WineD3D.
if { [ -s "$ASSETS/thirdparty/graphics/dxmt.tar.gz" ] || [ -s "$ASSETS/thirdparty/graphics/dxvk.tar.gz" ]; } && [ -f "$ASSETS/setup-graphics.sh" ]; then
    echo "==> Richte DirectX 10/11 ein…"
    run_logged /bin/bash "$ASSETS/setup-graphics.sh" "--${VIRTUAL_COMMON_GRAPHICS_BACKEND:-dxvk}" || fail "Grafikunterstützung konnte nicht eingerichtet werden."
else
    echo "==> Grafikpakete nicht geladen – übersprungen."
    echo "    (Einmal ./setup-graphics.sh ausführen, dann bekommen neue Räume DXMT/DXVK.)"
fi

# Registry auf die Platte schreiben lassen (endet der Server, speichert er sie).
wait_server 30
if [ "$DOTNET_FAILED" = 1 ]; then
    echo "==> Einrichtung abgeschlossen (ohne .NET)."
else
    echo "==> Einrichtung abgeschlossen."
fi
