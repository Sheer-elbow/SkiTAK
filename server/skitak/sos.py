"""
Clearing an SOS once the person is known to be OK.

TAK apps can only cancel their own. So the SkiTAK app sends a CLEAR event with
the uid of the SOS, and the website calls DELETE below. If the sender is allowed
to, everyone who got the SOS gets the same cancel event as if the person had sent
it, and a chat message that says who cleared it.

A phone that had no signal hears about it on reconnecting, from tell_phone().

Allowed: the person themselves, instructors of their teams, and admins. Anyone
else's cancel event for someone else's SOS is dropped.
"""
from __future__ import annotations

import xml.etree.ElementTree as ET
from datetime import datetime, timedelta, timezone
from xml.sax.saxutils import escape, quoteattr

from flask import Blueprint, jsonify
from flask_security import current_user
from opentakserver.extensions import db, logger
from sqlalchemy import text

from . import sharing
from .access import admin_required
from .direct_messages import instructor_queues, phone_queue
from .visibility import EVERYONE, NO_TEAM

bp = Blueprint("skitak_sos", __name__, url_prefix="/api/skitak/sos")

CLEAR = "t-x-skitak-clear-sos"
TELL_FOR = timedelta(days=1)  # after that, one nobody cleared has probably been forgotten
# How long the server can take to notice that a phone has lost its connection
UNNOTICED = timedelta(minutes=15)

# The newest from each phone. OTS keeps them in `alerts`, and TAK apps repeat them
# and give them their own uid plus -9-1-1. One in another phone's name is left out.
_NEWEST = """
    SELECT DISTINCT ON (a.sender_uid)
           a.sender_uid AS phone, a.uid, a.alert_type, a.start_time, a.cancel_time, e.user_id,
           COALESCE(c.display_name, u.username, e.callsign, 'Someone') AS name,
           COALESCE(e.callsign, u.username, 'Someone') AS callsign,
           p.latitude AS lat, p.longitude AS lon
    FROM alerts a
    JOIN euds e ON e.uid = a.sender_uid
    LEFT JOIN "user" u ON u.id = e.user_id
    LEFT JOIN skitak_clients c ON c.callsign = u.username
    LEFT JOIN points p ON p.id = a.point_id
    WHERE NOT EXISTS (
        SELECT 1 FROM euds other WHERE other.uid <> a.sender_uid
          AND a.uid IN (other.uid, other.uid || '-9-1-1')
    )
    ORDER BY a.sender_uid, a.start_time DESC, a.id DESC
"""


def open_sos(db_session) -> list:
    return db_session.execute(
        text(f"SELECT * FROM ({_NEWEST}) a WHERE cancel_time IS NULL ORDER BY start_time")
    ).all()


def may_pass(db_session, uid: str, event) -> bool:
    """False if a phone sends or cancels an SOS in another phone's name, or sends
    one again that has been cleared, because it never heard that it had arrived."""
    borrowed = db_session.execute(
        text("SELECT 1 FROM euds WHERE uid <> :uid AND :sos IN (uid, uid || '-9-1-1')"),
        {"uid": uid, "sos": event.get("uid")},
    ).first()
    if borrowed:
        return False
    if event.find("emergency", cancel=True):
        _close(db_session, uid)  # OTS only closes the newest
        return True
    # OTS has already stored the repeat as an open SOS. Nobody is told of it but the
    # sender, who hears on catching up that it was cleared.
    repeats = db_session.execute(
        text("""
            UPDATE alerts a SET cancel_time = :now FROM alerts cleared
            WHERE a.sender_uid = :uid AND a.cancel_time IS NULL
              AND cleared.sender_uid = a.sender_uid AND cleared.uid = a.uid
              AND cleared.start_time = a.start_time AND cleared.cancel_time IS NOT NULL
        """),
        {"now": _now(), "uid": uid},
    ).rowcount
    db_session.commit()
    return not repeats


def tell_phone(db_session, channel, user_id: int, uid: str, ttl: str | None) -> None:
    """
    docker/teams/patch.py calls this when any TAK app connects. OTS forgets what it
    could not deliver, so send what the phone may have missed.
    """
    try:
        queue = phone_queue(user_id, uid)
        events = _missed(db_session, user_id, uid)
        sharing.send(channel, [sharing.Delivery("dms", [queue], e, sharing.SERVER_UID) for e in events], ttl)
    except Exception as e:  # never a reason to refuse the phone
        db_session.rollback()
        logger.error(f"SkiTAK: could not tell a phone about SOSs: {e!r}")


def _missed(db_session, user_id: int, uid: str) -> list[str]:
    """Every SOS still open that this phone may see, and the cancel event for any
    that was cleared while it was away."""
    readable = sharing._groups(db_session, user_id, "OUT")
    last_heard = db_session.execute(
        text("SELECT last_event_time FROM euds WHERE uid = :uid"), {"uid": uid}
    ).scalar()
    events = []
    for sos in db_session.execute(
        text(f"SELECT * FROM ({_NEWEST}) a WHERE start_time > :since ORDER BY start_time"),
        {"since": _now() - TELL_FOR},
    ).all():
        is_own = sos.phone == uid
        if not is_own and not _audience(db_session, sos) & readable:
            continue
        if sos.cancel_time is None:
            if not is_own:
                events.append(_sos_event(sos))
        elif last_heard and sos.cancel_time > last_heard - UNNOTICED:
            # Even if this phone never got it. It may have: TAK apps repeat an SOS
            events.append(_cancel_event(sos, sos.cancel_time))
    return events


def clear_from_phone(db_session, user_id: int, uid: str, event) -> list:
    wanted = {link.get("uid") for link in event.find_all("link")}
    for sos in open_sos(db_session):
        if _shown_as(sos) in wanted and _may_clear(db_session, user_id, uid, sos):
            username = db_session.execute(
                text('SELECT username FROM "user" WHERE id = :id'), {"id": user_id}
            ).scalar_one()
            return _clear(db_session, sos, user_id, uid, username)
    return []


def catch_up(db_session, user_id: int, uid: str, readable: set[str]) -> tuple[str, list[str]]:
    """What a phone that was out of signal needs to know: the SOSs that are still
    open, as XML, and the cancel event if its own was cleared meanwhile."""
    still_open = "".join(
        f'<sos uid={quoteattr(_shown_as(sos))} clear="{int(_may_clear(db_session, user_id, uid, sos))}"/>'
        for sos in open_sos(db_session)
        if sos.user_id == user_id or _audience(db_session, sos) & readable
    )
    own = db_session.execute(
        text(f"SELECT * FROM ({_NEWEST}) a WHERE phone = :uid AND cancel_time > :since"),
        {"uid": uid, "since": _now() - sharing.KEEP},
    ).first()
    return f"<__sos>{still_open}</__sos>", [_cancel_event(own, own.cancel_time)] if own else []


def _shown_as(sos) -> str:
    """The uid that the SkiTAK app knows it by: normally the phone's own."""
    return sos.uid.removesuffix("-9-1-1")


def _audience(db_session, sos) -> set[str]:
    return sharing._groups(db_session, sos.user_id, "IN") | {EVERYONE}


def _may_clear(db_session, user_id: int, uid: str, sos) -> bool:
    return (
        user_id == sos.user_id
        or NO_TEAM in sharing._groups(db_session, user_id, "IN")  # only admins can write to it
        or phone_queue(user_id, uid)
        in instructor_queues(db_session, sos.user_id, _audience(db_session, sos))
    )


def _close(db_session, phone: str) -> None:
    db_session.execute(
        text("UPDATE alerts SET cancel_time = :now WHERE sender_uid = :phone AND cancel_time IS NULL"),
        {"now": _now(), "phone": phone},
    )
    db_session.commit()


def _clear(db_session, sos, user_id: int, uid: str, callsign: str) -> list:
    _close(db_session, sos.phone)
    groups = _audience(db_session, sos)
    note = sharing.chat_event(uid, callsign, f"{sos.name[:200]} is confirmed OK. SOS cleared.", "")
    sharing._keep(db_session, ET.fromstring(note).get("uid"), "chat", user_id, groups, note)
    return [
        *sharing._deliver(
            groups, {phone_queue(sos.user_id, sos.phone)}, _cancel_event(sos, _now()), sharing.SERVER_UID),
        *sharing._deliver(groups, set(), note, sharing.SERVER_UID),
    ]


def _sos_event(sos) -> str:
    """As TAK apps send it, with the time and place it was sent."""
    return sharing._event(sos.uid, "b-a-o-tbl", (
        f"<contact callsign={quoteattr(sos.callsign)}/>"
        f"<emergency type={quoteattr(sos.alert_type)}>{escape(sos.callsign)}</emergency>"
    ), sos.lat or 0, sos.lon or 0, sos.start_time)


def _cancel_event(sos, when: datetime) -> str:
    return sharing._event(sos.uid, "b-a-o-can", (
        f"<contact callsign={quoteattr(sos.callsign)}/>"
        f'<emergency cancel="true">{escape(sos.callsign)}</emergency>'
    ), sos.lat or 0, sos.lon or 0, when)


def _now() -> datetime:
    """As OTS stores times: UTC, without saying so."""
    return datetime.now(timezone.utc).replace(tzinfo=None)


# ── The website ───────────────────────────────────────────────────────────

def for_website(db_session) -> list[dict]:
    return [{
        "uid": sos.phone,
        "name": sos.name,
        "started_at": sos.start_time.isoformat() + "Z",
        "lat": sos.lat,
        "lon": sos.lon,
    } for sos in open_sos(db_session)]


@bp.delete("/<path:phone>")
@admin_required
def clear(phone: str):
    for sos in open_sos(db.session):
        if sos.phone == phone:
            sharing._publish(_clear(
                db.session, sos, current_user.id, f"SKITAK-WEB-{current_user.id}", current_user.username))
            return jsonify({"status": "cleared"})
    return jsonify({"error": "No open SOS from that phone"}), 404
