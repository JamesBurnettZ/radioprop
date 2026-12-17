#!/bin/sh
# Ad-hoc signs RadioProp.app and its native library (no Apple certificate needed).
#   packaging/macos/sign-app.sh <RadioProp.app>
set -eu
APP=${1:?RadioProp.app}
HERE=$(cd "$(dirname "$0")" && pwd)
for lib in "$APP"/Contents/Frameworks/*.dylib; do
	[ -e "$lib" ] && codesign --force --sign - --timestamp=none "$lib"
done
codesign --force --sign - --timestamp=none --entitlements "$HERE/entitlements.plist" "$APP"
codesign --verify --deep --strict --verbose=1 "$APP"
