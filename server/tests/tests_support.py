"""Helpers shared by the tests."""
from __future__ import annotations

import inspect

from sqlalchemy import text

from skitak.groups import create_device_user


def call(app, endpoint, *args, body=None):
    """Run an endpoint without its sign-in check: (status, JSON)."""
    with app.test_request_context(method="POST", json=body or {}):
        resp = app.make_response(inspect.unwrap(endpoint)(*args))
        return resp.status_code, resp.get_json()


def add_client(session, callsign):
    cid = session.execute(
        text("INSERT INTO skitak_clients (display_name, callsign) VALUES (:c, :c) RETURNING id"),
        {"c": callsign},
    ).scalar_one()
    session.commit()
    return str(cid)


def add_device(session, callsign, uid):
    # OTS models can only be imported once conftest has set up Flask-Security
    from opentakserver.models.EUD import EUD

    device = EUD()
    device.uid = uid
    device.callsign = callsign
    device.user_id = create_device_user(callsign).id
    session.add(device)
    session.commit()


def clean_accounts(session):
    from opentakserver.models.EUD import EUD
    from opentakserver.models.GroupUser import GroupUser
    from opentakserver.models.user import User

    session.rollback()
    session.query(EUD).delete()
    session.query(GroupUser).delete()
    for user in session.query(User).all():
        user.roles = []
        session.delete(user)
    session.commit()
