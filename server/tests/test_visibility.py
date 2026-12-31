"""Who sees and can message whom. These rules protect people's positions."""
from __future__ import annotations

import contextvars
import uuid
from types import SimpleNamespace

import pika
import pytest
from flask import Flask
from sqlalchemy import text
from tests_support import add_client, add_device, call, clean_accounts

from skitak import access, api, teams, visibility
from skitak.direct_messages import may_message
from skitak.enrollment import _consume_token, create_invite_token
from skitak.groups import create_device_user, deactivate_device_user, revoke_session_devices
from skitak.sessions import create_session, create_team, end_session, start_session


class FakeRabbit:
    """Records which groups each phone's queue is bound to, as RabbitMQ would."""

    def __init__(self):
        self.queues: dict[str, set[str]] = {}
        self.down = False

    def BlockingConnection(self, _params):
        if self.down:
            raise ConnectionError("RabbitMQ is down")
        return self

    def channel(self):
        return self

    def close(self):
        pass

    def queue_declare(self, queue, passive):
        assert passive
        if queue not in self.queues:
            raise pika.exceptions.ChannelClosedByBroker(404, "no queue")

    def queue_bind(self, queue, exchange, routing_key):
        assert exchange == "groups"
        self.queues[queue].add(routing_key)

    def queue_unbind(self, queue, exchange, routing_key):
        self.queues[queue].discard(routing_key)


@pytest.fixture()
def rabbit(monkeypatch):
    fake = FakeRabbit()
    monkeypatch.setattr(pika, "BlockingConnection", fake.BlockingConnection)
    monkeypatch.setattr(visibility, "_pending", set())
    return fake


@pytest.fixture()
def people(app, session, rabbit):
    """Ann and Bob in Blue, Cat in Red, Ivy instructs both, Zed is in neither."""
    clean_accounts(session)
    ids = {}
    for name in ("Ann", "Bob", "Cat", "Ivy", "Zed", "Boss"):
        ids[name] = add_client(session, name)
        add_device(session, name, f"{name}-uid")
    blue, red = (
        call(app, teams.create_saved_team, body={"name": n, "color": n})[1]["id"]
        for n in ("Blue", "Red")
    )
    for team, name, instructor in [
        (blue, "Ann", False), (blue, "Bob", False), (blue, "Ivy", True),
        (red, "Cat", False), (red, "Ivy", True),
    ]:
        body = {"instructor": instructor}
        assert call(app, teams.add_team_client, team, ids[name], body=body)[0] == 200
    session.execute(text("UPDATE skitak_clients SET sees_everyone = TRUE WHERE callsign = 'Boss'"))
    session.commit()
    visibility.sync_visibility(app)
    yield SimpleNamespace(ids=ids, blue=blue, red=red)
    clean_accounts(session)


def sees(session):
    """{who: the others whose positions, alerts and group chat reach them}, as OTS routes them."""
    rows = session.execute(text("""
        SELECT DISTINCT r.username, w.username
        FROM groups_users reads
        JOIN groups_users writes ON writes.group_id = reads.group_id AND writes.direction = 'IN'
        JOIN "user" r ON r.id = reads.user_id
        JOIN "user" w ON w.id = writes.user_id
        WHERE reads.direction = 'OUT' AND reads.enabled AND writes.enabled AND r.id <> w.id
    """)).all()
    result = {name: set() for name in session.execute(text('SELECT username FROM "user"')).scalars()}
    for reader, writer in rows:
        result[reader].add(writer)
    return result


def user_id(session, name):
    return session.execute(
        text('SELECT id FROM "user" WHERE username = :n'), {"n": name}
    ).scalar_one()


def make_administrator(app, session, name):
    user = app.security.datastore.find_user(username=name)
    user.roles = [app.security.datastore.find_or_create_role(name="administrator")]
    session.commit()


def test_people_see_their_teams_and_only_admins_see_everyone(session, people):
    assert sees(session) == {
        "Ann": {"Bob", "Ivy", "Boss"},
        "Bob": {"Ann", "Ivy", "Boss"},
        "Cat": {"Ivy", "Boss"},
        "Ivy": {"Ann", "Bob", "Cat", "Boss"},
        "Zed": {"Boss"},
        "Boss": {"Ann", "Bob", "Cat", "Ivy", "Zed"},
    }


def test_nobody_falls_back_to_the_group_everyone_shares(session, people):
    """OTS uses __ANON__ for an account that has nothing to read, or nothing to write."""
    for direction in ("IN", "OUT"):
        without = session.execute(text("""
            SELECT username FROM "user" u WHERE NOT EXISTS (
                SELECT 1 FROM groups_users g
                WHERE g.user_id = u.id AND g.direction = :d AND g.enabled)
        """), {"d": direction}).scalars().all()
        assert without == []


def test_direct_messages_follow_the_same_rules(session, people):
    seen_by = sees(session)
    for sender in seen_by:
        for receiver in seen_by:
            expected = sender == receiver or sender in seen_by[receiver]
            for dest in ({"callsign": receiver}, {"uid": f"{receiver}-uid"}):
                assert may_message(session, user_id(session, sender), dest) is expected, (sender, dest)
    ann = user_id(session, "Ann")
    assert may_message(session, ann, {"callsign": "Nobody"}) is False
    assert may_message(session, None, {"callsign": "Ann"}) is False
    # cot_parser delivers by callsign when both are given, so that is what counts
    assert may_message(session, ann, {"callsign": "Cat", "uid": "Bob-uid"}) is False
    assert may_message(session, ann, {"mission": "m"}) is True


def test_someone_can_be_in_two_teams_and_leave_one(app, session, people):
    call(app, teams.add_team_client, people.red, people.ids["Ann"])
    visibility.sync_visibility(app)
    assert sees(session)["Ann"] == {"Bob", "Cat", "Ivy", "Boss"}
    assert "Bob" not in sees(session)["Cat"]  # sharing Ann doesn't join the teams up

    call(app, teams.remove_team_client, people.blue, people.ids["Ann"])
    visibility.sync_visibility(app)
    assert sees(session)["Ann"] == {"Cat", "Ivy", "Boss"}


def test_deleting_a_team_or_an_admin_setting_takes_the_view_away(app, session, people):
    call(app, teams.delete_saved_team, people.blue)
    session.execute(text("UPDATE skitak_clients SET sees_everyone = FALSE"))
    session.commit()
    visibility.sync_visibility(app)
    assert sees(session) == {
        "Ann": set(), "Bob": set(), "Zed": set(), "Boss": set(),
        "Cat": {"Ivy"}, "Ivy": {"Cat"},
    }


def test_accounts_with_the_administrator_role_see_everyone(app, session, people):
    make_administrator(app, session, "Zed")
    visibility.sync_visibility(app)
    assert sees(session)["Zed"] == {"Ann", "Bob", "Cat", "Ivy", "Boss"}


def test_an_account_made_outside_skitak_is_seen_only_by_admins(app, session, people):
    create_device_user("Stray")
    visibility.sync_visibility(app)
    assert sees(session)["Stray"] == {"Boss"}
    assert [who for who, seen in sees(session).items() if "Stray" in seen] == ["Boss"]


def test_a_team_made_in_a_session_works_until_it_ends(app, session, people):
    sid = uuid.UUID(create_session(session, "S", "skiing", "g"))
    tid = uuid.UUID(create_team(session, sid, "Mixed", "Cyan"))
    session.execute(
        text("""INSERT INTO skitak_session_clients (session_id, team_id, client_id)
                VALUES (:s, :t, :c)"""),
        {"s": sid, "t": tid, "c": people.ids["Zed"]},
    )
    token = create_invite_token(session, sid, tid, "Mixed", "Cyan")
    create_device_user("Guest")
    _consume_token(session, token, "Guest")

    visibility.sync_visibility(app)
    assert sees(session)["Zed"] == {"Boss"}  # not started yet

    start_session(session, sid)
    visibility.sync_visibility(app)
    assert sees(session)["Zed"] == {"Guest", "Boss"}
    assert sees(session)["Guest"] == {"Zed", "Boss"}

    end_session(session, sid)
    visibility.sync_visibility(app)
    assert sees(session)["Zed"] == {"Boss"}


def test_a_copied_session_team_shares_the_lasting_teams_group(app, session, people):
    """Two groups for one team would deliver every message twice."""
    sid = call(app, api.create_session_endpoint, body={
        "name": "S", "guide_uid": "g", "saved_team_ids": [people.blue],
    })[1]["session_id"]
    start_session(session, uuid.UUID(sid))
    names, _ = visibility.desired_memberships()
    blue, red = (visibility.group_name_for_team(t) for t in (people.blue, people.red))
    assert names == {blue, red, visibility.EVERYONE, visibility.NO_TEAM}
    assert visibility.session_group_names(uuid.UUID(sid)) == [blue]


def test_a_connected_phone_changes_team_at_once(app, session, people, rabbit):
    blue, red = (visibility.group_name_for_team(t) + ".OUT" for t in (people.blue, people.red))
    # As left by OTS when Ann connected before having a team, plus an unrelated binding
    rabbit.queues["Ann-uid"] = {"__ANON__.OUT", blue, "other.OUT"}
    call(app, teams.remove_team_client, people.blue, people.ids["Ann"])
    call(app, teams.add_team_client, people.red, people.ids["Ann"])
    visibility.sync_visibility(app)
    assert rabbit.queues == {"Ann-uid": {red, "other.OUT"}}


def test_a_change_made_while_rabbitmq_is_down_is_applied_later(app, session, people, rabbit):
    blue = visibility.group_name_for_team(people.blue) + ".OUT"
    rabbit.queues["Ann-uid"] = {blue}
    rabbit.down = True
    call(app, teams.remove_team_client, people.blue, people.ids["Ann"])
    visibility.try_sync_visibility(app)  # logs, doesn't raise
    assert rabbit.queues["Ann-uid"] == {blue}
    rabbit.down = False
    visibility.try_sync_visibility(app)
    assert rabbit.queues["Ann-uid"] == {"skitak-no-team.OUT"}


def test_a_group_switched_off_on_a_phone_comes_back(app, session, people):
    before = sees(session)
    session.execute(text("UPDATE groups_users SET enabled = FALSE"))
    session.commit()
    visibility.sync_visibility(app)
    assert sees(session) == before


def test_deactivate_and_reenroll(app, session, people):
    """Deactivation is our revocation: eud_handler rejects inactive users.
    Re-enrolling the same callsign must reactivate the account."""
    assert deactivate_device_user("Ann") is True
    assert deactivate_device_user("Ann") is False  # already done
    assert deactivate_device_user("NoSuchUser") is False
    assert create_device_user("Ann").active


def test_revoke_session_devices(app, session, people):
    sid = uuid.UUID(create_session(session, "S", "skiing", "g"))
    tid = uuid.UUID(create_team(session, sid, "Team", "Cyan"))
    token = create_invite_token(session, sid, tid, "Team", "Cyan")
    create_device_user("KeenLynx3")
    _consume_token(session, token, "KeenLynx3")

    assert revoke_session_devices(sid) == ["KeenLynx3"]
    find = app.security.datastore.find_user
    assert not find(username="KeenLynx3").active
    assert find(username="Ann").active


# ── The website ───────────────────────────────────────────────────────────

def _ask(app, client, name, method, path):
    """The status `name` gets, or the status without signing in if None."""
    headers = {}
    if name:
        user = app.security.datastore.find_user(username=name)
        headers["Authentication-Token"] = user.get_auth_token()
    # The session fixture holds one app context open, where whoever asked first
    # would stay signed in. An empty context gives each request its own, as on
    # the server.
    return contextvars.Context().run(
        lambda: client.open(path, method=method, json={}, headers=headers).status_code
    )


def test_only_administrators_can_use_the_website(app, session, people, client):
    make_administrator(app, session, "Boss")
    refused, admitted = set(), set()
    for rule in app.url_map.iter_rules():
        if not rule.rule.startswith("/api/skitak/") or "/enroll/" in rule.rule:
            continue
        if rule.rule == "/api/skitak/health":
            continue
        path = rule.rule
        for arg in rule.arguments:
            path = path.replace(f"<{arg}>", str(uuid.uuid4()))
        for method in rule.methods - {"HEAD", "OPTIONS"}:
            page = f"{method} {rule.rule}"
            for name in ("Ann", "Ivy"):  # an instructor is not an administrator
                assert _ask(app, client, name, method, path) == 403, f"{page} let {name} in"
            assert _ask(app, client, None, method, path) in (302, 401), f"{page} is open"
            refused.add(page)
            if method == "GET":
                assert _ask(app, client, "Boss", method, path) in (200, 404), page
                admitted.add(page)
    assert len(refused) > 20
    assert {"GET /api/skitak/teams", "GET /api/skitak/clients"} <= admitted
    assert _ask(app, client, "Boss", "GET", "/api/skitak/teams") == 200


def test_locking_the_ots_api_leaves_sign_in_and_health_open(monkeypatch):
    ots = Flask("ots")
    paths = ["/api/eud", "/api/point", "/api/map_state", "/api/cot/<x>", "/api/healthy",
             "/api/me", "/api/health", "/api/rabbitmq/<x>", "/Marti/api/tls/config"]
    for path in paths:
        ots.add_url_rule(path, path, lambda **_: "open")
    ots.add_url_rule("/api/login", "security.login", lambda: "open")
    monkeypatch.setattr(access, "admin_required", lambda view: "locked")
    access.lock_ots_api(ots)
    locked = {e for e, view in ots.view_functions.items() if view == "locked"}
    assert locked == {"/api/eud", "/api/point", "/api/map_state", "/api/cot/<x>", "/api/healthy"}


@pytest.mark.parametrize(("signed_in", "admin", "allowed"), [
    (False, False, False), (True, False, False), (True, True, True),
])
def test_only_administrators_get_live_positions(monkeypatch, signed_in, admin, allowed):
    from flask_socketio import SocketIO

    flask_app = Flask("feed")
    flask_app.secret_key = "x"
    socketio = SocketIO(flask_app)
    socketio.on("connect", namespace="/socket.io")(lambda auth=None: None)  # as OTS does
    access.lock_live_feed(socketio)
    monkeypatch.setattr(access, "current_user", SimpleNamespace(
        is_authenticated=signed_in, has_role=lambda role: admin and role == "administrator",
    ))
    browser = socketio.test_client(flask_app, namespace="/socket.io")
    assert browser.is_connected("/socket.io") is allowed
