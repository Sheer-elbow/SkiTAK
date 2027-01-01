"""Who gets team chat and shared points, now and when they catch up later."""
# ruff: noqa: F811
from __future__ import annotations

import base64
import json
import re

import pytest
from bs4 import BeautifulSoup
from sqlalchemy import text
from test_visibility import _ask, make_administrator, people, queue, rabbit, user_id  # noqa: F401
from tests_support import add_phone, call

from skitak import icons, sharing, teams, visibility
from skitak.sharing import chat_event, point_event, route

EVERYONE = ["Ann", "Bob", "Cat", "Ivy", "Zed", "Boss"]


def group(team_id):
    return visibility.group_name_for_team(team_id)


def send(session, name, cot):
    """The names it reaches at once, as RabbitMQ would deliver it."""
    event = BeautifulSoup(cot, "xml").event
    deliveries = route(session, user_id(session, name), f"{name}-uid", event)
    if deliveries is None:
        return None
    reached = set()
    for person in EVERYONE:
        reads = {f"{g}.OUT" for g in sharing._groups(session, user_id(session, person), "OUT")}
        for d in deliveries:
            keys = reads if d.exchange == "groups" else {queue(session, person)}
            if keys & set(d.keys) and d.sender != f"{person}-uid":
                reached.add(person)
    return reached


def catch_up(session, name):
    """(teams to choose from, points that exist, text of everything kept) for a phone."""
    answer, *items = route(session, user_id(session, name), f"{name}-uid",
                           BeautifulSoup('<event uid="x" type="t-x-skitak"/>', "xml").event)
    assert {tuple(d.keys) for d in [answer, *items]} == {(queue(session, name),)}
    answer = BeautifulSoup(answer.cot, "xml").event
    texts = []
    for item in items:
        event = BeautifulSoup(item.cot, "xml").event
        texts.append(event.remarks.text if event.remarks else event.contact["callsign"])
    return [t["name"] for t in answer.find_all("team")], len(answer.find_all("item")), texts


def chat(name, body, group=""):
    return chat_event(f"{name}-uid", name, body, sharing.dest(group))


def point(name, label, group=""):
    return point_event(f"{name}-uid", name, label, 45.45, 6.98, sharing.dest(group))


def to(cot, **dest):
    attrs = " ".join(f'{k}="{v}"' for k, v in dest.items())
    return cot.replace("</detail>", f"<marti><dest {attrs}/></marti></detail>")


@pytest.mark.parametrize("make", [chat, point])
def test_a_team_choice_reaches_that_team_and_admins(session, people, make):
    blue, red = group(people.blue), group(people.red)
    assert send(session, "Ivy", make("Ivy", "to blue", blue)) == {"Ann", "Bob", "Boss"}
    assert send(session, "Ivy", make("Ivy", "to red", red)) == {"Cat", "Boss"}
    assert send(session, "Boss", make("Boss", "admin to red", red)) == {"Cat", "Ivy"}
    # Later, in the same places
    got = {name: catch_up(session, name)[2] for name in EVERYONE}
    assert got == {
        "Ann": ["to blue"], "Bob": ["to blue"], "Cat": ["to red", "admin to red"],
        "Ivy": ["to blue", "to red", "admin to red"], "Zed": [],
        "Boss": ["to blue", "to red", "admin to red"],
    }


@pytest.mark.parametrize("make", [chat, point])
def test_other_tak_apps_reach_all_the_senders_teams(session, people, make):
    assert send(session, "Ann", make("Ann", "a")) == {"Bob", "Ivy", "Boss"}
    assert send(session, "Ivy", make("Ivy", "b")) == {"Ann", "Bob", "Cat", "Boss"}
    assert send(session, "Zed", make("Zed", "c")) == {"Boss"}
    assert send(session, "Boss", make("Boss", "d")) == {"Ann", "Bob", "Cat", "Ivy", "Zed"}


@pytest.mark.parametrize("make", [chat, point])
def test_nobody_can_send_to_a_team_they_are_not_in(session, people, make):
    for name in ("Ann", "Zed"):
        assert send(session, name, make(name, "x", group(people.red))) == set()
        assert send(session, name, make(name, "x", "__ANON__")) == set()
        assert send(session, name, make(name, "x", visibility.NO_TEAM)) == set()
    assert all(catch_up(session, name)[2] == [] for name in EVERYONE)


def test_direct_messages_stay_between_two_people(app, session, people):
    assert send(session, "Ann", to(chat("Ann", "psst"), uid="Bob-uid")) == {"Bob"}
    assert send(session, "Ann", to(chat("Ann", "no"), callsign="Cat")) == set()
    got = {name: catch_up(session, name)[2] for name in EVERYONE}
    assert {name for name, texts in got.items() if texts} == {"Ann", "Bob"}
    assert website(app, session)["items"] == []


@pytest.mark.parametrize("make", [chat, point])
def test_instructors_only(app, session, people, make):
    # Bob instructs Red, so Ann in Blue can't reach Bob as an instructor
    call(app, teams.add_team_client, people.red, people.ids["Bob"], body={"instructor": True})
    visibility.sync_visibility(app)
    assert send(session, "Ann", make("Ann", "help", sharing.INSTRUCTORS)) == {"Ivy"}
    assert send(session, "Cat", make("Cat", "help", sharing.INSTRUCTORS)) == {"Bob", "Ivy"}
    assert send(session, "Ivy", make("Ivy", "hi", sharing.INSTRUCTORS)) == {"Bob"}
    assert send(session, "Boss", make("Boss", "meet", sharing.INSTRUCTORS)) == {"Bob", "Ivy"}
    assert send(session, "Zed", make("Zed", "x", sharing.INSTRUCTORS)) == set()
    assert catch_up(session, "Ann")[2] == ["help"]
    assert catch_up(session, "Ivy")[2] == ["help", "help", "hi", "meet"]
    assert [i["to"] for i in website(app, session)["items"]] == [["Instructors"]]  # only Boss's own


def test_a_reply_to_an_instructors_message_goes_only_to_its_sender(session, people):
    """iTAK answers in the room a message came in."""
    event = BeautifulSoup(chat("Ann", "All Chat Rooms?", sharing.INSTRUCTORS), "xml").event
    (delivery,) = route(session, user_id(session, "Ann"), "Ann-uid", event)
    got = BeautifulSoup(delivery.cot, "xml").event
    assert (got.find("__chat")["id"], got.chatgrp["uid0"], got.chatgrp["uid1"]) == ("Ivy-uid", "Ann-uid", "Ivy-uid")
    assert (got["uid"], got.remarks.text) == (event["uid"], "All Chat Rooms?")


def test_the_website_writes_to_one_person_and_gets_the_reply(app, session, people, rabbit):
    published = []
    rabbit.basic_publish = lambda **kw: published.append((kw["exchange"], kw["routing_key"]))
    ann, boss = (f"person-{user_id(session, n)}" for n in ("Ann", "Boss"))
    shown = website(app, session)["people"]
    assert {"Ann", "Bob", "Cat", "Ivy", "Zed"} <= {p["name"] for p in shown}
    assert boss not in {p["id"] for p in shown}

    assert website(app, session, {"to": ann, "text": "Where are you?"}) == 201
    assert published == [("dms", queue(session, "Ann"))]
    web = f"SKITAK-WEB-{user_id(session, 'Boss')}"
    send(session, "Ann", to(chat("Ann", "Here"), uid=web))
    send(session, "Ann", to(chat("Ann", "to your phone"), uid="Boss-uid"))
    send(session, "Ann", to(chat("Ann", "secret"), uid="Bob-uid"))
    assert [(i["text"], i["to"], i["sender_id"]) for i in website(app, session)["items"]] == [
        ("Where are you?", ["Ann"], boss), ("Here", ["you"], ann), ("to your phone", ["you"], ann),
    ]


def test_a_phone_cannot_pass_for_the_website(app, session, people):
    make_administrator(app, session, "Boss")
    web = f"SKITAK-WEB-{user_id(session, 'Boss')}"
    session.execute(text("UPDATE euds SET uid = :web WHERE uid = 'Bob-uid'"), {"web": web})
    session.commit()
    event = BeautifulSoup(to(chat("Ann", "Here"), uid=web), "xml").event
    deliveries = route(session, user_id(session, "Ann"), "Ann-uid", event)
    boss = user_id(session, "Boss")  # whose own phone gets the reply too
    assert [d.keys for d in deliveries] == [[f"{boss}.Boss-uid"], [f"{boss}.{web}"]]


@pytest.mark.parametrize("address", [{"callsign": "Bob"}, {"uid": "Bob-uid"}, {"uid": "Bob-new"}])
def test_a_message_reaches_all_of_a_persons_phones_as_a_chat_with_its_sender(session, people, address):
    add_phone(session, "Bob", "Bob-new", "Bob")
    cot = chat("Ann", "psst").replace("All Chat Rooms", address.get("uid", "Bob-uid"))
    event = BeautifulSoup(to(cot, **address), "xml").event
    deliveries = route(session, user_id(session, "Ann"), "Ann-uid", event)
    bob = user_id(session, "Bob")
    assert [d.keys for d in deliveries] == [[f"{bob}.Bob-new"], [f"{bob}.Bob-uid"]]
    rooms = [BeautifulSoup(d.cot, "xml").find("__chat")["id"] for d in deliveries]
    assert rooms == ["Bob-new", "Bob-uid"]
    assert send(session, "Cat", to(chat("Cat", "no"), **address)) == set()


def test_leaving_a_team_ends_access_to_what_was_said(app, session, people):
    send(session, "Bob", chat("Bob", "hello"))
    call(app, teams.remove_team_client, people.blue, people.ids["Ann"])
    visibility.sync_visibility(app)
    assert catch_up(session, "Ann") == (["Admins"], 0, [])


def test_the_teams_a_phone_can_choose(session, people):
    assert catch_up(session, "Ann")[0] == ["Blue", "Instructors"]
    assert catch_up(session, "Ivy")[0] == ["Blue", "Red"]
    assert catch_up(session, "Zed")[0] == ["Admins"]
    assert catch_up(session, "Boss")[0] == ["Blue", "Red", "Instructors", "Everyone"]


def test_only_its_owner_can_move_or_remove_a_point(session, people):
    cot = point("Ann", "Lunch")
    uid = re.search(r'uid="([^"]+)"', cot)[1]
    removal = f'<event uid="r" type="t-x-d-d"><detail><link uid="{uid}"/><__forcedelete/></detail></event>'
    assert send(session, "Ann", cot) == {"Bob", "Ivy", "Boss"}

    for name in ("Bob", "Cat"):
        assert send(session, name, cot.replace("Lunch", "Cliff")) == set()
        assert send(session, name, removal) == set()
    assert catch_up(session, "Bob")[1:] == (1, ["Lunch"])

    assert send(session, "Ann", cot.replace("Lunch", "Tea")) == {"Bob", "Ivy", "Boss"}
    assert catch_up(session, "Bob")[1:] == (1, ["Tea"])
    assert send(session, "Ann", removal) == {"Ann", "Bob", "Ivy", "Boss"}
    assert catch_up(session, "Bob")[1:] == (0, [])


def test_the_app_is_told_once_its_message_is_kept(session, people):
    cot = chat("Ann", "hi", group(people.blue)).replace("<detail>", "<detail><__skitak/>")
    event = BeautifulSoup(cot, "xml").event
    ann = user_id(session, "Ann")
    first, again = (route(session, ann, "Ann-uid", event) for _ in range(2))
    assert [d.exchange for d in first] == ["groups", "dms"]
    assert [(d.keys, d.sender) for d in again] == [([queue(session, "Ann")], sharing.SERVER_UID)]


def test_positions_alerts_and_pointers_are_left_to_ots(session, people):
    for cot in (
        '<event uid="Ann-uid" type="a-f-G-U-C"><contact callsign="Ann"/></event>',
        '<event uid="x" type="a-f-G-U-C"><contact callsign="A" endpoint="*:-1:stcp"/></event>',
        '<event uid="Ann-uid-9-1-1" type="b-a-o-tbl"><contact callsign="Ann"/></event>',
        '<event uid="p" type="b-m-p-s-p-i"/>',
        '<event uid="p" type="t-x-d-d"><link uid="Ann-uid"/></event>',
    ):
        assert send(session, "Ann", cot) is None
    assert catch_up(session, "Bob")[2] == []


def test_events_that_would_harm_other_phones_are_dropped(session, people):
    assert send(session, "Ann", chat("Ann", "x" * sharing.MAX_EVENT_LENGTH)) == set()
    for lat in ("nan", "inf", "90", ""):
        assert send(session, "Ann", point("Ann", "p").replace('lat="45.45"', f'lat="{lat}"')) == set()
    assert catch_up(session, "Bob")[2] == []


def test_everything_goes_after_a_week(session, people):
    send(session, "Ann", chat("Ann", "old"))
    session.execute(text("UPDATE skitak_shared SET sent_at = NOW() - INTERVAL '8 days'"))
    session.commit()
    assert catch_up(session, "Bob")[2] == []
    send(session, "Ann", chat("Ann", "new"))
    assert session.execute(text("SELECT COUNT(*) FROM skitak_shared")).scalar_one() == 1


# ── The website ───────────────────────────────────────────────────────────

def website(app, session, body=None, delete=None):
    make_administrator(app, session, "Boss")
    boss = app.security.datastore.find_user(username="Boss")
    token = {"Authentication-Token": boss.get_auth_token()}
    client = app.test_client()
    if body is not None:
        return client.post("/api/skitak/shared", json=body, headers=token).status_code
    if delete:
        return client.delete(f"/api/skitak/shared/{delete}", headers=token).status_code
    return client.get("/api/skitak/shared", headers=token).get_json()


def test_the_website_sends_reads_and_removes(app, session, people, rabbit):
    published = []
    rabbit.basic_publish = lambda **kw: published.append(
        (kw["exchange"], kw["routing_key"], *kw["properties"].headers["CC"], json.loads(kw["body"])["cot"])
    )
    blue = group(people.blue)
    send(session, "Ann", chat("Ann", "<b>hi</b> & bye".replace("&", "and")))
    assert website(app, session, {"to": blue, "text": 'Lifts "shut" & <windy>'}) == 201
    assert website(app, session, {"to": "", "name": "Café", "lat": 45.4, "lon": 6.9}) == 201
    assert published[0][0] == "groups"
    assert set(published[0][1:-1]) == {f"{blue}.OUT", "skitak-everyone.OUT"}  # team IDs are random, so in any order

    seen = website(app, session)
    assert [t["name"] for t in seen["teams"]] == ["Blue", "Red", "Instructors", "Everyone"]
    assert [(i["kind"], i["sender"], i["text"], i["own"]) for i in seen["items"]] == [
        ("chat", "Ann", "<b>hi</b> and bye", False),
        ("chat", "Boss", 'Lifts "shut" & <windy>', True),
        ("point", "Boss", "Café", True),
    ]
    assert [i["to"] for i in seen["items"]] == [["Blue"], ["Blue"], ["Everyone"]]
    assert catch_up(session, "Bob")[2] == ["<b>hi</b> and bye", 'Lifts "shut" & <windy>', "Café"]

    assert website(app, session, delete=seen["items"][2]["uid"]) == 200
    assert "<__forcedelete/>" in published[-1][-1]
    assert website(app, session, delete=seen["items"][0]["uid"]) == 404  # messages stay
    assert catch_up(session, "Bob")[1] == 0


@pytest.fixture()
def flag(session):
    """One icon, as OTS stores them."""
    path = icons.CHOICES[0]["path"]
    iconset, _, file = path.split("/")
    session.execute(text("DELETE FROM icons"))
    session.execute(
        text("INSERT INTO icons (iconset_uid, filename, bitmap) VALUES (:s, :f, :b)"),
        {"s": iconset, "f": file, "b": b"a flag"},
    )
    session.commit()
    yield path
    session.execute(text("DELETE FROM icons"))
    session.commit()


def test_points_keep_their_icons(app, session, people, rabbit, flag):
    rabbit.basic_publish = lambda **kw: None
    assert website(app, session, {"to": "", "name": "Meet", "lat": 45, "lon": 7, "icon": flag}) == 201
    assert website(app, session, {"to": "", "name": "x", "lat": 45, "lon": 7, "icon": "a/b/c.png"}) == 400
    for kind, detail in [
        ("a-u-G", f'<usericon iconsetpath="{flag}"/>'),
        ("a-h-G", '<usericon iconsetpath="COT_MAPPING_2525B/a-h/a-h-G"/>'),
        ("a-n-A", ""),
        ("b-m-p-s-m", '<color argb="-65536"/><usericon iconsetpath="COT_MAPPING_SPOTMAP/b-m-p-s-m/-65536"/>'),
        ("b-m-p-w", '<color argb="x"/>'),
    ]:
        send(session, "Ann", f'<event uid="{kind}" type="{kind}"><point lat="45" lon="7"/><detail>{detail}</detail></event>')
    seen = website(app, session)
    assert [(i["icon"], i["color"]) for i in seen["items"]] == [
        (flag, "#ffffff"), (flag, "#f59e0b"), ("COT_MAPPING_2525B/a-h", "#f59e0b"),
        ("COT_MAPPING_2525B/a-n", "#f59e0b"), (None, "#ff0000"), (None, "#f59e0b"),
    ]
    assert seen["icons"] == icons.CHOICES


def test_a_phone_can_ask_for_pictures(session, people, flag):
    asked = [flag, "COT_MAPPING_2525B/a-k", "COT_MAPPING_2525B/../../schema", "nope/x/y.png", "short", ""]
    request = f'<event uid="x" type="t-x-skitak">{"".join(f"<icon path={p!r}/>" for p in asked)}</event>'
    (answer,) = route(session, user_id(session, "Ann"), "Ann-uid", BeautifulSoup(request, "xml").event)
    assert answer.keys == [queue(session, "Ann")]
    got = {i["path"]: base64.b64decode(i["png"]) for i in BeautifulSoup(answer.cot, "xml").find_all("icon")}
    assert got.keys() == set(asked)
    assert got[flag] == b"a flag"
    assert got["nope/x/y.png"] == got[""] == icons.picture(session, "COT_MAPPING_2525B/a-u")
    assert all(png.startswith(b"\x89PNG") for path, png in got.items() if path != flag)


@pytest.mark.parametrize("body, status", [
    ({"to": "skitak-nowhere", "text": "x"}, 404),
    ({"to": "person-0", "text": "x"}, 404),
    ({"to": ["x"], "text": "x"}, 404),
    ({"text": "x"}, 404),
    ({"to": "", "text": "\x00 "}, 400),
    ({"to": "", "text": "x" * 251}, 400),
    ({"to": "", "name": "P", "lat": "nan", "lon": 1}, 400),
    ({"to": "", "name": "P"}, 400),
    ([], 400),
])
def test_the_website_refuses_nonsense(app, session, people, body, status):
    assert website(app, session, body) == status
