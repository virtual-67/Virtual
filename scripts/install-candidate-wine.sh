#!/bin/bash
# Install one completed Wine build into an existing isolated runtime candidate.
set -euo pipefail
BUILD="${1:?Wine build directory required}"
CANDIDATE="${2:?Candidate runtime directory required}"
[ -d "$CANDIDATE/wine-build" ] || { echo "Candidate runtime is missing wine-build." >&2; exit 1; }
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/virtual-wine-install.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
if [ -f "$CANDIDATE/wine-build/share/wine/wine.inf" ]; then
    cp -p "$CANDIDATE/wine-build/share/wine/wine.inf" "$STAGE/previous-wine.inf"
fi
make -C "$BUILD" install DESTDIR="$STAGE"
INSTALLED="$(find "$STAGE" -type d -name wine-build -prune | head -1)"
[ -n "$INSTALLED" ] && [ -x "$INSTALLED/bin/wine" ] || {
    echo "Staged Wine install is missing bin/wine." >&2; exit 1;
}
# Copy every rebuilt artifact, including binaries whose deployment target was
# already supported. Keep the candidate's additional graphics/media libraries.
rsync -a -c "$INSTALLED/" "$CANDIDATE/wine-build/"
INF="$CANDIDATE/wine-build/share/wine/wine.inf"
if [ -f "$STAGE/previous-wine.inf" ] && cmp -s "$STAGE/previous-wine.inf" "$INF"; then
    touch -r "$STAGE/previous-wine.inf" "$INF"
fi
