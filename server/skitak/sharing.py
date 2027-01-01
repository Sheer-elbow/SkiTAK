"""
Team chat and shared points.

Phones send these as ordinary TAK events (GeoChat, map markers), so iTAK, TAK
Aware, the SkiTAK app and the website all understand each other. OTS would pass
them on but forget them. docker/teams/patch.py hands every event to route()
first, which decides who gets it and keeps it for KEEP_DAYS:

  - without a <dest>, it goes to all the sender's teams, as TAK apps expect
  - <dest group="..."> picks one team. Only the SkiTAK app and website send it
  - <dest group="skitak-instructors"> is for the instructors of the sender's
    teams, or of every team if an admin sends it
  - <dest uid="..."> or <dest callsign="..."> is a direct message

The last two go to people's phones and not to a group, so admins don't get them.

A phone that has been out of signal asks for what it missed by sending an event
of type SYNC. It gets the teams it can write to, then everything kept for it. If
that event lists icons, it gets their pictures instead (see icons.py).

Each item keeps its audience: the OTS groups, or the phones' queues, that it was
sent to. Reading back uses the same groups as live delivery, so the rules in
visibility.py decide both.
"""
from __future__ import annotations

import base64
import json
import re
import uuid
import xml.etree.ElementTree as ET
from datetime import datetime, timedelta, timezone
from typing import NamedTuple
from xml.sax.saxutils import escape, quoteattr

import pika
from bs4 import BeautifulSoup
from flask import Blueprint, Response, current_app, jsonify, request
from flask_security import current_user
from opentakserver.extensions import db
from sqlalchemy import text

from . import icons, routes, sos
from .access import admin_required
from .direct_messages import PHONES, instructor_queues, phone_queue, queues_to_message
from .visibility import EVERYONE, GROUP_PREFIX, NO_TEAM

bp = Blueprint("skitak_sharing", __name__, url_prefix="/api/skitak/shared")

KEEP_DAYS = 7
KEEP = timedelta(days=KEEP_DAYS)
MAX_EVENT_LENGTH = 20_000  # one huge event would be sent to every phone again and again
MAX_TEXT_LENGTH = 250      # OTS stores 255
MAX_NAME_LENGTH = 64
MAX_PICTURES = 50
SYNC = "t-x-skitak"
REMOVE = "t-x-d-d"
SERVER_UID = "skitak-server"
INSTRUCTORS = f"{GROUP_PREFIX}instructors"  # a choice of who to send to, not an OTS group
ROOM = "All Chat Rooms"  # the one that every TAK app has

# Markers, but not the pointers and cameras that move all the time
_POINT_TYPE = re.compile(r"b-m-p-(?!s-p-)|a-[a-z]-[A-Z]")


class Delivery(NamedTuple):
    exchange: str    # "groups" or "dms"
    keys: list[str]
    cot: str
    sender: str      # OTS doesn't deliver a phone's own events back to it


# ── From phones ───────────────────────────────────────────────────────────

def route(db_session, user_id: int | None, uid: str, event) -> list[Delivery] | None:
    """
    Where an event goes, or None to leave it to OTS: positions and alerts, which
    go to the sender's groups. The account comes from the phone's certificate.
    """
    if event.get("type") == SYNC:
        if user_id is None:
            return []
        if paths := [i.get("path", "") for i in event.find_all("icon")]:
            return _pictures(db_session, phone_queue(user_id, uid), paths[:MAX_PICTURES])
        return _catch_up(db_session, user_id, uid)
    if event.get("type") == routes.ROUTES:
        return routes.from_phone(db_session, user_id, uid, event)
    if event.get("type") == sos.CLEAR:
        return sos.clear_from_phone(db_session, user_id, uid, event) if user_id else []
    if event.find("emergency") and not sos.may_pass(db_session, uid, event):
        return []

    dests = [d.attrs for d in event.find_all("dest")]
    kind = _kind(event, uid)
    if user_id is None:
        return [] if dests else None

    if event.get("type") == REMOVE:
        links = [link.get("uid") for link in event.find_all("link")]
        for item in _find(db_session, links):
            # Only whoever shared a point can take it away
            return _remove(db_session, item) if item.user_id == user_id else []

    if kind is None and not dests:
        return None

    writable = _groups(db_session, user_id, "IN")
    if dests:
        groups = {d["group"] for d in dests if d.get("group")} & writable
        if groups:
            groups.add(EVERYONE)
        queues = queues_to_message(db_session, user_id, [d for d in dests if not d.get("group")])
        if any(d.get("group") == INSTRUCTORS for d in dests):
            queues |= instructor_queues(db_session, user_id, writable)
    else:
        groups, queues = writable, set()
    if not groups and not queues:
        return []

    cot = str(event)
    is_new = True
    if kind:
        point = event.find("point")
        if len(cot) > MAX_EVENT_LENGTH or (
            kind == "point" and not (point and _is_place(point.get("lat"), point.get("lon")))
        ):
            return []
        is_new = _keep(db_session, event["uid"], kind, user_id, groups | queues, cot)
        if not is_new and not any(i.user_id == user_id for i in _find(db_session, [event["uid"]])):
            return []  # someone else's
    deliveries = []
    if is_new and kind == "chat":
        deliveries = _deliver(groups, set(), cot, uid)
        room = event.find("__chat").get("id")
        for queue in sorted(queues):
            owner, phone = queue.split(".", 1)
            # In the room for all, a reply from iTAK would go to all of someone's teams.
            # And a chat with one of a person's phones must look like one with each of them.
            direct = room == ROOM or phone_queue(owner, room) in queues
            deliveries += _deliver(set(), {queue}, _as_direct(cot, phone) if direct else cot, uid)
    elif is_new:
        deliveries = _deliver(groups, queues, cot, uid)
    if event.find("__skitak"):
        # The SkiTAK app shows a message as sent once its own copy comes back
        deliveries += _deliver(set(), {phone_queue(user_id, uid)}, cot, SERVER_UID)
    return deliveries


def send(channel, deliveries: list[Delivery], ttl: str | None) -> None:
    for d in deliveries:
        channel.basic_publish(
            exchange=d.exchange,
            routing_key=d.keys[0],
            body=json.dumps({"uid": d.sender, "cot": d.cot}),
            # With CC, RabbitMQ gives one copy to a phone that is in two of the groups
            properties=pika.BasicProperties(expiration=ttl, headers={"CC": d.keys[1:]}),
        )


def writable_teams(db_session, user_id: int) -> list[dict[str, str]]:
    """The choices for "send to". An empty ID means no <dest>: all of them."""
    groups = _groups(db_session, user_id, "IN")
    teams = [dict(row) for row in db_session.execute(
        text("""
            SELECT DISTINCT ON (lower(name), id) id, name, color FROM (
                SELECT :prefix || left(id::text, 8) AS id, name, color FROM skitak_saved_teams
                UNION ALL
                SELECT :prefix || left(id::text, 8), name, color FROM skitak_teams
            ) t WHERE id = ANY(:groups) ORDER BY lower(name), id
        """),
        {"prefix": GROUP_PREFIX, "groups": list(groups)},
    ).mappings()]
    if instructor_queues(db_session, user_id, groups):
        teams.append({"id": INSTRUCTORS, "name": "Instructors", "color": "White"})
    if NO_TEAM in groups:  # only admins can write to it
        teams.append({"id": "", "name": "Everyone", "color": "White"})
    return teams or [{"id": EVERYONE, "name": "Admins", "color": "White"}]


def _people(db_session) -> list:
    """Everyone with a phone or the website: their account's ID, name and phones' IDs."""
    return db_session.execute(text(f"""
        SELECT u.id, COALESCE(c.display_name, u.username) AS name, array_agg(p.uid) AS uids
        FROM {PHONES} p
        JOIN "user" u ON u.id = p.user_id AND u.active
        LEFT JOIN skitak_clients c ON c.callsign = u.username
        GROUP BY u.id, c.display_name, u.username
        ORDER BY lower(COALESCE(c.display_name, u.username))
    """)).all()


def _as_direct(cot: str, phone: str) -> str:
    """The same message, for a TAK app to show as a chat with its sender."""
    event = BeautifulSoup(cot, "xml").event
    chat, group = event.find("__chat"), event.find("chatgrp")
    chat["id"] = chat["chatroom"] = phone
    if group:
        group["id"] = group["uid1"] = phone
    if event.remarks:
        event.remarks["to"] = phone
    return str(event)


def _kind(event, uid: str) -> str | None:
    if event.get("type") == "b-t-f" and event.find("__chat"):
        return "chat"
    contact = event.find("contact")
    is_person = event.find("takv") or (contact and contact.get("endpoint")) or event["uid"] == uid
    return "point" if _POINT_TYPE.match(event.get("type", "")) and not is_person else None


def _is_place(lat, lon) -> bool:
    try:
        return abs(float(lat)) <= 85 and abs(float(lon)) <= 180  # false for NaN too
    except (TypeError, ValueError):
        return False


def _groups(db_session, user_id: int, direction: str) -> set[str]:
    return set(db_session.execute(
        text("""
            SELECT g.name FROM groups_users gu JOIN groups g ON g.id = gu.group_id
            WHERE gu.user_id = :user_id AND gu.direction = :direction AND gu.enabled
        """),
        {"user_id": user_id, "direction": direction},
    ).scalars())


def _deliver(groups: set[str], queues: set[str], cot: str, sender: str) -> list[Delivery]:
    keys = {"groups": sorted(f"{g}.OUT" for g in groups), "dms": sorted(queues)}
    return [Delivery(exchange, k, cot, sender) for exchange, k in keys.items() if k]


def _catch_up(db_session, user_id: int, uid: str) -> list[Delivery]:
    queue = phone_queue(user_id, uid)
    readable = _groups(db_session, user_id, "OUT")
    items = _kept(db_session, readable | {queue}, user_id)
    teams = "".join(
        f'<team id={quoteattr(t["id"])} name={quoteattr(t["name"])} color={quoteattr(t["color"])}/>'
        for t in writable_teams(db_session, user_id)
    )
    # The points that still exist, so the phone can drop any removed meanwhile
    points = "".join(f"<item uid={quoteattr(i.uid)}/>" for i in items if i.kind == "point")
    choices = "".join(
        f'<choice path={quoteattr(c["path"])} name={quoteattr(c["name"])}/>' for c in icons.CHOICES
    )
    open_sos, cleared = sos.catch_up(db_session, user_id, uid, readable)
    answer = _event("skitak-teams", SYNC, teams + points + choices + open_sos)
    return [Delivery("dms", [queue], cot, SERVER_UID) for cot in [answer, *cleared, *(i.cot for i in items)]]


def _pictures(db_session, queue: str, paths: list[str]) -> list[Delivery]:
    cot = _event("skitak-pictures", SYNC, "".join(
        f'<icon path={quoteattr(path)} png="{base64.b64encode(icons.picture(db_session, path)).decode()}"/>'
        for path in set(paths)
    ))
    return [Delivery("dms", [queue], cot, SERVER_UID)]


# ── What is kept ──────────────────────────────────────────────────────────

def _keep(db_session, uid, kind, user_id, audience, cot) -> bool:
    """False if it was there already. A point can be moved, but only by its owner."""
    db_session.execute(
        text("DELETE FROM skitak_shared WHERE sent_at < NOW() - make_interval(days => :days)"),
        {"days": KEEP_DAYS},
    )
    kept = db_session.execute(
        text("""
            INSERT INTO skitak_shared (uid, kind, user_id, audience, cot)
            VALUES (:uid, :kind, :user_id, :audience, :cot)
            ON CONFLICT (uid) DO UPDATE
            SET audience = EXCLUDED.audience, cot = EXCLUDED.cot, sent_at = NOW()
            WHERE skitak_shared.kind = 'point' AND EXCLUDED.kind = 'point'
              AND skitak_shared.user_id = EXCLUDED.user_id
        """),
        {"uid": uid, "kind": kind, "user_id": user_id, "audience": sorted(audience), "cot": cot},
    ).rowcount
    db_session.commit()
    return kept == 1


def _kept(db_session, audience: set[str], user_id: int):
    """The newest 200 messages and 200 points for this audience, oldest first."""
    return db_session.execute(
        text("""
            SELECT s.*, u.username, c.display_name
            FROM (
                SELECT *, row_number() OVER (PARTITION BY kind ORDER BY sent_at DESC) AS n
                FROM skitak_shared
                WHERE (audience && CAST(:audience AS text[]) OR user_id = :user_id)
                  AND sent_at > NOW() - make_interval(days => :days)
            ) s
            LEFT JOIN "user" u ON u.id = s.user_id
            LEFT JOIN skitak_clients c ON c.callsign = u.username
            WHERE s.n <= 200 ORDER BY s.sent_at
        """),
        {"audience": list(audience), "user_id": user_id, "days": KEEP_DAYS},
    ).all()


def _find(db_session, uids: list[str]):
    return db_session.execute(
        text("SELECT uid, kind, user_id, audience FROM skitak_shared WHERE uid = ANY(:uids)"),
        {"uids": [u for u in uids if u]},
    ).all()


def _remove(db_session, item) -> list[Delivery]:
    """Forget a point, and tell everyone who was sent it."""
    db_session.execute(text("DELETE FROM skitak_shared WHERE uid = :uid"), {"uid": item.uid})
    db_session.commit()
    cot = _event(str(uuid.uuid4()), REMOVE, (
        f'<link uid={quoteattr(item.uid)} relation="p-p" type="b-m-p-s-m"/><__forcedelete/>'))
    groups = {a for a in item.audience if a.startswith(GROUP_PREFIX)}
    return _deliver(groups, set(item.audience) - groups, cot, SERVER_UID)


# ── TAK events ────────────────────────────────────────────────────────────

def _event(
    uid: str, kind: str, detail: str, lat: float = 0, lon: float = 0, when: datetime | None = None
) -> str:
    def stamp(when):
        return when.strftime("%Y-%m-%dT%H:%M:%S.%fZ")
    now = when or datetime.now(timezone.utc)
    return (
        f'<event version="2.0" uid={quoteattr(uid)} type="{kind}" how="h-g-i-g-o"'
        f' time="{stamp(now)}" start="{stamp(now)}" stale="{stamp(now + KEEP)}">'
        f'<point lat="{lat}" lon="{lon}" hae="9999999.0" ce="9999999.0" le="9999999.0"/>'
        f"<detail>{detail}</detail></event>"
    )


def dest(group: str = "", phones: tuple[str, ...] | list[str] = ()) -> str:
    dests = [f"<dest group={quoteattr(group)}/>"] if group else [f"<dest uid={quoteattr(p)}/>" for p in phones]
    return f"<marti>{''.join(dests)}</marti>" if dests else ""


def chat_event(uid: str, callsign: str, body: str, dest: str) -> str:
    room, message_id = ROOM, str(uuid.uuid4())
    now = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%fZ")
    return _event(f"GeoChat.{uid}.{room}.{message_id}", "b-t-f", (
        f'<__chat parent="RootContactGroup" groupOwner="false" messageId="{message_id}"'
        f' chatroom="{room}" id="{room}" senderCallsign={quoteattr(callsign)}>'
        f'<chatgrp uid0={quoteattr(uid)} uid1="{room}" id="{room}"/></__chat>'
        f'<link uid={quoteattr(uid)} type="a-f-G-U-C" relation="p-p"/>'
        f'<remarks source={quoteattr(f"BAO.F.SkiTAK.{uid}")} to="{room}" time="{now}">'
        f"{escape(body)}</remarks>{dest}"
    ))


def point_event(uid: str, callsign: str, name: str, lat: float, lon: float, dest: str,
                icon: str = "") -> str:
    """With an icon from icons.py, or a yellow spot marker."""
    kind, argb = ("a-u-G", -1) if icon else ("b-m-p-s-m", -256)
    return _event(str(uuid.uuid4()), kind, (
        f"<contact callsign={quoteattr(name)}/>"
        f'<link uid={quoteattr(uid)} type="a-f-G-U-C" parent_callsign={quoteattr(callsign)} relation="p-p"/>'
        f'<color argb="{argb}"/>'
        f'<usericon iconsetpath={quoteattr(icon or "COT_MAPPING_SPOTMAP/b-m-p-s-m/-256")}/>'
        f"<archive/>{dest}"
    ), lat, lon)


# ── The website ───────────────────────────────────────────────────────────
# Shows what admins' phones are sent and this account's own direct messages, but
# never other people's.

@bp.get("")
@admin_required
def list_shared():
    teams = writable_teams(db.session, current_user.id)
    people = _people(db.session)
    names = {t["id"]: t["name"] for t in teams}
    names |= {phone_queue(p.id, uid): p.name for p in people for uid in p.uids}
    own_phones = {phone_queue(p.id, uid) for p in people if p.id == current_user.id for uid in p.uids}
    items = []
    for row in _kept(db.session, {EVERYONE} | own_phones, current_user.id):
        event = ET.fromstring(row.cot)
        item = {
            "uid": row.uid,
            "kind": row.kind,
            "sender": row.display_name or row.username,
            "own": row.user_id == current_user.id,
            "sender_id": _person_id(row.user_id),
            "to": sorted({names[a] for a in row.audience if a in names}),
            "sent_at": row.sent_at.isoformat(),
        }
        if event.find(f"detail/marti/dest[@group='{INSTRUCTORS}']") is not None:
            item["to"] = ["Instructors"]
        elif NO_TEAM in row.audience:
            item["to"] = ["Everyone"]
        elif EVERYONE not in row.audience and not item["own"]:
            item["to"] = ["you"]
        if row.kind == "chat":
            item["text"] = event.findtext("detail/remarks", "")
        else:
            contact, point = event.find("detail/contact"), event.find("point")
            item["text"] = (contact is not None and contact.get("callsign")) or "Point"
            usericon, color = event.find("detail/usericon"), event.find("detail/color")
            item["icon"] = icons.icon_path(
                event.get("type"), usericon.get("iconsetpath") if usericon is not None else None
            )
            item["color"] = icons.spot_color(color.get("argb") if color is not None else None)
            item["lat"], item["lon"] = float(point.get("lat")), float(point.get("lon"))
        items.append(item)
    return jsonify({
        "teams": teams,
        "people": [{"id": _person_id(p.id), "name": p.name} for p in people if p.id != current_user.id],
        "icons": icons.CHOICES,
        "items": items,
        "sos": sos.for_website(db.session),
    })


@bp.get("/icon")
@admin_required
def icon():
    png = icons.picture(db.session, request.args.get("path", ""))
    return Response(png, mimetype="image/png", headers={"Cache-Control": "private, max-age=604800"})


def _person_id(user_id: int) -> str:
    """Can't be taken for a team's ID."""
    return f"person-{user_id}"


@bp.post("")
@admin_required
def share():
    """Send a message ({text}) or a point ({name, lat, lon, icon}) to any of the choices above."""
    body = request.get_json(force=True)
    if not isinstance(body, dict):
        return jsonify({"error": "Expected a JSON object"}), 400
    choices = {t["id"]: dest(t["id"]) for t in writable_teams(db.session, current_user.id)}
    choices |= {_person_id(p.id): dest(phones=p.uids) for p in _people(db.session)}
    to = body.get("to")
    if not isinstance(to, str) or to not in choices:
        return jsonify({"error": "Nobody to send that to"}), 404
    uid, callsign = f"SKITAK-WEB-{current_user.id}", current_user.username

    if "text" in body:
        message, limit = _clean(body["text"]), MAX_TEXT_LENGTH
        event = chat_event(uid, callsign, message, choices[to])
    else:
        message, limit = _clean(body.get("name")), MAX_NAME_LENGTH
        lat, lon = body.get("lat"), body.get("lon")
        if not _is_place(lat, lon):
            return jsonify({"error": "lat and lon must be a place on the map"}), 400
        picked = body.get("icon", "")
        if picked and picked not in [c["path"] for c in icons.CHOICES]:
            return jsonify({"error": "Not one of the icons"}), 400
        event = point_event(uid, callsign, message, float(lat), float(lon), choices[to], picked)
    if not 0 < len(message) <= limit:
        return jsonify({"error": f"Must be 1-{limit} characters"}), 400

    _publish(route(db.session, current_user.id, uid, BeautifulSoup(event, "xml").event))
    return jsonify({"status": "sent"}), 201


@bp.delete("/<path:uid>")
@admin_required
def remove_point(uid: str):
    for item in _find(db.session, [uid]):
        if item.kind == "point" and (EVERYONE in item.audience or item.user_id == current_user.id):
            _publish(_remove(db.session, item))
            return jsonify({"status": "removed"})
    return jsonify({"error": "Point not found"}), 404


def _clean(value) -> str:
    """Without the control characters that XML can't hold."""
    return re.sub(r"[\x00-\x08\x0b-\x1f\ufffe\uffff]", "", value).strip() if isinstance(value, str) else ""


def _publish(deliveries: list[Delivery]) -> None:
    config = current_app.config
    connection = pika.BlockingConnection(pika.ConnectionParameters(
        host=config.get("OTS_RABBITMQ_SERVER_ADDRESS", "127.0.0.1"),
        credentials=pika.PlainCredentials(
            config.get("OTS_RABBITMQ_USERNAME", "guest"), config.get("OTS_RABBITMQ_PASSWORD", "guest")
        ),
    ))
    try:
        send(connection.channel(), deliveries, config.get("OTS_RABBITMQ_TTL"))
    finally:
        connection.close()
