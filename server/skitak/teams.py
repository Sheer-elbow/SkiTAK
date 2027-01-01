"""
Lasting teams — groups of clients that exist whether or not a session is running.

A client can be in several, as a member or as an instructor. Who can see whom
follows from these teams (see visibility.py). Starting a session copies the
chosen teams into it (skitak_teams and skitak_session_clients), so later edits
here never change what a session records. A session records each client under one
team, so someone in two chosen teams goes in the one copied last.
"""
from __future__ import annotations

import uuid
from typing import Any

from flask import Blueprint, jsonify, request
from opentakserver.extensions import db
from sqlalchemy import text
from sqlalchemy.orm import Session

from .access import admin_required
from .common import parse_uuid, serialise

bp = Blueprint("skitak_saved_teams", __name__, url_prefix="/api/skitak/teams")

# The colours the dashboard offers, named as TAK apps name them
TEAM_COLORS = {
    "Cyan", "Blue", "Green", "Yellow", "Orange", "Red", "Maroon", "Purple", "White",
}
MAX_NAME_LENGTH = 64


# ── Data access ───────────────────────────────────────────────────────────

def list_saved_teams(db_session: Session) -> list[dict[str, Any]]:
    """Every lasting team with its clients and the devices they can sign in on."""
    teams = [
        {**serialise(row), "clients": []}
        for row in db_session.execute(
            text("SELECT id, name, color FROM skitak_saved_teams ORDER BY lower(name), created_at")
        ).mappings()
    ]
    by_id = {t["id"]: t for t in teams}
    clients = db_session.execute(
        text("""
            SELECT m.team_id, m.instructor, c.id, c.display_name, c.callsign,
                   ARRAY(
                       SELECT e.uid FROM euds e
                       JOIN "user" u ON u.id = e.user_id
                       WHERE u.username = c.callsign AND u.active
                       ORDER BY e.uid
                   ) AS tak_uids
            FROM skitak_saved_team_clients m
            JOIN skitak_clients c ON c.id = m.client_id
            ORDER BY m.instructor DESC, c.display_name
        """)
    ).mappings().all()
    for row in clients:
        client = serialise(row)
        team = by_id.get(client.pop("team_id"))
        if team is not None:
            team["clients"].append(client)
    return teams


def missing_saved_teams(db_session: Session, team_ids: list[uuid.UUID]) -> bool:
    """True if any of these lasting teams does not exist."""
    if not team_ids:
        return False
    found = db_session.execute(
        text("SELECT COUNT(*) FROM skitak_saved_teams WHERE id = ANY(:ids)"),
        {"ids": team_ids},
    ).scalar_one()
    return found != len(set(team_ids))


def copy_team_to_session(
    db_session: Session, session_id: uuid.UUID, saved_team_id: uuid.UUID
) -> uuid.UUID | None:
    """
    Copy a lasting team and its clients into a session. Returns the new session
    team's ID, or None if the lasting team does not exist. The caller commits.
    """
    team_id = db_session.execute(
        text("""
            INSERT INTO skitak_teams (id, session_id, name, color, saved_team_id)
            SELECT :id, :session_id, name, color, id
            FROM skitak_saved_teams WHERE id = :saved_team_id
            RETURNING id
        """),
        {"id": uuid.uuid4(), "session_id": session_id, "saved_team_id": saved_team_id},
    ).scalar_one_or_none()
    if team_id is None:
        return None
    # Someone already in the session moves: this is the guide's latest choice
    db_session.execute(
        text("""
            INSERT INTO skitak_session_clients (session_id, team_id, client_id)
            SELECT :session_id, :team_id, client_id
            FROM skitak_saved_team_clients WHERE team_id = :saved_team_id
            ON CONFLICT (session_id, client_id) DO UPDATE SET team_id = EXCLUDED.team_id
        """),
        {"session_id": session_id, "team_id": team_id, "saved_team_id": saved_team_id},
    )
    return team_id


# ── Endpoints ─────────────────────────────────────────────────────────────

@bp.get("")
@admin_required
def list_teams():
    return jsonify({"teams": list_saved_teams(db.session)})


@bp.post("")
@admin_required
def create_saved_team():
    values, error = _team_values(request.get_json(force=True))
    if error:
        return jsonify({"error": error}), 400
    if "name" not in values:
        return jsonify({"error": "name is required"}), 400
    row = db.session.execute(
        text("""
            INSERT INTO skitak_saved_teams (name, color) VALUES (:name, :color)
            RETURNING id, name, color
        """),
        {"color": "Cyan", **values},
    ).mappings().one()
    db.session.commit()
    return jsonify({**serialise(row), "clients": []}), 201


@bp.patch("/<team_id>")
@admin_required
def update_saved_team(team_id: str):
    values, error = _team_values(request.get_json(force=True))
    if error:
        return jsonify({"error": error}), 400
    updated = db.session.execute(
        text("""
            UPDATE skitak_saved_teams
            SET name = COALESCE(:name, name), color = COALESCE(:color, color)
            WHERE id = :id
        """),
        {"name": None, "color": None, **values, "id": parse_uuid(team_id)},
    ).rowcount
    db.session.commit()
    if not updated:
        return jsonify({"error": "Team not found"}), 404
    return jsonify({"status": "updated"})


@bp.delete("/<team_id>")
@admin_required
def delete_saved_team(team_id: str):
    """Delete a lasting team. Its clients and any past sessions are kept."""
    deleted = db.session.execute(
        text("DELETE FROM skitak_saved_teams WHERE id = :id"), {"id": parse_uuid(team_id)}
    ).rowcount
    db.session.commit()
    if not deleted:
        return jsonify({"error": "Team not found"}), 404
    return jsonify({"status": "deleted"})


@bp.put("/<team_id>/clients/<client_id>")
@admin_required
def add_team_client(team_id: str, client_id: str):
    """Put a client in a team, or change whether they are an instructor there."""
    body = request.get_json(silent=True)
    instructor = body.get("instructor", False) if isinstance(body, dict) else False
    if not isinstance(instructor, bool):
        return jsonify({"error": "instructor must be true or false"}), 400
    added = db.session.execute(
        text("""
            INSERT INTO skitak_saved_team_clients (client_id, team_id, instructor)
            SELECT c.id, t.id, :instructor FROM skitak_clients c, skitak_saved_teams t
            WHERE c.id = :client_id AND t.id = :team_id
            ON CONFLICT (team_id, client_id) DO UPDATE SET instructor = EXCLUDED.instructor
        """),
        {
            "client_id": parse_uuid(client_id),
            "team_id": parse_uuid(team_id),
            "instructor": instructor,
        },
    ).rowcount
    db.session.commit()
    if not added:
        return jsonify({"error": "Team or client not found"}), 404
    return jsonify({"status": "added"})


@bp.delete("/<team_id>/clients/<client_id>")
@admin_required
def remove_team_client(team_id: str, client_id: str):
    removed = db.session.execute(
        text("""
            DELETE FROM skitak_saved_team_clients
            WHERE client_id = :client_id AND team_id = :team_id
        """),
        {"client_id": parse_uuid(client_id), "team_id": parse_uuid(team_id)},
    ).rowcount
    db.session.commit()
    if not removed:
        return jsonify({"error": "Client is not in this team"}), 404
    return jsonify({"status": "removed"})


def _team_values(body: Any) -> tuple[dict[str, str], str | None]:
    """Validate the name and colour that were supplied: (values, error)."""
    if not isinstance(body, dict):
        return {}, "Expected a JSON object"
    values = {}
    if body.get("name") is not None:
        name = body["name"].strip() if isinstance(body["name"], str) else ""
        if not name or len(name) > MAX_NAME_LENGTH:
            return {}, f"name must be 1-{MAX_NAME_LENGTH} characters"
        values["name"] = name
    if body.get("color") is not None:
        if body["color"] not in TEAM_COLORS:
            return {}, f"color must be one of: {', '.join(sorted(TEAM_COLORS))}"
        values["color"] = body["color"]
    return values, None
