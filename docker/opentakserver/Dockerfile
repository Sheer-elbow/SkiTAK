# Build context is the repository root (see docker-compose.yml) so the
# skitak plugin package under server/ can be installed into the image.

# ── Wheels ────────────────────────────────────────────────────────────────
# Some OTS dependencies (e.g. unishox2-py3) ship source only and need a C
# compiler. Build in the full Python image so the runtime image stays slim.
FROM python:3.11 AS wheels

# Pin the OTS version so builds are reproducible — bump deliberately.
# docker/qr/itak.py and docker/teams/patch.py must support the version chosen here.
# psycopg (v3) matches OTS's postgresql+psycopg:// SQLAlchemy driver.
ARG OTS_VERSION=1.8.4
RUN pip wheel --no-cache-dir --wheel-dir /wheels \
    "opentakserver==${OTS_VERSION}" \
    "psycopg[binary]"

# ── Runtime ───────────────────────────────────────────────────────────────
FROM python:3.11-slim

# openssl: OTS shells out to it for CA/cert generation
# curl: container health checks
RUN apt-get update && apt-get install -y --no-install-recommends \
    curl \
    openssl \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app

COPY --from=wheels /wheels /wheels
RUN pip install --no-cache-dir --no-index --find-links=/wheels \
        opentakserver "psycopg[binary]" \
    && rm -rf /wheels

# iTAK sign-in fix. Fails the build if the OTS source isn't the expected 1.8.4.
COPY docker/qr/itak.py docker/qr/test_itak.py /opt/itak/
RUN root="$(python -c 'import sysconfig; print(sysconfig.get_path("purelib"))')/opentakserver" \
    && python /opt/itak/itak.py "$root" \
    && python /opt/itak/test_itak.py "$root"

# SkiTAK plugin — discovered by OTS via the opentakserver.plugin entry point
COPY server/ /opt/skitak-server/
RUN pip install --no-cache-dir /opt/skitak-server

# Keep direct messages inside teams. Needs the plugin above, and fails the build
# if the OTS source isn't the expected 1.8.4.
COPY docker/teams/ /opt/teams/
RUN root="$(python -c 'import sysconfig; print(sysconfig.get_path("purelib"))')/opentakserver" \
    && python /opt/teams/patch.py "$root" \
    && python /opt/teams/test_patch.py "$root"

COPY docker/opentakserver/entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh

# Persistent data: config.yml, CA, uploads, logs — shared by all three processes
ENV OTS_DATA_FOLDER=/data/opentakserver
VOLUME ["/data/opentakserver"]

# 8081: Flask API + Socket.IO (internal, Nginx proxies this)
# 8089: CoT TLS streaming (eud_handler --ssl)
EXPOSE 8081 8089

ENTRYPOINT ["/entrypoint.sh"]
# Overridden per compose service: opentakserver | eud_handler --ssl | cot_parser
CMD ["opentakserver"]
