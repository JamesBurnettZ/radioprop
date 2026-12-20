# Building RadioProp

RadioProp is a [Godot 4.8](https://godotengine.org) project with a native
C++ library (a GDExtension) that holds the radio model, coverage engine, terrain
data and file import. GitHub Actions builds everything automatically (see
[Continuous integration](#continuous-integration)); this page is for building by hand.

## Contents

- [Requirements](#requirements)
- [1. Build godot-cpp](#1-build-godot-cpp)
- [2. Build the native library](#2-build-the-native-library)
- [3. Run the tests](#3-run-the-tests)
- [4. Run or export the app](#4-run-or-export-the-app)
- [5. Make the installers](#5-make-the-installers)
- [Continuous integration](#continuous-integration)
- [Making a release](#making-a-release)
- [Source layout](#source-layout)
- [Troubleshooting](#troubleshooting)

## Requirements

| Tool | Version | Used for |
|---|---|---|
| [Godot](https://godotengine.org/download) | 4.8 (standard, not .NET) | Editor, tests, export |
| [godot-cpp](https://github.com/godotengine/godot-cpp) | tag `10.0.1-stable` | C++ bindings |
| SCons | 4.x | Building godot-cpp |
| GCC (`g++`) | 13 or newer | Linux library |
| MinGW-w64 (`x86_64-w64-mingw32-g++`, POSIX threads) | 13 or newer | Windows library, cross-compiled on Linux |
| Xcode command line tools (`clang++`) | recent | macOS library, on macOS |
| `dpkg-deb`, `rpmbuild`, ImageMagick, `zip` | any | Linux installers, Windows zip |

On Debian or Ubuntu:

```sh
sudo apt install build-essential scons g++-mingw-w64-x86-64-posix rpm imagemagick zip
```

## 1. Build godot-cpp

```sh
git clone --depth 1 --branch 10.0.1-stable https://github.com/godotengine/godot-cpp
cd godot-cpp

# Linux and Windows (on Linux)
scons platform=linux target=template_release arch=x86_64 api_version=4.8
scons platform=windows use_mingw=yes target=template_release arch=x86_64 api_version=4.8

# macOS (on a Mac): one universal library for Apple silicon and Intel
scons platform=macos arch=universal target=template_release api_version=4.8 macos_deployment_target=11.0
```

## 2. Build the native library

From the RadioProp folder, with `GCPP` pointing at godot-cpp:

```sh
export GCPP=/path/to/godot-cpp

native/build.sh linux   bin/libradioprop_native.so              # Linux
native/build.sh windows bin/radioprop_native.dll                # Windows (cross-compiled)
native/build.sh macos   bin/libradioprop_native.macos.dylib     # macOS (on a Mac)
```

`bin/radioprop_native.gdextension` tells Godot which file to load on each system.
The built libraries are not committed to git.

NTIA's ITM source in `native/itm/` is kept exactly as published. The build script
compiles a temporary copy with its Windows-style include paths turned round.

## 3. Run the tests

The test suite needs a **test build** of the library, which also exposes the inner
formulas to the tests. Never ship this build.

```sh
native/build.sh test bin/libradioprop_native.so
godot --headless --path . --import
godot --headless --path . -s tests/run_tests.gd     # ends with "ALL TESTS PASSED"
```

The suite checks, among other things, the ITM implementation against NTIA's
published point-to-point examples (`data/itm_validation/`), the Fresnel, horizon,
foliage and link-budget math, FCC power limits, every band, RF bubbles, repeaters
and terrain collision.

Afterwards, put the normal library back (`native/build.sh linux ...`).

## 4. Run or export the app

Open the folder in Godot 4.8 and press **F5**, or export from the command line.
The export presets (`export_presets.cfg`) are named `Windows`, `Linux` and `macOS`:

```sh
godot --headless --path . --export-release Windows build/windows/RadioProp.exe
godot --headless --path . --export-release Linux   build/linux/RadioProp.x86_64
godot --headless --path . --export-release macOS   build/macos/RadioProp.zip
```

Each export needs the Godot 4.8 export templates
(*Editor > Manage Export Templates*) and that platform's native library in `bin/`.
Windows and Linux builds have the game data packed inside the executable; the
native library sits next to it.

A finished build can check itself. It prints the ITM validation result, makes a
practice map, simulates one link and quits:

```sh
build/linux/RadioProp.x86_64 --headless -- --selfcheck
```

## 5. Make the installers

```sh
packaging/windows/make-zip.sh       1.0.0 build/windows dist   # RadioProp-1.0.0-windows-x86_64.zip
packaging/linux/build-packages.sh   1.0.0 build/linux   dist   # .deb and .rpm
packaging/macos/make-dmg.sh         1.0.0 RadioProp.app dist   # on a Mac: unzip the macOS export first
```

| Package | For | Installs to |
|---|---|---|
| `radioprop_<v>_amd64.deb` | Debian 13, Ubuntu 26.04, Linux Mint 22.3 | `/opt/radioprop`, `radioprop` command, menu entry |
| `radioprop-<v>-1.x86_64.rpm` | Fedora 45 | same as the .deb |
| `RadioProp-<v>-macos-universal.dmg` | macOS 11 or newer, Apple silicon and Intel | drag to Applications |
| `RadioProp-<v>-windows-x86_64.zip` | Windows 10 and 11, 64-bit | unzip anywhere; no installer |

The Linux packages are not stripped on purpose: stripping would remove the game
data packed inside the executable.

## Continuous integration

`.github/workflows/build.yml` runs on every push to `main`, on pull requests and on
version tags:

1. **Native libraries:** Linux and Windows on Ubuntu 24.04, macOS (universal) on
   macOS. godot-cpp is cached between runs.
2. **Tests:** the full test suite against the test build.
3. **Export and package:** official Godot 4.8 binaries and export templates,
   checked against Godot's SHA-512 sums. The Linux export runs its self-check.
4. **macOS disk image:** the app is ad-hoc signed, self-checked and put in a `.dmg`.
5. **Install tests:** the `.deb` is installed and started on Debian 13, Ubuntu 26.04
   and Linux Mint 22.3 containers, and the `.rpm` on Fedora 45.
6. **Release** (tags only): a draft GitHub Release with every package and a
   `SHA256SUMS.txt`.

Every run keeps its packages as downloadable artifacts on the run's page.

## Making a release

1. Set `config/version` in `project.godot` and the version fields in
   `export_presets.cfg` (Windows `file_version` / `product_version`, macOS
   `short_version` / `version`).
2. Add the changes to `CHANGELOG.md`.
3. Commit, then tag and push:

   ```sh
   git tag v0.10.0
   git push origin v0.10.0
   ```

4. When the workflow finishes, open **Releases** on GitHub, check the draft and
   publish it.

The workflow stops if the tag doesn't match `config/version`.

## Source layout

| Path | Holds |
|---|---|
| `native/src/model.hpp` | Every native class, and what each is for |
| `native/src/radio.cpp` | Radio math, antennas, cable, FCC rules, settings, the bridge to ITM |
| `native/src/terrain.cpp` | Elevation grid, woods, practice terrain |
| `native/src/files.cpp` | Maps, GeoTIFF and SRTM import, GPS text, saved settings |
| `native/src/coverage.cpp` | Links, coverage map, RF bubbles |
| `native/src/register.cpp` | GDExtension entry point |
| `native/itm/` | NTIA's Irregular Terrain Model, unmodified |
| `scripts/` | GDScript: user interface, cameras, 3D scene, map overlay |
| `scenes/`, `shaders/` | Main scene and terrain shader |
| `data/` | Augusta County test map (used by the tests, not shipped) and the ITM validation data |
| `tests/run_tests.gd` | Test suite |
| `tools/dem_to_heightmap.py` | Optional converter for other elevation formats |
| `packaging/` | Installer scripts, desktop entry, macOS entitlements |
| `assets/icons/` | App icon in the sizes each platform needs (source: `icon.svg`) |

## Troubleshooting

**Godot can't find a class after an update.** Close Godot, delete the `.godot`
folder (it's only a cache) and open the project again.

**The first `--import` ends with "Aborted".** Godot 4.8 on Linux can crash while
closing after the very first import of a project that has a native library. The
import is finished by then: run it again and it ends normally. The editor isn't
affected.

**macOS says the app "cannot be opened".** Builds are ad-hoc signed, not notarized.
Right-click the app, choose **Open**, then **Open** again; or allow it in
*System Settings > Privacy & Security*.
