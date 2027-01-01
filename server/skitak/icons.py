"""
The pictures on shared points, so that they look the same in every app.

TAK apps don't send a point's picture, only where to find it: a set that the app
already has, and a file in it. OTS keeps the sets that TAK apps come with in its
`icons` table, which it fills when it first starts. The website and the SkiTAK
app get the pictures from here, so neither has to carry the sets.

A point with no such picture is either one of four standard shapes, drawn in
icons/*.png (friendly, hostile, neutral, unknown), or a coloured spot.
"""
from __future__ import annotations

from pathlib import Path

from sqlalchemy import text

_GOOGLE = "f7f71666-8b28-4b57-9fbb-e38e61d33b79/Google/"
_SHAPE = "COT_MAPPING_2525B/"
_SHAPES = {"f": "f", "a": "f", "n": "n", "h": "h", "s": "h", "j": "h", "k": "h"}

# What the website and the SkiTAK app offer. All are in a set that TAK apps have.
CHOICES = [{"path": f"{_GOOGLE}{file}.png", "name": name} for file, name in [
    ("flag", "Meeting point"), ("dining", "Food"), ("caution", "Hazard"), ("hospitals", "First aid"),
    ("toilets", "Toilets"), ("ski", "Skiing"), ("bus", "Bus"), ("lodging", "Lodging"),
]]


def icon_path(event_type: str, usericon: str | None) -> str | None:
    """Where a point's picture is, or None for a spot. CoTEvent.swift does the same."""
    if usericon and usericon.lower().endswith(".png"):
        return usericon
    return _SHAPE + event_type[:3] if event_type.startswith("a-") else None


def spot_color(argb: str | None) -> str:
    """CSS for TAK's colour, a signed 32-bit number. Orange if there is none."""
    try:
        return f"#{int(argb) & 0xFFFFFF:06x}"
    except (TypeError, ValueError):
        return "#f59e0b"


def picture(db_session, path: str) -> bytes:
    """A PNG. As in TAK apps, one we don't have gets the shape for "unknown"."""
    parts = path.split("/")
    found = len(parts) == 3 and db_session.execute(
        text("SELECT bitmap FROM icons WHERE iconset_uid = :set AND filename = :file LIMIT 1"),
        {"set": parts[0], "file": parts[2]},
    ).scalar()
    shape = _SHAPES.get(path.removeprefix(_SHAPE)[2:3], "u") if path.startswith(_SHAPE) else "u"
    return found or (Path(__file__).parent / "icons" / f"a-{shape}.png").read_bytes()
