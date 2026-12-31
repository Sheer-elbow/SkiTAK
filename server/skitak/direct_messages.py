"""
Keeps each phone's messages private to it.

OTS names a phone's message queue after the ID and name the phone gives itself,
and delivers direct messages by them without looking at groups. So a phone could
take on someone else's and read their messages. docker/teams/patch.py makes OTS
use these instead: a queue named after the account the phone signed in with, and
direct messages only to people who can see the sender.
"""
from __future__ import annotations

from sqlalchemy import text


def phone_queue(user_id: int | None, uid: str) -> str:
    """The RabbitMQ queue for one phone. The account comes from its certificate."""
    return f"{user_id or ''}.{uid}"


def queues_to_message(db_session, sender_id: int | None, dests: list[dict]) -> set[str]:
    """The queues a message may go to. `dests` are its <dest> tags' attributes."""
    queues: set[str] = set()
    for dest in dests:
        # As OTS does: callsign first, otherwise uid. Missions have neither.
        column = "callsign" if dest.get("callsign") else "uid"
        phones = db_session.execute(
            text(f"""
                SELECT e.user_id, e.uid FROM euds e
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
            """),
            {"address": dest.get(column), "sender": sender_id},
        )
        queues.update(phone_queue(user_id, uid) for user_id, uid in phones)
    return queues
