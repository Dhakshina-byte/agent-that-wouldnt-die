#!/usr/bin/env bash
# Shared settings and helpers for setup.sh, cleanup.sh and scripts/*.sh.
# Source it; don't run it.

# ---- Settings (override any of them with an environment variable) ----------
# shellcheck disable=SC2034 # used by the scripts that source this file
# us-central1 is one of GCP's lowest-priced regions for Autopilot Pods
# (US$0.0445 per vCPU-hour, US$0.004922 per GiB-hour, Cloud Billing Catalog, Dec 2026).
REGION="${REGION:-us-central1}"
CLUSTER_NAME="${CLUSTER_NAME:-devfest-agent}"
AGENT_NAMESPACE="agent"
AGENT_KSA="gemini-agent"
ARGOCD_NAMESPACE="argocd"
ARGOCD_RELEASE="argocd"
ARGOCD_CHART_VERSION="10.20.6" # Argo CD v3.6.4
ARGOCD_HELM_REPO="https://argoproj.github.io/argo-helm"
# Per-cluster state, so several clusters (e.g. the speaker's spares) can be set up side by side.
STATE_DIR="${HOME}/.agent-that-wouldnt-die/${CLUSTER_NAME}"
if [[ "${CLUSTER_NAME}" == "devfest-agent" ]]; then
  SETUP_LOG="${HOME}/agent-that-wouldnt-die-setup.log"
else
  SETUP_LOG="${HOME}/agent-that-wouldnt-die-setup-${CLUSTER_NAME}.log"
fi
REQUIRED_APIS=(container.googleapis.com aiplatform.googleapis.com)
GEMINI_ROLE="roles/aiplatform.user"

# ---- Output -----------------------------------------------------------------
if [[ -t 1 ]]; then
  C_RED=$'\e[31m' C_GREEN=$'\e[32m' C_YELLOW=$'\e[33m' C_BLUE=$'\e[34m' C_BOLD=$'\e[1m' C_RESET=$'\e[0m'
else
  C_RED="" C_GREEN="" C_YELLOW="" C_BLUE="" C_BOLD="" C_RESET=""
fi

ts()   { date +%H:%M:%S; }
step() { printf '\n%s[%s] %s%s\n' "${C_BOLD}${C_BLUE}" "$(ts)" "$*" "${C_RESET}"; }
info() { printf '  %s\n' "$*"; }
ok()   { printf '  %s✓%s %s\n' "${C_GREEN}" "${C_RESET}" "$*"; }
skip() { printf '  %s–%s %s\n' "${C_YELLOW}" "${C_RESET}" "$*"; }
warn() { printf '  %s!%s %s\n' "${C_YELLOW}" "${C_RESET}" "$*" >&2; }

# die "short problem" "what to do about it" ...
die() {
  printf '\n%s✗ %s%s\n' "${C_RED}${C_BOLD}" "$1" "${C_RESET}" >&2
  shift
  local line
  for line in "$@"; do printf '  %s\n' "${line}" >&2; done
  exit 1
}

require_cmd() {
  local cmd
  for cmd in "$@"; do
    command -v "${cmd}" >/dev/null 2>&1 || die "'${cmd}' is not installed." \
      "This codelab is designed for Google Cloud Shell, where it is preinstalled." \
      "Open https://shell.cloud.google.com and run the script there."
  done
}

# ---- Project ------------------------------------------------------------------
# Sets PROJECT_ID and PROJECT_NUMBER, or stops with a friendly message.
load_project() {
  PROJECT_ID="${PROJECT_ID:-$(gcloud config get-value project 2>/dev/null || true)}"
  [[ -n "${PROJECT_ID}" && "${PROJECT_ID}" != "(unset)" ]] || die "No Google Cloud project is selected." \
    "Run:  gcloud config set project YOUR_PROJECT_ID" \
    "then run this script again."
  PROJECT_NUMBER="$(gcloud projects describe "${PROJECT_ID}" --format='value(projectNumber)' 2>/dev/null || true)"
  [[ -n "${PROJECT_NUMBER}" ]] || die "Can't open project '${PROJECT_ID}'." \
    "Check the ID with:  gcloud projects list" \
    "If Cloud Shell asked you to authorize gcloud, click Authorize and try again."
  export PROJECT_ID PROJECT_NUMBER
}

# The Workload Identity principal for the agent's Kubernetes ServiceAccount.
ksa_principal() {
  printf 'principal://iam.googleapis.com/projects/%s/locations/global/workloadIdentityPools/%s.svc.id.goog/subject/ns/%s/sa/%s' \
    "${PROJECT_NUMBER}" "${PROJECT_ID}" "${AGENT_NAMESPACE}" "${AGENT_KSA}"
}

kube_context() { printf 'gke_%s_%s_%s' "${PROJECT_ID}" "${REGION}" "${CLUSTER_NAME}"; }

# Prints the cluster's status (PROVISIONING, RUNNING, ...) or nothing if it doesn't exist.
cluster_status() {
  gcloud container clusters describe "${CLUSTER_NAME}" --region "${REGION}" \
    --project "${PROJECT_ID}" --format='value(status)' 2>/dev/null || true
}

# Turns raw gcloud errors into advice. Usage: explain_gcloud_error "$output"
explain_gcloud_error() {
  local out="$1"
  # Order matters: an API-not-enabled message can mention "Cloud Billing API".
  case "${out}" in
    *SERVICE_DISABLED*|*"has not been used"*|*"is disabled"*)
      die "A Google Cloud API is still switching on (this can take a few minutes on a new project)." \
        "Wait one minute and run this script again." \
        "Details: ${out}" ;;
    *[Bb]illing*)
      die "Billing isn't enabled on project '${PROJECT_ID}'." \
        "Link a billing account (free trial credits are fine):" \
        "  https://console.cloud.google.com/billing/linkedaccount?project=${PROJECT_ID}" \
        "then run this script again." ;;
    *[Qq]uota*|*QUOTA_EXCEEDED*|*"Insufficient regional"*)
      die "Your project is out of quota in ${REGION}." \
        "Check quotas: https://console.cloud.google.com/iam-admin/quotas?project=${PROJECT_ID}" \
        "Or try another low-cost region:  REGION=us-east1 ./setup.sh" \
        "Details: ${out}" ;;
    *PERMISSION_DENIED*|*"does not have permission"*|*"403"*)
      die "Your account doesn't have enough permissions on project '${PROJECT_ID}'." \
        "Use a project where you are Owner (for example, one you created yourself)." \
        "Details: ${out}" ;;
    *)
      die "A gcloud command failed." "Details: ${out}" ;;
  esac
}

# Runs a gcloud command and retries for a few minutes while a freshly enabled API
# propagates. Any other failure is explained and stops the script.
gcloud_retry() {
  local attempt out
  for attempt in 1 2 3 4 5 6 7 8 9 10; do
    if out="$("$@" 2>&1)"; then
      [[ -n "${out}" ]] && printf '%s\n' "${out}"
      return 0
    fi
    case "${out}" in
      *SERVICE_DISABLED*|*"has not been used"*|*"is disabled"*)
        info "Waiting for Google Cloud APIs to finish switching on (attempt ${attempt}/10)..."
        sleep 20 ;;
      *) explain_gcloud_error "${out}" ;;
    esac
  done
  explain_gcloud_error "${out}"
}
