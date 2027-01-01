"""
Keeps each phone's messages private to it.

OTS names a phone's message queue after the ID and name the phone gives itself,
and delivers direct messages by them without looking at groups. So a phone could
take on someone else's and read their messages. docker/teams/patch.py makes OTS
use these instead: a queue named after the account the phone signed in with, and
direct messages only to people who can see the sender.

One person can use several apps, or reinstall one. OTS refuses a second phone with
the same name, so each is recorded under a name of its own (see record_name), and a
message to any of a person's phones goes to all of them.
"""
from __future__ import annotations

from sqlalchemy import text

# The website counts as a phone of each administrator, so that people can reply
# to what it sends. Nobody's real phone may pass for it.
PHONES = """(
    SELECT user_id, uid, callsign FROM euds
    WHERE user_id IS NOT NULL AND uid NOT LIKE 'SKITAK-WEB-%'
    UNION ALL
    SELECT u.id, 'SKITAK-WEB-' || u.id, u.username FROM "user" u
    JOIN roles_users ru ON ru.user_id = u.id
    JOIN role r ON r.id = ru.role_id AND r.name = 'administrator'
)"""


def phone_queue(user_id: int | None, uid: str) -> str:
    """The RabbitMQ queue for one phone. The account comes from its certificate."""
    return f"{user_id or ''}.{uid}"


def record_name(db_session, user_id: int | None, uid: str, name: str) -> str:
    """
    The name to record a phone under: its own, with a number added if another phone
    has it or it is someone else's account name. Nobody loses a name to a newcomer.
    The website shows this name. Other phones show the one the phone itself sends.
    """
    # Held until the caller saves the phone, so two can't be given the same name
    db_session.execute(text("SELECT pg_advisory_xact_lock(hashtext('skitak_record_name'))"))
    free, number = name, 1
    while db_session.execute(
        text("""
            SELECT 1 FROM euds WHERE callsign = :name AND uid <> :uid
            UNION ALL
            SELECT 1 FROM "user" WHERE username = :name AND active AND id IS DISTINCT FROM :user_id
        """),
        {"name": free, "uid": uid, "user_id": user_id},
    ).first():
        number += 1
        free = f"{name[:240]} ({number})"
    return free


def queues_to_message(db_session, sender_id: int | None, dests: list[dict]) -> set[str]:
    """The queues a message may go to. `dests` are its <dest> tags' attributes."""
    queues: set[str] = set()
    for dest in dests:
        # As OTS does: callsign first, otherwise uid. Missions have neither.
        column = "callsign" if dest.get("callsign") else "uid"
        phones = db_session.execute(
            text(f"""
                SELECT e.user_id, e.uid FROM {PHONES} e
                WHERE e.user_id IN (SELECT user_id FROM {PHONES} a WHERE a.{column} = :address) AND (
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


def instructor_queues(db_session, sender_id: int, groups: set[str]) -> set[str]:
    """The phones of everyone else who instructs a team with one of these groups."""
    phones = db_session.execute(
        text(f"""
            SELECT DISTINCT p.user_id, p.uid
            FROM skitak_saved_team_clients m
            JOIN skitak_clients c ON c.id = m.client_id
            JOIN "user" u ON u.username = c.callsign
            JOIN {PHONES} p ON p.user_id = u.id
            WHERE m.instructor AND 'skitak-' || left(m.team_id::text, 8) = ANY(:groups)
              AND u.id <> :sender
        """),
        {"groups": list(groups), "sender": sender_id},
    )
    return {phone_queue(user_id, uid) for user_id, uid in phones}
