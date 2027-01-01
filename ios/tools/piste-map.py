#!/usr/bin/env python3
"""Draws the map that is in the app, for when there is no signal.

    pip install numpy pillow pyarrow shapely contourpy scipy skia-python
    python3 ios/tools/piste-map.py ios/SkiTAK/Resources/piste-map.mbtiles

The pistes, lifts, paths and places are OpenStreetMap's, from the Overture Maps
Foundation's free copy (ODbL), because OpenStreetMap's and OpenTopoMap's own
pictures may not be saved for offline use. The ground is drawn from the heights
that map-heights.py made. Run it again each autumn, with a newer RELEASE.
"""
import io
import math
import sqlite3
import sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import contourpy
import numpy as np
import pyarrow.compute as pc
import pyarrow.dataset
import pyarrow.fs
import shapely
import skia
from PIL import Image
from scipy.ndimage import gaussian_filter

RELEASE = "2026-12-16.0"  # docs.overturemaps.org/release-calendar
HEIGHTS = Path(__file__).parents[2] / "dashboard/public/heights"
# west, south, east, north: where map-heights.py has detailed heights
AREAS = [(6.80, 45.37, 7.09, 45.54), (6.66, 44.87, 6.99, 45.07)]
MIN_ZOOM, MAX_ZOOM = 10, 14
TILE = 512  # shown at 256 points, so it is sharp on an iPhone

THEMES = {
    "land": "base/type=land", "water": "base/type=water",
    "use": "base/type=land_use", "lifts": "base/type=infrastructure",
    "roads": "transportation/type=segment", "buildings": "buildings/type=building",
    "places": "divisions/type=division",
}
COLUMNS = ["names", "subtype", "class", "elevation", "source_tags"]

# The colours on European piste signs. Freeride runs aren't patrolled or groomed.
PISTES = {"novice": "#16913c", "easy": "#1463d8", "intermediate": "#d81e2c",
          "advanced": "#111111", "expert": "#111111", "freeride": "#e07b00"}
OTHER_PISTE, NORDIC = "#5b6b7b", "#8a3ab9"
LIFT, INK, ROCK_INK = "#3a3f47", "#22262b", "#5a5148"
GROUND = {"forest": "#cfe3c6", "wood": "#cfe3c6", "bare_rock": "#e3dfd9", "rock": "#e3dfd9",
          "scree": "#e9e5de", "shingle": "#e9e5de", "glacier": "#d8edf7"}
LIFTS = {"chair_lift", "gondola", "cable_car", "mixed_lift", "t-bar", "j-bar", "platter", "drag_lift",
         "rope_tow", "magic_carpet"}


# ── Data ──────────────────────────────────────────────────────────────────

def load(theme, area, filesystem=None):
    west, south, east, north = area
    data = pyarrow.dataset.dataset(
        f"overturemaps-us-west-2/release/{RELEASE}/theme={theme}/", format="parquet",
        filesystem=filesystem or pyarrow.fs.S3FileSystem(anonymous=True, region="us-west-2"),
    )
    box = lambda side: pc.field("bbox", side)
    near = ((box("xmin") < east) & (box("xmax") > west) & (box("ymin") < north) & (box("ymax") > south))
    columns = [c for c in COLUMNS if c in data.schema.names] + ["geometry"]
    return data.to_table(filter=near, columns=columns).to_pylist()


def prepared(row):
    return {
        "shape": shapely.from_wkb(row["geometry"]),
        "name": (row.get("names") or {}).get("primary"),
        "kind": row.get("class") or row.get("subtype"),
        "height": row.get("elevation"),
        "difficulty": dict(row.get("source_tags") or []).get("piste:difficulty"),
    }


def position(longitude, latitude, zoom):
    """In pixels from the top left of the whole world's map"""
    size = TILE * 2 ** zoom
    y = (1 - np.arcsinh(np.tan(np.radians(latitude))) / math.pi) / 2
    return (np.asarray(longitude) + 180) / 360 * size, y * size


def heights(left, top, width, height, zoom):
    """In metres, for each pixel of the picture"""
    source = min(zoom, 13)
    scale = 256 * 2 ** source / (TILE * 2 ** zoom)
    west, north = math.floor(left * scale / 256), math.floor(top * scale / 256)
    east = math.ceil((left + width) * scale / 256)
    south = math.ceil((top + height) * scale / 256)
    grid = np.zeros(((south - north) * 256, (east - west) * 256), dtype=np.float32)
    for x in range(west, east):
        for y in range(north, south):
            tile = np.asarray(Image.open(HEIGHTS / f"{source}/{x}/{y}.webp").convert("RGB"), dtype=np.float32)
            grid[(y - north) * 256:(y - north + 1) * 256, (x - west) * 256:(x - west + 1) * 256] = (
                tile @ np.array([256, 1, 1 / 256], dtype=np.float32) - 32768)
    grid = gaussian_filter(grid, 1.6)  # the surveys' rows would show as stripes
    corner = left * scale - west * 256, top * scale - north * 256
    return np.asarray(Image.fromarray(grid).resize(
        (width, height), Image.Resampling.BICUBIC,
        box=(*corner, corner[0] + width * scale, corner[1] + height * scale)))


# ── Drawing ───────────────────────────────────────────────────────────────

class Picture:
    """One area at one zoom"""

    def __init__(self, area, zoom, data):
        self.zoom, self.data = zoom, data
        # Whole tiles at the closest zoom, so that no tile is half empty there
        (west, east), (north, south) = position([area[0], area[2]], [area[3], area[1]], MAX_ZOOM)
        shrink = TILE / 2 ** (MAX_ZOOM - zoom)
        self.left, self.top = math.ceil(west / TILE) * shrink, math.ceil(north / TILE) * shrink
        self.width = round(math.floor(east / TILE) * shrink - self.left)
        self.height = round(math.floor(south / TILE) * shrink - self.top)
        self.left, self.top = round(self.left), round(self.top)
        self.surface = skia.Surface(self.width, self.height)
        self.canvas = self.surface.getCanvas()
        self.size = {10: 0.3, 11: 0.45, 12: 0.65, 13: 0.85, 14: 1.15}[zoom] * 2
        self.taken = []  # where there is writing already

    def draw(self):
        ground = heights(self.left, self.top, self.width, self.height, self.zoom)
        self.canvas.clear(skia.ColorWHITE)
        for kind in ("forest", "wood", "shingle", "scree", "rock", "bare_rock", "glacier"):
            self.fill([f for f in self.data["land"] if f["kind"] == kind], GROUND[kind])
        self.shade(ground)
        self.contours(ground)
        water = self.data["water"]
        if self.zoom >= 12:
            self.line([f for f in water if f["kind"] in ("river", "stream", "canal")], "#7fb8dd", 0.9)
        self.fill(water, "#a9d3ee")
        self.roads()
        if self.zoom >= 13:
            self.fill(self.data["buildings"], "#8f8780")
        self.pistes()
        self.lifts()
        self.names()
        return self.surface.makeImageSnapshot().toarray(colorType=skia.kRGBA_8888_ColorType)

    def shade(self, ground):
        metres = 40075016.7 * math.cos(math.radians(45.2)) / (TILE * 2 ** self.zoom)
        down, across = np.gradient(ground, metres)
        steep = np.sqrt(1 + down ** 2 + across ** 2)
        # Light from the north west, as on most maps
        light = (across * 0.5 + down * 0.5 + 0.707) / steep
        dark = np.clip((0.707 - light) * 150, 0, 120).astype(np.uint8)
        layer = np.zeros((*ground.shape, 4), dtype=np.uint8)
        layer[..., 0], layer[..., 1], layer[..., 2], layer[..., 3] = 60, 72, 96, dark
        self.canvas.drawImage(skia.Image.fromarray(layer, colorType=skia.kRGBA_8888_ColorType), 0, 0)

    def contours(self, ground):
        if self.zoom < 12:
            return
        step = {12: 100, 13: 50, 14: 20}[self.zoom]
        lines = contourpy.contour_generator(z=ground)
        for level in range(int(ground.min() // step + 1) * step, int(ground.max()) + 1, step):
            path, bold = skia.Path(), level % (step * 5) == 0
            for points in lines.lines(level):
                if len(points) > 40:
                    path.addPoly([skia.Point(*p) for p in points[::3].tolist()], False)
            self.canvas.drawPath(path, self.stroke("#b08a5e", 0.8 if bold else 0.4, alpha=0.75 if bold else 0.5))

    def roads(self):
        by_kind = lambda *kinds: [f for f in self.data["roads"] if f["kind"] in kinds]
        main = by_kind("motorway", "trunk", "primary", "secondary")
        small = by_kind("tertiary", "residential", "unclassified", "living_street")
        if self.zoom >= 13:
            self.line(by_kind("path", "footway", "steps"), "#8d7b68", 0.7, dash=(3, 2.5))
            self.line(by_kind("track", "service"), "#9b8f83", 0.8)
        if self.zoom >= 12:
            self.line(small, "#8f8780", 2.4)
            self.line(small, "#ffffff", 1.5)
        self.line(main, "#a77b28", 3.4)
        self.line(main, "#fbe19a", 2.3)
        self.line(by_kind("funicular", "rail", "standard_gauge", "narrow_gauge"), LIFT, 1.6)

    def pistes(self):
        runs = [f for f in self.data["use"] if f["kind"] == "downhill"]
        for run in runs:
            if run["shape"].geom_type.endswith("Polygon"):
                self.fill([run], PISTES.get(run["difficulty"], OTHER_PISTE), alpha=0.22)
        self.line([f for f in self.data["use"] if f["kind"] == "nordic"], NORDIC, 1.2, dash=(5, 3))
        self.line([f for f in self.data["use"] if f["kind"] == "connection"], OTHER_PISTE, 1.4)
        lines = [f for f in runs if f["shape"].geom_type.endswith("LineString")]
        self.line(lines, "#ffffff", 4.2, alpha=0.8)
        for difficulty in (None, "freeride", "novice", "easy", "intermediate", "advanced", "expert"):
            self.line([f for f in lines if f["difficulty"] == difficulty],
                      PISTES.get(difficulty, OTHER_PISTE), 2.5,
                      dash=(6, 3.5) if difficulty in ("freeride", "expert") else None)

    def lifts(self):
        lifts = [f for f in self.data["lifts"] if f["shape"].geom_type == "LineString"]
        self.line(lifts, "#ffffff", 3.2, alpha=0.8)
        self.line(lifts, LIFT, 1.5)
        for lift in lifts:
            ends = self.points(lift["shape"])
            for x, y in (ends[0], ends[-1]):
                self.canvas.drawCircle(x, y, 2.6 * self.size, self.paint("#ffffff"))
                self.canvas.drawCircle(x, y, 1.8 * self.size, self.paint(LIFT))

    def names(self):
        rank = {"town": 0, "village": 1, "hamlet": 2}
        for place in sorted(self.data["places"], key=lambda f: rank.get(f["kind"], 9)):
            if place["kind"] in ("town", "village") or (place["kind"] == "hamlet" and self.zoom >= 13):
                self.write(place["name"], self.points(place["shape"])[0], INK,
                           13 if place["kind"] != "hamlet" else 10, bold=place["kind"] != "hamlet")
        if self.zoom < 12:
            return
        peaks = [f for f in self.data["land"] if f["kind"] in ("peak", "saddle") and f["name"]]
        for peak in sorted(peaks, key=lambda f: -(f["height"] or 0)):
            x, y = self.points(peak["shape"])[0]
            text = f"{peak['name']} {peak['height']}" if peak["height"] else peak["name"]
            if self.write(text, (x, y - 8 * self.size), ROCK_INK, 9) and peak["kind"] == "peak":
                side = 3 * self.size
                mark = skia.Path().addPoly(
                    [skia.Point(x - side, y + side * 0.8), skia.Point(x, y - side), skia.Point(x + side, y + side * 0.8)], True)
                self.canvas.drawPath(mark, self.paint(ROCK_INK))
        if self.zoom < 13:
            return
        for lift in self.data["lifts"]:
            if lift["shape"].geom_type == "LineString":
                self.write_along(lift, LIFT)
        written = {}
        runs = [f for f in self.data["use"] if f["kind"] == "downhill" and f["shape"].geom_type == "LineString"]
        for run in sorted(runs, key=lambda f: -f["shape"].length):
            middle = run["shape"].interpolate(0.5, normalized=True)
            others = written.setdefault(run["name"], [])
            # A run is often mapped in many pieces, so don't name each of them
            if all(middle.distance(other) > 0.008 for other in others):
                if self.write_along(run, PISTES.get(run["difficulty"], OTHER_PISTE)):
                    others.append(middle)

    # Parts

    def points(self, shape):
        longitude, latitude = np.asarray(shape.coords)[:, :2].T
        x, y = position(longitude, latitude, self.zoom)
        return np.stack([x - self.left, y - self.top], axis=1).tolist()

    def paint(self, colour, alpha=1.0):
        paint = skia.Paint(Color=skia.Color(*bytes.fromhex(colour[1:])), AntiAlias=True)
        paint.setAlphaf(alpha)
        return paint

    def stroke(self, colour, width, alpha=1.0, dash=None):
        paint = self.paint(colour, alpha)
        paint.setStyle(skia.Paint.kStroke_Style)
        paint.setStrokeWidth(width * self.size)
        paint.setStrokeJoin(skia.Paint.kRound_Join)
        paint.setStrokeCap(skia.Paint.kButt_Cap if dash else skia.Paint.kRound_Cap)
        if dash:
            paint.setPathEffect(skia.DashPathEffect.Make([d * self.size for d in dash], 0))
        return paint

    def fill(self, features, colour, alpha=1.0):
        path = skia.Path()
        path.setFillType(skia.PathFillType.kEvenOdd)
        for shape in (part for f in features for part in shapely.get_parts(f["shape"])):
            if shape.geom_type == "Polygon":
                for ring in (shape.exterior, *shape.interiors):
                    path.addPoly([skia.Point(*p) for p in self.points(ring)], True)
        self.canvas.drawPath(path, self.paint(colour, alpha))

    def line(self, features, colour, width, alpha=1.0, dash=None):
        path = skia.Path()
        for shape in (part for f in features for part in shapely.get_parts(f["shape"])):
            if shape.geom_type == "LineString":
                path.addPoly([skia.Point(*p) for p in self.points(shape)], False)
        self.canvas.drawPath(path, self.stroke(colour, width, alpha, dash))

    def write_along(self, feature, colour):
        if not feature["name"]:
            return False
        length = feature["shape"].length
        ends = [feature["shape"].interpolate(length / 2 + side * min(length / 3, 0.001)) for side in (-1, 1)]
        (x1, y1), (x2, y2) = (self.points(p)[0] for p in ends)
        angle = math.degrees(math.atan2(y2 - y1, x2 - x1))
        angle = angle - 180 if angle > 90 else angle + 180 if angle < -90 else angle
        return self.write(feature["name"], ((x1 + x2) / 2, (y1 + y2) / 2), colour, 9.5, bold=True, angle=angle)

    def write(self, text, middle, colour, points, bold=False, angle=0):
        """Unless it would cover other writing or be cut off"""
        if not text:
            return False
        face = skia.Typeface("Inter", skia.FontStyle.Bold() if bold else skia.FontStyle.Normal())
        # Writing shrinks less than the rest of the map
        font = skia.Font(face, points * 2 * (0.75 + self.size / 9))
        width, height = font.measureText(text), font.getSize()
        turn = math.radians(angle)
        across = (abs(width * math.cos(turn)) + abs(height * math.sin(turn))) / 2
        down = (abs(width * math.sin(turn)) + abs(height * math.cos(turn))) / 2
        x, y = middle
        box = (x - across, y - down, x + across, y + down)
        if box[0] < 4 or box[1] < 4 or box[2] > self.width - 4 or box[3] > self.height - 4:
            return False
        if any(box[0] < b[2] and box[2] > b[0] and box[1] < b[3] and box[3] > b[1] for b in self.taken):
            return False
        self.taken.append(box)
        self.canvas.save()
        self.canvas.translate(x, y)
        self.canvas.rotate(angle)
        edge = self.paint("#ffffff", 0.9)
        edge.setStyle(skia.Paint.kStroke_Style)
        edge.setStrokeWidth(height * 0.3)
        edge.setStrokeJoin(skia.Paint.kRound_Join)
        for paint in (edge, self.paint(colour)):
            self.canvas.drawString(text, -width / 2, height * 0.36, font, paint)
        self.canvas.restore()
        return True


# ── Tiles ─────────────────────────────────────────────────────────────────

def tiles(area, data):
    for zoom in range(MIN_ZOOM, MAX_ZOOM + 1):
        picture = Picture(area, zoom, data)
        pixels = Image.fromarray(picture.draw())
        for x in range(picture.left // TILE, math.ceil((picture.left + picture.width) / TILE)):
            for y in range(picture.top // TILE, math.ceil((picture.top + picture.height) / TILE)):
                tile = Image.new("RGBA", (TILE, TILE))
                tile.paste(pixels, (picture.left - x * TILE, picture.top - y * TILE))
                yield (zoom, x, y), tile


def main():
    target = Path(sys.argv[1])
    wanted = [(theme, area) for area in AREAS for theme in THEMES]
    with ThreadPoolExecutor(6) as pool:
        loaded = dict(zip(wanted, pool.map(lambda w: [prepared(r) for r in load(THEMES[w[0]], w[1])], wanted)))

    made = {}
    for area in AREAS:
        data = {theme: loaded[theme, area] for theme in THEMES}
        data["lifts"] = [f for f in data["lifts"] if f["kind"] in LIFTS]
        for key, tile in tiles(area, data):
            # The areas share a tile when zoomed out
            made[key] = Image.alpha_composite(made[key], tile) if key in made else tile

    target.unlink(missing_ok=True)
    database = sqlite3.connect(target)
    database.execute("CREATE TABLE metadata (name TEXT, value TEXT)")
    database.execute("CREATE TABLE tiles (zoom_level INTEGER, tile_column INTEGER, tile_row INTEGER, tile_data BLOB)")
    database.execute("CREATE UNIQUE INDEX tile_index ON tiles (zoom_level, tile_column, tile_row)")
    database.executemany("INSERT INTO metadata VALUES (?, ?)", {
        "name": "SkiTAK piste map",
        "format": "webp",
        "type": "baselayer",
        "minzoom": str(MIN_ZOOM),
        "maxzoom": str(MAX_ZOOM),
        "bounds": ",".join(str(f(a[i] for a in AREAS)) for i, f in enumerate((min, min, max, max))),
        "attribution": "© OpenStreetMap contributors (ODbL), Overture Maps Foundation, IGN, Regione Piemonte (CC BY 4.0)",
    }.items())
    for (zoom, x, y), tile in sorted(made.items()):
        data = io.BytesIO()
        tile.save(data, "WEBP", quality=70, method=6)
        database.execute("INSERT INTO tiles VALUES (?, ?, ?, ?)", (zoom, x, 2 ** zoom - 1 - y, data.getvalue()))
    database.commit()
    database.execute("VACUUM")
    print(f"{len(made)} tiles, {target.stat().st_size / 1e6:.1f} MB")


if __name__ == "__main__":
    main()
