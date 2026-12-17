#!/bin/sh
# Builds RadioProp's native library (GDExtension). See docs/BUILDING.md.
#
#   GCPP=/path/to/godot-cpp native/build.sh windows bin/radioprop_native.dll
#   GCPP=/path/to/godot-cpp native/build.sh linux   bin/libradioprop_native.so
#   GCPP=/path/to/godot-cpp native/build.sh macos   bin/libradioprop_native.macos.dylib
#   GCPP=/path/to/godot-cpp native/build.sh test    bin/libradioprop_native.so
#
# windows, linux and test run on Linux (windows cross-compiles with MinGW-w64);
# macos runs on macOS and makes one universal (arm64 + x86_64) library.
# The test build also binds the inner formulas for tests/run_tests.gd: never ship it.
set -e
: "${GCPP:?Set GCPP to the godot-cpp folder}"
GCPP=$(cd "$GCPP" && pwd)
OUT_ARG=${2:?Say where to put the library}
mkdir -p "$(dirname "$OUT_ARG")"
OUT="$(cd "$(dirname "$OUT_ARG")" && pwd)/$(basename "$OUT_ARG")"
cd "$(dirname "$0")"
OBJ=$(mktemp -d)
trap 'rm -rf "$OBJ"' EXIT
JOBS=$(nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 2)
FLAGS="-std=c++17 -O2 -fno-exceptions -fvisibility=hidden -I$GCPP/include -I$GCPP/gen/include -I$GCPP/gdextension"
case "$1" in
	windows)
		CXX=x86_64-w64-mingw32-g++
		LIB=godot-cpp.windows.template_release.x86_64
		LINK="-shared -static -static-libgcc -static-libstdc++ -s" ;;
	linux | test)
		CXX=g++
		LIB=godot-cpp.linux.template_release.x86_64
		FLAGS="$FLAGS -fPIC -Wall"
		[ "$1" = test ] && FLAGS="$FLAGS -DRADIOPROP_TEST_API"
		# libstdc++ is linked in, so one build runs on every supported distribution.
		LINK="-shared -static-libgcc -static-libstdc++ -s" ;;
	macos)
		CXX=clang++
		LIB=godot-cpp.macos.template_release.universal
		ARCH="-arch arm64 -arch x86_64 -mmacosx-version-min=11.0"
		FLAGS="$FLAGS $ARCH -fPIC -Wall"
		LINK="$ARCH -dynamiclib -install_name @rpath/$(basename "$OUT")" ;;
	*) echo "Say windows, linux, macos or test." >&2; exit 2 ;;
esac
# NTIA's files stay unmodified. They write their include paths the Windows way, so
# a temporary copy is compiled with the slashes turned round. Its functions are also
# no longer exported, as only this library uses them.
cp -r itm "$OBJ/itm"
for f in "$OBJ"/itm/src/*.cpp "$OBJ"/itm/include/*.h; do
	sed '/#include/s/\\/\//g; s/__declspec(dllexport)//' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
done
for f in src/*.cpp "$OBJ"/itm/src/*.cpp; do
	echo "$f $OBJ/$(basename "$f" .cpp).o"
done | xargs -P "$JOBS" -L 1 sh -c '"$0" $1 -c "$2" -o "$3"' "$CXX" "$FLAGS"
$CXX "$OBJ"/*.o -L"$GCPP/bin" -l"$LIB" $LINK -o "$OUT"
[ "$1" = macos ] && strip -x "$OUT"
echo "Built $OUT"
