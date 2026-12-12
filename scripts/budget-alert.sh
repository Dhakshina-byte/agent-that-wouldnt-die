#!/usr/bin/env bash
# For the speaker: creates a US$10 budget with email alerts at 50%, 90% and 100%
# on a billing account. Alerts go to the billing account's admins and users.
#
#   ./scripts/budget-alert.sh BILLING_ACCOUNT_ID [PROJECT_ID]
#
# With PROJECT_ID, the budget only counts that project's spend; without it, the
# whole billing account. Find your account ID with:  gcloud billing accounts list
#
# A budget only alerts; it never stops spending. Clean up with ./cleanup.sh.
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib.sh
source "${SCRIPT_DIR}/lib.sh"

BILLING_ACCOUNT="${1:-}"
SCOPE_PROJECT="${2:-}"
BUDGET_NAME="devfest-agent-that-wouldnt-die"
AMOUNT="10USD"

[[ -n "${BILLING_ACCOUNT}" ]] || die "Missing the billing account ID." \
  "Usage: ./scripts/budget-alert.sh BILLING_ACCOUNT_ID [PROJECT_ID]" \
  "List yours with:  gcloud billing accounts list"
BILLING_ACCOUNT="${BILLING_ACCOUNT#billingAccounts/}"
[[ "${BILLING_ACCOUNT}" =~ ^[0-9A-F]{6}-[0-9A-F]{6}-[0-9A-F]{6}$ ]] || die \
  "'${BILLING_ACCOUNT}' doesn't look like a billing account ID (format: 012345-6789AB-CDEF01)."

require_cmd gcloud
load_project # the budgets API is called on behalf of your current project

step "Enabling the Cloud Billing Budget API in ${PROJECT_ID}"
gcloud_retry gcloud services enable billingbudgets.googleapis.com --project "${PROJECT_ID}" >/dev/null
ok "Enabled"

step "Creating budget '${BUDGET_NAME}' (${AMOUNT}, alerts at 50/90/100%)"
existing="$(gcloud billing budgets list --billing-account "${BILLING_ACCOUNT}" \
  --filter="displayName=${BUDGET_NAME}" --format='value(name)' 2>/dev/null || true)"
if [[ -n "${existing}" ]]; then
  skip "Already exists: ${existing}"
  exit 0
fi

args=(
  --billing-account "${BILLING_ACCOUNT}"
  --display-name "${BUDGET_NAME}"
  --budget-amount "${AMOUNT}"
  --threshold-rule percent=0.5
  --threshold-rule percent=0.9
  --threshold-rule percent=1.0
)
if [[ -n "${SCOPE_PROJECT}" ]]; then
  scope_number="$(gcloud projects describe "${SCOPE_PROJECT}" --format='value(projectNumber)' 2>/dev/null || true)"
  [[ -n "${scope_number}" ]] || die "Can't find project '${SCOPE_PROJECT}'."
  args+=(--filter-projects "projects/${scope_number}")
fi

if ! out="$(gcloud billing budgets create "${args[@]}" 2>&1)"; then
  case "${out}" in
    *currency*|*Currency*)
      die "This billing account doesn't use US dollars." \
        "Edit AMOUNT in this script to your account's currency (for example 3000LKR) and run it again." ;;
    *PERMISSION_DENIED*|*"does not have permission"*)
      die "You need the Billing Account Administrator or Costs Manager role on ${BILLING_ACCOUNT}." ;;
    *) explain_gcloud_error "${out}" ;;
  esac
fi
ok "Budget created${SCOPE_PROJECT:+ for project ${SCOPE_PROJECT}}"
info "See it at https://console.cloud.google.com/billing/${BILLING_ACCOUNT}/budgets"
