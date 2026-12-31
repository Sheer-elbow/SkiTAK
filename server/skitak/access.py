"""
The website is for administrators only.

It shows every phone and can change everything, while an ordinary account
belongs to one person's phone. OTS lets any signed-in account read positions
and listen to the live feed, so lock those as well as SkiTAK's own endpoints.
"""
from __future__ import annotations

import re

from flask_security import auth_required, current_user, roles_accepted

# Needed before or without an administrator sign-in. SkiTAK's endpoints and
# Flask-Security's own (sign in, sign out, password) carry their own checks.
OPEN_PATHS = re.compile(
    r"^/api/(skitak/.*|health|me|language(/.*)?|truststore|connection|ldap_login"
    r"|external_auth|rabbitmq/.*|mediamtx/webhook)$"
)


def admin_required(view):
    """Signed in, by any method OTS accepts, as an administrator."""
    guarded = auth_required()(roles_accepted("administrator")(view))
    guarded.__wrapped__ = view
    return guarded


def lock_ots_api(app) -> None:
    """Apply admin_required to the OTS endpoints that lack it."""
    endpoints = {
        rule.endpoint
        for rule in app.url_map.iter_rules()
        if rule.rule.startswith("/api/")
        and not OPEN_PATHS.match(rule.rule)
        and not rule.endpoint.startswith("security.")
    }
    for endpoint in endpoints:
        app.view_functions[endpoint] = admin_required(app.view_functions[endpoint])


def lock_live_feed(socketio) -> None:
    """Replace OTS's connect handler, which accepts any signed-in account."""

    @socketio.on("connect", namespace="/socket.io")
    def connect(auth=None):
        # Returning False refuses the connection
        return current_user.is_authenticated and current_user.has_role("administrator")
