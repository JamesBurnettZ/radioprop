#!/bin/sh
# Downloads the official Godot build named in the workflow's env and checks it
# against the release's SHA512-SUMS.txt.
#   get-godot.sh editor      -> ./godot (Linux editor, used headless)
#   get-godot.sh templates   -> export templates installed for that editor
set -eu
: "${GODOT_URL:?}" "${GODOT_RELEASE:?}"
CACHE="$HOME/.cache/radioprop-godot"
mkdir -p "$CACHE"

fetch() {
	if [ ! -f "$CACHE/$1" ]; then
		curl -fsSL --retry 3 -o "$CACHE/$1.part" "$GODOT_URL/$1"
		mv "$CACHE/$1.part" "$CACHE/$1"
	fi
	curl -fsSL --retry 3 -o "$CACHE/SHA512-SUMS.txt" "$GODOT_URL/SHA512-SUMS.txt"
	(cd "$CACHE" && grep " $1\$" SHA512-SUMS.txt | sha512sum -c -)
}

case "${1:?editor or templates}" in
	editor)
		file="Godot_v${GODOT_RELEASE}_linux.x86_64.zip"
		fetch "$file"
		unzip -o -q "$CACHE/$file" -d "$CACHE"
		cp "$CACHE/Godot_v${GODOT_RELEASE}_linux.x86_64" ./godot
		chmod +x ./godot
		./godot --version ;;
	templates)
		file="Godot_v${GODOT_RELEASE}_export_templates.tpz"
		fetch "$file"
		tmp=$(mktemp -d)
		unzip -q "$CACHE/$file" -d "$tmp"
		version=$(cat "$tmp/templates/version.txt")
		dest="${XDG_DATA_HOME:-$HOME/.local/share}/godot/export_templates/$version"
		mkdir -p "$dest"
		mv "$tmp"/templates/* "$dest/"
		rm -rf "$tmp"
		ls "$dest" ;;
	*) echo "Say editor or templates." >&2; exit 2 ;;
esac
