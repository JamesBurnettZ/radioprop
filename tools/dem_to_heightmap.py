#!/usr/bin/env python3
"""Convert a downloaded elevation tile into files RadioProp can load.

Works with USGS 3DEP GeoTIFFs (https://apps.nationalmap.gov/downloader/),
SRTM .hgt tiles, and anything else GDAL can read that has map coordinates.

    pip install rasterio numpy
    python dem_to_heightmap.py tile.tif --center 40.00 -105.30 --size-km 20 -o my_area

You can list several tiles if your area crosses a tile edge. Optional extras:
--landcover nlcd.tif   woodland and towns from an NLCD GeoTIFF (https://www.mrlc.gov/)
--outline area.geojson a border line to draw on the map

Writes my_area.png (16-bit heights) and my_area.json (size, bounds, range).
Keep the two together, then choose the .json inside the app.

The area is re-projected onto a flat meter grid centerd on your location
(azimuthal equidistant projection), so distances and bearings from the center
are true and "up" on the map is true north at the center.
"""
import argparse
import json
import math
import sys
import warnings
from pathlib import Path

import numpy as np
import rasterio
from rasterio.enums import Resampling
from rasterio.errors import NotGeoreferencedWarning
from rasterio.fill import fillnodata
from rasterio.transform import from_origin
from rasterio.warp import reproject, transform, transform_bounds

MAX_PIXELS = 4097  # the app's limit per side
US_FOOT = 1200 / 3937
UNITS_TO_M = {"foot": 0.3048, "feet": 0.3048, "ft": 0.3048,
              "us survey foot": US_FOOT, "us_survey_foot": US_FOOT, "ftus": US_FOOT}


def parse_args():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("dem", nargs="+", help="elevation raster(s), e.g. USGS 3DEP .tif or SRTM .hgt")
    p.add_argument("-o", "--output", type=Path, help="output name without extension (default: beside the input)")
    p.add_argument("--center", nargs=2, type=float, metavar=("LAT", "LON"), help="map center (default: middle of the tile)")
    p.add_argument("--size-km", type=float, default=20.0, help="width and height of the area (default 20)")
    p.add_argument("--pixels", type=int, default=1025, help="samples per side (default 1025)")
    p.add_argument("--name", help="title shown in the app")
    p.add_argument("--landcover", help="NLCD land cover GeoTIFF covering the same area")
    p.add_argument("--outline", help="GeoJSON Polygon or MultiPolygon to draw on the map")
    p.add_argument("--feet", action="store_true", help="heights are in feet but the file does not say so")
    a = p.parse_args()
    if not 2 <= a.pixels <= MAX_PIXELS:
        p.error(f"--pixels must be between 2 and {MAX_PIXELS}")
    if a.size_km <= 0:
        p.error("--size-km must be positive")
    return a


def write_png(path, pixels):
    with rasterio.MemoryFile() as mem:  # avoids GDAL's extra .aux.xml file
        with mem.open(driver="PNG", width=pixels.shape[1], height=pixels.shape[0], count=1, dtype=pixels.dtype) as dst:
            dst.write(pixels, 1)
        path.write_bytes(mem.read())


def read_dem(path, args, crs, grid, cell):
    """One source tile resampled onto the output grid, in meters; NaN where empty."""
    heights = np.full((args.pixels, args.pixels), np.nan, dtype="float32")
    with rasterio.open(path) as src:
        # Average when throwing away detail, interpolate otherwise.
        left, bottom, right, top = transform_bounds(src.crs, crs, *src.bounds)
        src_cell = math.sqrt((right - left) * (top - bottom) / (src.width * src.height))
        method = Resampling.average if cell > 2 * src_cell else Resampling.bilinear
        reproject(rasterio.band(src, 1), heights, dst_transform=grid, dst_crs=crs,
                  src_nodata=src.nodata, dst_nodata=np.nan, resampling=method)
        unit = (src.units[0] or "").strip().lower()
    heights *= UNITS_TO_M.get(unit, 0.3048 if args.feet else 1.0)
    heights[(heights < -500) | (heights > 9000)] = np.nan  # gaps the file did not mark
    return heights


def main():
    args = parse_args()
    boxes = []
    for path in args.dem:
        with rasterio.open(path) as src:
            if src.crs is None:
                sys.exit(f"{path} has no coordinate system, so it cannot be placed on a map.")
            boxes.append(transform_bounds(src.crs, "EPSG:4326", *src.bounds))
    if args.center:
        lat, lon = args.center
    else:
        lat = (min(b[1] for b in boxes) + max(b[3] for b in boxes)) / 2
        lon = (min(b[0] for b in boxes) + max(b[2] for b in boxes)) / 2

    # Grid samples are points, so N samples span N-1 cells. GDAL treats pixels
    # as little squares; start half a cell out so the centers line up.
    cell = args.size_km * 1000 / (args.pixels - 1)
    edge = args.pixels * cell / 2
    grid = from_origin(-edge, edge, cell, cell)
    crs = f"+proj=aeqd +lat_0={lat} +lon_0={lon} +datum=WGS84 +units=m +no_defs"

    heights = np.full((args.pixels, args.pixels), np.nan, dtype="float32")
    for path in args.dem:
        part = read_dem(path, args, crs, grid, cell)
        heights = np.where(np.isfinite(heights), heights, part)

    known = np.isfinite(heights)
    missing = float(1 - known.mean())
    if missing > 0.2:
        sys.exit(f"{missing:.0%} of that area has no elevation data. Is the center inside this tile, "
                 "and the area small enough to fit?")
    if missing > 0:
        print(f"Warning: filled {missing:.2%} of the area (gaps or past the tile edge) from nearby heights.")
        heights = fillnodata(np.where(known, heights, 0), mask=known.astype("uint8"),
                             max_search_distance=args.pixels)

    lo, hi = float(heights.min()), float(heights.max())
    scaled = np.rint((heights.astype("float64") - lo) / max(hi - lo, 1e-6) * 65535).astype("uint16")

    out = args.output or Path(args.dem[0]).with_suffix("")
    out.parent.mkdir(parents=True, exist_ok=True)
    png, meta = out.parent / (out.name + ".png"), out.parent / (out.name + ".json")
    # A PNG cannot store map coordinates; the JSON file does that instead.
    warnings.simplefilter("ignore", NotGeoreferencedWarning)
    write_png(png, scaled)

    extra = {}
    if args.landcover:
        codes = np.zeros((args.pixels, args.pixels), dtype="uint8")
        with rasterio.open(args.landcover) as src:
            reproject(rasterio.band(src, 1), codes, dst_transform=grid, dst_crs=crs, resampling=Resampling.nearest)
        write_png(out.parent / (out.name + "_landcover.png"), codes)
        extra["landcover"] = out.name + "_landcover.png"
    if args.outline:
        geo = json.loads(Path(args.outline).read_text(encoding="utf-8"))
        geo = geo["features"][0]["geometry"] if "features" in geo else geo.get("geometry", geo)
        polygons = [geo["coordinates"]] if geo["type"] == "Polygon" else geo["coordinates"]
        extra["outlines_m"] = []  # rings of [meters east, meters north] from the center
        for ring in (ring for polygon in polygons for ring in polygon):
            x, y = transform("EPSG:4326", crs, [q[0] for q in ring], [q[1] for q in ring])
            extra["outlines_m"].append([[round(i), round(j)] for i, j in zip(x, y)])

    half = args.size_km * 500
    lons, lats = transform(crs, "EPSG:4326", [-half, half, 0, 0], [0, 0, -half, half])
    meta.write_text(json.dumps({
        "format": "gmrs-heightmap", "version": 1,
        "name": args.name or out.name,
        "heightmap": png.name,
        "width": args.pixels, "height": args.pixels,
        "cell_size_m": cell,
        "elevation_min_m": lo, "elevation_max_m": hi,
        "center": {"lat": float(lat), "lon": float(lon)},
        "bounds": {"west": lons[0], "east": lons[1], "south": lats[2], "north": lats[3]},
        "projection": crs,
        "source": ", ".join(Path(d).name for d in args.dem),
        "filled_fraction": missing,
        **extra,
    }) + "\n", encoding="utf-8")
    print(f"Wrote {png} and {meta}")
    print(f"{args.size_km:g} km square, one sample every {cell:.1f} m, elevation {lo:.0f} to {hi:.0f} m")


if __name__ == "__main__":
    main()
