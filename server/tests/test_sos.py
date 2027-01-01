"""Who can clear an SOS, and who hears about it."""
# ruff: noqa: F811
from __future__ import annotations

import json
from datetime import datetime, timezone
from types import SimpleNamespace

import pytest
from bs4 import BeautifulSoup
from sqlalchemy import text
from test_sharing import send, website
from test_visibility import _ask, people, queue, rabbit, user_id  # noqa: F401

from skitak import sos
from skitak.sharing import route


@pytest.fixture(autouse=True)
def no_old_alerts(session, people):
    yield
    session.rollback()
    session.execute(text("DELETE FROM alerts"))
    session.commit()


def raise_sos(session, name, uid=None, minutes_ago=5):
    """As OTS stores one, which it does before asking where it goes."""
    session.execute(text("""
        INSERT INTO alerts (uid, sender_uid, start_time, alert_type)
        VALUES (:uid, :phone, (NOW() AT TIME ZONE 'utc') - make_interval(mins => :ago), '911')
    """), {"uid": uid or f"{name}-uid-9-1-1", "phone": f"{name}-uid", "ago": minutes_ago})
    session.commit()


def clear_event(name):
    return f'<event uid="x" type="{sos.CLEAR}"><detail><link uid="{name}-uid"/></detail></event>'


def cancel_event(name):
    return (f'<event uid="{name}-uid-9-1-1" type="b-a-o-can"><detail>'
            '<emergency cancel="true"/></detail></event>')


def deliveries(session, name, cot):
    return route(session, user_id(session, name), f"{name}-uid", BeautifulSoup(cot, "xml").event)


def still_open(session, name):
    """{whose SOS: whether this phone may clear it}, as its app is told."""
    answer = BeautifulSoup(deliveries(session, name, '<event uid="x" type="t-x-skitak"/>')[0].cot, "xml")
    return {s["uid"].removesuffix("-uid"): s["clear"] == "1" for s in answer.find("__sos").find_all("sos")}


def test_only_the_person_their_instructors_and_admins_can_clear_it(session, people):
    raise_sos(session, "Ann")
    told = {name: still_open(session, name) for name in ("Ann", "Bob", "Cat", "Ivy", "Zed", "Boss")}
    assert told == {
        "Ann": {"Ann": True}, "Ivy": {"Ann": True}, "Boss": {"Ann": True},
        "Bob": {"Ann": False}, "Cat": {}, "Zed": {},
    }
    for name in ("Bob", "Cat", "Zed"):
        assert send(session, name, clear_event("Ann")) == set()
        assert still_open(session, "Ivy") == {"Ann": True}
    for name in ("Ann", "Ivy", "Boss"):
        assert send(session, name, clear_event("Ann")) == {"Ann", "Bob", "Ivy", "Boss"}
        assert still_open(session, "Ivy") == {}
        assert send(session, name, clear_event("Ann")) == set()  # nothing left to clear
        raise_sos(session, "Ann", minutes_ago=0)


def test_everyone_is_told_who_cleared_it(session, people):
    raise_sos(session, "Ann", minutes_ago=6)
    raise_sos(session, "Ann", minutes_ago=5)  # TAK apps repeat it
    to_groups, to_ann, note = deliveries(session, "Ivy", clear_event("Ann"))
    assert to_ann.keys == [queue(session, "Ann")]
    for d in (to_groups, to_ann):
        event = BeautifulSoup(d.cot, "xml").event
        assert (event["uid"], event["type"]) == ("Ann-uid-9-1-1", "b-a-o-can")
        assert event.emergency["cancel"] == "true"
    assert 'senderCallsign="Ivy"' in note.cot and "Ann is confirmed OK" in note.cot
    assert catch_up_texts(session, "Bob") == ["Ann is confirmed OK. SOS cleared."]
    assert catch_up_texts(session, "Cat") == []


def catch_up_texts(session, name):
    _answer, *items = deliveries(session, name, '<event uid="x" type="t-x-skitak"/>')
    return [e.remarks.text for d in items if (e := BeautifulSoup(d.cot, "xml").event).remarks]


def test_a_phone_that_was_out_of_signal_learns_that_its_own_was_cleared(session, people):
    raise_sos(session, "Ann")
    deliveries(session, "Ivy", clear_event("Ann"))
    cleared_at = session.execute(text("SELECT cancel_time FROM alerts")).scalar_one()
    _answer, cancel, _note = deliveries(session, "Ann", '<event uid="x" type="t-x-skitak"/>')
    event = BeautifulSoup(cancel.cot, "xml").event
    # The time it was cleared, so that the app doesn't take it for a newer SOS's
    assert event["type"] == "b-a-o-can" and event["time"] == cleared_at.strftime("%Y-%m-%dT%H:%M:%S.%fZ")
    raise_sos(session, "Ann", minutes_ago=0)
    assert all("b-a-o-can" not in d.cot for d in deliveries(
        session, "Ann", '<event uid="x" type="t-x-skitak"/>'))


def test_an_sos_sent_again_after_it_was_cleared_alarms_nobody(session, people):
    again = '<event uid="Ann-uid-9-1-1" type="b-a-o-tbl"><detail><emergency type="911"/></detail></event>'
    raise_sos(session, "Ann")
    assert send(session, "Ann", again) is None  # left to OTS, which passes it on
    deliveries(session, "Ivy", clear_event("Ann"))
    session.execute(text("""
        INSERT INTO alerts (uid, sender_uid, start_time, alert_type)
        SELECT uid, sender_uid, start_time, alert_type FROM alerts LIMIT 1"""))
    session.commit()
    assert send(session, "Ann", again) == set()
    assert still_open(session, "Ivy") == {}
    assert "b-a-o-can" in deliveries(session, "Ann", '<event uid="x" type="t-x-skitak"/>')[1].cot
    raise_sos(session, "Ann", minutes_ago=0)
    assert send(session, "Ann", again) is None  # but a new one does
    assert still_open(session, "Ivy") == {"Ann": True}


def test_a_phone_cannot_pretend_to_be_another(session, people):
    raise_sos(session, "Ann")
    for uid in ("Ann-uid", "Ann-uid-9-1-1"):
        forged = cancel_event("Ann").replace("Ann-uid-9-1-1", uid)
        assert send(session, "Bob", forged) == set()
        assert send(session, "Bob", forged.replace('cancel="true"', 'type="911"')) == set()
    assert still_open(session, "Ivy") == {"Ann": True}
    # Nor by sending one in Ann's name and clearing that
    raise_sos(session, "Bob", uid="Ann-uid-9-1-1", minutes_ago=1)
    assert send(session, "Bob", clear_event("Ann")) == set()
    assert still_open(session, "Ivy") == {"Ann": True}


def test_cancelling_your_own_still_works_and_closes_every_repeat(session, people):
    raise_sos(session, "Ann", minutes_ago=6)
    raise_sos(session, "Ann", minutes_ago=5)
    assert send(session, "Ann", cancel_event("Ann")) is None  # left to OTS
    assert still_open(session, "Ivy") == {}


def test_the_website_shows_and_clears_one(app, session, people, rabbit, client):
    published = []
    rabbit.basic_publish = lambda **kw: published.append(json.loads(kw["body"])["cot"])
    raise_sos(session, "Zed")
    shown, = website(app, session)["sos"]
    assert (shown["uid"], shown["name"], shown["lat"]) == ("Zed-uid", "Zed", None)
    assert _ask(app, client, "Ann", "delete", "/api/skitak/sos/Zed-uid") == 403
    assert _ask(app, client, "Boss", "delete", "/api/skitak/sos/Zed-uid") == 200
    assert "b-a-o-can" in published[0]
    assert website(app, session)["sos"] == []
    assert _ask(app, client, "Boss", "delete", "/api/skitak/sos/Zed-uid") == 404


# ── A phone that had no signal ────────────────────────────────────────────

def missed(session, name):
    """[(event type, whose SOS)] that a phone is told on connecting."""
    sent = []
    channel = SimpleNamespace(basic_publish=lambda **kw: sent.append(kw))
    sos.tell_phone(session, channel, user_id(session, name), f"{name}-uid", "1")
    assert {(kw["exchange"], kw["routing_key"]) for kw in sent} <= {("dms", queue(session, name))}
    events = [BeautifulSoup(json.loads(kw["body"])["cot"], "xml").event for kw in sent]
    return [(e["type"], e["uid"].removesuffix("-uid-9-1-1")) for e in events]


def last_heard(session, name, minutes_ago):
    session.execute(text("""
        UPDATE euds SET last_event_time = (NOW() AT TIME ZONE 'utc') - make_interval(mins => :ago)
        WHERE uid = :uid
    """), {"uid": f"{name}-uid", "ago": minutes_ago})
    session.commit()


def test_a_phone_is_told_about_an_open_sos_when_it_connects(session, people):
    raise_sos(session, "Ann", minutes_ago=30)
    told = {name: missed(session, name) for name in ("Ann", "Bob", "Cat", "Ivy", "Zed", "Boss")}
    anns = [("b-a-o-tbl", "Ann")]
    assert told == {"Ann": [], "Bob": anns, "Ivy": anns, "Boss": anns, "Cat": [], "Zed": []}


def test_an_sos_cleared_meanwhile_raises_no_alarm(session, people):
    last_heard(session, "Ivy", minutes_ago=20)   # saw it, but not its repeat or that it was cleared
    raise_sos(session, "Ann", minutes_ago=30)
    raise_sos(session, "Ann", minutes_ago=10)
    sos._close(session, "Ann-uid")
    assert missed(session, "Bob") == []          # has never connected before
    assert missed(session, "Ivy") == [("b-a-o-can", "Ann")]
    last_heard(session, "Ivy", minutes_ago=-20)  # has been connected since
    assert missed(session, "Ivy") == []


def test_a_forgotten_sos_is_not_repeated_for_ever(session, people):
    raise_sos(session, "Ann", minutes_ago=25 * 60)
    assert missed(session, "Bob") == []


def test_the_event_keeps_the_time_it_was_sent(session, people):
    raise_sos(session, "Ann", minutes_ago=30)
    row, = sos.open_sos(session)
    event = BeautifulSoup(sos._sos_event(row), "xml").event
    assert event["time"] == row.start_time.strftime("%Y-%m-%dT%H:%M:%S.%fZ")
    assert event["stale"] > datetime.now(timezone.utc).isoformat()  # or TAK apps would ignore it
    assert event.emergency["type"] == "911"


def test_trouble_finding_sos_does_not_stop_a_phone_connecting(session, people):
    def broken(**kw):
        raise ConnectionError
    raise_sos(session, "Ann")
    sos.tell_phone(session, SimpleNamespace(basic_publish=broken), user_id(session, "Bob"), "Bob-uid", "1")
