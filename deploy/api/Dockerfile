FROM python:3.12-slim-bookworm

LABEL org.opencontainers.image.title="vr/api" \
      org.opencontainers.image.description="VibeRemote multi-user SMS auth, address book & heartbeat API"

ENV PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    PIP_NO_CACHE_DIR=1 \
    VR_API_HOST=0.0.0.0 \
    VR_API_PORT=8000

RUN apt-get update \
    && apt-get install -y --no-install-recommends curl \
    && rm -rf /var/lib/apt/lists/* \
    && groupadd --gid 10001 vrapi \
    && useradd --uid 10001 --gid 10001 --home-dir /tmp --no-create-home --shell /usr/sbin/nologin vrapi \
    && mkdir -p /app /data \
    && chown 10001:10001 /data \
    && chmod 750 /data

WORKDIR /app

ARG PIP_INDEX_URL=https://pypi.org/simple

COPY requirements.txt /app/requirements.txt
RUN pip install --no-cache-dir -i "${PIP_INDEX_URL}" -r /app/requirements.txt

COPY alembic.ini /app/alembic.ini
COPY alembic /app/alembic
COPY scripts /app/scripts
COPY app /app/app
COPY docker-entrypoint.sh /app/docker-entrypoint.sh
RUN chmod 755 /app/docker-entrypoint.sh

EXPOSE 8000/tcp

ENTRYPOINT ["/app/docker-entrypoint.sh"]
