#!/usr/bin/env bash
# cleanup.sh: deletes everything setup.sh created, then checks that it's gone.
#
#   ./cleanup.sh        asks before deleting
#   ./cleanup.sh --yes  no questions (for scripts)
#
# Deletes: the GKE cluster (Argo CD and the agent go with it), the Gemini IAM grant
# for the agent's ServiceAccount, and setup's local files (kubeconfig entry, logs).
# Leaves alone: your project, your GitHub fork, and enabled APIs (they cost nothing).
set -Eeuo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib.sh
source "${REPO_ROOT}/scripts/lib.sh"

DELETED=()
NOT_FOUND=()
KEPT_GRANT=0
assume_yes=0
case "${1:-}" in
  "") ;;
  -y | --yes) assume_yes=1 ;;
  -h | --help) sed -n '2,10p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
  *) die "Unknown option: $1" "Usage: ./cleanup.sh [--yes]" ;;
esac

require_cmd gcloud kubectl
load_project
MEMBER="$(ksa_principal)"
CONTEXT="$(kube_context)"

iam_grant_present() {
  local members
  members="$(gcloud projects get-iam-policy "${PROJECT_ID}" --flatten='bindings[].members' \
    --filter="bindings.role=${GEMINI_ROLE}" --format='value(bindings.members)' 2>/dev/null || true)"
  grep -qxF "${MEMBER}" <<<"${members}"
}

confirm() {
  cat <<EOF
This deletes, in project ${C_BOLD}${PROJECT_ID}${C_RESET}:
  • GKE cluster '${CLUSTER_NAME}' in ${REGION}, with Argo CD and the agent inside it
  • the IAM grant ${GEMINI_ROLE} for the agent's Kubernetes ServiceAccount
  • setup's local files: kubeconfig entry, ${STATE_DIR}, ${SETUP_LOG}
Your project, your GitHub fork and the enabled APIs are not touched.
EOF
  ((assume_yes)) && return 0
  local answer
  read -r -p "Delete these? [y/N] " answer
  [[ "${answer}" =~ ^[Yy]([Ee][Ss])?$ ]] || { echo "Nothing deleted."; exit 0; }
}

stop_local_helpers() {
  step "Stopping local helpers"
  local pid_file="${STATE_DIR}/setup.pid"
  if [[ -f "${pid_file}" ]] && kill -0 "$(cat "${pid_file}")" 2>/dev/null; then
    kill "$(cat "${pid_file}")" 2>/dev/null || true
    ok "Stopped the background setup"
  fi
  "${REPO_ROOT}/scripts/port-forward.sh" stop >/dev/null 2>&1 || true
  ok "Stopped port-forwards"
}

delete_cluster() {
  step "Deleting cluster '${CLUSTER_NAME}' (3 to 6 minutes)"
  local status out
  status="$(cluster_status)"
  if [[ -z "${status}" ]]; then
    skip "No cluster named '${CLUSTER_NAME}' in ${REGION}"
    NOT_FOUND+=("cluster ${CLUSTER_NAME}")
    return 0
  fi
  # A cluster can't be deleted while it's still being created or updated.
  while [[ "${status}" == "PROVISIONING" || "${status}" == "RECONCILING" ]]; do
    info "The cluster is still ${status}; waiting for that to finish so it can be deleted..."
    sleep 20
    status="$(cluster_status)"
  done
  if [[ "${status}" == "STOPPING" ]]; then
    info "Deletion is already in progress; waiting for it to finish..."
    while [[ -n "$(cluster_status)" ]]; do sleep 15; done
  else
    info "Deletion keeps going on Google's side even if you close Cloud Shell now."
    if ! out="$(gcloud container clusters delete "${CLUSTER_NAME}" --region "${REGION}" \
      --project "${PROJECT_ID}" --quiet 2>&1)"; then
      explain_gcloud_error "${out}"
    fi
  fi
  ok "Deleted cluster ${CLUSTER_NAME} (and Argo CD and the agent with it)"
  DELETED+=("GKE cluster ${CLUSTER_NAME} (${REGION})")
}

remove_iam_grant() {
  step "Removing the Gemini access grant"
  # The grant names ns/agent/sa/gemini-agent in the project's identity pool, so every
  # cluster in the project shares it. Keep it while any other cluster still exists.
  local others
  others="$(gcloud container clusters list --project "${PROJECT_ID}" --format='value(name)' 2>/dev/null |
    grep -vxF "${CLUSTER_NAME}" || true)"
  if [[ -n "${others}" ]]; then
    skip "Kept: other clusters in this project use the same grant ($(echo "${others}" | paste -sd, -))"
    KEPT_GRANT=1
    return 0
  fi
  if iam_grant_present; then
    gcloud_retry gcloud projects remove-iam-policy-binding "${PROJECT_ID}" \
      --role "${GEMINI_ROLE}" --member "${MEMBER}" --condition=None --quiet >/dev/null
    ok "Removed ${GEMINI_ROLE} from the agent's ServiceAccount"
    DELETED+=("IAM grant ${GEMINI_ROLE} → ns/${AGENT_NAMESPACE}/sa/${AGENT_KSA}")
  else
    skip "No grant to remove"
    NOT_FOUND+=("IAM grant")
  fi
}

remove_local_files() {
  step "Removing local files"
  local removed=0
  if kubectl config get-contexts "${CONTEXT}" >/dev/null 2>&1; then
    kubectl config delete-context "${CONTEXT}" >/dev/null 2>&1 || true
    kubectl config delete-cluster "${CONTEXT}" >/dev/null 2>&1 || true
    kubectl config delete-user "${CONTEXT}" >/dev/null 2>&1 || true
    removed=1
  fi
  if [[ -e "${STATE_DIR}" || -e "${SETUP_LOG}" ]]; then
    rm -rf "${STATE_DIR}" "${SETUP_LOG}"
    rmdir "$(dirname "${STATE_DIR}")" 2>/dev/null || true
    removed=1
  fi
  if ((removed)); then
    ok "Removed the kubeconfig entry and setup's state and log files"
    DELETED+=("local kubeconfig entry and setup files")
  else
    skip "Nothing to remove"
  fi
}

verify() {
  step "Double-checking that nothing billable is left"
  local leftovers=0 clusters disks
  clusters="$(gcloud container clusters list --project "${PROJECT_ID}" \
    --filter='resourceLabels.devfest=true' --format='value(name,location)' 2>/dev/null || true)"
  if [[ -n "${clusters}" ]]; then
    warn "Other clusters labelled devfest=true still exist:"
    printf '      %s\n' "${clusters}" >&2
    leftovers=1
  else
    ok "No GKE clusters labelled devfest=true"
  fi
  disks="$(gcloud compute disks list --project "${PROJECT_ID}" \
    --filter="name~^gke-${CLUSTER_NAME}" --format='value(name)' 2>/dev/null || true)"
  if [[ -n "${disks}" ]]; then
    warn "Disks from the cluster are still being cleaned up (GKE removes them shortly):"
    printf '      %s\n' "${disks}" >&2
    leftovers=1
  else
    ok "No leftover disks from the cluster"
  fi
  if ((KEPT_GRANT)); then
    ok "IAM grant kept on purpose for the other clusters (it costs nothing)"
  elif iam_grant_present; then
    warn "The IAM grant is still there"
    leftovers=1
  else
    ok "No IAM grant left for the agent"
  fi
  return "${leftovers}"
}

confirm
stop_local_helpers
delete_cluster
remove_iam_grant
remove_local_files

all_clear=1
verify || all_clear=0

printf '\n%sDeleted:%s\n' "${C_BOLD}" "${C_RESET}"
if ((${#DELETED[@]})); then printf '  ✓ %s\n' "${DELETED[@]}"; else printf '  (nothing)\n'; fi
if ((${#NOT_FOUND[@]})); then
  printf '%sAlready gone:%s\n' "${C_BOLD}" "${C_RESET}"
  printf '  – %s\n' "${NOT_FOUND[@]}"
fi
if ((all_clear)); then
  printf '\n%sAll clean.%s Nothing from this codelab is costing you money.\n' "${C_GREEN}${C_BOLD}" "${C_RESET}"
else
  printf '\n%sAlmost clean:%s check the warnings above (you can run ./cleanup.sh again).\n' "${C_YELLOW}${C_BOLD}" "${C_RESET}"
fi
