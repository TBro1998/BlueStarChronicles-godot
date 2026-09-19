FROM python:3.12-slim-bookworm@sha256:392307d22300de8b5986851a12d9176dfc0fc073e65bf6523ebd7dcbeb23564e
ENV PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1
WORKDIR /app
COPY server/admission /app/server/admission
COPY server/domain /app/server/domain
COPY server/scheduler /app/server/scheduler
COPY server/world_data/grid.py /app/server/world_data/grid.py
RUN mkdir /state && chown 10001:10001 /state
USER 10001:10001
EXPOSE 8767
HEALTHCHECK --interval=3s --timeout=2s --retries=3 CMD ["python", "-c", "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8767/health', timeout=1).close()"]
ENTRYPOINT ["python", "-m", "server.admission", "--config", "/run/secrets/admission_config"]
