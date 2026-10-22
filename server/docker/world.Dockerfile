FROM python:3.12-slim-bookworm@sha256:392307d22300de8b5986851a12d9176dfc0fc073e65bf6523ebd7dcbeb23564e
WORKDIR /app
# apt mirror is switchable: the default CDN is unreachable from some networks.
# Pass --build-arg APT_MIRROR=http://<mirror> to override; the default stays upstream.
# Use http:// for a mirror unless the image already carries ca-certificates (the slim
# base does not), otherwise HTTPS verification fails before anything downloads.
ARG APT_MIRROR=http://deb.debian.org
RUN sed -i "s|http://deb.debian.org|${APT_MIRROR}|" /etc/apt/sources.list.d/debian.sources
RUN apt-get update && apt-get install -y --no-install-recommends libexpat1 && rm -rf /var/lib/apt/lists/*
COPY server/world_data/requirements.txt /tmp/requirements.txt
# Same reason as APT_MIRROR: the default index is unreachable from some networks, and pip's
# own retries turn a slow link into a 40-minute timeout rather than a clear failure.
ARG PIP_INDEX_URL=https://pypi.org/simple
ARG PIP_TIMEOUT=60
ARG PIP_RETRIES=8
# /state/tiles is its own volume so the downloaded Copernicus GeoTIFFs outlive a save-data
# wipe; it must exist in the image so Docker copies this ownership into a fresh volume.
RUN pip install --no-cache-dir --timeout ${PIP_TIMEOUT} --retries ${PIP_RETRIES}         --index-url ${PIP_INDEX_URL} -r /tmp/requirements.txt     && useradd -u 10001 -m world && mkdir -p /state/tiles /worlds     && chown world:world /state /worlds /state/tiles
COPY server/world_data /app/server/world_data
ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1
USER 10001:10001
HEALTHCHECK --interval=5s --timeout=3s --start-period=20s --retries=3 CMD ["python", "-c", "import json,urllib.request;c=json.load(open('/run/secrets/world_config'));r=urllib.request.Request('http://127.0.0.1:8766/health',headers={'Authorization':'Bearer '+c['token']});urllib.request.urlopen(r,timeout=2).close()"]
ENTRYPOINT ["python", "-m", "server.world_data.deployment"]
