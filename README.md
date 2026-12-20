<div align="center">

<img src="docs/icon.png" alt="RadioProp icon" width="128" height="128">

# RadioProp

**Terrain-based VHF/UHF radio propagation analysis for 2 m, 70 cm and GMRS.**

Longley-Rice (ITM) path loss, Fresnel clearance, foliage attenuation and link budgets
on real 3D elevation data.

[![Build](https://github.com/JamesBurnettZ/radioprop/actions/workflows/build.yml/badge.svg)](https://github.com/JamesBurnettZ/radioprop/actions/workflows/build.yml)
[![License: GPL v3](https://img.shields.io/badge/License-GPLv3-blue.svg)](LICENSE)
[![Godot 4.8](https://img.shields.io/badge/Godot-4.8-478cbf?logo=godotengine&logoColor=white)](https://godotengine.org)
![Platforms](https://img.shields.io/badge/platforms-Windows%20%7C%20Linux%20%7C%20macOS-555)

[Download](#download) · [Quick start](#quick-start) · [How it works](#how-it-works) · [Build from source](docs/BUILDING.md)

<img src="docs/screenshots/coverage-and-link-table.png" alt="RF bubbles, link table and path profile on the Augusta County, Virginia sample map" width="900">

</div>

RadioProp shows, on a 3D map of real terrain, how well radios at different places can
reach each other. Place stations and repeaters, choose the band, radio, antenna,
height and cable, and press **Simulate**: RadioProp works out every link in both
directions, draws coverage over the ground and shows why a path works or fails.

It's built for GMRS users, amateur radio operators, emergency and community
communication groups (CERT, ARES, search and rescue, event teams), and anyone
learning how terrain shapes VHF/UHF range.

> [!IMPORTANT]
> **Results are estimates, not guarantees.** Real range changes with weather,
> buildings, exactly where you stand and the radio itself. The *Methods* page in the
> app lists every model, its source and its limits.

## Credits

RadioProp stands on the work of others:

| | |
|---|---|
| **Propagation model** | [Irregular Terrain Model (ITM / Longley-Rice) v1.4](https://github.com/NTIA/itm), NTIA Institute for Telecommunication Sciences. U.S. Government work, used unmodified ([notice](native/itm/LICENSE.md)). |
| **Elevation** | [USGS 3D Elevation Program (3DEP)](https://www.usgs.gov/3d-elevation-program), U.S. Geological Survey |
| **Land cover** | [National Land Cover Database (NLCD) 2021](https://www.mrlc.gov/), USGS / Multi-Resolution Land Characteristics Consortium |
| **County borders** | [U.S. Census Bureau](https://www.census.gov/geographies/mapping-files.html) TIGER/Line |
| **Radio science** | ITU-R recommendations P.525 (free space), P.526 (diffraction), P.530 (Fresnel clearance) and P.833 (vegetation) |
| **Regulations** | FCC rules, 47 CFR Part 95 (GMRS) and Part 97 (amateur service) |
| **Engine** | [Godot Engine](https://godotengine.org) and [godot-cpp](https://github.com/godotengine/godot-cpp), MIT license, including [Jolt Physics](https://github.com/jrouwe/JoltPhysics) |

## Contents

- [Features](#features)
- [Screenshots](#screenshots)
- [Download](#download)
- [Quick start](#quick-start)
- [Controls](#controls)
- [Using your own terrain](#using-your-own-terrain)
- [How it works](#how-it-works)
- [Licensing and responsible use](#licensing-and-responsible-use)
- [Building from source](#building-from-source)
- [Project layout](#project-layout)
- [Contributing](#contributing)
- [License](#license)

## Features

**Bands and radios**
- **GMRS** (default) with the real channel plan; with a repeater, everyone moves to
  the matching repeater channel (17 becomes 17R).
- **2 meter** and **70 cm** amateur bands at any frequency you enter, including
  repeater offsets.
- Handheld, mobile and base radios; every station starts at 5 W. GMRS power follows
  FCC limits; on the amateur bands the slider stops at 10 W for handhelds and 100 W
  for everything else.
- Omnidirectional antennas for each band: rubber duck, 1/4, 1/2 and 5/8 wave,
  collinear and high-gain collinear, plus J-pole and dual-band mobile whip on the
  amateur bands. Ground-plane and vehicle-roof effects, dBd/dBi conversion.
- Antenna height, coax type and length, connectors, body and vehicle loss.

**Terrain and environment**
- Load your own **USGS GeoTIFF** or **SRTM `.hgt`** tiles, several at once across
  tile edges. The whole tile loads with every elevation sample (every 34 ft for
  a 1/3 arc-second tile), and calculations use all of them.
- The 3D view draws the whole map at once and gets sharper as you zoom in, down
  to every sample.
- Built-in sample map: Augusta County, Virginia, with real elevation and land
  cover; or generate practice terrain from a seed.
- Woodland from NLCD land cover; open, suburban or urban surroundings (plus inside a
  vehicle or building) and radio noise; ground permittivity and conductivity,
  refractivity and climate for ITM.
- Stations keep their **GPS position** across maps. Paste coordinates from
  Google Maps to drop a station, repeater or pin on an exact spot.

**Analysis**
- **Link table:** distance, signal (dBm) and margin both ways, line-of-sight state,
  tree loss, the main cause of loss and a verdict for every pair.
- **Path profile** with earth curvature, line of sight, the first Fresnel zone and
  the full **link budget**, line by line.
- **Coverage heat map** over the ground, for handheld, mobile or base receivers.
- **RF bubbles:** 3D domes showing where each station can be heard.
- **Repeaters:** two-hop links through the best repeater, with a *No repeater*
  column to compare.
- **Confidence:** *Typical* (50% time / 50% locations / 90% confidence) or
  *Conservative* (90 / 90 / 90).
- **CSV export** of the link table and the coverage map.

**Explore in 3D**
- Orbit, pan and zoom; top-down view, contour lines, 1 mile grid, borders.
- **See from a station** with a live "what this station hears" panel, or from the
  top of a repeater.
- Walk the terrain, fly over it, or **fly along a link** 15 ft above the ground.
- Radio vision, antenna-pattern shell and radio horizon views.

**Everything is remembered** between sessions: stations, radios, band and channel,
pins, the map, the camera and every setting. An option (on by default) hides GPS
coordinates on screen for screenshots and streaming.

## Screenshots

| | |
|---|---|
| <img src="docs/screenshots/repeater-3d.png" alt="3D terrain with a hilltop repeater R1 linking stations, with the link table and path profile"> | <img src="docs/screenshots/station-view.png" alt="View from station A with a compass strip and the 'What A hears now' panel"> |
| **Repeater planning:** links through hilltop repeater R1, compared with direct paths. | **See from a station:** what station A hears now, and which stations are in its line-of-sight shadow. |
| <img src="docs/screenshots/fly-along-link.png" alt="Flying along link A to E, 15 feet above wooded terrain"> | <img src="docs/screenshots/coverage-and-link-table.png" alt="Top-down map with RF bubbles, link table and path profile"> |
| **Fly along a link:** follow the path 15 ft above the ground to see what's in the way. | **Analysis:** RF bubbles, the link table, and the path profile with its link budget. |

## Download

Get the latest version from the [**Releases**](https://github.com/JamesBurnettZ/radioprop/releases) page.

| System | File | How to install |
|---|---|---|
| **Windows** 10/11, 64-bit | `RadioProp-<version>-windows-x86_64.zip` | Unzip anywhere and run `RadioProp.exe`. Keep `radioprop_native.dll` beside it. |
| **Debian 13, Ubuntu 26.04, Linux Mint 22.3** | `radioprop_<version>_amd64.deb` | `sudo apt install ./radioprop_<version>_amd64.deb` |
| **Fedora 45** | `radioprop-<version>-1.x86_64.rpm` | `sudo dnf install ./radioprop-<version>-1.x86_64.rpm` |
| **macOS** 11+, Apple silicon and Intel | `RadioProp-<version>-macos-universal.dmg` | Open the disk image and drag RadioProp to Applications. |

Each release includes `SHA256SUMS.txt` so you can check your download.

**Requirements:** a 64-bit system and a graphics card that supports Vulkan,
Direct3D 12 (Windows) or Metal (macOS), with current drivers. On Linux, RadioProp appears in the
applications menu and can be started with `radioprop`.

**First run:** the builds are not yet signed by Microsoft or notarized by Apple.
- **Windows** may show *Windows protected your PC*: click **More info**, then **Run anyway**.
- **macOS** may say the app *cannot be opened*: right-click it, choose **Open**, then
  **Open** again (or allow it in *System Settings > Privacy & Security*).

## Quick start

1. Start RadioProp and load elevation data for your area (see
   [Using your own terrain](#using-your-own-terrain)), or the Augusta County sample
   on the **Terrain** tab.
2. Press **P** and click the map to place stations; press **Esc** to stop.
3. In the **Station** tab, pick the band and set up each radio: power, antenna,
   height and cable.
4. Press **Simulate**.
5. Click a link in the table to see its path profile and link budget. Use **Fly**
   to travel along it.
6. Try **Place repeater** on high ground and simulate again.

## Controls

| Control | Action |
|---|---|
| Right-drag / middle-drag / wheel | Orbit / pan / zoom to the cursor |
| Pinch, or two-finger scroll up and down (Mac trackpad) | Zoom to the cursor |
| T, Home | Top-down view, whole map |
| P | Place stations (Esc stops) |
| Click, drag, Delete | Select, move, remove a station |
| F | See from the selected station, or from the top of a repeater (Esc leaves) |
| W A S D, Space | Walk, jump |
| Shift | Fly from here; Shift again to land |
| + and -, or the wheel | Flying speed |
| R, G, V, Tab | Radio vision, pattern shell, view from behind, free the mouse |

## Using your own terrain

1. On the **Terrain** tab, press **Get elevation data** to open the USGS download page.
2. Download the **1 or 1/3 arc-second DEM** as **GeoTIFF** for your area. The search
   often lists the same tile several times, from different years (such as
   `USGS_13_n37w083_20240923.tif`): one is enough, and the newest is best.
3. Press **Open elevation file** and select one or more tiles. SRTM `.hgt` files work too.
   The whole tile loads, which takes a few seconds; a progress bar shows how far along it is.

GeoTIFFs carry their own coordinates, so stations and GPS pins land in the right
place. Stations outside a newly loaded map are set aside and come back when a map
that covers them is loaded.

For other formats, or to add real land cover and a border line, use
[`tools/dem_to_heightmap.py`](tools/dem_to_heightmap.py) (Python with rasterio). The
sample map was made with:

```sh
python tools/dem_to_heightmap.py USGS_1_n39w080.tif USGS_1_n38w080.tif USGS_1_n39w079.tif USGS_1_n38w079.tif \
  --center 38.18 -79.1414 --size-km 72 --pixels 2049 --landcover nlcd.tif \
  --outline county.geojson --name "Augusta County, Virginia" -o data/augusta_va
```

## How it works

| Part | Model | Notes |
|---|---|---|
| Path loss | **ITM (Longley-Rice) v1.4**, point-to-point mode, NTIA's own code | 20 MHz to 20 GHz. Validated against NTIA's published examples in the test suite. |
| Short paths | Free space (ITU-R P.525) joined to two-ray ground reflection, with knife-edge diffraction (ITU-R P.526) | Blends into ITM between 0.6 and 1.2 miles. |
| Line of sight | Terrain profile over a 4/3 earth radius; first Fresnel zone with 60% clearance (ITU-R P.530) | Trees and buildings count as losses, not as blockers. |
| Foliage | ITU-R P.833, capped by diffraction over the canopy | Uses mapped woodland, not single trees. |
| Antennas | sin<sup>n</sup>(θ) patterns matched to each antenna's gain | Ground-plane and vehicle-roof effects are simplified assumptions. |
| Repeaters | Two hops, each direction as good as its weaker hop; 1.5 dB duplexer loss | Access tones, interference and receiver overload are not modeled. |
| Variability | ITM time / location / situation statistics | *Typical* or *Conservative* confidence. |

The radio model, coverage engine and file import are written in C++ as a Godot
GDExtension; the interface and 3D scene are GDScript.

**Limits:** buildings are not modeled; cable losses are typical values (check your
cable's datasheet); local band plans are not checked. See *Methods* in the app for
the full list with sources.

## Licensing and responsible use

RadioProp only plans; it never transmits. On the air:

- **GMRS** requires an FCC GMRS license (no exam).
- **2 meter and 70 cm** require an amateur radio license.
- Use a repeater only with its owner's permission.

## Building from source

You need Godot 4.8, godot-cpp 10.0.1, SCons and a C++17 compiler. In short:

```sh
GCPP=/path/to/godot-cpp native/build.sh linux bin/libradioprop_native.so
godot --path .                                   # run it
```

[**docs/BUILDING.md**](docs/BUILDING.md) covers every platform, the test suite,
exporting, the installers, CI and making a release.

Every push is built and tested by [GitHub Actions](.github/workflows/build.yml):
native libraries for all three systems, the full test suite, all packages, and an
install-and-start test on Debian 13, Ubuntu 26.04, Linux Mint 22.3 and Fedora 45.
Version tags (`v1.2.3`) produce a draft release.

## Project layout

```
.github/            CI workflow, issue templates
assets/icons/       App icon for each platform (source: icon.svg)
bin/                GDExtension manifest; built native libraries go here
data/               Sample map (Augusta County, VA) and ITM validation data
docs/               Build guide and screenshots
native/             C++ source (src/) and NTIA's ITM (itm/), build script
packaging/          Windows zip, Linux .deb/.rpm and macOS .dmg scripts
scenes/ scripts/ shaders/   Godot scene, GDScript and terrain shader
tests/              Test suite
tools/              Elevation converter (Python)
```

## Contributing

Bug reports and ideas are welcome: please open an
[issue](https://github.com/JamesBurnettZ/radioprop/issues). For code changes, see
[CONTRIBUTING.md](CONTRIBUTING.md).

## License

RadioProp is free software under the **GNU General Public License v3.0 or later**:
see [LICENSE](LICENSE).

Bundled components keep their own terms: NTIA's ITM is a U.S. Government work
([notice](native/itm/LICENSE.md)); Godot Engine and godot-cpp are MIT-licensed;
USGS, NLCD and Census data are U.S. public domain.

RadioProp was formerly called *GMRS Coverage Planner*. Settings saved under the old
name are carried over the first time RadioProp starts.
