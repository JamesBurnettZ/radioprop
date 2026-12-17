#!/bin/sh
# Builds the Linux installers from an exported Linux build:
#   - radioprop_<version>_amd64.deb      Debian 13, Ubuntu 26.04, Linux Mint 22.3
#   - radioprop-<version>-1.x86_64.rpm   Fedora 45
#
#   packaging/linux/build-packages.sh <version> <export-dir> <out-dir>
#
# <export-dir> holds RadioProp.x86_64 and libradioprop_native.so from
# `godot --export-release Linux`. Needs dpkg-deb, rpmbuild and objdump.
# The program has its data packed inside it, so nothing may strip it.
set -eu
VERSION=${1:?version}
EXPORT=$(cd "${2:?export dir}" && pwd)
mkdir -p "${3:?out dir}"
OUT=$(cd "$3" && pwd)
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

for f in RadioProp.x86_64 libradioprop_native.so; do
	[ -f "$EXPORT/$f" ] || { echo "Missing $EXPORT/$f" >&2; exit 1; }
done

# --- The installed tree, shared by both packages -----------------------------
TREE="$WORK/tree"
install -Dm755 "$EXPORT/RadioProp.x86_64" "$TREE/opt/radioprop/RadioProp.x86_64"
install -Dm644 "$EXPORT/libradioprop_native.so" "$TREE/opt/radioprop/libradioprop_native.so"
mkdir -p "$TREE/usr/bin"
cat > "$TREE/usr/bin/radioprop" <<'EOF'
#!/bin/sh
exec /opt/radioprop/RadioProp.x86_64 "$@"
EOF
chmod 755 "$TREE/usr/bin/radioprop"
install -Dm644 "$HERE/radioprop.desktop" "$TREE/usr/share/applications/radioprop.desktop"
install -Dm644 "$ROOT/icon.svg" "$TREE/usr/share/icons/hicolor/scalable/apps/radioprop.svg"
for size in 16 32 48 64 128 256 512; do
	dir="$TREE/usr/share/icons/hicolor/${size}x${size}/apps"
	mkdir -p "$dir"
	if command -v magick >/dev/null 2>&1; then
		magick "$ROOT/assets/icons/radioprop-1024.png" -resize "${size}x${size}" "$dir/radioprop.png"
	else
		convert "$ROOT/assets/icons/radioprop-1024.png" -resize "${size}x${size}" "$dir/radioprop.png"
	fi
done
install -Dm644 "$ROOT/LICENSE" "$TREE/usr/share/licenses/radioprop/LICENSE"
install -Dm644 "$ROOT/README.md" "$TREE/usr/share/doc/radioprop/README.md"
install -Dm644 "$ROOT/native/itm/LICENSE.md" "$TREE/usr/share/doc/radioprop/NTIA-ITM-LICENSE.md"

# Lowest glibc the two binaries need, read from their symbol versions.
GLIBC=$(objdump -T "$EXPORT/RadioProp.x86_64" "$EXPORT/libradioprop_native.so" |
	grep -oE 'GLIBC_[0-9]+\.[0-9]+' | sed 's/GLIBC_//' | sort -t. -k1,1n -k2,2n | tail -1)
SIZE_KB=$(du -sk "$TREE" | cut -f1)
SUMMARY="Terrain-based VHF/UHF radio propagation planner"
DESCRIPTION="RadioProp plans GMRS, 2 m and 70 cm radio coverage over real 3D terrain.
Place stations and repeaters, then see who can hear whom: Longley-Rice (ITM)
path loss, Fresnel clearance, foliage loss, link budgets and coverage maps.
Results are estimates, not guarantees."
MAINTAINER="RadioProp project <https://github.com/JamesBurnettZ/radioprop>"
URL="https://github.com/JamesBurnettZ/radioprop"

# --- .deb ---------------------------------------------------------------------
DEB="$WORK/deb"
cp -a "$TREE" "$DEB"
mkdir -p "$DEB/DEBIAN" "$DEB/usr/share/doc/radioprop"
mv "$DEB/usr/share/licenses/radioprop/LICENSE" "$DEB/usr/share/doc/radioprop/copyright.GPL-3"
rm -r "$DEB/usr/share/licenses"
cat > "$DEB/usr/share/doc/radioprop/copyright" <<EOF
Format: https://www.debian.org/doc/packaging-manuals/copyright-format/1.0/
Upstream-Name: RadioProp
Source: $URL

Files: *
Copyright: 2026 RadioProp contributors
License: GPL-3.0-or-later
 See /usr/share/common-licenses/GPL-3 or copyright.GPL-3 in this folder.

Files: ITM
Copyright: none (U.S. Government work, NTIA Institute for Telecommunication Sciences)
License: public-domain
 See NTIA-ITM-LICENSE.md in this folder.

Files: Godot Engine
Copyright: 2014-present Godot Engine contributors; 2007-2014 Juan Linietsky, Ariel Manzur
License: Expat
 See https://godotengine.org/license
EOF
{
	echo "Package: radioprop"
	echo "Version: $VERSION"
	echo "Architecture: amd64"
	echo "Maintainer: $MAINTAINER"
	echo "Installed-Size: $SIZE_KB"
	echo "Depends: libc6 (>= $GLIBC)"
	echo "Recommends: libvulkan1 | libgl1, libgl1, libx11-6, libxcursor1, libxinerama1, libxrandr2, libxi6, libxkbcommon0, libfontconfig1"
	echo "Section: hamradio"
	echo "Priority: optional"
	echo "Homepage: $URL"
	echo "Description: $SUMMARY"
	echo "$DESCRIPTION" | sed 's/^/ /'
} > "$DEB/DEBIAN/control"
chmod -R u+rwX,go+rX,go-w "$DEB"
dpkg-deb --root-owner-group -Zxz --build "$DEB" "$OUT/radioprop_${VERSION}_amd64.deb"

# --- .rpm ---------------------------------------------------------------------
RPMTOP="$WORK/rpm"
mkdir -p "$RPMTOP/SPECS"
cat > "$RPMTOP/SPECS/radioprop.spec" <<EOF
# The program carries its data inside it: no stripping, no debug package.
%global debug_package %{nil}
%global __os_install_post %{nil}
%global __brp_strip %{nil}
%define _build_id_links none

Name:           radioprop
Version:        $VERSION
Release:        1
Summary:        $SUMMARY
License:        GPL-3.0-or-later AND MIT AND LicenseRef-NTIA-public-domain
URL:            $URL
ExclusiveArch:  x86_64
Requires:       glibc >= $GLIBC
Recommends:     vulkan-loader
Recommends:     mesa-libGL
Recommends:     libX11
Recommends:     libXcursor
Recommends:     libXinerama
Recommends:     libXrandr
Recommends:     libXi
Recommends:     libxkbcommon
Recommends:     fontconfig

%description
$DESCRIPTION

%install
cp -a "$TREE"/. %{buildroot}/

%files
%license /usr/share/licenses/radioprop/LICENSE
%doc /usr/share/doc/radioprop/README.md
%doc /usr/share/doc/radioprop/NTIA-ITM-LICENSE.md
/opt/radioprop
/usr/bin/radioprop
/usr/share/applications/radioprop.desktop
/usr/share/icons/hicolor/*/apps/radioprop.*
EOF
rpmbuild -bb --quiet --define "_topdir $RPMTOP" --define "_rpmdir $OUT" \
	--define "_build_name_fmt %%{NAME}-%%{VERSION}-%%{RELEASE}.%%{ARCH}.rpm" \
	"$RPMTOP/SPECS/radioprop.spec"

ls -l "$OUT"
