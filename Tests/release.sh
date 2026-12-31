#!/bin/bash
# No writes to an actual Screen Savers folder, even if this file is called directly.
set -euo pipefail
cd "$(dirname "$0")/.."
if grep -Eq 'killall|xattr|rm -rf|defaults write|WallpaperAgent' scripts/install.sh; then
    echo 'Unsafe installer operation' >&2
    exit 1
fi
test -x build/TileShift.app/Contents/MacOS/TileShiftHost
plan="$(make -nB all)"
if grep -qi 'MarimbaFix' <<<"$plan"; then
    echo 'Unexpected second plugin in normal build' >&2
    exit 1
fi
work="$(mktemp -d "${TMPDIR:-/tmp}/ts-release.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
mkdir "$work/broken"
for i in {1..8}; do printf 'invalid image' > "$work/broken/$i.jpg"; done
if build/TileShiftHost --benchmark "$work/broken"; then
    echo 'Accepted corrupt input' >&2
    exit 1
fi
if build/TileShiftHost --test "$work/no-such-directory"; then
    echo 'Accepted missing folder' >&2
    exit 1
fi
root="$PWD"
(cd "$work" && "$root/build/TileShift.app/Contents/MacOS/TileShiftHost" --test)
test -f build/TileShift.app/Contents/Resources/TileShift.icns
test "$(find build/TileShift.app/Contents/Resources/Demo -name '*.jpg' | wc -l)" -eq 14
photo="$(find build/TileShift.app/Contents/Resources/Demo -name '*.jpg' | sort | sed -n '1p')"
build/DetailProbe "$photo" "$work/comparison.png"
test -s "$work/comparison.png"
if build/DetailProbe "$photo" "$work/comparison.png" 2>/dev/null; then
    echo "DetailProbe overwrote an existing file" >&2
    exit 1
fi
(cd "$work" && "$root/build/TileShift.app/Contents/MacOS/TileShiftHost" --check-app)
export HOME="$work/fake-home"
dest="$HOME/Library/Screen Savers"
mkdir -p "$dest/TileShift.saver"
touch "$dest/TileShift.saver/marker"
/bin/bash scripts/install.sh
test -f "$dest/TileShift.saver/Contents/Info.plist"
test ! -e "$dest/MarimbaFix.saver"
test -n "$(find "$HOME" -type f -name marker -print)"
/usr/bin/codesign --verify --strict "$dest/TileShift.saver"
test -x "$HOME/Applications/TileShift.app/Contents/MacOS/TileShiftHost"
/usr/bin/codesign --verify --deep --strict "$HOME/Applications/TileShift.app"
echo "Packaging and isolated install passed"
