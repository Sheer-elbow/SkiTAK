"""
Keeps direct messages inside teams.

OTS delivers anything addressed to one person straight to their phone, without
looking at groups. docker/teams/patch.py adds a call to may_message to OTS's
cot_parser, so a phone reaches only people who can see it: its own teams and
the admins, or everyone if it belongs to an admin.
"""
from __future__ import annotations

from sqlalchemy import text


def may_message(db_session, sender_id: int | None, dest: dict) -> bool:
    """Whether a CoT <dest> may be delivered. `dest` is the tag's attributes."""
    # The same choice cot_parser makes: callsign first, otherwise uid
    column, address = "callsign", dest.get("callsign")
    if not address:
        column, address = "uid", dest.get("uid")
    if not address:
        return True  # addressed to a mission, which cot_parser handles itself
    if sender_id is None:
        return False
    return bool(db_session.execute(
        text(f"""
            SELECT EXISTS (
                SELECT 1 FROM euds e
                WHERE e.{column} = :address AND (
                    e.user_id = :sender OR EXISTS (
                        SELECT 1
                        FROM groups_users reads
                        JOIN groups_users writes ON writes.group_id = reads.group_id
                        WHERE reads.user_id = e.user_id
                          AND reads.direction = 'OUT' AND reads.enabled
                          AND writes.user_id = :sender
                          AND writes.direction = 'IN' AND writes.enabled
                    )
                )
            )
        """),
        {"address": address, "sender": sender_id},
    ).scalar())
