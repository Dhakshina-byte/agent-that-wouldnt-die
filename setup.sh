#!/usr/bin/env bash
# setup.sh: builds everything for "The Agent That Wouldn't Die" codelab:
#   GKE Autopilot cluster, Argo CD (Helm), the agent's namespace and ServiceAccount,
#   and keyless Gemini access through Workload Identity Federation for GKE.
#
# Run it in Google Cloud Shell after:  gcloud config set project YOUR_PROJECT_ID
# Safe to re-run at any time: every step checks what already exists first.
#
#   ./setup.sh               quick checks here, then the slow part runs in the background
#   ./setup.sh --status      show progress
#   ./setup.sh --foreground  run everything in this terminal
#
# Settings: REGION (default us-central1) and CLUSTER_NAME (default devfest-agent).
set -Eeuo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib.sh
source "${REPO_ROOT}/scripts/lib.sh"

PID_FILE="${STATE_DIR}/setup.pid"
STATUS_FILE="${STATE_DIR}/setup.status"
PHASE="prepare"

usage() {
  sed -n '2,13p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

set_status() {
  mkdir -p "${STATE_DIR}"
  printf '%s\n' "$*" >"${STATUS_FILE}"
}

background_running() {
  [[ -f "${PID_FILE}" ]] && kill -0 "$(cat "${PID_FILE}")" 2>/dev/null
}

show_status() {
  if background_running; then
    printf 'Setup is running in the background (PID %s).\n' "$(cat "${PID_FILE}")"
    printf 'Follow along:  tail -f %s\n' "${SETUP_LOG}"
  elif [[ -f "${STATUS_FILE}" ]]; then
    printf 'Setup status: %s\n' "$(cat "${STATUS_FILE}")"
    [[ -f "${SETUP_LOG}" ]] && printf 'Full log:      %s\n' "${SETUP_LOG}"
  else
    printf 'Setup has not run yet. Start it with:  ./setup.sh\n'
  fi
}

on_exit() {
  local rc=$?
  if [[ "${PHASE}" == "finish" ]]; then
    rm -f "${PID_FILE}"
    if [[ ${rc} -ne 0 ]]; then
      set_status "FAILED (exit ${rc}). Read the end of ${SETUP_LOG}, fix the problem, then run ./setup.sh again."
    fi
  fi
}
trap on_exit EXIT

# ---- Phase 1: quick checks, in the foreground --------------------------------

check_tools() {
  require_cmd gcloud kubectl helm curl
  command -v gke-gcloud-auth-plugin >/dev/null 2>&1 || die "gke-gcloud-auth-plugin is not installed." \
    "It's preinstalled in Cloud Shell. Elsewhere: gcloud components install gke-gcloud-auth-plugin"
}

check_billing() {
  local billing
  billing="$(gcloud billing projects describe "${PROJECT_ID}" --format='value(billingEnabled)' 2>/dev/null || true)"
  case "${billing}" in
    True | true) ok "Billing is enabled" ;;
    False | false)
      die "Billing isn't enabled on project '${PROJECT_ID}'." \
        "Link a billing account (free trial credits are fine):" \
        "  https://console.cloud.google.com/billing/linkedaccount?project=${PROJECT_ID}" \
        "then run this script again." ;;
    *) warn "Couldn't read the billing status (that's fine, continuing)." ;;
  esac
}

enable_apis() {
  gcloud_retry gcloud services enable "${REQUIRED_APIS[@]}" --project "${PROJECT_ID}" >/dev/null
  ok "Enabled: ${REQUIRED_APIS[*]}"
}

# Warns early when the region's quota looks too small for a small Autopilot cluster.
# The authoritative check is cluster creation itself, which explains quota errors.
check_quota() {
  local quotas cpus_free ips_free
  if ! quotas="$(gcloud compute regions describe "${REGION}" --project "${PROJECT_ID}" \
    --flatten=quotas --format='csv[no-heading](quotas.metric,quotas.limit,quotas.usage)' 2>/dev/null)"; then
    warn "Couldn't read quota yet (normal on a brand-new project). Continuing."
    return 0
  fi
  cpus_free="$(awk -F, '$1=="CPUS" {printf "%d", $2-$3}' <<<"${quotas}")"
  ips_free="$(awk -F, '$1=="IN_USE_ADDRESSES" {printf "%d", $2-$3}' <<<"${quotas}")"
  if [[ -n "${cpus_free}" && "${cpus_free}" -lt 4 ]]; then
    warn "Only ${cpus_free} vCPUs of quota left in ${REGION}; the cluster needs about 4."
    warn "If creation fails, free up quota or try:  REGION=us-east1 ./setup.sh"
  else
    ok "vCPU quota OK (${cpus_free:-unknown} available)"
  fi
  if [[ -n "${ips_free}" && "${ips_free}" -lt 2 ]]; then
    warn "Only ${ips_free} in-use IP addresses of quota left in ${REGION}; nodes need some."
  fi
}

start_cluster() {
  local elsewhere status
  elsewhere="$(gcloud container clusters list --project "${PROJECT_ID}" \
    --filter="name=${CLUSTER_NAME}" --format='value(location)' 2>/dev/null | head -n1 || true)"
  if [[ -n "${elsewhere}" && "${elsewhere}" != "${REGION}" ]]; then
    die "You already have a cluster named '${CLUSTER_NAME}' in ${elsewhere}." \
      "Re-run with that region:  REGION=${elsewhere} ./setup.sh"
  fi

  status="$(cluster_status)"
  case "${status}" in
    "")
      info "Asking GKE for an Autopilot cluster. This takes 5 to 8 minutes on Google's side."
      gcloud_retry gcloud container clusters create-auto "${CLUSTER_NAME}" \
        --region "${REGION}" --project "${PROJECT_ID}" \
        --labels devfest=true --async --quiet >/dev/null
      ok "Cluster creation started" ;;
    RUNNING) ok "Cluster '${CLUSTER_NAME}' already exists and is running" ;;
    PROVISIONING | RECONCILING) ok "Cluster '${CLUSTER_NAME}' is already being set up" ;;
    STOPPING)
      die "Cluster '${CLUSTER_NAME}' is being deleted right now." \
        "Wait until it's gone (check: gcloud container clusters list), then run ./setup.sh again." ;;
    *)
      die "Cluster '${CLUSTER_NAME}' is in state ${status}." \
        "Delete it with ./cleanup.sh, then run ./setup.sh again." ;;
  esac
}

phase_prepare() {
  step "Checking your environment"
  check_tools
  load_project
  ok "Project ${PROJECT_ID}, region ${REGION}, cluster ${CLUSTER_NAME}"
  check_billing

  step "Enabling Google Cloud APIs (up to a minute on a new project)"
  enable_apis

  step "Checking quota in ${REGION}"
  check_quota

  step "Creating the GKE Autopilot cluster"
  start_cluster
}

# ---- Phase 2: the slow part, in the background ----------------------------------

wait_for_cluster() {
  local status started=${SECONDS}
  while :; do
    status="$(cluster_status)"
    case "${status}" in
      RUNNING) ok "Cluster is running"; return 0 ;;
      PROVISIONING | RECONCILING) info "Cluster status: ${status} ($(((SECONDS - started) / 60)) min so far)..." ;;
      "") die "The cluster disappeared while we were waiting for it." \
        "Run ./setup.sh again to recreate it." ;;
      *) die "The cluster ended up in state ${status}." \
        "See: https://console.cloud.google.com/kubernetes/list?project=${PROJECT_ID}" \
        "Then delete it with ./cleanup.sh and run ./setup.sh again." ;;
    esac
    ((SECONDS - started < 1800)) || die "The cluster still isn't ready after 30 minutes." \
      "Check https://console.cloud.google.com/kubernetes/list?project=${PROJECT_ID}"
    sleep 20
  done
}

ensure_namespace() {
  kubectl create namespace "$1" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  kubectl label namespace "$1" devfest=true --overwrite >/dev/null
}

grant_gemini_access() {
  local member members
  member="$(ksa_principal)"
  members="$(gcloud projects get-iam-policy "${PROJECT_ID}" --flatten='bindings[].members' \
    --filter="bindings.role=${GEMINI_ROLE}" --format='value(bindings.members)' 2>/dev/null || true)"
  if grep -qxF "${member}" <<<"${members}"; then
    skip "Already granted: ${GEMINI_ROLE} → ${member}"
  else
    gcloud_retry gcloud projects add-iam-policy-binding "${PROJECT_ID}" \
      --role "${GEMINI_ROLE}" --member "${member}" --condition=None --quiet >/dev/null
    ok "Granted ${GEMINI_ROLE} → ${member}"
  fi
}

explain_stuck_pods() {
  warn "Some Argo CD Pods are not ready. Current state:"
  kubectl -n "${ARGOCD_NAMESPACE}" get pods >&2 || true
  local events
  events="$(kubectl -n "${ARGOCD_NAMESPACE}" get events --field-selector type=Warning 2>/dev/null || true)"
  if grep -qi quota <<<"${events}"; then
    die "Autopilot can't add nodes because the project is out of quota in ${REGION}." \
      "Check quotas: https://console.cloud.google.com/iam-admin/quotas?project=${PROJECT_ID}"
  fi
  die "Argo CD didn't become ready in time." \
    "Run ./setup.sh again: Helm picks up where it stopped." \
    "To dig in:  kubectl -n ${ARGOCD_NAMESPACE} get events --sort-by=.lastTimestamp"
}

install_argocd() {
  ensure_namespace "${ARGOCD_NAMESPACE}"
  helm repo add argo "${ARGOCD_HELM_REPO}" --force-update >/dev/null
  if ! helm upgrade --install "${ARGOCD_RELEASE}" argo/argo-cd \
    --version "${ARGOCD_CHART_VERSION}" \
    --namespace "${ARGOCD_NAMESPACE}" \
    --values "${REPO_ROOT}/argocd/argocd-values.yaml" \
    --wait --timeout 15m >/dev/null; then
    explain_stuck_pods
  fi
  ok "Argo CD is running (chart ${ARGOCD_CHART_VERSION})"
}

print_next_steps() {
  cat <<EOF

${C_GREEN}${C_BOLD}Setup complete.${C_RESET} Your cluster '${CLUSTER_NAME}' is ready in ${REGION}.

Step 1, Connect:
  ./scripts/port-forward.sh
  Then in Cloud Shell: Web Preview → Change port → 8081 → Change and Preview (Argo CD).
  Username: admin
  Password: kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo

Cost: up to about US\$0.15 an hour while the cluster exists (US\$0.10 of it is the cluster
fee, which the GKE free tier covers for one cluster per billing account). Run ./cleanup.sh when done.
EOF
}

phase_finish() {
  PHASE="finish"
  load_project

  set_status "running: waiting for the cluster"
  step "Waiting for the cluster to be ready"
  wait_for_cluster

  set_status "running: connecting kubectl"
  step "Connecting kubectl to the cluster"
  # Work through a private kubeconfig: if several setups run at once (spare clusters),
  # none of them can switch another one's kubectl or Helm to the wrong cluster.
  export KUBECONFIG="${STATE_DIR}/kubeconfig"
  gcloud_retry gcloud container clusters get-credentials "${CLUSTER_NAME}" \
    --region "${REGION}" --project "${PROJECT_ID}" >/dev/null
  ok "Connected to $(kubectl config current-context)"
  local pool
  pool="$(gcloud container clusters describe "${CLUSTER_NAME}" --region "${REGION}" \
    --project "${PROJECT_ID}" --format='value(workloadIdentityConfig.workloadPool)')"
  [[ "${pool}" == "${PROJECT_ID}.svc.id.goog" ]] || die "Workload Identity Federation isn't enabled on this cluster." \
    "Autopilot turns it on by default. Delete the cluster with ./cleanup.sh and run ./setup.sh again."
  ok "Workload Identity Federation is on (pool ${pool})"

  set_status "running: creating the namespace and ServiceAccount"
  step "Creating the '${AGENT_NAMESPACE}' namespace and the agent's ServiceAccount"
  ensure_namespace "${AGENT_NAMESPACE}"
  kubectl apply -f "${REPO_ROOT}/k8s/serviceaccount.yaml" >/dev/null
  ok "Namespace ${AGENT_NAMESPACE} and ServiceAccount ${AGENT_KSA} are ready"

  set_status "running: granting Gemini access"
  step "Granting the ServiceAccount access to Gemini (no keys involved)"
  grant_gemini_access

  set_status "running: installing Argo CD"
  step "Installing Argo CD with Helm (2 to 4 minutes while Autopilot adds nodes)"
  install_argocd

  # Finally, point the user's own kubectl (~/.kube/config) at the new cluster.
  unset KUBECONFIG
  gcloud_retry gcloud container clusters get-credentials "${CLUSTER_NAME}" \
    --region "${REGION}" --project "${PROJECT_ID}" >/dev/null

  set_status "done: cluster ${CLUSTER_NAME} in ${REGION} with Argo CD ${ARGOCD_CHART_VERSION}"
  print_next_steps
}

# ---- Main ---------------------------------------------------------------------------

main() {
  local foreground=0
  case "${1:-}" in
    "") ;;
    --foreground) foreground=1 ;;
    --status) show_status; return 0 ;;
    --phase2) phase_finish; return 0 ;; # internal: the background half
    -h | --help) usage; return 0 ;;
    *) usage; return 2 ;;
  esac

  if background_running; then
    printf 'Setup is already running in the background, nothing to do.\n'
    show_status
    return 0
  fi

  phase_prepare

  if ((foreground)); then
    phase_finish
    return 0
  fi

  mkdir -p "${STATE_DIR}"
  : >"${SETUP_LOG}"
  set_status "running"
  PROJECT_ID="${PROJECT_ID}" REGION="${REGION}" CLUSTER_NAME="${CLUSTER_NAME}" \
    nohup "${REPO_ROOT}/setup.sh" --phase2 >>"${SETUP_LOG}" 2>&1 &
  echo $! >"${PID_FILE}"

  cat <<EOF

${C_GREEN}${C_BOLD}The rest of setup is running in the background${C_RESET} (about 10 minutes). Enjoy the talk!
  Follow along:  tail -f ${SETUP_LOG}   (Ctrl+C stops watching, not setup)
  Check later:   ./setup.sh --status
  If Cloud Shell disconnects, just run ./setup.sh again: it picks up where it left off.
EOF
}

main "$@"
