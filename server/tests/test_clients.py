"""Client enrolment and last contact, read from the devices OTS has seen."""
from __future__ import annotations

import uuid
from datetime import datetime, timedelta, timezone

import pytest
from sqlalchemy import text

from skitak.clients import _fetch_client, assign_clients, get_client, list_clients
from skitak.enrollment import _consume_token, create_invite_token
from skitak.groups import create_device_user
from skitak.ingest import ingest_position
from skitak.sessions import create_session, create_team, end_session, start_session
from skitak.tracks import get_session_track

SEEN = datetime(2026, 12, 30, 19, 45, 9)  # OTS stores naive UTC


@pytest.fixture()
def devices(session):
    # OTS models can only be imported once conftest has set up Flask-Security
    from opentakserver.models.EUD import EUD
    from opentakserver.models.user import User

    def clean():
        session.rollback()
        session.query(EUD).delete()
        for user in session.query(User).all():
            user.roles = []
            session.delete(user)
        session.commit()

    clean()
    yield session
    clean()


def _client(session, callsign):
    cid = session.execute(
        text("INSERT INTO skitak_clients (display_name, callsign) VALUES (:c, :c) RETURNING id"),
        {"c": callsign},
    ).scalar_one()
    session.commit()
    return cid


def _device(session, user, uid, seen, callsign=None):
    from opentakserver.models.EUD import EUD

    device = EUD()
    device.uid = uid
    device.callsign = callsign or uid
    device.user_id = user.id
    device.last_event_time = seen
    session.add(device)
    session.commit()


def _listed(app):
    with app.test_request_context():
        body = list_clients.__wrapped__().get_json()
    return {c["callsign"]: c for c in body["clients"]}


def test_client_without_a_device_was_never_seen(app, devices):
    cid = _client(devices, "Lanky")
    create_device_user("Lanky")

    assert _listed(app)["Lanky"]["last_seen_at"] is None
    assert _listed(app)["Lanky"]["has_enrolled"] is False
    assert _fetch_client(devices, cid)["last_seen_at"] is None


def test_last_seen_is_the_latest_contact_from_any_of_the_clients_devices(app, devices):
    cid = _client(devices, "Alpha")
    _client(devices, "Lanky")
    alpha = create_device_user("Alpha")
    # The name set inside the phone app need not match the account
    _device(devices, alpha, "ITAK", SEEN - timedelta(hours=3), callsign="Gaz")
    _device(devices, alpha, "TAKAWARE", SEEN)

    listed = _listed(app)
    expected = SEEN.replace(tzinfo=timezone.utc)
    assert datetime.fromisoformat(listed["Alpha"]["last_seen_at"]) == expected
    assert listed["Alpha"]["has_enrolled"] is True
    assert listed["Lanky"]["last_seen_at"] is None
    assert listed["Lanky"]["has_enrolled"] is False

    detail = _fetch_client(devices, cid)
    assert detail["last_seen_at"] == expected
    assert detail["has_enrolled"] is True


def test_a_phone_with_a_fast_clock_is_not_seen_in_the_future(devices):
    cid = _client(devices, "Alpha")
    ahead = datetime.now(timezone.utc).replace(tzinfo=None) + timedelta(days=1)
    _device(devices, create_device_user("Alpha"), "FAST", ahead)

    assert _fetch_client(devices, cid)["last_seen_at"] <= datetime.now(timezone.utc) + timedelta(
        minutes=1
    )


def test_a_device_with_no_recorded_contact_is_enrolled_but_never_seen(devices):
    cid = _client(devices, "Alpha")
    _device(devices, create_device_user("Alpha"), "SILENT", None)

    detail = _fetch_client(devices, cid)
    assert detail["has_enrolled"] is True
    assert detail["last_seen_at"] is None


def _position(uid, callsign, lat, minute):
    return {
        "uid": uid,
        "callsign": callsign,
        "time": datetime(2026, 12, 31, 10, minute, tzinfo=timezone.utc),
        "point": {"lat": lat, "lon": 7.0, "hae": None, "ce": None},
        "detail": {"track": {"speed": 2.0, "course": None}, "status": {"battery": None}},
    }


def _assign(app, session_id, team_id, client_id):
    with app.test_request_context(
        method="POST",
        json={
            "session_id": str(session_id),
            "team_id": str(team_id),
            "client_ids": [str(client_id)],
        },
    ):
        return assign_clients.__wrapped__().get_json()["assigned"]


def _running_session(session):
    sid = uuid.UUID(create_session(session, "Tignes", "skiing", "GUIDE-1"))
    tid = uuid.UUID(create_team(session, sid, "Blue", "Blue"))
    start_session(session, sid)
    return sid, tid


def test_session_records_an_assigned_phone_that_enrolled_by_qr(app, devices):
    # A TAK Aware QR code creates the account and device; no invite is redeemed
    cid = _client(devices, "Alpha")
    _device(devices, create_device_user("Alpha"), "TAKAWARE", SEEN)
    sid, tid = _running_session(devices)
    position = _position("TAKAWARE", "Alpha", 45.0, 0)

    assert ingest_position(devices, position) is False  # not in this session yet
    assert len(_assign(app, sid, tid, cid)) == 1
    assert ingest_position(devices, position) is True
    assert len(get_session_track(devices, sid, "TAKAWARE")) == 1

    end_session(devices, sid)
    assert ingest_position(devices, _position("TAKAWARE", "Alpha", 45.1, 1)) is False


def test_a_renamed_phone_is_still_recorded_and_others_are_not(app, devices):
    cid = _client(devices, "Alpha")
    _client(devices, "Lanky")
    _device(devices, create_device_user("Alpha"), "ITAK", SEEN, callsign="Gaz")
    _device(devices, create_device_user("Lanky"), "OTHER", SEEN)
    sid, tid = _running_session(devices)
    _assign(app, sid, tid, cid)

    assert ingest_position(devices, _position("ITAK", "Gaz", 45.0, 0)) is True
    # Only the account counts: calling yourself Alpha does not make you Alpha
    assert ingest_position(devices, _position("OTHER", "Alpha", 45.0, 0)) is False


def test_ending_a_session_updates_the_clients_totals_once(app, devices):
    cid = _client(devices, "Alpha")
    alpha = create_device_user("Alpha")
    _device(devices, alpha, "TAKAWARE", SEEN)
    _device(devices, alpha, "ITAK", SEEN, callsign="Gaz")
    for _ in range(2):
        sid, tid = _running_session(devices)
        _assign(app, sid, tid, cid)
        for uid, name in (("TAKAWARE", "Alpha"), ("ITAK", "Gaz")):  # both apps on one phone
            ingest_position(devices, _position(uid, name, 45.00, 0))
            ingest_position(devices, _position(uid, name, 45.01, 1))  # about 1.11 km north
        end_session(devices, sid)
        end_session(devices, sid)

    client = _fetch_client(devices, cid)
    assert client["total_sessions"] == 2
    assert client["total_distance_km"] == pytest.approx(2.22, abs=0.02)

    with app.test_request_context():
        history = get_client.__wrapped__(str(cid)).get_json()["sessions"]
    assert [float(s["distance_km"]) for s in history] == pytest.approx([1.11, 1.11], abs=0.01)


def test_the_guides_choice_of_team_beats_a_redeemed_invite(app, devices):
    cid = _client(devices, "Alpha")
    _device(devices, create_device_user("Alpha"), "TAKAWARE", SEEN)
    sid, blue = _running_session(devices)
    red = uuid.UUID(create_team(devices, sid, "Red", "Red"))
    token = create_invite_token(devices, sid, blue, "Blue", "Blue")
    _consume_token(devices, token, "Alpha")

    def teams():
        return devices.execute(
            text("SELECT team_id FROM skitak_team_members WHERE tak_uid = 'TAKAWARE'")
        ).scalars().all()

    ingest_position(devices, _position("TAKAWARE", "Alpha", 45.0, 0))
    assert teams() == [blue]

    _assign(app, sid, red, cid)
    ingest_position(devices, _position("TAKAWARE", "Alpha", 45.0, 1))
    assert teams() == [red]
