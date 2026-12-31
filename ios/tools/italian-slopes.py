#!/usr/bin/env python3
"""Makes the slope-angle layer for the Milky Way (Via Lattea) ski area in Italy.

    pip install numpy pillow pyproj
    python3 ios/tools/italian-slopes.py ios/SkiTAK/Resources/via-lattea-slopes.mbtiles

France's slope layer stops near the border, and Piedmont's own slope map puts
everything from 30° to 45° in one class. So this works the angles out from
Piedmont's 5 m heights (RIPRESA AEREA ICE 2009-2011 - DTM 5, Regione Piemonte,
CC BY 4.0), with the same colours as the French layer. The angle is averaged
over 25 m, exactly as the app does for a tapped point (Map/Terrain.swift).
"""
import io
import math
import sqlite3
import sys
import urllib.parse
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import numpy as np
from PIL import Image
from pyproj import Transformer

WCS = "https://geomap.reteunitaria.piemonte.it/ws/taims/rp-01/taimsdtmwcs/wcs_ice_2009_2011_dtm"
WEST, SOUTH, SIZE = 318_000, 4_969_000, 27_000  # metres, UTM zone 32N
CELL, PART = 5, 9_000  # the service returns at most 2048 cells a side
MIN_ZOOM, MAX_ZOOM = 8, 15
BANDS = [(30, (241, 231, 11)), (35, (248, 111, 33)), (40, (248, 0, 0)), (45, (203, 135, 186))]


def heights():
    """Rows run north to south. Cells without data are NaN."""
    def fetch(part):
        column, row = part
        west, south = WEST + column * PART, SOUTH + row * PART
        query = urllib.parse.urlencode({
            "service": "WCS", "version": "1.0.0", "request": "GetCoverage", "coverage": "DTM",
            "crs": "EPSG:32632", "bbox": f"{west},{south},{west + PART},{south + PART}",
            "width": PART // CELL, "height": PART // CELL, "format": "GEOTIFF_16",
        })
        with urllib.request.urlopen(f"{WCS}?{query}", timeout=100) as reply:
            return part, np.array(Image.open(io.BytesIO(reply.read())), dtype=np.float32)

    cells, step, count = SIZE // CELL, PART // CELL, SIZE // PART
    grid = np.full((cells, cells), np.nan, dtype=np.float32)
    with ThreadPoolExecutor(3) as pool:
        for (column, row), part in pool.map(fetch, [(c, r) for c in range(count) for r in range(count)]):
            top = cells - (row + 1) * step
            grid[top:top + step, column * step:(column + 1) * step] = part
    grid[grid < 0] = np.nan
    return grid


def slopes(grid):
    """Degrees, from the heights 12.5 m to each side: halfway between 2 and 3 cells."""
    def shifted(axis, cells):
        out = np.full_like(grid, np.nan)
        keep, take = [slice(None)] * 2, [slice(None)] * 2
        keep[axis] = slice(None, -cells) if cells > 0 else slice(-cells, None)
        take[axis] = slice(cells, None) if cells > 0 else slice(None, cells)
        out[tuple(keep)] = grid[tuple(take)]
        return out

    def gradient(axis):
        ahead = (shifted(axis, 2) + shifted(axis, 3)) / 2
        behind = (shifted(axis, -2) + shifted(axis, -3)) / 2
        return (ahead - behind) / 25

    return np.degrees(np.arctan(np.hypot(gradient(0), gradient(1))))


def coloured(angles):
    picture = np.zeros((*angles.shape, 4), dtype=np.uint8)
    for start, colour in BANDS:
        picture[angles >= start] = (*colour, 255)
    return picture


def longitude_latitude(zoom, x, y):
    """Of the middle of each pixel in a tile"""
    middle = (np.arange(256) + 0.5) / 256
    n = 2 ** zoom
    longitude = (x + middle) / n * 360 - 180
    latitude = np.degrees(np.arctan(np.sinh(math.pi * (1 - 2 * (y + middle) / n))))
    return np.meshgrid(longitude, latitude)


def tile_at(longitude, latitude, zoom):
    n = 2 ** zoom
    return (
        int((longitude + 180) / 360 * n),
        int((1 - math.asinh(math.tan(math.radians(latitude))) / math.pi) / 2 * n),
    )


def main():
    target = Path(sys.argv[1])
    picture = coloured(slopes(heights()))
    to_lonlat = Transformer.from_crs(32632, 4326, always_xy=True)
    to_utm = Transformer.from_crs(4326, 32632, always_xy=True)
    corners = [to_lonlat.transform(WEST + dx, SOUTH + dy) for dx in (0, SIZE) for dy in (0, SIZE)]
    west, east = min(c[0] for c in corners), max(c[0] for c in corners)
    south, north = min(c[1] for c in corners), max(c[1] for c in corners)

    tiles = {}
    (left, top), (right, bottom) = tile_at(west, north, MAX_ZOOM), tile_at(east, south, MAX_ZOOM)
    for x in range(left, right + 1):
        for y in range(top, bottom + 1):
            eastings, northings = to_utm.transform(*longitude_latitude(MAX_ZOOM, x, y))
            column = np.floor((eastings - WEST) / CELL).astype(int)
            row = np.floor((SOUTH + SIZE - northings) / CELL).astype(int)
            inside = (column >= 0) & (row >= 0) & (column < picture.shape[1]) & (row < picture.shape[0])
            tile = np.zeros((256, 256, 4), dtype=np.uint8)
            tile[inside] = picture[row[inside], column[inside]]
            if tile.any():
                tiles[MAX_ZOOM, x, y] = Image.fromarray(tile)
    # Each lower zoom joins four tiles and halves them
    for zoom in range(MAX_ZOOM - 1, MIN_ZOOM - 1, -1):
        for x, y in {(x // 2, y // 2) for z, x, y in list(tiles) if z == zoom + 1}:
            joined = Image.new("RGBA", (512, 512))
            for dx in (0, 1):
                for dy in (0, 1):
                    if part := tiles.get((zoom + 1, 2 * x + dx, 2 * y + dy)):
                        joined.paste(part, (dx * 256, dy * 256))
            tiles[zoom, x, y] = joined.resize((256, 256), Image.Resampling.BOX)

    target.unlink(missing_ok=True)
    database = sqlite3.connect(target)
    database.execute("CREATE TABLE metadata (name TEXT, value TEXT)")
    database.execute("CREATE TABLE tiles (zoom_level INTEGER, tile_column INTEGER, tile_row INTEGER, tile_data BLOB)")
    database.execute("CREATE UNIQUE INDEX tile_index ON tiles (zoom_level, tile_column, tile_row)")
    database.executemany("INSERT INTO metadata VALUES (?, ?)", {
        "name": "Slope angle, Via Lattea",
        "format": "png",
        "type": "overlay",
        "minzoom": str(MIN_ZOOM),
        "maxzoom": str(MAX_ZOOM),
        "bounds": f"{west:.5f},{south:.5f},{east:.5f},{north:.5f}",
        "attribution": "Heights © Regione Piemonte (CC BY 4.0)",
    }.items())
    for (zoom, x, y), tile in sorted(tiles.items()):
        data = io.BytesIO()
        tile.quantize(16, method=Image.Quantize.FASTOCTREE).save(data, "PNG", optimize=True)
        database.execute("INSERT INTO tiles VALUES (?, ?, ?, ?)", (zoom, x, 2 ** zoom - 1 - y, data.getvalue()))
    database.commit()
    database.execute("VACUUM")
    print(f"{len(tiles)} tiles, {target.stat().st_size / 1e6:.1f} MB")


if __name__ == "__main__":
    main()
