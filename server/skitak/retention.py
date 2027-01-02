"""
Deletes positions recorded outside sessions after KEEP_DAYS.

OTS keeps every position for good: the event itself in `cot`, and its place in
`points`. SkiTAK's session recordings are in skitak_track_points, which this never
touches. It also leaves what OTS holds from the time of a session its sender was in,
because positions that a phone sent late, after the session ended, are only there.

OTS has its own delete_old_data job. Don't turn it on: it spares no session, and it
also deletes phones that have been quiet for a week, and their SOSs.
"""
from __future__ import annotations

import threading

from opentakserver.extensions import db, logger
from sqlalchemy import text

KEEP_DAYS = 7
INTERVAL_S = 3600  # the first run is this long after a start, to leave time to step in

# Only a phone's own positions, which carry its uid. Chat, shared points and SOSs
# don't, or have another type. OTS stores times as UTC, without saying so.
OLD_POSITIONS = """
    FROM cot
    WHERE cot.type LIKE 'a-%'
      AND cot.uid = cot.sender_uid
      AND cot.timestamp < (NOW() AT TIME ZONE 'UTC') - make_interval(days => :days)
      AND NOT EXISTS (SELECT 1 FROM alerts a WHERE a.cot_id = cot.id)
      AND NOT EXISTS (SELECT 1 FROM casevac c WHERE c.cot_id = cot.id)
      AND NOT EXISTS (SELECT 1 FROM video_streams v WHERE v.cot_id = cot.id)
      AND NOT EXISTS (
          SELECT 1
          FROM (
              SELECT t.session_id, tm.tak_uid
              FROM skitak_team_members tm
              JOIN skitak_teams t ON t.id = tm.team_id
              UNION
              SELECT m.session_id, e.uid
              FROM (
                  SELECT session_id, callsign FROM skitak_invite_tokens WHERE used_at IS NOT NULL
                  UNION
                  SELECT sc.session_id, c.callsign
                  FROM skitak_session_clients sc
                  JOIN skitak_clients c ON c.id = sc.client_id
              ) m
              JOIN "user" u ON u.username = m.callsign
              JOIN euds e ON e.user_id = u.id
          ) took_part
          JOIN skitak_sessions s ON s.id = took_part.session_id
          WHERE took_part.tak_uid = cot.sender_uid
            AND cot.timestamp >= s.started_at AT TIME ZONE 'UTC'
            AND cot.timestamp <= COALESCE(s.ended_at, NOW()) AT TIME ZONE 'UTC'
      )
"""


def delete_old_positions(db_session) -> int:
    """Returns how many. The database deletes each one's row in `points` with it."""
    deleted = db_session.execute(text(f"DELETE {OLD_POSITIONS}"), {"days": KEEP_DAYS}).rowcount
    db_session.commit()
    return deleted


class RetentionWorker:
    """Runs in the background, inside the opentakserver process."""

    def __init__(self, app):
        self._app = app
        self._stop = threading.Event()

    def start(self) -> None:
        threading.Thread(target=self._run, name="skitak-retention", daemon=True).start()

    def stop(self) -> None:
        self._stop.set()

    def _run(self) -> None:
        while not self._stop.wait(INTERVAL_S):
            with self._app.app_context():
                try:
                    if deleted := delete_old_positions(db.session):
                        logger.info(f"SkiTAK: deleted {deleted} positions from outside sessions")
                except Exception as e:
                    db.session.rollback()
                    logger.error(f"SkiTAK: could not delete old positions, will retry: {e!r}")
