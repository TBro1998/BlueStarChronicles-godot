FROM python:3.12-slim-bookworm@sha256:392307d22300de8b5986851a12d9176dfc0fc073e65bf6523ebd7dcbeb23564e
WORKDIR /app
RUN apt-get update && apt-get install -y --no-install-recommends libexpat1 && rm -rf /var/lib/apt/lists/*
COPY server/world_data/requirements.txt /tmp/requirements.txt
RUN pip install --no-cache-dir -r /tmp/requirements.txt && useradd -u 10001 -m world && mkdir /state /worlds && chown world:world /state /worlds
COPY server/world_data /app/server/world_data
ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1
USER 10001:10001
HEALTHCHECK --interval=5s --timeout=3s --start-period=20s --retries=3 CMD ["python", "-c", "import json,urllib.request;c=json.load(open('/run/secrets/world_config'));r=urllib.request.Request('http://127.0.0.1:8766/health',headers={'Authorization':'Bearer '+c['token']});urllib.request.urlopen(r,timeout=2).close()"]
ENTRYPOINT ["python", "-m", "server.world_data.deployment"]
