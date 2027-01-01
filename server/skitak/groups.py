"""
OTS accounts for phones.

eud_handler authenticates a TLS client by looking up an OTS user whose username
matches the certificate CN, and drops the connection if none exists. So every
enrolled device needs an account. Deactivating it (`user.active = False`) makes
eud_handler refuse the certificate on the next connection, which is how SkiTAK
revokes one. What an account can see is decided in visibility.py.
"""
from __future__ import annotations

import secrets
import uuid

from flask import current_app
from flask_security.utils import hash_password
from opentakserver.extensions import db, logger


def create_device_user(callsign: str):
    """
    Create (or reactivate) the OTS user account a device authenticates as —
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
    elif not user.active:
        user.active = True
        db.session.commit()
        logger.info(f"SkiTAK: reactivated device user {callsign}")

    return user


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
    from sqlalchemy import text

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
