#!/bin/bash
# Baut den CrossOver-Arbeitsbaum (thirdparty/wine-cx) inkrementell und legt daraus eine
# Kandidaten-Runtime neben die Live-Runtime, ohne diese anzufassen:
#
#   scripts/update-candidate-runtime.sh [runtime-kandidat]     (Vorgabe: runtime-next)
#
# Der Kandidat ist ein APFS-Klon von runtime/, in den nur geänderte Dateien kommen.
# Danach dieselben Nachbearbeitungen wie build-wine.sh (GStreamer-Suchpfad, ICU) und das
# alte wine.inf-Datum: Ein neueres Datum ließe jeden Raum beim nächsten Start ein
# Wine-Update (wineboot) ausführen. Umschalten erst nach den Tests:
#   mv runtime runtime.vorher && mv runtime-next runtime
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CANDIDATE="$ROOT/${1:-runtime-next}"
BUILD="$ROOT/thirdparty/wine-cx-build"
export PATH=/opt/homebrew/opt/bison/bin:/opt/homebrew/opt/flex/bin:/opt/homebrew/bin:$PATH

echo "==> Baue $BUILD"
nice -n 10 make -C "$BUILD" -j"$(sysctl -n hw.perflevel0.physicalcpu 2>/dev/null || echo 4)" >"$BUILD/make-candidate.out" 2>&1 ||
    { tail -20 "$BUILD/make-candidate.out"; exit 1; }

echo "==> Kandidat $CANDIDATE (Klon von runtime/)"
rm -rf "$CANDIDATE"
cp -cR "$ROOT/runtime" "$CANDIDATE"
"$ROOT/scripts/install-candidate-wine.sh" "$BUILD" "$CANDIDATE" >"$BUILD/install-candidate.out" 2>&1
bash "$ROOT/scripts/bundle-gstreamer.sh" "$CANDIDATE/wine-build" >/dev/null
for arch in x86_64 i386; do
    [ -f "$ROOT/thirdparty/icu/out/$arch-windows/icu.dll" ] || continue
    mkdir -p "$CANDIDATE/wine-build/lib/icu/$arch-windows"
    cp "$ROOT/thirdparty/icu/out/$arch-windows/"{icu,icuuc,icuin}.dll "$CANDIDATE/wine-build/lib/icu/$arch-windows/"
done
"$ROOT/scripts/write-runtime-wrappers.sh" "$CANDIDATE"
echo "==> Fertig: $CANDIDATE ($("$CANDIDATE/wine-build/bin/wine" --version))"
