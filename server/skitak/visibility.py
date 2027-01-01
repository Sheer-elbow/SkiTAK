"""
Who sees whom. Keeps OpenTAKServer's groups in step with SkiTAK's teams.

OTS copies a phone's positions, alerts and group chat to every group the account
can write to (IN), and a phone receives every group its account can read (OUT).
SkiTAK owns these groups:

  skitak-<team>    IN and OUT for the team's people and instructors, IN for admins
  skitak-everyone  IN for every account, OUT for admins
  skitak-no-team   OUT for people in no team, IN for admins

So people see their own teams and the admins, and only admins see everyone.
skitak-no-team also matters because OTS shows an account with nothing to read
the shared __ANON__ group.

An admin is an account with the administrator role, or a client marked
sees_everyone. Teams are the lasting ones, plus those of a running session. A
session team copied from a lasting one shares that team's group.

A deactivated account reads nothing. Its phone can't connect again, but one that is
still connected (a lost phone, say) must not go on seeing its teams.

sync_visibility() works out the whole picture each time, so it is safe to call
whenever anything may have changed. VisibilityWorker repeats it, which covers
accounts made outside SkiTAK and phones that connect during a change.
"""
from __future__ import annotations

import threading
import uuid

from opentakserver.extensions import db, logger
from sqlalchemy import text

from .direct_messages import phone_queue

GROUP_PREFIX = "skitak-"
EVERYONE = f"{GROUP_PREFIX}everyone"
NO_TEAM = f"{GROUP_PREFIX}no-team"
ANON = "__ANON__"

SYNC_INTERVAL_S = 10
_LOCK_ID = 7_549_001  # arbitrary, only has to be unique to this job

# Accounts whose phones still need their live connection updated. It starts as
# None, meaning everyone, so a restart repairs anything missed while stopped.
_pending: set[int] | None = None
_pending_lock = threading.Lock()

_RUNNING_TEAMS = """
    SELECT t.id, t.session_id, COALESCE(st.id, t.id) AS group_team
    FROM skitak_teams t
    JOIN skitak_sessions s ON s.id = t.session_id
    LEFT JOIN skitak_saved_teams st ON st.id = t.saved_team_id
    WHERE s.started_at IS NOT NULL AND s.ended_at IS NULL
"""


def group_name_for_team(team_id: uuid.UUID | str) -> str:
    """Stable, unique OTS group name for a SkiTAK team."""
    return f"{GROUP_PREFIX}{str(team_id)[:8]}"


def session_group_names(session_id: uuid.UUID) -> list[str]:
    """The groups that reach a session's teams."""
    rows = db.session.execute(
        text("""
            SELECT DISTINCT COALESCE(st.id, t.id)
            FROM skitak_teams t
            LEFT JOIN skitak_saved_teams st ON st.id = t.saved_team_id
            WHERE t.session_id = :session_id
        """),
        {"session_id": session_id},
    ).scalars()
    return [group_name_for_team(t) for t in rows]


def desired_memberships() -> tuple[set[str], set[tuple[int, str, str]]]:
    """(every SkiTAK group name, every (user_id, group name, direction))."""
    accounts = db.session.execute(
        text("""
            SELECT u.id, u.username, u.active,
                   COALESCE(c.sees_everyone, FALSE) OR EXISTS (
                       SELECT 1 FROM roles_users ru JOIN role r ON r.id = ru.role_id
                       WHERE ru.user_id = u.id AND r.name = 'administrator'
                   ) AS is_admin
            FROM "user" u
            LEFT JOIN skitak_clients c ON c.callsign = u.username
        """)
    ).all()
    team_ids = db.session.execute(
        text(f"""
            WITH running AS ({_RUNNING_TEAMS})
            SELECT id FROM skitak_saved_teams UNION SELECT group_team FROM running
        """)
    ).scalars().all()
    members = db.session.execute(
        text(f"""
            WITH running AS ({_RUNNING_TEAMS})
            SELECT c.callsign, m.team_id
            FROM skitak_saved_team_clients m
            JOIN skitak_clients c ON c.id = m.client_id
            UNION
            SELECT c.callsign, r.group_team
            FROM skitak_session_clients sc
            JOIN skitak_clients c ON c.id = sc.client_id
            JOIN running r ON r.id = sc.team_id
            UNION
            -- Joined by invite, unless the guide has since placed them
            SELECT it.callsign, r.group_team
            FROM skitak_invite_tokens it
            JOIN running r ON r.id = it.team_id
            WHERE it.used_at IS NOT NULL
              AND NOT EXISTS (
                  SELECT 1 FROM skitak_session_clients sc
                  JOIN skitak_clients c ON c.id = sc.client_id
                  WHERE sc.session_id = r.session_id AND c.callsign = it.callsign
              )
        """)
    ).all()

    team_groups = {group_name_for_team(t) for t in team_ids}
    teams_of: dict[str, set[str]] = {}
    for callsign, team_id in members:
        teams_of.setdefault(callsign, set()).add(group_name_for_team(team_id))

    wanted: set[tuple[int, str, str]] = set()
    for user_id, username, active, is_admin in accounts:
        teams = teams_of.get(username, set())
        wanted.add((user_id, EVERYONE, "IN"))
        if not active:
            continue
        if is_admin:
            # Reading only `everyone` avoids a second copy of each message
            wanted.add((user_id, EVERYONE, "OUT"))
            wanted.update((user_id, name, "IN") for name in team_groups | {NO_TEAM})
        elif teams:
            wanted.update((user_id, name, d) for name in teams for d in ("IN", "OUT"))
        else:
            wanted.add((user_id, NO_TEAM, "OUT"))
    return team_groups | {EVERYONE, NO_TEAM}, wanted


def _update_memberships() -> set[int]:
    """Make the OTS tables match. Returns the accounts that changed."""
    from opentakserver.models.Group import Group, GroupTypeEnum

    # One at a time, or two requests could each create the same group
    db.session.execute(text("SELECT pg_advisory_xact_lock(:id)"), {"id": _LOCK_ID})
    names, wanted = desired_memberships()

    group_ids = dict(db.session.execute(text("SELECT name, id FROM groups")).all())
    for name in sorted(names - group_ids.keys()):
        group = Group()  # __init__ assigns the next free bitpos
        group.name = name
        group.type = GroupTypeEnum.SYSTEM
        group.description = "Managed by SkiTAK"
        db.session.add(group)
        db.session.flush()
        group_ids[name] = group.id

    current = {
        (user_id, name, direction): enabled
        for user_id, name, direction, enabled in db.session.execute(
            text("""
                SELECT gu.user_id, g.name, gu.direction, gu.enabled
                FROM groups_users gu JOIN groups g ON g.id = gu.group_id
                WHERE starts_with(g.name, :prefix) OR g.name = :anon
            """),
            {"prefix": GROUP_PREFIX, "anon": ANON},
        )
    }
    # A phone can switch its own groups off, so a disabled row counts as missing
    add = {key for key in wanted if not current.get(key)}
    remove = current.keys() - wanted
    for user_id, name, direction in remove:
        db.session.execute(
            text("""
                DELETE FROM groups_users
                WHERE user_id = :user_id AND group_id = :group_id AND direction = :direction
            """),
            {"user_id": user_id, "group_id": group_ids[name], "direction": direction},
        )
    for user_id, name, direction in add:
        db.session.execute(
            text("""
                INSERT INTO groups_users (user_id, group_id, direction, enabled)
                VALUES (:user_id, :group_id, :direction, TRUE)
                ON CONFLICT (user_id, group_id, direction) DO UPDATE SET enabled = TRUE
            """),
            {"user_id": user_id, "group_id": group_ids[name], "direction": direction},
        )
    db.session.commit()
    return {key[0] for key in add | remove}


def _rebind_phones(app, user_ids: set[int] | None) -> None:
    """
    OTS reads groups only when a phone connects. Point phones that are already
    connected at the right ones, so a change applies at once.
    """
    phones = db.session.execute(
        text("""
            SELECT e.user_id, e.uid, COALESCE(e.last_status, '') <> 'Disconnected' AS connected,
                   ARRAY(
                       SELECT g.name FROM groups_users gu JOIN groups g ON g.id = gu.group_id
                       WHERE gu.user_id = e.user_id AND gu.direction = 'OUT' AND gu.enabled
                   ) AS readable
            FROM euds e
            WHERE e.user_id IS NOT NULL AND (:everyone OR e.user_id = ANY(:ids))
        """),
        {"everyone": user_ids is None, "ids": list(user_ids or [])},
    ).all()
    managed = set(db.session.execute(
        text("SELECT name FROM groups WHERE starts_with(name, :prefix)"),
        {"prefix": GROUP_PREFIX},
    ).scalars()) | {ANON}
    db.session.commit()  # don't hold a transaction open while talking to RabbitMQ
    if not phones:
        return

    import pika

    connection = pika.BlockingConnection(
        pika.ConnectionParameters(
            host=app.config.get("OTS_RABBITMQ_SERVER_ADDRESS", "127.0.0.1"),
            credentials=pika.PlainCredentials(
                app.config.get("OTS_RABBITMQ_USERNAME", "guest"),
                app.config.get("OTS_RABBITMQ_PASSWORD", "guest"),
            ),
        )
    )
    try:
        for user_id, uid, connected, readable in phones:
            queue = phone_queue(user_id, uid)
            channel = connection.channel()
            try:
                # Fails if the phone has no queue, which means nothing to update
                channel.queue_declare(queue, passive=True)
                for name in managed - set(readable):
                    channel.queue_unbind(queue, exchange="groups", routing_key=f"{name}.OUT")
                if connected:
                    for name in managed & set(readable):
                        channel.queue_bind(queue, exchange="groups", routing_key=f"{name}.OUT")
                channel.close()
            except pika.exceptions.ChannelClosedByBroker as e:
                if e.reply_code != 404:
                    raise
    finally:
        connection.close()


def sync_visibility(app) -> None:
    """Apply the current teams to every account and connected phone."""
    global _pending
    changed = _update_memberships()
    with _pending_lock:
        todo = None if _pending is None else _pending | changed
        # Repeat this change next time: a phone connecting right now may have
        # read its groups just before we changed them.
        _pending = set(changed)
    if todo is None or todo:
        try:
            _rebind_phones(app, todo)
        except Exception:
            with _pending_lock:
                _pending = None if todo is None or _pending is None else _pending | todo
            raise
    if changed:
        logger.info(f"SkiTAK: updated who {len(changed)} account(s) can see")


def try_sync_visibility(app) -> None:
    """For use after a change that is already saved: the worker will retry."""
    try:
        sync_visibility(app)
    except Exception as e:
        db.session.rollback()
        logger.error(f"SkiTAK: could not update who sees whom, will retry: {e!r}")


class VisibilityWorker:
    """Repeats the sync in the background, inside the opentakserver process."""

    def __init__(self, app):
        self._app = app
        self._stop = threading.Event()

    def start(self) -> None:
        threading.Thread(target=self._run, name="skitak-visibility", daemon=True).start()

    def stop(self) -> None:
        self._stop.set()

    def _run(self) -> None:
        while not self._stop.is_set():
            with self._app.app_context():
                try_sync_visibility(self._app)
            self._stop.wait(SYNC_INTERVAL_S)
