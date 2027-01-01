"""Lasting invites: links that put a named person's phone in their teams for good."""
from __future__ import annotations

import pytest
from sqlalchemy import text
from tests_support import add_client, add_device, call, clean_accounts

from skitak import clients, enrollment, teams, visibility
from skitak.groups import deactivate_device_user


@pytest.fixture()
def phones(app, session, monkeypatch, tmp_path):
    """Invites can be redeemed, with the CA and RabbitMQ stood in for."""
    clean_accounts(session)
    (tmp_path / "certs").mkdir()
    app.config["OTS_CA_FOLDER"] = str(tmp_path)
    monkeypatch.setattr(enrollment, "_issue_p12", lambda callsign: callsign.encode())
    monkeypatch.setattr(enrollment, "_load_ca_cert", lambda: b"ca")
    monkeypatch.setattr(enrollment, "_load_truststore_p12", lambda: b"trust")
    monkeypatch.setattr("skitak.visibility._rebind_phones", lambda app, users: None)
    yield session
    clean_accounts(session)


def _invite(app, client_id):
    status, invite = call(
        app, clients.generate_enrollment, client_id, body={"team_name": "Family", "team_color": "Green"}
    )
    assert status == 200
    return invite["token"]


def _join(client, token):
    reply = client.get(f"/api/skitak/enroll/{token}")
    return reply.status_code, reply.get_json()


def _groups(session, name):
    return session.execute(
        text("""
            SELECT count(*) FROM groups_users gu JOIN groups g ON g.id = gu.group_id
            JOIN "user" u ON u.id = gu.user_id
            WHERE u.username = :name AND gu.direction = 'OUT'
              AND g.name NOT IN ('skitak-no-team', 'skitak-everyone')
        """),
        {"name": name},
    ).scalar_one()


def test_an_invite_without_a_session_puts_a_phone_in_its_team_for_good(app, client, phones):
    chloe = add_client(phones, "ChloeW")
    team = call(app, teams.create_saved_team, body={"name": "Family", "color": "Green"})[1]["id"]
    call(app, teams.add_team_client, team, chloe)
    token = _invite(app, chloe)

    status, joined = _join(client, token)
    assert status == 200
    assert (joined["callsign"], joined["teamName"], joined["teamColor"], joined["sessionId"]) == (
        "ChloeW", "Family", "Green", None,
    )
    assert _groups(phones, "ChloeW") == 1
    assert _join(client, token)[0] == 410  # works once


def test_a_link_preview_does_not_use_an_invite_up(app, client, phones):
    token = _invite(app, add_client(phones, "ChloeW"))
    for agent in ("WhatsApp/2.24 i", "facebookexternalhit/1.1 Facebot Twitterbot/1.0"):
        assert client.get(f"/join/{token}", headers={"User-Agent": agent}).status_code == 200
        assert client.head(f"/join/{token}", headers={"User-Agent": agent}).status_code == 200
    assert _join(client, token)[0] == 200


def test_a_cancelled_or_replaced_link_stops_working(app, client, phones):
    chloe = add_client(phones, "ChloeW")
    bens = _invite(app, add_client(phones, "Ben"))
    first, second = _invite(app, chloe), _invite(app, chloe)
    assert _join(client, first)[0] == 410
    assert call(app, clients.cancel_enrollment, chloe)[0] == 200
    assert _join(client, second)[0] == 410
    assert _join(client, bens)[0] == 200
    assert call(app, clients.cancel_enrollment, "not-an-id")[0] == 404


def test_cancelling_stops_a_used_package_being_downloaded_again(app, client, phones):
    chloe = add_client(phones, "ChloeW")
    package = f"/api/skitak/enroll/{_invite(app, chloe)}/package"
    assert client.get(package).status_code == 200
    assert client.get(package).status_code == 200
    call(app, clients.cancel_enrollment, chloe)
    assert client.get(package).status_code == 410


def test_a_lost_phone_stays_blocked_when_its_owner_joins_again(app, client, phones):
    from opentakserver.models.user import User

    chloe = add_client(phones, "ChloeW")
    team = call(app, teams.create_saved_team, body={"name": "Family"})[1]["id"]
    call(app, teams.add_team_client, team, chloe)
    add_device(phones, "ChloeW", "LOST")
    deactivate_device_user("ChloeW")
    (listed,) = teams.list_saved_teams(phones)[0]["clients"]
    assert listed["tak_uids"] == []

    status, joined = _join(client, _invite(app, chloe))
    assert (status, joined["callsign"]) == (200, "ChloeW1")
    accounts = dict(phones.query(User.username, User.active).all())
    assert accounts == {"ChloeW": False, "ChloeW1": True}
    assert (_groups(phones, "ChloeW"), _groups(phones, "ChloeW1")) == (0, 1)
    # Still the same person, with their past
    (listed,) = teams.list_saved_teams(phones)[0]["clients"]
    assert (listed["id"], listed["callsign"], listed["tak_uids"]) == (chloe, "ChloeW1", ["LOST"])


def test_an_invite_can_be_tried_again_if_the_certificate_failed(app, client, phones, monkeypatch):
    chloe = add_client(phones, "ChloeW")
    add_device(phones, "ChloeW", "LOST")
    deactivate_device_user("ChloeW")
    token = _invite(app, chloe)
    with monkeypatch.context() as broken:
        broken.setattr(enrollment, "_issue_p12", lambda callsign: 1 / 0)
        assert _join(client, token)[0] == 500
    status, joined = _join(client, token)
    assert (status, joined["callsign"]) == (200, "ChloeW1")


def test_a_removed_persons_link_stops_working(app, client, phones):
    chloe = add_client(phones, "ChloeW")
    token = _invite(app, chloe)
    assert call(app, clients.delete_client, chloe)[0] == 200
    assert _join(client, token)[0] == 410


def test_a_new_person_never_gets_an_old_accounts_name(app, phones):
    add_device(phones, "ChloeW", "OLD")  # an account, but nobody on the Clients page
    for name, expected in (("Chloe Ward", "ChloeW1"), ("Chloe West", "ChloeW2")):
        status, made = call(app, clients.create_client, body={"display_name": name})
        assert (status, made["callsign"]) == (201, expected)
    assert call(app, clients.create_client, body={"display_name": "C", "callsign": "chloew"})[1][
        "callsign"] == "chloew3"


def test_a_blocked_phone_is_cut_off_before_its_history_moves(app, client, phones, monkeypatch):
    chloe = add_client(phones, "ChloeW")
    team = call(app, teams.create_saved_team, body={"name": "Family"})[1]["id"]
    call(app, teams.add_team_client, team, chloe)
    add_device(phones, "ChloeW", "LOST")
    old = phones.execute(text("SELECT user_id FROM euds")).scalar_one()
    token = _invite(app, chloe)
    visibility.sync_visibility(app)
    deactivate_device_user("ChloeW")
    cut_off = []

    def rabbit_is_down(app, users):
        raise ConnectionError

    def rebind(app, users):
        if users is None or old in users:
            cut_off.append(phones.execute(text("SELECT user_id FROM euds")).scalar_one())

    monkeypatch.setattr(visibility, "_rebind_phones", rabbit_is_down)
    assert _join(client, token)[0] == 500
    monkeypatch.setattr(visibility, "_rebind_phones", rebind)
    assert _join(client, token)[0] == 200
    assert cut_off[0] == old
