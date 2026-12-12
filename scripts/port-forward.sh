#!/usr/bin/env bash
# Opens both UIs on Cloud Shell's localhost, ready for Web Preview:
#   8080 → the agent's chat UI   (svc/gemini-agent in namespace agent)
#   8081 → the Argo CD UI        (svc/argocd-server in namespace argocd)
#
# A plain `kubectl port-forward` stops working when the Pod behind it dies, which is
# exactly what Step 4 does on purpose. This script watches each tunnel and reopens it.
#
#   ./scripts/port-forward.sh          start (in the background)
#   ./scripts/port-forward.sh stop     stop
#   ./scripts/port-forward.sh status   show whether each UI answers
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib.sh
source "${SCRIPT_DIR}/lib.sh"

PF_DIR="${STATE_DIR}/port-forward"
# name namespace service local-port service-port health-path
TUNNELS=(
  "agent ${AGENT_NAMESPACE} gemini-agent 8080 80 /health"
  "argocd ${ARGOCD_NAMESPACE} argocd-server 8081 80 /healthz"
)

answers() { curl -fsS -m 3 -o /dev/null "http://127.0.0.1:$1$2" 2>/dev/null; }

# Keeps one tunnel open forever; reopens it when the health check fails twice.
supervise() {
  local name=$1 ns=$2 svc=$3 lport=$4 rport=$5 path=$6 pf fails
  while :; do
    kubectl -n "${ns}" port-forward "svc/${svc}" "${lport}:${rport}" >>"${PF_DIR}/${name}.log" 2>&1 &
    pf=$!
    fails=0
    sleep 2
    while kill -0 "${pf}" 2>/dev/null; do
      if answers "${lport}" "${path}"; then fails=0; else fails=$((fails + 1)); fi
      if ((fails >= 2)); then kill "${pf}" 2>/dev/null || true; fi
      sleep 3
    done
    wait "${pf}" 2>/dev/null || true
    sleep 2
  done
}

stop_all() {
  local f pid children child
  for f in "${PF_DIR}"/*.pid; do
    [[ -e "${f}" ]] || continue
    pid="$(cat "${f}")"
    # Stop the supervisor first so it can't open a new tunnel, then its kubectl child.
    children="$(pgrep -P "${pid}" || true)"
    kill "${pid}" 2>/dev/null || true
    for child in ${children}; do kill "${child}" 2>/dev/null || true; done
    rm -f "${f}"
  done
}

status() {
  local t name ns svc lport rport path
  for t in "${TUNNELS[@]}"; do
    read -r name ns svc lport rport path <<<"${t}"
    if answers "${lport}" "${path}"; then
      ok "${name}: http://localhost:${lport} is up (Web Preview → port ${lport})"
    else
      skip "${name}: port ${lport} not answering yet"
    fi
  done
}

start() {
  require_cmd kubectl curl
  kubectl get namespace "${ARGOCD_NAMESPACE}" >/dev/null 2>&1 || die "kubectl can't see the cluster." \
    "Is setup finished? Check with:  ./setup.sh --status" \
    "Then connect kubectl:  gcloud container clusters get-credentials ${CLUSTER_NAME} --region ${REGION}"
  stop_all
  mkdir -p "${PF_DIR}"
  local t name ns svc lport rport path
  for t in "${TUNNELS[@]}"; do
    read -r name ns svc lport rport path <<<"${t}"
    supervise "${name}" "${ns}" "${svc}" "${lport}" "${rport}" "${path}" </dev/null >/dev/null 2>&1 &
    echo $! >"${PF_DIR}/${name}.pid"
  done
  sleep 5
  status
  cat <<EOF

Open a UI in Cloud Shell: Web Preview (the eye icon, top right) → Change port → type the
port → Change and Preview.
  8081  Argo CD   (user: admin, password command below)
  8080  The agent (works once Argo CD has deployed it in Step 2)

Argo CD password:
  kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo
Stop the tunnels with:  ./scripts/port-forward.sh stop
EOF
}

case "${1:-start}" in
  start) start ;;
  stop) stop_all; ok "Port-forwards stopped" ;;
  status) status ;;
  *) die "Unknown command: $1" "Usage: ./scripts/port-forward.sh [start|stop|status]" ;;
esac
