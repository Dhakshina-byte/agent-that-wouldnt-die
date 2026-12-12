# The image attendees run. Built once by the speaker with scripts/build-and-push.sh.
# Base image pinned by digest (python:3.13-slim, multi-arch index, 2026-12-11).
FROM python:3.13-slim@sha256:168d3a5d10f2152f8e8d77b6843ac82c22a846cfefeef7afdf9aa630404e82a7

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1 \
    PORT=8080

WORKDIR /app

# Every dependency is pinned with hashes, so rebuilding gives the same packages.
COPY requirements.txt .
RUN pip install --require-hashes -r requirements.txt

RUN useradd --uid 10001 --no-create-home --shell /usr/sbin/nologin agent

COPY main.py .
COPY devfest_agent/ devfest_agent/

USER 10001
EXPOSE 8080
CMD ["python", "main.py"]
