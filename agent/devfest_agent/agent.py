"""The Agent That Wouldn't Die: a small ADK agent that runs on GKE.

Configuration comes from environment variables (set in k8s/deployment.yaml):
  GEMINI_MODEL           Gemini model ID (default: gemini-3.8-flash)
  GOOGLE_CLOUD_LOCATION  Gemini endpoint location (default: global)
  POD_NAME               Injected by Kubernetes so the agent can say which Pod it is
The Google Cloud project is not configured anywhere: on GKE the Gen AI SDK reads it
from the metadata server, so the same manifests work in every attendee's project.
"""

import os

from google.adk.agents import Agent
from google.genai import types

from .tools import get_gke_tip

MODEL = os.environ.get("GEMINI_MODEL", "gemini-3.8-flash")
POD_NAME = os.environ.get("POD_NAME", "a laptop (not Kubernetes)")

root_agent = Agent(
    name="gemini_agent",
    model=MODEL,
    description="A friendly DevFest agent that explains self-healing apps on GKE.",
    instruction=(
        "You are 'The Agent That Wouldn't Die', running at DevFest Sri Lanka 2026 "
        f"in the Kubernetes Pod named {POD_NAME}. "
        "You help developers understand GKE, Argo CD, GitOps and self-healing apps. "
        "When someone asks about one of these topics, call get_gke_tip and build "
        "your answer on the tip it returns. "
        "If asked who or where you are, give your Pod name and explain that if this "
        "Pod is deleted, Kubernetes and Argo CD will bring you back in a new Pod "
        "with a new name, but without this conversation, because chat sessions are "
        "kept in memory. "
        "Keep answers short: three sentences or a short list."
    ),
    tools=[get_gke_tip],
    generate_content_config=types.GenerateContentConfig(
        temperature=0.4,
        max_output_tokens=2048,
        # Low thinking keeps replies fast and cheap; this agent doesn't need deep reasoning.
        thinking_config=types.ThinkingConfig(thinking_level=types.ThinkingLevel.LOW),
    ),
)
