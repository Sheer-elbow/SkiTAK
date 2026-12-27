"""The invite page, whose app link must name the server for a new phone."""
from __future__ import annotations

from flask import Flask

from skitak.join import bp

TOKEN = "abcDEF123_-abcDEF123_-abcDEF123_-"


def _get(path: str, host: str = "ski.example"):
    app = Flask(__name__)
    app.register_blueprint(bp)
    return app.test_client().get(path, headers={"Host": host})


def test_app_link_names_the_server():
    page = _get(f"/join/{TOKEN}", host="ski.example:8443").get_data(as_text=True)
    assert f'href="skitak://join/{TOKEN}?server=ski.example%3A8443"' in page
    assert f"/api/skitak/enroll/{TOKEN}/package" in page


def test_bad_token_is_not_found():
    assert _get("/join/nope").status_code == 404
