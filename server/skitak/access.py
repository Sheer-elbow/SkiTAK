"""SkiTAK's endpoints are for administrators. The website (docker/nginx) checks
this for every page, and this repeats it for ours in case that is ever missed."""
from __future__ import annotations

from flask_security import auth_required, roles_accepted


def admin_required(view):
    guarded = auth_required()(roles_accepted("administrator")(view))
    guarded.__wrapped__ = view
    return guarded
