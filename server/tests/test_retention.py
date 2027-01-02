"""Positions outside sessions go after a week. Everything else stays."""
from __future__ import annotations

from datetime import datetime, timedelta, timezone

import pytest
from sqlalchemy import text
from tests_support import add_client, add_device, clean_accounts

from skitak.enrollment import create_invite_token
from skitak.ingest import ingest_position, parse_cot_position
from skitak.retention import delete_old_positions
from skitak.sessions import (
    create_session,
    create_team,
    end_session,
    get_session_detail,
    start_session,
)

DAY = timedelta(days=1)


@pytest.fixture()
def phones(session):
    def clean():
        session.rollback()
        for table in ("video_streams", "alerts", "markers", "geochat", "points", "cot"):
            session.execute(text(f"DELETE FROM {table}"))
        session.commit()
        clean_accounts(session)

    clean()
    for name in ("Anna", "Ben"):
        add_client(session, name)
        add_device(session, name, f"PHONE-{name}")
    yield
    clean()


def record(session, phone, age, uid=None, type_="a-f-G-U-C"):
    """As OTS's cot_parser does for each event. Returns the cot and point ids."""
    at = datetime.now(timezone.utc).replace(tzinfo=None) - age
    values = {"uid": uid or phone, "phone": phone, "type": type_, "at": at}
    cot = session.execute(text("""
        INSERT INTO cot (uid, sender_uid, type, how, timestamp, start, stale, xml)
        VALUES (:uid, :phone, :type, 'm-g', :at, :at, :at, '<event/>') RETURNING id
    """), values).scalar_one()
    point = session.execute(text("""
        INSERT INTO points (uid, device_uid, latitude, longitude, timestamp, cot_id)
        VALUES (:uid, :phone, 45.45, 6.9, :at, :cot) RETURNING id
    """), {**values, "cot": cot}).scalar_one()
    session.commit()
    return cot, point


def left(session):
    cots = set(session.execute(text("SELECT id FROM cot")).scalars())
    assert set(session.execute(text("SELECT cot_id FROM points")).scalars()) == cots
    return cots


def past_session(session, client, started, ended):
    """`started` and `ended` are how long ago; None if it is still running."""
    sid = create_session(session, "Lesson", "skiing", "GUIDE")
    team = create_team(session, sid, "Reds")
    session.execute(text("""
        INSERT INTO skitak_session_clients (session_id, team_id, client_id)
        SELECT :sid, :team, id FROM skitak_clients WHERE callsign = :client
    """), {"sid": sid, "team": team, "client": client})
    now = datetime.now(timezone.utc)
    session.execute(
        text("UPDATE skitak_sessions SET started_at = :s, ended_at = :e WHERE id = :sid"),
        {"s": now - started, "e": now - ended if ended else None, "sid": sid},
    )
    session.commit()
    return sid


def test_only_positions_over_a_week_old_go(session, phones):
    record(session, "PHONE-Anna", 7 * DAY + timedelta(minutes=5))
    record(session, "PHONE-Anna", 300 * DAY)
    kept, _ = record(session, "PHONE-Anna", 7 * DAY - timedelta(minutes=5))

    assert delete_old_positions(session) == 2
    assert left(session) == {kept}
    assert delete_old_positions(session) == 0
    assert session.execute(text("SELECT COUNT(*) FROM euds")).scalar() == 2


def test_the_server_clock_zone_makes_no_difference(session, phones):
    kept, _ = record(session, "PHONE-Anna", 7 * DAY - timedelta(hours=1))
    record(session, "PHONE-Anna", 7 * DAY + timedelta(hours=1))
    session.execute(text("SET LOCAL TIME ZONE 'Asia/Tokyo'"))
    assert delete_old_positions(session) == 1
    assert left(session) == {kept}


def test_a_session_keeps_its_members_positions(session, phones):
    """Ben wasn't in it. Anna's phone may have sent hers after it ended."""
    past_session(session, "Anna", 30 * DAY, 29 * DAY)
    during, _ = record(session, "PHONE-Anna", 29.5 * DAY)
    record(session, "PHONE-Anna", 31 * DAY)
    record(session, "PHONE-Anna", 28 * DAY)
    record(session, "PHONE-Ben", 29.5 * DAY)

    assert delete_old_positions(session) == 3
    assert left(session) == {during}


def test_a_running_session_keeps_its_members_positions(session, phones):
    past_session(session, "Anna", 10 * DAY, None)
    during, _ = record(session, "PHONE-Anna", 9 * DAY)
    record(session, "PHONE-Anna", 11 * DAY)
    assert delete_old_positions(session) == 1
    assert left(session) == {during}


def test_an_invited_guest_counts_as_in_the_session(session, phones):
    sid = past_session(session, "Anna", 30 * DAY, 29 * DAY)
    session.execute(text("""
        INSERT INTO skitak_invite_tokens (token, session_id, team_name, expires_at, used_at, callsign)
        VALUES ('used', :sid, 'Reds', NOW() - INTERVAL '29 days', NOW() - INTERVAL '30 days', 'Ben')
    """), {"sid": sid})
    session.commit()
    create_invite_token(session, None, None, "Blues", "Blue")  # clears out old invites
    during, _ = record(session, "PHONE-Ben", 29.5 * DAY)
    assert delete_old_positions(session) == 0
    assert left(session) == {during}


def test_session_recordings_and_distances_stay(session, phones):
    sid = past_session(session, "Anna", 30 * DAY, None)
    start_session(session, sid)
    for lat in ("45.45", "45.46"):
        ingest_position(session, parse_cot_position(
            f'<event type="a-f-G-U-C" uid="PHONE-Anna" time="2026-01-01T10:00:0{lat[-1]}Z">'
            f'<point lat="{lat}" lon="6.9" hae="2100" ce="5"/>'
            '<detail><contact callsign="Anna"/></detail></event>'))
    end_session(session, sid)
    before = get_session_detail(session, sid)["participants"]
    assert before[0]["point_count"] == 2 and before[0]["distance_km"] > 1

    record(session, "PHONE-Anna", 300 * DAY)
    assert delete_old_positions(session) == 1
    assert get_session_detail(session, sid)["participants"] == before


def test_sos_chat_and_shared_points_stay(session, phones):
    old = 30 * DAY
    sos, sos_point = record(session, "PHONE-Anna", old, type_="b-a-o-tbl")
    # Some apps send an SOS as a position
    sos2, sos2_point = record(session, "PHONE-Ben", old)
    for cot, point, phone in ((sos, sos_point, "PHONE-Anna"), (sos2, sos2_point, "PHONE-Ben")):
        session.execute(text("""
            INSERT INTO alerts (uid, sender_uid, start_time, alert_type, point_id, cot_id)
            VALUES (:phone, :phone, NOW(), '911 Alert', :point, :cot)
        """), {"phone": phone, "point": point, "cot": cot})
    chat, _ = record(session, "PHONE-Anna", old, uid="GeoChat.1", type_="b-t-f")
    shared, _ = record(session, "PHONE-Anna", old, uid="FOOD-1", type_="a-u-G")
    session.commit()

    assert delete_old_positions(session) == 0
    assert left(session) == {sos, sos2, chat, shared}


def test_a_position_with_a_video_stream_does_not_stop_the_rest(session, phones):
    """The database refuses to delete what a stream points to."""
    cot, _ = record(session, "PHONE-Anna", 30 * DAY)
    session.execute(text("""
        INSERT INTO video_streams (path, protocol, port, network_timeout, ready, mediamtx_settings, cot_id)
        VALUES ('cam', 'rtsp', 8554, 1, FALSE, '', :cot)
    """), {"cot": cot})
    record(session, "PHONE-Ben", 30 * DAY)
    session.commit()
    assert delete_old_positions(session) == 1
    assert left(session) == {cot}
