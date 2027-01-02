"""Who can see, change and remove a route, and what reaches their phones."""
# ruff: noqa: F811
from __future__ import annotations

import json
import time
import uuid

import pytest
from bs4 import BeautifulSoup
from sqlalchemy import text
from test_visibility import make_administrator, people, queue, rabbit, user_id  # noqa: F401
from tests_support import add_phone

from skitak import groups, routes, sharing, visibility
from skitak.sharing import route

EVERYONE = ["Ann", "Bob", "Cat", "Ivy", "Zed", "Boss"]
LINE = [[45.45, 6.9, 2500], [45.46, 6.91, 2300]]


def group(team_id):
    return visibility.group_name_for_team(team_id)


@pytest.fixture()
def app_phones(session, people):
    """Each person's phone runs the SkiTAK app, except Bob's."""
    for name in EVERYONE:
        if name != "Bob":
            session.execute(text("UPDATE euds SET uid = :new WHERE uid = :old"),
                            {"new": f"SKITAK-IOS-{name}", "old": f"{name}-uid"})
    session.commit()
    return people


def phone(name):
    return f"{name}-uid" if name == "Bob" else f"SKITAK-IOS-{name}"


def send(session, name, detail):
    """{who: the types of event their phones are sent at once}"""
    event = BeautifulSoup(f'<event uid="e-{uuid.uuid4()}" type="{routes.ROUTES}">{detail}</event>', "xml").event
    reached = {}
    for d in route(session, user_id(session, name), phone(name), event):
        assert d.exchange == "dms"
        for who in EVERYONE:
            if f"{user_id(session, who)}.{phone(who)}" in d.keys:
                reached.setdefault(who, []).append(BeautifulSoup(d.cot, "xml").event["type"])
    return reached


def save(session, name, label, *teams, to=(), public=False, route_id=None):
    route_id = route_id or str(uuid.uuid4())
    line = " ".join(",".join(map(str, p)) for p in LINE)
    shared = "".join(f'<team id="{t}"/>' for t in teams)
    shared += "".join(f'<person id="{user_id(session, p)}"/>' for p in to)
    told = send(session, name, f'<save id="{route_id}" name="{label}" public="{int(public)}" line="{line}">{shared}</save>')
    return route_id, told


def sees(session):
    return {name: {r["name"] for r in routes.visible(session, user_id(session, name))} for name in EVERYONE}


def test_who_sees_each_kind_of_route(session, app_phones):
    blue = group(app_phones.blue)
    save(session, "Ann", "mine")
    [mine] = routes.visible(session, user_id(session, "Ann"))
    assert abs(mine["version"] / 1000 - time.time()) < 60  # the app shows it as a date
    assert sees(session) == {**dict.fromkeys(EVERYONE, set()), "Ann": {"mine"}}
    save(session, "Ann", "team", blue)
    save(session, "Ann", "person", to=["Bob"])
    save(session, "Ann", "public", public=True)
    assert sees(session) == {
        "Ann": {"mine", "team", "person", "public"}, "Bob": {"team", "person", "public"},
        "Cat": {"public"}, "Ivy": {"team", "public"}, "Zed": {"public"},
        "Boss": {"team", "public"},  # not what one person shares with another
    }


def test_nobody_can_share_with_a_team_or_person_they_cannot_message(session, app_phones):
    red = group(app_phones.red)
    for bad in (red, visibility.EVERYONE, visibility.NO_TEAM, visibility.ANON, sharing.INSTRUCTORS):
        save(session, "Ann", "no", bad, to=["Cat", "Zed"])
    assert sees(session) == {**dict.fromkeys(EVERYONE, set()), "Ann": {"no"}}
    teams, reachable = routes.choices(session, user_id(session, "Ann"))
    assert [t["name"] for t in teams] == ["Blue"]
    assert {"Bob", "Ivy", "Boss"} <= {p["name"] for p in reachable}
    assert not {"Ann", "Cat", "Zed"} & {p["name"] for p in reachable}


def test_only_the_owner_changes_a_route_and_admins_remove_only_public_ones(session, app_phones):
    blue = group(app_phones.blue)
    team, _ = save(session, "Ann", "team", blue)
    public, _ = save(session, "Ann", "public", public=True)
    for other in ("Bob", "Boss"):
        assert save(session, other, "stolen", public=True, route_id=team)[1] == {}
    for other in ("Bob", "Ivy", "Zed"):
        assert send(session, other, f'<delete id="{public}"/>') == {}
    assert send(session, "Boss", f'<delete id="{team}"/>') == {}
    assert sees(session)["Bob"] == {"team", "public"}
    assert send(session, "Boss", f'<delete id="{public}"/>')
    assert send(session, "Ann", f'<delete id="{team}"/>')
    assert sees(session) == dict.fromkeys(EVERYONE, set())


def test_everyone_concerned_hears_of_a_change(session, app_phones):
    blue, asks = group(app_phones.blue), [routes.ROUTES]
    route_id, told = save(session, "Ann", "a", blue)
    assert told == {"Ann": asks, "Ivy": asks, "Boss": asks, "Bob": ["b-m-r"]}  # Bob uses iTAK
    _, told = save(session, "Ann", "a", to=["Ivy"], route_id=route_id)
    assert told == {"Ann": asks, "Ivy": asks, "Boss": asks, "Bob": [sharing.REMOVE]}
    _, told = save(session, "Ann", "a", public=True, route_id=route_id)
    assert set(told) == {"Ann", "Ivy", "Cat", "Zed", "Boss"}  # other TAK apps don't get public ones


def ask(session, name, has=()):
    """(routes sent, the closing list) for a phone that already has some"""
    known = "".join(f'<has id="{i}" v="{v}"/>' for i, v in has)
    event = BeautifulSoup(f'<event uid="q" type="{routes.ROUTES}"><ask/>{known}</event>', "xml").event
    answer = route(session, user_id(session, name), phone(name), event)
    assert {tuple(d.keys) for d in answer} == {(f"{user_id(session, name)}.{phone(name)}",)}
    *sent, listed = [BeautifulSoup(d.cot, "xml").event for d in answer]
    return [e.find("route") for e in sent], listed.find("routes")


def test_a_phone_is_sent_only_what_is_new_to_it(session, app_phones):
    blue = group(app_phones.blue)
    one, _ = save(session, "Ann", "A &amp; &lt;b&gt;", blue, to=["Ivy"])
    (got,), listed = ask(session, "Ann")
    assert (got["name"], got["line"], got["own"], got["to"]) == (
        "A & <b>", "45.45,6.9,2500 45.46,6.91,2300", "1", "Blue, Ivy")
    assert ([t["id"] for t in got.find_all("team")], len(got.find_all("person"))) == ([blue], 1)
    assert {t["name"] for t in listed.find_all("team")} == {"Blue"}
    has = [(h["id"], h["v"]) for h in listed.find_all("has")]
    assert ask(session, "Ann", has)[0] == []
    # Others aren't told who else has it
    (got,), _ = ask(session, "Bob")
    assert (got["own"], got["by"], got["to"], got.find_all(["team", "person"])) == ("0", "Ann", "Blue", [])
    save(session, "Ann", "new name", blue, route_id=one)
    assert [r["name"] for r in ask(session, "Ann", has)[0]] == ["new name"]
    send(session, "Ann", f'<delete id="{one}"/>')
    assert ask(session, "Ann", has)[1].find_all("has") == []


def test_a_phone_is_told_to_ask_again_when_its_teams_change(app, session, app_phones, monkeypatch):
    published = []
    monkeypatch.setattr(sharing, "_publish", published.extend)
    session.execute(text("DELETE FROM skitak_saved_team_clients WHERE client_id IN (:a, :b)"),
                    {"a": app_phones.ids["Ann"], "b": app_phones.ids["Bob"]})
    session.commit()
    visibility.sync_visibility(app)
    [told] = published  # Bob's isn't the SkiTAK app
    assert told.keys == [f"{user_id(session, 'Ann')}.{phone('Ann')}"]
    assert "<changed/>" in told.cot


def test_leaving_a_team_or_being_blocked_ends_access(app, session, app_phones):
    save(session, "Ann", "team", group(app_phones.blue))
    save(session, "Ann", "public", public=True)
    session.execute(text("DELETE FROM skitak_saved_team_clients WHERE client_id = :c"), {"c": app_phones.ids["Bob"]})
    session.commit()
    visibility.sync_visibility(app)
    assert sees(session)["Bob"] == {"public"}
    bob = user_id(session, "Bob")
    groups.deactivate_device_user("Bob")
    assert routes.visible(session, bob) == []
    assert send(session, "Bob", "<ask/>") == {}
    assert save(session, "Bob", "x", public=True)[1] == {}
    assert sees(session)["Cat"] == {"public"}


@pytest.mark.parametrize("points", [
    None, "45,6", [], [[45, 6]], [[45, 6], [91, 6]], [[45, 6], [float("nan"), 6]], [[45, 6], ["x", 6]],
    [[45, 6], [45]], [[45, 6], [45, 6, 1, 2]], [[45, 6], [45, 6, "nan"]], [[45, 6], [45, 6, 1e9]],
    [[45, 6], {"lat": 1}], [[45, 6]] * (routes.MAX_POINTS + 1),
])
def test_refuses_what_is_not_a_line(points):
    with pytest.raises(routes.RouteError):
        routes._line(points)


def test_limits_how_many_each_person_keeps(session, app_phones, monkeypatch):
    monkeypatch.setattr(routes, "MAX_ROUTES_EACH", 1)
    one, _ = save(session, "Ann", "one")
    assert save(session, "Ann", "two")[1] == {}
    assert save(session, "Ann", "uno", route_id=one)[1]
    assert sees(session)["Ann"] == {"uno"}


def test_leaves_no_copy_in_the_servers_log(session, app_phones):
    from opentakserver.models.CoT import CoT

    uids = ["secret", "other"]
    for uid in uids:
        session.execute(CoT.__table__.insert().values(
            uid=uid, type=routes.ROUTES, xml="<event/>", sender_uid=phone("Ann"),
            timestamp=text("NOW()"), start=text("NOW()"), stale=text("NOW()")))
    session.commit()
    event = BeautifulSoup(f'<event uid="secret" type="{routes.ROUTES}"/>', "xml").event
    route(session, user_id(session, "Ann"), phone("Ann"), event)
    kept = dict(session.execute(text("SELECT uid, xml FROM cot WHERE uid = ANY(:u)"), {"u": uids}).all())
    assert kept == {"secret": "", "other": "<event/>"}
    session.execute(text("DELETE FROM cot"))
    session.commit()


def test_other_tak_apps_get_a_route_short_enough_for_them(session, app_phones):
    ann = user_id(session, "Ann")
    long = [[45 + i / 10000, 6.9] for i in range(routes.MAX_POINTS)]
    sent = routes.save(session, ann, {"name": 'Long "one"', "points": long, "teams": [group(app_phones.blue)]})
    cot = next(d.cot for d in sent if "b-m-r" in d.cot)
    assert len(cot) < 16_000
    event = BeautifulSoup(cot, "xml").event
    stops = [link["point"] for link in event.find_all("link")]
    assert (len(stops), stops[0], stops[-1]) == (100, "45.0,6.9,0", "45.0399,6.9,0")
    assert event.contact["callsign"] == 'Long "one"'


def test_the_website_saves_and_removes(app, session, app_phones, rabbit):
    published = []
    rabbit.basic_publish = lambda **kw: published.append(json.loads(kw["body"])["cot"])
    client, base = app.test_client(), "/api/skitak/routes"
    make_administrator(app, session, "Boss")
    boss = {"Authentication-Token": app.security.datastore.find_user(username="Boss").get_auth_token()}
    body = {"name": "Loop", "points": LINE, "people": [user_id(session, "Ann")], "teams": [{}], "is_public": "yes"}
    assert client.post(base, json=body, headers=boss).status_code == 201
    assert published
    got = client.get(base, headers=boss).get_json()["routes"]
    assert [(r["name"], r["to"], r["is_public"], r["points"]) for r in got] == [("Loop", ["Ann"], False, LINE)]
    for bad in ([], {"name": "x"}, {"name": " ", "points": LINE}, {"name": 5, "points": LINE}):
        assert client.post(base, json=bad, headers=boss).status_code == 400
    private, _ = save(session, "Ann", "private")
    assert client.delete(f"{base}/{private}", headers=boss).status_code == 404
    assert client.delete(f"{base}/nonsense", headers=boss).status_code == 404
    assert client.delete(f"{base}/{got[0]['id']}", headers=boss).status_code == 200


def test_routes_follow_someone_to_a_new_account(app, session, app_phones):
    """As when a blocked client is invited again."""
    save(session, "Ann", "hers")
    save(session, "Bob", "for Ann", to=["Ann"])
    groups.deactivate_device_user("Ann")
    token = session.execute(text(
        "INSERT INTO skitak_invite_tokens (token, team_name, callsign, expires_at) VALUES ('t', 'Blue', 'Ann', NOW()) RETURNING token"
    )).scalar_one()
    session.commit()
    with app.app_context():
        new = groups.replace_account("Ann", token)
    visibility.sync_visibility(app)
    assert {r["name"] for r in routes.visible(session, user_id(session, new))} == {"hers", "for Ann"}


def test_two_phones_of_one_person_both_hear(session, app_phones):
    add_phone(session, "Ann", "SKITAK-IOS-second", "Ann")
    event = BeautifulSoup(
        f'<event uid="e" type="{routes.ROUTES}"><save id="{uuid.uuid4()}" name="x" line="45,6 45,7"/></event>', "xml").event
    (told,) = route(session, user_id(session, "Ann"), phone("Ann"), event)
    assert len(told.keys) == 2
