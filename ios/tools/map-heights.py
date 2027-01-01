#!/usr/bin/env python3
"""Makes the heights that the 3D map is raised by, on the website and in the app.

    pip install numpy pillow
    python3 ios/tools/map-heights.py dashboard/public/heights

Tiles hold heights as colours ("terrarium"). The ski areas are detailed; the
Alps around them are coarser, so that the land doesn't end in a cliff. In the
Milky Way area, heights come from Piedmont's survey where it has them, and
otherwise from IGN's. IGN's stops a little way into Italy; what is left, and the
coarse land around, is from the free worldwide set that Amazon hosts.
"""
import io
import math
import sys
import time
import urllib.parse
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import numpy as np
from PIL import Image

AROUND = (6.35, 44.70, 7.35, 45.75)  # west, south, east, north
TIGNES = (6.80, 45.37, 7.09, 45.54)
MILKY_WAY = (6.66, 44.87, 6.99, 45.07)
ZOOMS = {8: [AROUND], 9: [AROUND], 10: [AROUND], 11: [AROUND],
         12: [TIGNES, MILKY_WAY], 13: [TIGNES, MILKY_WAY]}
EDGE = 20037508.342789244  # of the web map's square, in its metres

WORLD = "https://s3.amazonaws.com/elevation-tiles-prod/terrarium"
IGN = "https://data.geopf.fr/wms-r/wms"
PIEDMONT = "https://geomap.reteunitaria.piemonte.it/ws/taims/rp-01/taimsdtmwcs/wcs_ice_2009_2011_dtm"


def fetch(url, query=None):
    if query:
        url += "?" + urllib.parse.urlencode(query)
    for wait in (1, 4, None):
        try:
            with urllib.request.urlopen(url, timeout=60) as reply:
                return reply.read()
        except OSError:
            if wait is None:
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


def heights(zoom, x, y):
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
        raised = heights(*tile) + 32768
        whole = np.floor(raised).astype(int)
        colours = np.dstack([whole >> 8, whole & 255, ((raised - whole) * 256).astype(int)])
        file = Path(sys.argv[1]) / str(zoom) / str(x) / f"{y}.webp"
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
