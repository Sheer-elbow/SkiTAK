-- SkiTAK schema — applied idempotently by the plugin at activation.
-- OTS manages its own tables via Flask-Migrate; these are SkiTAK-specific.
-- Requires the postgis extension (created by docker/postgres/init.sql, which
-- runs as the database superuser on first boot).

CREATE TABLE IF NOT EXISTS skitak_sessions (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    name            TEXT NOT NULL,
    activity_type   TEXT NOT NULL,           -- skiing, trail_run, equestrian, hiking
    guide_uid       TEXT NOT NULL,           -- TAK UID of the guide
    created_at      TIMESTAMPTZ DEFAULT NOW(),
    started_at      TIMESTAMPTZ,
    ended_at        TIMESTAMPTZ,
    metadata        JSONB DEFAULT '{}'
);

CREATE TABLE IF NOT EXISTS skitak_teams (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    session_id      UUID REFERENCES skitak_sessions(id) ON DELETE CASCADE,
    name            TEXT NOT NULL,
    color           TEXT DEFAULT 'Cyan',     -- TAK team colour
    role            TEXT DEFAULT 'Team Member'
);

CREATE TABLE IF NOT EXISTS skitak_team_members (
    team_id         UUID REFERENCES skitak_teams(id) ON DELETE CASCADE,
    tak_uid         TEXT NOT NULL,           -- device UID
    callsign        TEXT NOT NULL,
    joined_at       TIMESTAMPTZ DEFAULT NOW(),
    PRIMARY KEY (team_id, tak_uid)
);

-- Rich track point storage — one row per GPS sample
CREATE TABLE IF NOT EXISTS skitak_track_points (
    id              BIGSERIAL PRIMARY KEY,
    session_id      UUID REFERENCES skitak_sessions(id) ON DELETE CASCADE,
    tak_uid         TEXT NOT NULL,
    recorded_at     TIMESTAMPTZ NOT NULL,
    location        GEOGRAPHY(POINT, 4326) NOT NULL,
    altitude_m      REAL,
    speed_ms        REAL,
    course_deg      REAL,
    accuracy_m      REAL,
    -- Biometric fields (populated when available)
    heart_rate_bpm  SMALLINT,
    cadence_rpm     SMALLINT,
    power_watts     SMALLINT,
    -- Device fields
    battery_pct     SMALLINT,
    extra           JSONB DEFAULT '{}'
);

CREATE INDEX IF NOT EXISTS idx_track_points_session_uid_time
    ON skitak_track_points (session_id, tak_uid, recorded_at DESC);

CREATE INDEX IF NOT EXISTS idx_track_points_location
    ON skitak_track_points USING GIST (location);

-- Invite tokens for zero-friction onboarding
CREATE TABLE IF NOT EXISTS skitak_invite_tokens (
    token                TEXT PRIMARY KEY,
    session_id           UUID REFERENCES skitak_sessions(id) ON DELETE CASCADE,
    team_id              UUID REFERENCES skitak_teams(id) ON DELETE CASCADE,
    team_name            TEXT NOT NULL,
    team_color           TEXT NOT NULL DEFAULT 'Cyan',
    created_at           TIMESTAMPTZ DEFAULT NOW(),
    expires_at           TIMESTAMPTZ NOT NULL,
    used_at              TIMESTAMPTZ,               -- NULL = not yet used
    -- Set on first package generation; allows re-download for 2h
    callsign             TEXT,
    client_p12_data      BYTEA,
    package_generated_at TIMESTAMPTZ
);

CREATE INDEX IF NOT EXISTS idx_invite_tokens_expires
    ON skitak_invite_tokens (expires_at);

-- Registered clients (persistent across sessions)
CREATE TABLE IF NOT EXISTS skitak_clients (
    id               UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    display_name     TEXT NOT NULL,
    callsign         TEXT NOT NULL UNIQUE,
    email            TEXT,
    phone            TEXT,
    notes            TEXT,
    created_at       TIMESTAMPTZ DEFAULT NOW(),
    last_seen_at     TIMESTAMPTZ,
    -- Enrollment state
    tak_uid          TEXT,                    -- device UID set when client first connects
    cert_expires_at  TIMESTAMPTZ,
    enrolled_at      TIMESTAMPTZ,
    -- Denormalised stats (updated at session end)
    total_sessions   INTEGER DEFAULT 0,
    total_distance_km REAL DEFAULT 0
);

CREATE INDEX IF NOT EXISTS idx_clients_callsign ON skitak_clients (callsign);
CREATE INDEX IF NOT EXISTS idx_clients_tak_uid  ON skitak_clients (tak_uid);

-- Link table: which clients are in which session teams
CREATE TABLE IF NOT EXISTS skitak_session_clients (
    session_id   UUID REFERENCES skitak_sessions(id) ON DELETE CASCADE,
    team_id      UUID REFERENCES skitak_teams(id) ON DELETE CASCADE,
    client_id    UUID REFERENCES skitak_clients(id) ON DELETE CASCADE,
    invite_token TEXT,                        -- the token sent to this client for this session
    joined_at    TIMESTAMPTZ,                 -- set when client actually connects
    PRIMARY KEY (session_id, client_id)
);

-- Lasting teams — kept outside sessions and copied into one when it starts.
-- (skitak_teams above holds the teams inside each session.)
CREATE TABLE IF NOT EXISTS skitak_saved_teams (
    id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    name         TEXT NOT NULL,
    color        TEXT NOT NULL DEFAULT 'Cyan',
    created_at   TIMESTAMPTZ DEFAULT NOW()
);

-- Which lasting team a session team was copied from. Only a note of the origin:
-- the lasting team may since have changed or been deleted.
ALTER TABLE skitak_teams ADD COLUMN IF NOT EXISTS saved_team_id UUID;

-- A client can be in several teams. Instructors look after a team: they see it
-- and it sees them, like any member, but the dashboard lists them apart.
CREATE TABLE IF NOT EXISTS skitak_saved_team_clients (
    team_id      UUID NOT NULL REFERENCES skitak_saved_teams(id) ON DELETE CASCADE,
    client_id    UUID NOT NULL REFERENCES skitak_clients(id) ON DELETE CASCADE,
    instructor   BOOLEAN NOT NULL DEFAULT FALSE,
    added_at     TIMESTAMPTZ DEFAULT NOW(),
    PRIMARY KEY (team_id, client_id)
);

-- Admins: their phone sees everyone, and everyone sees them
ALTER TABLE skitak_clients ADD COLUMN IF NOT EXISTS sees_everyone BOOLEAN NOT NULL DEFAULT FALSE;

-- Geofences — keep_in (boundary: alert when a client leaves) or
-- keep_out (hazard: alert when a client enters)
CREATE TABLE IF NOT EXISTS skitak_geofences (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    session_id      UUID REFERENCES skitak_sessions(id) ON DELETE CASCADE,
    name            TEXT NOT NULL,
    fence_type      TEXT NOT NULL DEFAULT 'keep_in',   -- keep_in | keep_out
    geometry        GEOGRAPHY(POLYGON, 4326) NOT NULL,
    created_by      TEXT,
    created_at      TIMESTAMPTZ DEFAULT NOW(),
    active          BOOLEAN DEFAULT TRUE
);

CREATE INDEX IF NOT EXISTS idx_geofences_session ON skitak_geofences (session_id);

-- Geofence violation log — one row per transition, not per position
CREATE TABLE IF NOT EXISTS skitak_geofence_events (
    id              BIGSERIAL PRIMARY KEY,
    geofence_id     UUID REFERENCES skitak_geofences(id) ON DELETE CASCADE,
    session_id      UUID REFERENCES skitak_sessions(id) ON DELETE CASCADE,
    tak_uid         TEXT NOT NULL,
    callsign        TEXT,
    event_type      TEXT NOT NULL,                     -- violation | cleared
    location        GEOGRAPHY(POINT, 4326),
    occurred_at     TIMESTAMPTZ DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_geofence_events_session
    ON skitak_geofence_events (session_id, occurred_at DESC);

-- POI / waypoints overlay
CREATE TABLE IF NOT EXISTS skitak_pois (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    session_id      UUID REFERENCES skitak_sessions(id) ON DELETE CASCADE,
    created_by_uid  TEXT NOT NULL,
    name            TEXT NOT NULL,
    poi_type        TEXT DEFAULT 'waypoint',  -- waypoint, hazard, meetpoint, emergency
    location        GEOGRAPHY(POINT, 4326) NOT NULL,
    description     TEXT,
    created_at      TIMESTAMPTZ DEFAULT NOW(),
    expires_at      TIMESTAMPTZ
);

-- Team chat and shared points, kept for a week so that phones can catch up
-- after being out of signal. See sharing.py.
CREATE TABLE IF NOT EXISTS skitak_shared (
    uid             TEXT PRIMARY KEY,        -- the TAK event's
    kind            TEXT NOT NULL,           -- chat | point
    user_id         INTEGER NOT NULL,        -- the account that sent it
    audience        TEXT[] NOT NULL,         -- OTS groups and phone queues
    cot             TEXT NOT NULL,
    sent_at         TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- Routes people draw or upload, kept until they delete them. See routes.py for
-- who can see one. (skitak_routes, one per session, is from before these.)
CREATE TABLE IF NOT EXISTS skitak_saved_routes (
    id              UUID PRIMARY KEY,
    user_id         INTEGER NOT NULL,        -- the account it belongs to
    name            TEXT NOT NULL,
    points          JSONB NOT NULL,          -- [[lat, lon], ...], perhaps with heights
    is_public       BOOLEAN NOT NULL,        -- everyone on this server
    teams           TEXT[] NOT NULL,         -- OTS groups
    people          INTEGER[] NOT NULL,      -- accounts
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- On an OTS table, which has none. Deleting old positions looks up each one's point.
-- See retention.py.
CREATE INDEX IF NOT EXISTS idx_points_cot_id ON points (cot_id);
