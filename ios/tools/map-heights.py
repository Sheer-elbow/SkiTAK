#!/usr/bin/env python3
"""Makes the heights that the 3D map is raised by, on the website and in the app.

    pip install numpy pillow rasterio
    python3 ios/tools/map-heights.py dashboard/public/heights

Tiles hold heights as colours ("terrarium"). The ski areas are detailed; the
Alps around them are coarser, so that the land doesn't end in a cliff. In the
Milky Way area, heights come from Piedmont's survey where it has them, and
otherwise from IGN's. IGN's stops a little way into Italy; what is left, and the
coarse land around, is from the free worldwide set that Amazon hosts.

The UK is from Europe's Copernicus survey, as Amazon's set is often 20 to 40 m
lower on British summits. To keep the files small, only hilly places get the more
detailed tiles; elsewhere the map uses the coarser ones.

Tiles that are already there are kept, so delete those you want made again.
"""
import io
import math
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from functools import lru_cache
from pathlib import Path

import numpy as np
import rasterio
from PIL import Image

AROUND = (6.35, 44.70, 7.35, 45.75)  # west, south, east, north
TIGNES = (6.80, 45.37, 7.09, 45.54)
MILKY_WAY = (6.66, 44.87, 6.99, 45.07)
UK = [(-8.7, 54.0, 0.0, 60.9), (-6.4, 49.85, 1.8, 54.0)]  # north, with Northern Ireland, and south
ZOOMS = {8: [AROUND, *UK], 9: [AROUND, *UK], 10: [AROUND, *UK], 11: [AROUND, *UK],
         12: [TIGNES, MILKY_WAY], 13: [TIGNES, MILKY_WAY]}
HILLY = {8: 1, 9: 1, 10: 200, 11: 500}  # a UK tile is made if its heights differ by this many metres
EDGE = 20037508.342789244  # of the web map's square, in its metres

WORLD = "https://s3.amazonaws.com/elevation-tiles-prod/terrarium"
IGN = "https://data.geopf.fr/wms-r/wms"
COPERNICUS = "https://copernicus-dem-30m.s3.amazonaws.com"
PIEDMONT = "https://geomap.reteunitaria.piemonte.it/ws/taims/rp-01/taimsdtmwcs/wcs_ice_2009_2011_dtm"


def fetch(url, query=None):
    if query:
        url += "?" + urllib.parse.urlencode(query)
    for wait in (1, 4, None):
        try:
            with urllib.request.urlopen(url, timeout=60) as reply:
                return reply.read()
        except OSError as error:
            if wait is None or getattr(error, "code", None) == 404:
                raise
            time.sleep(wait)


def world(zoom, x, y):
    with Image.open(io.BytesIO(fetch(f"{WORLD}/{zoom}/{x}/{y}.png"))) as picture:
        red, green, blue = np.moveaxis(np.asarray(picture.convert("RGB"), dtype=float), 2, 0)
    return red * 256 + green + blue / 256 - 32768


def box(zoom, x, y):
    side = 2 * EDGE / 2 ** zoom
    return ",".join(map(str, (-EDGE + x * side, EDGE - (y + 1) * side, -EDGE + (x + 1) * side, EDGE - y * side)))


def ign(zoom, x, y):
    reply = fetch(IGN, {
        "SERVICE": "WMS", "VERSION": "1.3.0", "REQUEST": "GetMap", "STYLES": "",
        "LAYERS": "ELEVATION.ELEVATIONGRIDCOVERAGE.HIGHRES", "CRS": "EPSG:3857",
        "BBOX": box(zoom, x, y), "WIDTH": 256, "HEIGHT": 256, "FORMAT": "image/x-bil;bits=32",
    })
    return np.frombuffer(reply, "<f4").reshape(256, 256).astype(float)


def piedmont(zoom, x, y):
    reply = fetch(PIEDMONT, {
        "service": "WCS", "version": "1.0.0", "request": "GetCoverage", "coverage": "DTM",
        "crs": "EPSG:3857", "bbox": box(zoom, x, y), "width": 256, "height": 256, "format": "GEOTIFF_16",
    })
    with Image.open(io.BytesIO(reply)) as picture:
        return np.asarray(picture, dtype=float)


@lru_cache(40)
def copernicus_square(south, west, shrink):
    """One degree each way, or None if it is all sea"""
    name = f"Copernicus_DSM_COG_10_N{south:02}_00_{'W' if west < 0 else 'E'}{abs(west):03}_00_DEM"
    try:
        file = fetch(f"{COPERNICUS}/{name}/{name}.tif")
    except urllib.error.HTTPError as error:
        if error.code == 404:
            return None
        raise
    with rasterio.MemoryFile(file) as memory, memory.open() as square:
        return square.read(1, out_shape=(square.height // shrink, square.width // shrink))


def copernicus(zoom, x, y):
    # Two samples each way for each of the tile's points, then averaged
    steps = (np.arange(512) + 0.5) / 512
    longitudes = (x + steps) / 2 ** zoom * 360 - 180
    latitudes = np.degrees(np.arctan(np.sinh(math.pi * (1 - 2 * (y + steps) / 2 ** zoom))))
    grid = np.zeros((512, 512))
    for south in np.unique(np.floor(latitudes)).astype(int):
        for west in np.unique(np.floor(longitudes)).astype(int):
            square = copernicus_square(south, west, 2 ** (11 - zoom))
            if square is None:
                continue
            rows, columns = np.floor(latitudes) == south, np.floor(longitudes) == west
            down = np.clip((south + 1 - latitudes[rows]) * square.shape[0] - 0.5, 0, square.shape[0] - 1.001)
            along = np.clip((longitudes[columns] - west) * square.shape[1] - 0.5, 0, square.shape[1] - 1.001)
            top, left = down.astype(int), along.astype(int)
            down, along = (down - top)[:, None], along - left
            upper = square[top][:, left] * (1 - along) + square[top][:, left + 1] * along
            lower = square[top + 1][:, left] * (1 - along) + square[top + 1][:, left + 1] * along
            grid[np.ix_(rows, columns)] = upper * (1 - down) + lower * down
    return np.round(grid.reshape(256, 2, 256, 2).mean(axis=(1, 3)))


def is_uk(zoom, x):
    return x < 2 ** zoom * 0.51  # west of 3.6 degrees east


def heights(zoom, x, y):
    if is_uk(zoom, x):
        return copernicus(zoom, x, y)
    grid = world(zoom, x, y)
    if zoom < 12:
        return np.round(grid)
    surveys = [ign] if y < 1470 * 2 ** (zoom - 12) else [ign, piedmont]
    for survey in surveys:
        found = survey(zoom, x, y)
        grid = np.where(found > 50, found, grid)
    return np.round(grid * 4) / 4


def main():
    def save(tile):
        zoom, x, y = tile
        file = Path(sys.argv[1]) / str(zoom) / str(x) / f"{y}.webp"
        if file.exists():
            return
        grid = heights(*tile)
        if is_uk(zoom, x) and np.ptp(grid) < HILLY[zoom]:
            return
        raised = grid + 32768
        whole = np.floor(raised).astype(int)
        colours = np.dstack([whole >> 8, whole & 255, ((raised - whole) * 256).astype(int)])
        file.parent.mkdir(parents=True, exist_ok=True)
        Image.fromarray(colours.astype(np.uint8)).save(file, lossless=True, quality=100, method=6)

    def column(longitude, zoom):
        return int((longitude + 180) / 360 * 2 ** zoom)

    def row(latitude, zoom):
        return int((1 - math.asinh(math.tan(math.radians(latitude))) / math.pi) / 2 * 2 ** zoom)

    tiles = {
        (zoom, x, y)
        for zoom, areas in ZOOMS.items() for west, south, east, north in areas
        for x in range(column(west, zoom), column(east, zoom) + 1)
        for y in range(row(north, zoom), row(south, zoom) + 1)
    }
    with ThreadPoolExecutor(4) as pool:
        list(pool.map(save, sorted(tiles)))


if __name__ == "__main__":
    main()
