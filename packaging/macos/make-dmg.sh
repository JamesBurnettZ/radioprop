#!/bin/sh
# Ad-hoc signs RadioProp.app and puts it in a drag-to-install .dmg.
#   packaging/macos/make-dmg.sh <version> <RadioProp.app> <out-dir>
# Runs on macOS (needs codesign and hdiutil).
set -eu
VERSION=${1:?version}
APP=${2:?RadioProp.app}
mkdir -p "${3:?out dir}"
OUT=$(cd "$3" && pwd)
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/RadioProp"
ditto "$APP" "$WORK/RadioProp/RadioProp.app"
"$HERE/sign-app.sh" "$WORK/RadioProp/RadioProp.app"
ln -s /Applications "$WORK/RadioProp/Applications"
cp "$ROOT/LICENSE" "$WORK/RadioProp/LICENSE.txt"
cat > "$WORK/RadioProp/Read me first.txt" <<'TXT'
RadioProp: drag RadioProp.app onto Applications.

The app is not notarized by Apple yet, so the first time you open it macOS may
say it "cannot be opened". Open it once with right-click (or Control-click) >
Open > Open, or in System Settings > Privacy & Security click "Open Anyway".

Results are estimates, not guarantees.
https://github.com/JamesBurnettZ/radioprop
TXT
hdiutil create -volname "RadioProp $VERSION" -srcfolder "$WORK/RadioProp" -fs HFS+ \
	-format UDZO -imagekey zlib-level=9 -ov "$OUT/RadioProp-$VERSION-macos-universal.dmg"
