#!/usr/bin/env bash
# Fell behind? This puts you at the end of Step 2 (Deploy) in one command:
# connects kubectl, opens both UIs, and creates the Argo CD Application for your fork.
#
#   ./scripts/catch-up.sh https://github.com/YOUR_GITHUB_USER/agent-that-wouldnt-die.git
#
# Safe to run more than once.
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(dirname "${SCRIPT_DIR}")"
# shellcheck source=scripts/lib.sh
source "${SCRIPT_DIR}/lib.sh"

FORK_URL="${1:-}"
[[ -n "${FORK_URL}" ]] || die "Tell me where your fork is." \
  "Usage: ./scripts/catch-up.sh https://github.com/YOUR_GITHUB_USER/agent-that-wouldnt-die.git"
[[ "${FORK_URL}" =~ ^https://github\.com/[A-Za-z0-9._-]+/[A-Za-z0-9._-]+(\.git)?$ ]] || die \
  "That doesn't look like a GitHub repository URL: ${FORK_URL}" \
  "Expected something like https://github.com/YOUR_GITHUB_USER/agent-that-wouldnt-die.git"

require_cmd gcloud kubectl curl
load_project

step "Step 1: connecting to your cluster"
[[ "$(cluster_status)" == "RUNNING" ]] || die "Cluster '${CLUSTER_NAME}' isn't running in ${REGION}." \
  "Check setup with:  ./setup.sh --status"
gcloud_retry gcloud container clusters get-credentials "${CLUSTER_NAME}" \
  --region "${REGION}" --project "${PROJECT_ID}" >/dev/null
ok "kubectl is connected ($(kubectl config current-context))"

step "Step 2: creating the Argo CD Application for your fork"
sed "s#<your-fork-url>#${FORK_URL}#" "${REPO_ROOT}/argocd/application.yaml" | kubectl apply -f -
info "Waiting for Argo CD to sync and the agent to become healthy (up to 5 minutes)..."
kubectl -n "${ARGOCD_NAMESPACE}" wait application/gemini-agent \
  --for=jsonpath='{.status.sync.status}'=Synced --timeout=300s >/dev/null
kubectl -n "${ARGOCD_NAMESPACE}" wait application/gemini-agent \
  --for=jsonpath='{.status.health.status}'=Healthy --timeout=300s >/dev/null
ok "Application gemini-agent is Synced and Healthy"

step "Opening both UIs"
"${SCRIPT_DIR}/port-forward.sh" start
