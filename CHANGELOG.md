# Changelog

All notable changes to RadioProp are listed here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and versions follow
[Semantic Versioning](https://semver.org/).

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

[0.10.0]: https://github.com/JamesBurnettZ/radioprop/releases/tag/v0.10.0
