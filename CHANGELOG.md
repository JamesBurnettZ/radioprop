# Changelog

All notable changes to RadioProp are listed here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and versions follow
[Semantic Versioning](https://semver.org/).

## [0.11.0] - Unreleased

### Changed
- Opening a downloaded tile loads the whole tile, with every elevation sample, in
  place of a square of up to 50 miles thinned out to about a million samples. A
  1/3 arc-second USGS tile (55 x 69 miles) keeps a sample every 34 ft, and
  every calculation uses them all. Several tiles at once are thinned only as
  much as needed to stay near 480 MB.
- The 3D view draws the whole map coarsely and a patch around the view sharply,
  down to every sample when close in.
- A progress bar with the time left shows while a map loads.
- The app starts by asking for elevation data instead of opening a sample map.
- `--selfcheck` uses practice terrain.

### Added
- Ground elevation beside station tags and GPS pins, and at a hill that blocks a
  link, whose red cross now sits in a warning triangle. *View > Elevations on
  tags and obstructions* turns the numbers off.

### Fixed
- Zooming with a Mac trackpad: pinch, or scroll up and down with two fingers.
  Both also change the flying speed.

### Removed
- The *Choose the area to load* window (center and size): no longer needed.
- The Augusta County sample map and its button. The tests still use it; the
  app does not ship it. A saved session that had the sample open starts at the
  welcome screen instead.

## [0.10.0] - 2026-12-17

First public test release. Formerly *GMRS Coverage Planner*.

### Added
- 2 meter and 70 cm amateur bands alongside GMRS, with band-specific antennas
  (including J-pole and dual-band mobile whip), cable loss and foliage loss.
- Repeater planning for every band, with a *No repeater* comparison column.
- Stations keep their GPS position when another map is loaded; stations outside
  the map are set aside until a covering map is loaded.
- Radio model, coverage engine, terrain data and file import in C++ (GDExtension).
- Installers: Windows zip, `.deb` (Debian 13, Ubuntu 26.04, Linux Mint 22.3),
  `.rpm` (Fedora 45) and a universal macOS `.dmg`, built by GitHub Actions.
- New app icon.

### Changed
- Renamed to RadioProp. Saved settings are carried over from the old name.
- *Person* is now *Station*; section headings in the side panel stand out more.
- Every station starts at 5 W.
- `--selfcheck` also works with `--headless`.

[0.11.0]: https://github.com/JamesBurnettZ/radioprop/releases/tag/v0.11.0
[0.10.0]: https://github.com/JamesBurnettZ/radioprop/releases/tag/v0.10.0
