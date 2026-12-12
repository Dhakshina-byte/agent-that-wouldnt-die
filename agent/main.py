"""Serves the agent's API and the ADK web UI on one port.

Open http://localhost:8080/ (or the Cloud Shell Web Preview URL) and pick
"devfest_agent" in the UI.
"""

import os

import uvicorn
from google.adk.cli.fast_api import get_fast_api_app

AGENTS_DIR = os.path.dirname(os.path.abspath(__file__))

# ADK rejects browser requests whose Origin isn't the server's own origin or in this
# list. Cloud Shell Web Preview serves the UI from https://8080-cs-<id>.cs-<region>-<x>.cloudshell.dev
# while the Pod itself sees plain http, so allow that origin explicitly.
# Entries starting with "regex:" are treated as patterns by ADK.
ALLOW_ORIGINS = [
    origin.strip()
    for origin in os.environ.get(
        "ALLOW_ORIGINS",
        r"regex:https://[a-z0-9.-]+\.cloudshell\.dev,http://localhost:8080,http://127.0.0.1:8080",
    ).split(",")
    if origin.strip()
]

app = get_fast_api_app(
    agents_dir=AGENTS_DIR,
    web=True,  # serve the ADK chat UI at /dev-ui/ (the root path redirects there)
    allow_origins=ALLOW_ORIGINS,
    # Sessions live in memory: the Pod comes back after it's killed, its chats don't.
    # It also means nothing is written to disk, so the container's filesystem can be read-only.
    use_local_storage=False,
)

if __name__ == "__main__":
    uvicorn.run(app, host="0.0.0.0", port=int(os.environ.get("PORT", "8080")))
