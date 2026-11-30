#!/bin/bash
# Gibt das Zertifikat aus, mit dem Virtual signiert wird ("-" = ad-hoc).
# macOS merkt sich Freigaben (Ordner, Mikrofon, Kamera …) anhand der Signatur. Ad-hoc hängt
# sie am Datei-Hash: Nach jedem Neubau und Update fragt macOS dann alles neu ab. Mit festem
# Zertifikat bleibt die Regel gleich. WINMAC_SIGN_IDENTITY wählt ein bestimmtes Zertifikat.
if [ -n "${WINMAC_SIGN_IDENTITY:-}" ]; then echo "$WINMAC_SIGN_IDENTITY"; exit 0; fi
identity="$(security find-identity -v -p codesigning 2>/dev/null \
    | awk '/"Developer ID Application:/ { print $2; exit }')"
[ -n "$identity" ] || identity="$(security find-identity -v -p codesigning 2>/dev/null \
    | awk '/"Apple Development:/ { print $2; exit }')"
echo "${identity:--}"
