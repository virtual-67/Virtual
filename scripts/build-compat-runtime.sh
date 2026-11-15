#!/bin/bash
# Baut alle Mac-Teile der Engine (Wine-Unix-Bibliotheken, wine, wineserver, Werkzeuge,
# libinotify, cabextract) für eine ältere macOS-Mindestversion neu. Ohne das übernimmt clang
# das System des Entwickler-Macs als Minimum, und die Engine startet auf älteren Macs nicht.
#
#   scripts/build-compat-runtime.sh [kandidat]      (Vorgabe: runtime-compat)
#
# Arbeitet auf einem APFS-Klon des Build-Ordners und einem Klon von runtime/; die Windows-Seite
# (PE-DLLs) bleibt unverändert. Umschalten erst nach den Tests:
#   mv runtime runtime.vorher && mv runtime-compat runtime
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TARGET="${VIRTUAL_MACOS_MIN:-13.0}"
CANDIDATE="$ROOT/${1:-runtime-compat}"
BUILD="${VIRTUAL_WINE_BUILD:-$ROOT/build/threadpool-fix/build}"
COMPAT="$BUILD-macos$TARGET"
LOG="$ROOT/logs/build-compat-runtime.log"
export MACOSX_DEPLOYMENT_TARGET="$TARGET"
export PATH=/opt/homebrew/opt/bison/bin:/opt/homebrew/opt/flex/bin:/opt/homebrew/bin:$PATH
JOBS="$(sysctl -n hw.ncpu)"
mkdir -p "$ROOT/logs"
: >"$LOG"

minos() { otool -l "$1" 2>/dev/null | awk '/LC_BUILD_VERSION/{b=1} b&&/minos/{print $2; exit}'; }
newer() { [ "$(printf '%s\n%s\n' "$1" "$TARGET" | sort -V | tail -1)" != "$TARGET" ]; }

echo "==> libinotify für macOS ${TARGET}…"
if [ "$(minos "$ROOT/thirdparty/inotify/install/lib/libinotify.a")" != "$TARGET" ]; then
    rm -rf "$ROOT/thirdparty/inotify/install"
    "$ROOT/scripts/build-libinotify.sh" >>"$LOG" 2>&1
fi

echo "==> Build-Klon ${COMPAT}…"
rm -rf "$COMPAT"
cp -cR "$BUILD" "$COMPAT"
# Alle Mac-Objekte, -Archive und -Programme weg; die Windows-Seite bleibt gebaut.
# Fremde Bibliotheken (FreeType für sfnt2fon u. a.) bleiben liegen.
find "$COMPAT" -type f \( -name '*.o' -o -name '*.a' -o -name '*.so' -o -perm -u+x \) ! -name '*.dylib' -print0 \
    | xargs -0 file | grep 'Mach-O\|ar archive' | cut -d: -f1 | while IFS= read -r f; do
        case "$(file -b "$f")" in
            *ar\ archive*) { otool -l "$f" 2>/dev/null | grep -q LC_BUILD_VERSION && rm -f "$f"; } || true ;;
            *) rm -f "$f" ;;
        esac
    done

# configure lief auf dem Entwickler-Mac und fand Funktionen, die es erst in neueren macOS gibt.
# Als schwache Symbole wären sie auf älteren Macs NULL; Wine hat für sie einen Ersatzweg.
for fn in PIPE2; do
    sed -i '' "s|^#define HAVE_$fn 1$|/* #undef HAVE_$fn  (erst ab neuerem macOS) */|" "$COMPAT/include/config.h"
done

echo "==> Baue (macOS $TARGET, $JOBS Kerne; Protokoll $LOG)…"
nice -n 10 make -C "$COMPAT" -j"$JOBS" >>"$LOG" 2>&1 || { tail -30 "$LOG"; exit 1; }
if grep -E "only available on macOS ([0-9]+)" "$LOG" | grep -vE "only available on macOS (10\.|11\.|12\.|13\.0)" | sort -u | head -20 | grep .; then
    echo "Achtung: APIs neuer als macOS $TARGET (siehe oben) – bitte prüfen." >&2
fi

echo "==> Kandidat $CANDIDATE (Klon von runtime/)…"
rm -rf "$CANDIDATE"
cp -cR "$ROOT/runtime" "$CANDIDATE"
replaced=0
while IFS= read -r -d '' f; do
    m="$(minos "$f")"; [ -n "$m" ] && newer "$m" || continue
    rel="${f#$CANDIDATE/wine-build/}"; name="$(basename "$f")"; src=""
    case "$rel" in
        lib/wine/x86_64-unix/wine) src="$COMPAT/loader/wine" ;;
        lib/wine/x86_64-unix/*.so) src="$(find "$COMPAT/dlls" -maxdepth 2 -name "$name" -type f | head -1)" ;;
        bin/wineserver) src="$COMPAT/server/wineserver" ;;
        bin/wine) src="$COMPAT/tools/wine/wine" ;;
        bin/*) src="$(find "$COMPAT/tools" -maxdepth 2 -name "$name" -type f | head -1)" ;;
    esac
    case "$name" in winemetal.so) continue ;; esac   # DXMT (eigener Build, braucht ohnehin macOS 15)
    [ -n "$src" ] && [ -f "$src" ] || { echo "Kein neu gebautes Gegenstück für $rel" >&2; exit 1; }
    rm -f "$f"; cp "$src" "$f"; codesign -f -s - "$f" >/dev/null 2>&1
    replaced=$((replaced + 1))
done < <(find "$CANDIDATE/wine-build" -type f \( -name '*.so' -o -perm -u+x \) -print0)
echo "    ersetzt: $replaced Dateien"
# Wie scripts/bundle-gstreamer.sh: winegstreamer.so findet das gebündelte GStreamer unter lib/gst.
GSO="$CANDIDATE/wine-build/lib/wine/x86_64-unix/winegstreamer.so"
if [ -f "$GSO" ] && ! otool -l "$GSO" | grep -q "@loader_path/../../gst"; then
    install_name_tool -add_rpath @loader_path/../../gst "$GSO" 2>/dev/null
    codesign -f -s - "$GSO" >/dev/null 2>&1
fi

echo "==> cabextract für macOS ${TARGET}…"
CABVER=1.11 CABSHA=b5546db1155e4c718ff3d4b278573604f30dd64c3c5bfd4657cd089b823a3ac6
CABDIR="$ROOT/thirdparty/cabextract"
mkdir -p "$CABDIR"
if [ "$(shasum -a 256 "$CABDIR/cabextract-$CABVER.tar.gz" 2>/dev/null | awk '{print $1}')" != "$CABSHA" ]; then
    curl -fsSL "https://www.cabextract.org.uk/cabextract-$CABVER.tar.gz" -o "$CABDIR/cabextract-$CABVER.tar.gz"
    [ "$(shasum -a 256 "$CABDIR/cabextract-$CABVER.tar.gz" | awk '{print $1}')" = "$CABSHA" ] || { echo "cabextract-Prüfsumme stimmt nicht." >&2; exit 1; }
fi
for arch in x86_64 arm64; do
    rm -rf "$CABDIR/src-$arch"; mkdir -p "$CABDIR/src-$arch"
    tar -xzf "$CABDIR/cabextract-$CABVER.tar.gz" -C "$CABDIR/src-$arch" --strip-components=1
    ( cd "$CABDIR/src-$arch" && ./configure CC="clang -arch $arch" --host="$arch-apple-darwin" >>"$LOG" 2>&1 && make -j"$JOBS" >>"$LOG" 2>&1 )
done
lipo -create "$CABDIR/src-x86_64/cabextract" "$CABDIR/src-arm64/cabextract" -output "$CANDIDATE/tools/bin/cabextract"
codesign -f -s - "$CANDIDATE/tools/bin/cabextract" >/dev/null 2>&1

echo "==> Prüfe Mindestversionen…"
bad=0
while IFS= read -r -d '' f; do
    m="$(minos "$f")"; [ -n "$m" ] && newer "$m" || continue
    case "$(basename "$f")" in winemetal.so) continue ;; esac
    echo "    noch macOS $m: ${f#$CANDIDATE/}"; bad=1
done < <(find "$CANDIDATE/wine-build" "$CANDIDATE/tools" "$CANDIDATE/sspi" -type f \( -name '*.so' -o -name '*.dylib' -o -perm -u+x \) -print0)
[ "$bad" = 0 ] || exit 1
echo "==> Fertig: $CANDIDATE läuft ab macOS $TARGET (DXMT ab macOS 15)."
