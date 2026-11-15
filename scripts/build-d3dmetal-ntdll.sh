#!/bin/bash
# Baut die ntdll.so der Spiele-Engine für Apples D3DMetal: dieselbe Quelle wie die Engine, nur
# ohne Patch 0028 (macOS-TEB/GSBASE). D3DMetal ruft Mach-O- und PE-Code direkt gegenseitig auf
# und braucht dafür CrossOvers TEB-Spiegelung, die 0028 ersetzt.
#
#   scripts/build-d3dmetal-ntdll.sh [quelle] [build-ordner]
#
# Ergebnis: runtime/d3dmetal/ntdll.so und runtime/d3dmetal/pairs-with (SHA-256 der ntdll.so der
# Engine, zu der sie gehört). build-app.sh legt beides in die App; Virtual baut daraus beim Nutzer
# die Spiele-Engine (Klon der Engine + diese Datei). Danach steht der Quellbaum wieder mit 0028 da,
# und es wird geprüft, dass die Engine-ntdll.so daraus unverändert entsteht.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="${1:-$ROOT/build/threadpool-fix/source}"
BUILD="${2:-$ROOT/build/threadpool-fix/build}"
PATCH="$ROOT/patches/crossover/0027-Virtual-0028-ntdll-macos-teb.patch"
ENGINE_SO="${VIRTUAL_ENGINE_NTDLL:-$ROOT/runtime/wine-build/lib/wine/x86_64-unix/ntdll.so}"
OUT="$ROOT/runtime/d3dmetal"
FILES=$(grep '^+++ b/' "$PATCH" | sed 's#^+++ b/##')

code() { otool -X -t "$1" | shasum -a 256 | awk '{print $1}'; }
build() {
    # make vergleicht Zeitstempel; zwei Builds in derselben Sekunde übersehen sonst die Änderung.
    for f in $FILES; do touch "$SRC/$f"; rm -f "$BUILD/${f%.c}.o"; done
    rm -f "$BUILD/dlls/ntdll/ntdll.so"
    make -C "$BUILD" -j"$(sysctl -n hw.ncpu)" dlls/ntdll/ntdll.so >/dev/null
}

[ -f "$ENGINE_SO" ] || { echo "Engine fehlt: $ENGINE_SO" >&2; exit 1; }
git -C "$SRC" apply --check -R "$PATCH" 2>/dev/null || { echo "Patch 0028 ist in $SRC nicht angewandt." >&2; exit 1; }
[ "$(code "$BUILD/dlls/ntdll/ntdll.so")" = "$(code "$ENGINE_SO")" ] || {
    echo "Der Build-Ordner passt nicht zur Engine (andere ntdll.so). Erst die Engine aus $BUILD bauen." >&2; exit 1;
}

restore() { git -C "$SRC" apply --check -R "$PATCH" 2>/dev/null || git -C "$SRC" apply "$PATCH"; }
trap restore EXIT

echo "==> ntdll.so ohne 0028…"
git -C "$SRC" apply -R "$PATCH"
build
STAGE="$(mktemp -d)"
cp "$BUILD/dlls/ntdll/ntdll.so" "$STAGE/ntdll.so"
codesign -f -s - "$STAGE/ntdll.so" >/dev/null 2>&1

echo "==> Quellbaum zurück auf 0028…"
git -C "$SRC" apply "$PATCH"
build
[ "$(code "$BUILD/dlls/ntdll/ntdll.so")" = "$(code "$ENGINE_SO")" ] || {
    echo "Nach dem Zurückspielen entsteht nicht mehr die Engine-ntdll.so – bitte prüfen." >&2; exit 1;
}

mkdir -p "$OUT"
mv "$STAGE/ntdll.so" "$OUT/ntdll.so.new" && mv "$OUT/ntdll.so.new" "$OUT/ntdll.so"
rmdir "$STAGE"
shasum -a 256 "$ENGINE_SO" | awk '{print $1}' > "$OUT/pairs-with"
echo "==> Fertig: $OUT/ntdll.so (gehört zu Engine-ntdll $(cut -c1-12 "$OUT/pairs-with"))"
