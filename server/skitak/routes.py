"""
Routes that people draw or upload, and who can see each one.

A route is private to its owner, shared with teams and people, or public, which
means everyone on this server. _CAN_SEE below is the only place that decides.
Admins see what teams share, as with chat, but not what one person shares with
another. Only the owner can change a route. Admins can remove a public one.

GPX files are read and made by the app and the website, so the server only ever
gets a name and a line.

The SkiTAK app sends and gets events of type ROUTES:

  <save id name public line><team id/><person id/></save>
  <delete id/>
  <ask/> with <has id v/> for each route it has. The answer lists who it can
      share with and each route it may see, then sends those that are new to it

When a route or someone's teams change, the phones concerned are told only to ask again. So a
phone that was out of signal needs nothing special: it asks when it connects.

Other TAK apps get routes shared with their person or team as ordinary TAK
routes, if they are connected at the time.
"""
from __future__ import annotations

import json
import uuid
from typing import Any
from xml.sax.saxutils import escape, quoteattr

from flask import Blueprint, jsonify, request
from flask_security import current_user
from opentakserver.extensions import db
from sqlalchemy import text

from . import sharing
from .access import admin_required
from .common import parse_uuid
from .direct_messages import PHONES, phone_queue
from .visibility import EVERYONE, NO_TEAM

bp = Blueprint("skitak_routes", __name__, url_prefix="/api/skitak/routes")

ROUTES = "t-x-skitak-routes"
# The app thins a line to this. An event then fits in one 16 kB TLS record, and
# OTS can lose the start of one that doesn't.
MAX_POINTS = 400
MAX_ROUTES_EACH = 100
MAX_SHOWN = 200
MAX_TAK_POINTS = 100  # a TAK route takes about 130 characters a point

# For route r and account :me, which can read :groups
_CAN_SEE = f"""(
    r.user_id = :me OR r.is_public OR :me = ANY(r.people)
    OR r.teams && CAST(:groups AS text[])
    OR ('{EVERYONE}' = ANY(CAST(:groups AS text[])) AND r.teams <> '{{}}')
)"""


class RouteError(ValueError):
    pass


# ── Who can see what ──────────────────────────────────────────────────────

def visible(db_session, user_id: int) -> list[dict[str, Any]]:
    """The routes an account may see: its own first, then the newest."""
    if not _is_active(db_session, user_id):
        return []
    groups = sharing._groups(db_session, user_id, "OUT")
    names = {t["id"]: t["name"] for t in sharing.writable_teams(db_session, user_id)}
    people = dict(db_session.execute(text("""
        SELECT u.id, COALESCE(c.display_name, u.username) FROM "user" u
        LEFT JOIN skitak_clients c ON c.callsign = u.username
    """)).all())
    rows = db_session.execute(
        text(f"""
            SELECT r.*, CAST(EXTRACT(EPOCH FROM updated_at) * 1000 AS bigint) AS version
            FROM skitak_saved_routes r WHERE {_CAN_SEE}
            ORDER BY r.user_id = :me DESC, r.updated_at DESC LIMIT :limit
        """),
        {"me": user_id, "groups": list(groups), "limit": MAX_SHOWN},
    ).all()
    routes = []
    for r in rows:
        own = r.user_id == user_id
        # Others aren't told who else has it
        to = [names[t] for t in r.teams if t in names]
        if own:
            to += [people[p] for p in r.people if p in people]
        elif user_id in r.people:
            to.append("you")
        routes.append({
            "id": str(r.id), "version": r.version, "name": r.name, "points": r.points,
            "is_public": r.is_public, "own": own, "by": people.get(r.user_id, "Someone"), "to": to,
            "teams": r.teams if own else [], "people": r.people if own else [],
        })
    return routes


def choices(db_session, user_id: int) -> tuple[list[dict], list[dict]]:
    """The teams and people an account can share a route with: those it can message."""
    teams = [t for t in sharing.writable_teams(db_session, user_id)
             if t["id"] not in ("", EVERYONE, sharing.INSTRUCTORS)]
    people = db_session.execute(
        text("""
            SELECT DISTINCT u.id, COALESCE(c.display_name, u.username) AS name
            FROM groups_users writes
            JOIN groups_users reads ON reads.group_id = writes.group_id
                 AND reads.direction = 'OUT' AND reads.enabled
            JOIN "user" u ON u.id = reads.user_id AND u.active AND u.id <> :me
            LEFT JOIN skitak_clients c ON c.callsign = u.username
            WHERE writes.user_id = :me AND writes.direction = 'IN' AND writes.enabled
            ORDER BY name
        """),
        {"me": user_id},
    ).mappings()
    return teams, [dict(p) for p in people]


def _is_active(db_session, user_id: int) -> bool:
    return bool(db_session.execute(
        text('SELECT active FROM "user" WHERE id = :id'), {"id": user_id}).scalar())


def _phones(db_session, route) -> dict[tuple[int, str], bool]:
    """{(account, phone): whether it was shared with them, and isn't only public}"""
    if route is None:
        return {}
    return {(p.user_id, p.uid): p.is_shared for p in db_session.execute(
        text(f"""
            SELECT * FROM (
                SELECT p.user_id, p.uid, :public AS is_public,
                       p.user_id = :owner OR p.user_id = ANY(:people) OR EXISTS (
                           SELECT 1 FROM groups_users gu JOIN groups g ON g.id = gu.group_id
                           WHERE gu.user_id = p.user_id AND gu.direction = 'OUT' AND gu.enabled
                             AND (g.name = ANY(:teams) OR (g.name = :everyone AND :has_teams))
                       ) AS is_shared
                FROM {PHONES} p JOIN "user" u ON u.id = p.user_id AND u.active
            ) p WHERE is_public OR is_shared
        """),
        {"public": route.is_public, "owner": route.user_id, "people": route.people,
         "teams": route.teams, "has_teams": bool(route.teams), "everyone": EVERYONE},
    )}


# ── Changing them ─────────────────────────────────────────────────────────

def save(db_session, user_id: int, route: dict[str, Any]) -> list[sharing.Delivery]:
    """Add a route, or change one's name, line or audience. Teams and people that
    the owner can't message, or no longer can, are left out."""
    route_id = parse_uuid(str(route.get("id") or uuid.uuid4()))
    name = sharing._clean(route.get("name"))[:sharing.MAX_NAME_LENGTH]
    if not route_id or not name:
        raise RouteError("A route needs a name")
    points = _line(route.get("points"))
    teams, people = choices(db_session, user_id)
    before = _find(db_session, route_id)
    if before is None:
        count = db_session.execute(
            text("SELECT COUNT(*) FROM skitak_saved_routes WHERE user_id = :me"), {"me": user_id}
        ).scalar_one()
        if count >= MAX_ROUTES_EACH:
            raise RouteError(f"You already have {MAX_ROUTES_EACH} routes. Delete one first.")
    saved = db_session.execute(
        text("""
            INSERT INTO skitak_saved_routes (id, user_id, name, points, is_public, teams, people)
            VALUES (:id, :me, :name, CAST(:points AS jsonb), :public, :teams, :people)
            ON CONFLICT (id) DO UPDATE
            SET name = EXCLUDED.name, points = EXCLUDED.points, is_public = EXCLUDED.is_public,
                teams = EXCLUDED.teams, people = EXCLUDED.people, updated_at = clock_timestamp()
            WHERE skitak_saved_routes.user_id = EXCLUDED.user_id
        """),
        {
            "id": route_id, "me": user_id, "name": name, "points": json.dumps(points),
            "public": route.get("is_public") is True,
            "teams": [t["id"] for t in teams if t["id"] in _list(route.get("teams"))],
            "people": [p["id"] for p in people if p["id"] in _list(route.get("people"))],
        },
    ).rowcount
    db_session.commit()
    if not saved:
        raise RouteError("Only its owner can change a route")
    return _tell(db_session, before, _find(db_session, route_id))


def delete(db_session, user_id: int, route_id: str) -> list[sharing.Delivery] | None:
    """None if there is no such route, or this account may not remove it."""
    route = _find(db_session, parse_uuid(route_id))
    is_admin = NO_TEAM in sharing._groups(db_session, user_id, "IN")  # only they can write to it
    if route is None or not (route.user_id == user_id or (route.is_public and is_admin)):
        return None
    deliveries = _tell(db_session, route, None)
    db_session.execute(text("DELETE FROM skitak_saved_routes WHERE id = :id"), {"id": route.id})
    db_session.commit()
    return deliveries


def _find(db_session, route_id: uuid.UUID | None):
    return db_session.execute(
        text("SELECT * FROM skitak_saved_routes WHERE id = :id"), {"id": route_id}
    ).first()


def _list(value) -> list:
    return value if isinstance(value, list) else []


def _line(points) -> list[list[float]]:
    """[[lat, lon], ...], or with a height in metres as the third number."""
    if not isinstance(points, list) or not 2 <= len(points) <= MAX_POINTS:
        raise RouteError(f"A route needs 2 to {MAX_POINTS} points")
    line = []
    for point in points:
        if not isinstance(point, list) or len(point) not in (2, 3) or not sharing._is_place(*point[:2]):
            raise RouteError("A point isn't a place on the map")
        place = [round(float(point[0]), 5), round(float(point[1]), 5)]
        if len(point) == 3:
            try:
                height = float(point[2])
            except (TypeError, ValueError):
                height = float("nan")
            if not -500 <= height <= 9000:
                raise RouteError("A height isn't possible")
            place.append(round(height))
        line.append(place)
    return line


def _tell(db_session, before, after) -> list[sharing.Delivery]:
    """Everyone who could see a route, or now can, hears that it changed."""
    old, new = _phones(db_session, before), _phones(db_session, after)
    app, added, removed = set(), set(), set()
    for phone in old.keys() | new.keys():
        queue = phone_queue(*phone)
        if phone[1].startswith("SKITAK-IOS-"):
            app.add(queue)
        elif phone[1].startswith("SKITAK-"):
            pass  # the website asks by itself
        elif new.get(phone):
            added.add(queue)
        elif old.get(phone):
            removed.add(queue)
    deliveries = _ask_again(app)
    if added:
        deliveries += sharing._deliver(set(), added, _tak_route(after), sharing.SERVER_UID)
    if removed:
        deliveries += sharing._deliver(set(), removed, sharing._event(str(uuid.uuid4()), sharing.REMOVE, (
            f'<link uid="{_tak_uid(before)}" relation="p-p" type="b-m-r"/><__forcedelete/>'
        )), sharing.SERVER_UID)
    return deliveries


def _ask_again(queues: set[str]) -> list[sharing.Delivery]:
    return sharing._deliver(
        set(), queues, sharing._event(str(uuid.uuid4()), ROUTES, "<changed/>"), sharing.SERVER_UID)


def teams_changed(accounts: set[int]) -> None:
    """Their phones may now see other routes. Those that miss this ask when they next connect."""
    sharing._publish(_ask_again({phone_queue(p.user_id, p.uid) for p in db.session.execute(
        text(f"SELECT * FROM {PHONES} p WHERE user_id = ANY(:accounts) AND uid LIKE 'SKITAK-IOS-%'"),
        {"accounts": list(accounts)},
    )}))


# ── The app ───────────────────────────────────────────────────────────────

def from_phone(db_session, user_id: int | None, uid: str, event) -> list[sharing.Delivery]:
    if user_id is None or not _is_active(db_session, user_id):
        return []
    if event.find("ask"):
        has = {h.get("id"): h.get("v") for h in event.find_all("has")}
        return _answer(db_session, user_id, phone_queue(user_id, uid), has)
    _forget_event(db_session, event.get("uid"))
    if found := event.find("save"):
        try:
            return save(db_session, user_id, {
                "id": found.get("id"),
                "name": found.get("name"),
                "is_public": found.get("public") == "1",
                "points": [point.split(",") for point in found.get("line", "").split()],
                "teams": [t.get("id") for t in found.find_all("team")],
                "people": [int(p["id"]) for p in found.find_all("person") if p.get("id", "").isdecimal()],
            })
        except RouteError:
            return []  # the app goes on showing it as not saved
    if found := event.find("delete"):
        return delete(db_session, user_id, found.get("id", "")) or []
    return []


def _forget_event(db_session, uid: str) -> None:
    """OTS logs every event for good. Deleting a route has to delete it, so don't
    leave a copy there. It is among the newest."""
    db_session.execute(
        text("""
            UPDATE cot SET xml = '' WHERE type = :type AND uid = :uid
              AND id > (SELECT MAX(id) FROM cot) - 1000
        """),
        {"type": ROUTES, "uid": uid},
    )
    db_session.commit()


def _answer(db_session, user_id: int, queue: str, has: dict[str, str]) -> list[sharing.Delivery]:
    teams, people = choices(db_session, user_id)
    routes = visible(db_session, user_id)
    listed = "".join(
        [f"<team id={quoteattr(t['id'])} name={quoteattr(t['name'])} color={quoteattr(t['color'])}/>"
         for t in teams]
        + [f'<person id="{p["id"]}" name={quoteattr(p["name"])}/>' for p in people]
        + [f'<has id="{r["id"]}" v="{r["version"]}"/>' for r in routes]
    )
    # The routes first, so that the list never names one the phone doesn't have yet
    events = [_route_xml(r) for r in routes if has.get(r["id"]) != str(r["version"])]
    return [
        sharing.Delivery("dms", [queue], sharing._event(str(uuid.uuid4()), ROUTES, detail), sharing.SERVER_UID)
        for detail in [*events, f"<routes>{listed}</routes>"]
    ]


def _route_xml(r: dict[str, Any]) -> str:
    line = " ".join(",".join(map(str, point)) for point in r["points"])
    shared = "".join(
        [f"<team id={quoteattr(t)}/>" for t in r["teams"]] + [f'<person id="{p}"/>' for p in r["people"]])
    return (
        f'<route id="{r["id"]}" v="{r["version"]}" name={quoteattr(r["name"])} by={quoteattr(r["by"])}'
        f' to={quoteattr(", ".join(r["to"]))} own="{int(r["own"])}" public="{int(r["is_public"])}"'
        f' line="{line}">{shared}</route>'
    )


# ── Other TAK apps ────────────────────────────────────────────────────────

def _tak_uid(route) -> str:
    return f"skitak-route-{route.id}"


def _tak_route(route) -> str:
    """One checkpoint for each point, thinned out because TAK's form is so long."""
    points = route.points
    if len(points) > MAX_TAK_POINTS:
        step = (len(points) - 1) / (MAX_TAK_POINTS - 1)
        points = [points[round(i * step)] for i in range(MAX_TAK_POINTS)]
    uid = _tak_uid(route)
    links = "".join(
        f'<link uid="{uid}.{i}" callsign="CP{i + 1}" type="b-m-p-c"'
        f' point="{",".join(map(str, [*point, 0][:3]))}"/>'
        for i, point in enumerate(points)
    )
    return sharing._event(uid, "b-m-r", (
        f"<contact callsign={quoteattr(route.name)}/>"
        '<link_attr planningmethod="Infil" color="-16776961" method="Walking" prefix="CP"'
        ' type="On Foot" stroke="-16776961" direction="Infil" routetype="Primary"'
        f' order="Ascending Check Points"/>{links}<__routeinfo><__navcues/></__routeinfo>'
        f"<remarks>{escape(f'SkiTAK route: {route.name}')}</remarks>"
    ), *points[0][:2])


# ── The website ───────────────────────────────────────────────────────────

@bp.get("")
@admin_required
def list_routes():
    teams, people = choices(db.session, current_user.id)
    return jsonify({"routes": visible(db.session, current_user.id), "teams": teams, "people": people})


@bp.post("")
@admin_required
def save_route():
    body = request.get_json(force=True)
    if not isinstance(body, dict):
        return jsonify({"error": "Expected a JSON object"}), 400
    try:
        sharing._publish(save(db.session, current_user.id, body))
    except RouteError as e:
        return jsonify({"error": str(e)}), 400
    return jsonify({"status": "saved"}), 201


@bp.delete("/<route_id>")
@admin_required
def delete_route(route_id: str):
    deliveries = delete(db.session, current_user.id, route_id)
    if deliveries is None:
        return jsonify({"error": "Route not found"}), 404
    sharing._publish(deliveries)
    return jsonify({"status": "deleted"})
