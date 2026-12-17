#!/bin/sh
# Packs the Windows export into a zip with a RadioProp folder inside.
#   packaging/windows/make-zip.sh <version> <export-dir> <out-dir>
# <export-dir> holds RadioProp.exe and radioprop_native.dll.
set -eu
VERSION=${1:?version}
EXPORT=$(cd "${2:?export dir}" && pwd)
mkdir -p "${3:?out dir}"
OUT=$(cd "$3" && pwd)
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/RadioProp"
cp "$EXPORT/RadioProp.exe" "$EXPORT/radioprop_native.dll" "$WORK/RadioProp/"
sed 's/$/\r/' "$ROOT/LICENSE" > "$WORK/RadioProp/LICENSE.txt"
sed 's/$/\r/' > "$WORK/RadioProp/README.txt" <<'TXT'
RadioProp - terrain-based VHF/UHF radio propagation planner

1. Keep RadioProp.exe and radioprop_native.dll together in this folder.
2. Double-click RadioProp.exe. Nothing needs installing.

The program is not code-signed yet, so Windows may show "Windows protected your
PC" the first time. Click "More info", then "Run anyway".

Your settings are saved in your Windows profile, so you can move this folder.
Results are estimates, not guarantees.
https://github.com/JamesBurnettZ/radioprop
TXT
rm -f "$OUT/RadioProp-$VERSION-windows-x86_64.zip"
(cd "$WORK" && zip -9 -r -q "$OUT/RadioProp-$VERSION-windows-x86_64.zip" RadioProp)
ls -l "$OUT/RadioProp-$VERSION-windows-x86_64.zip"
