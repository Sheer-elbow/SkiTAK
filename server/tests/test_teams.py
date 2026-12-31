"""Lasting teams: kept outside sessions, copied in when one starts."""
from __future__ import annotations

import uuid
from datetime import datetime, timezone

import pytest
from sqlalchemy import text

from skitak import api, teams
from skitak.groups import create_device_user, revoke_session_devices
from skitak.ingest import ingest_position
from skitak.sessions import end_session, list_sessions, start_session
from skitak.tracks import get_session_track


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


def _call(app, endpoint, *args, body=None):
    """Run an endpoint without its sign-in check: (status, JSON)."""
    with app.test_request_context(method="POST", json=body or {}):
        resp = app.make_response(endpoint.__wrapped__(*args))
        return resp.status_code, resp.get_json()


def _client(session, callsign):
    cid = session.execute(
        text("INSERT INTO skitak_clients (display_name, callsign) VALUES (:c, :c) RETURNING id"),
        {"c": callsign},
    ).scalar_one()
    session.commit()
    return str(cid)


def _device(session, callsign, uid):
    from opentakserver.models.EUD import EUD

    device = EUD()
    device.uid = uid
    device.callsign = callsign
    device.user_id = create_device_user(callsign).id
    session.add(device)
    session.commit()


def _team(app, name="Blue", color="Blue", clients=()):
    status, team = _call(app, teams.create_saved_team, body={"name": name, "color": color})
    assert status == 201
    for cid in clients:
        assert _call(app, teams.add_team_client, team["id"], cid)[0] == 200
    return team["id"]


def _listed(session):
    return {
        t["name"]: [c["callsign"] for c in t["clients"]] for t in teams.list_saved_teams(session)
    }


def _create_session(app, team_ids):
    return _call(app, api.create_session_endpoint, body={
        "name": "Tignes", "activity_type": "skiing", "guide_uid": "g", "saved_team_ids": team_ids,
    })


def _position(uid, callsign, minute=0):
    return {
        "uid": uid,
        "callsign": callsign,
        "time": datetime(2026, 12, 31, 10, minute, tzinfo=timezone.utc),
        "point": {"lat": 45.0, "lon": 7.0, "hae": None, "ce": None},
        "detail": {"track": {"speed": 2.0, "course": None}, "status": {"battery": None}},
    }


def test_a_team_can_be_built_and_changed_with_no_session(app, devices):
    alpha, lanky = _client(devices, "Alpha"), _client(devices, "Lanky")
    _device(devices, "Alpha", "TAKAWARE")
    blue = _team(app, clients=[alpha, lanky])

    listed = teams.list_saved_teams(devices)
    assert [(c["callsign"], c["tak_uids"]) for c in listed[0]["clients"]] == [
        ("Alpha", ["TAKAWARE"]), ("Lanky", []),
    ]

    assert _call(app, teams.update_saved_team, blue, body={"name": "Family"})[0] == 200
    assert _call(app, teams.remove_team_client, blue, lanky)[0] == 200
    listed = teams.list_saved_teams(devices)
    assert (listed[0]["name"], listed[0]["color"]) == ("Family", "Blue")
    assert _listed(devices) == {"Family": ["Alpha"]}
    assert list_sessions(devices) == []


def test_adding_someone_to_a_second_team_moves_them(app, session):
    alpha = _client(session, "Alpha")
    _team(app, "Blue", clients=[alpha])
    _team(app, "Red", "Red", clients=[alpha])
    assert _listed(session) == {"Blue": [], "Red": ["Alpha"]}


def test_deleting_a_team_keeps_its_people_and_deleting_a_person_keeps_the_team(app, session):
    alpha, lanky = _client(session, "Alpha"), _client(session, "Lanky")
    blue = _team(app, "Blue", clients=[alpha])
    _team(app, "Red", "Red", clients=[lanky])

    assert _call(app, teams.delete_saved_team, blue)[0] == 200
    session.execute(text("DELETE FROM skitak_clients WHERE id = :id"), {"id": uuid.UUID(lanky)})
    session.commit()

    assert _listed(session) == {"Red": []}
    remaining = session.execute(text("SELECT callsign FROM skitak_clients")).scalars().all()
    assert remaining == ["Alpha"]


def test_bad_requests_are_refused(app, session):
    alpha, blue = _client(session, "Alpha"), _team(app)
    unknown = str(uuid.uuid4())
    for body in ({}, {"name": " "}, {"name": 5}, {"name": "x" * 65}, {"name": "A", "color": "Pink"}):
        assert _call(app, teams.create_saved_team, body=body)[0] == 400
    assert _call(app, teams.update_saved_team, blue, body={"name": ""})[0] == 400
    for bad in (unknown, "not-an-id"):
        assert _call(app, teams.update_saved_team, bad, body={"name": "A"})[0] == 404
        assert _call(app, teams.delete_saved_team, bad)[0] == 404
        assert _call(app, teams.add_team_client, bad, alpha)[0] == 404
        assert _call(app, teams.add_team_client, blue, bad)[0] == 404
        assert _call(app, teams.remove_team_client, blue, bad)[0] == 404
        assert _create_session(app, [blue, bad])[0] == 404
    assert list_sessions(session) == []  # a refused start leaves nothing behind


def test_a_session_records_the_teams_picked_for_it(app, devices):
    alpha, lanky = _client(devices, "Alpha"), _client(devices, "Lanky")
    _device(devices, "Alpha", "TAKAWARE")
    _device(devices, "Lanky", "OTHER")
    blue = _team(app, "Blue", clients=[alpha])
    _team(app, "Red", "Red", clients=[lanky])

    status, created = _create_session(app, [blue])
    assert status == 201
    sid = uuid.UUID(created["session_id"])
    start_session(devices, sid)

    assert ingest_position(devices, _position("TAKAWARE", "Alpha")) is True
    assert ingest_position(devices, _position("OTHER", "Lanky")) is False
    (team,) = list_sessions(devices)[0]["teams"]
    assert (team["name"], team["color"], team["assigned"]) == ("Blue", "Blue", ["Alpha"])
    assert [m["tak_uid"] for m in team["members"]] == ["TAKAWARE"]


def test_changing_a_team_later_leaves_sessions_as_they_were(app, devices):
    alpha = _client(devices, "Alpha")
    _device(devices, "Alpha", "TAKAWARE")
    blue = _team(app, clients=[alpha])
    sid = uuid.UUID(_create_session(app, [blue])[1]["session_id"])
    start_session(devices, sid)
    ingest_position(devices, _position("TAKAWARE", "Alpha"))

    _call(app, teams.update_saved_team, blue, body={"name": "Renamed", "color": "Red"})
    _call(app, teams.delete_saved_team, blue)

    # Still recording, under the team as it was when the session started
    assert ingest_position(devices, _position("TAKAWARE", "Alpha", 1)) is True
    end_session(devices, sid)
    (team,) = list_sessions(devices)[0]["teams"]
    assert (team["name"], team["color"], team["assigned"]) == ("Blue", "Blue", ["Alpha"])
    assert len(get_session_track(devices, sid, "TAKAWARE")) == 2


def test_session_teams_remember_which_lasting_team_they_came_from(app, session):
    first, second = _team(app, "Blue"), _team(app, "Blue")
    sid = _create_session(app, [second])[1]["session_id"]
    _call(app, api.create_team_endpoint, sid, body={"name": "Blue"})  # this session only

    copied = [t["saved_team_id"] for t in list_sessions(session)[0]["teams"]]
    assert sorted(copied, key=str) == sorted([uuid.UUID(second), None], key=str)
    assert uuid.UUID(first) not in copied


def test_a_team_can_join_a_running_session_and_ending_it_cuts_nobody_off(app, devices):
    from opentakserver.models.user import User

    alpha = _client(devices, "Alpha")
    _device(devices, "Alpha", "TAKAWARE")
    blue = _team(app, clients=[alpha])
    sid = _create_session(app, [])[1]["session_id"]
    start_session(devices, uuid.UUID(sid))
    assert ingest_position(devices, _position("TAKAWARE", "Alpha")) is False

    status, _ = _call(app, api.create_team_endpoint, sid, body={"saved_team_id": blue})
    assert status == 201
    status, _ = _call(app, api.create_team_endpoint, sid, body={"saved_team_id": str(uuid.uuid4())})
    assert status == 404
    assert ingest_position(devices, _position("TAKAWARE", "Alpha", 1)) is True

    end_session(devices, uuid.UUID(sid))
    assert revoke_session_devices(uuid.UUID(sid)) == []
    assert devices.query(User).filter_by(username="Alpha").one().active
    assert _listed(devices) == {"Blue": ["Alpha"]}
