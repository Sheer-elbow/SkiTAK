"""
OTS accounts for phones.

eud_handler authenticates a TLS client by looking up an OTS user whose username
matches the certificate CN, and drops the connection if none exists. So every
enrolled device needs an account. Deactivating it (`user.active = False`) makes
eud_handler refuse the certificate on the next connection, which is how SkiTAK
revokes one. Certificates are never revoked any other way, so an account that was
deactivated must stay so, and its name is never used again: that would let the old
phone back in. What an account can see is decided in visibility.py.
"""
from __future__ import annotations

import secrets
import uuid

from flask import current_app
from flask_security.utils import hash_password
from opentakserver.extensions import db, logger
from sqlalchemy import text

from .visibility import sync_visibility


def create_device_user(callsign: str):
    """
    Create (or find) the OTS user account a device authenticates as —
    eud_handler matches the cert CN against usernames. The password is random
    and never shared: these accounts exist only for cert authentication.
    """
    datastore = current_app.security.datastore
    user = datastore.find_user(username=callsign)
    if user is None:
        role = datastore.find_or_create_role(
            name="user", permissions={"user-read", "user-write"}
        )
        user = datastore.create_user(
            username=callsign,
            password=hash_password(secrets.token_urlsafe(32)),
            roles=[role],
        )
        db.session.commit()
        logger.info(f"SkiTAK: created device user {callsign}")

    return user


def free_callsign(base: str) -> str:
    """`base`, or with a number added if a person or an account ever had it."""
    callsign, suffix = base, 0
    while db.session.execute(
        text("""
            SELECT 1 FROM skitak_clients WHERE lower(callsign) = lower(:name)
            UNION ALL SELECT 1 FROM "user" WHERE lower(username) = lower(:name)
        """),
        {"name": callsign},
    ).first():
        suffix += 1
        callsign = f"{base[:60]}{suffix}"
    return callsign


def replace_account(callsign: str, token: str) -> str | None:
    """
    Give someone whose account was deactivated a new one, under a new name, as
    they redeem an invite. Their phones' history and what they shared move to it.
    Returns the new name, or None if no one has the old one any more.
    """
    # The old phone may still be connected, and is found by its account. So cut it
    # off before its history moves. If that fails, the invite can be tried again.
    sync_visibility(current_app._get_current_object())
    new = free_callsign(callsign)
    renamed = db.session.execute(
        text("UPDATE skitak_clients SET callsign = :new WHERE callsign = :old"),
        {"new": new, "old": callsign},
    ).rowcount
    if not renamed:
        db.session.rollback()
        return None
    db.session.execute(
        text("UPDATE skitak_invite_tokens SET callsign = :new WHERE token = :token"),
        {"new": new, "token": token},
    )
    account = create_device_user(new)  # commits the above too
    for table in ("euds", "skitak_shared", "skitak_saved_routes"):
        db.session.execute(
            text(f"""UPDATE {table} SET user_id = :new
                     WHERE user_id = (SELECT id FROM "user" WHERE username = :old)"""),
            {"new": account.id, "old": callsign},
        )
    db.session.execute(  # routes that others shared with them
        text("""UPDATE skitak_saved_routes SET people = array_replace(people, u.id, :new)
                FROM "user" u WHERE u.username = :old AND u.id = ANY(people)"""),
        {"new": account.id, "old": callsign},
    )
    db.session.commit()
    return new


def deactivate_device_user(callsign: str) -> bool:
    """
    Revoke a device's access: eud_handler rejects certs whose user is
    inactive. Returns True if a user was deactivated.
    """
    if not callsign:
        return False
    datastore = current_app.security.datastore
    user = datastore.find_user(username=callsign)
    if user is None or not user.active:
        return False
    user.active = False
    db.session.commit()
    logger.info(f"SkiTAK: deactivated device user {callsign}")
    return True


def revoke_session_devices(session_id: uuid.UUID) -> list[str]:
    """
    Deactivate every device user enrolled through this session's invites.
    Called on session end so ex-clients don't retain live tracking access.
    """
    rows = db.session.execute(
        text("""
            SELECT callsign FROM skitak_invite_tokens
            WHERE session_id = :session_id
              AND used_at IS NOT NULL
              AND callsign IS NOT NULL
        """),
        {"session_id": session_id},
    ).scalars().all()

    revoked = [cs for cs in rows if deactivate_device_user(cs)]
    if revoked:
        logger.info(f"SkiTAK: revoked {len(revoked)} device user(s) for session {session_id}")
    return revoked
