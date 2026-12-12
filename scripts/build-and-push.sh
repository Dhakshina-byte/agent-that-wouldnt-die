#!/usr/bin/env bash
# For the speaker: builds the agent image once and publishes it to a PUBLIC Artifact
# Registry repository, so attendees never have to build anything.
#
#   ./scripts/build-and-push.sh            asks before making the repository public
#   ./scripts/build-and-push.sh --yes      no questions
#
# Settings: PROJECT_ID (default: gcloud's project), REGION (default us-central1),
# TAG (default 1.0.0). Needs Docker with buildx (Docker Desktop has it).
#
# Afterwards it rewrites the image line in k8s/deployment.yaml to the exact digest
# it pushed. Commit that change before the event.
#
# The repository lives in the same region as attendees' clusters on purpose: image
# pulls within a region are free. As owner of a public repository you pay for
# cross-region pulls (network egress) by anyone.
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(dirname "${SCRIPT_DIR}")"
# shellcheck source=scripts/lib.sh
source "${SCRIPT_DIR}/lib.sh"

AR_REPO="devfest"
IMAGE_NAME="gemini-agent"
TAG="${TAG:-1.0.0}"
assume_yes=0
[[ "${1:-}" == "--yes" || "${1:-}" == "-y" ]] && assume_yes=1

require_cmd gcloud docker curl
docker buildx version >/dev/null 2>&1 || die "docker buildx is missing." "Install Docker Desktop or the buildx plugin."
load_project
REGISTRY="${REGION}-docker.pkg.dev"
IMAGE="${REGISTRY}/${PROJECT_ID}/${AR_REPO}/${IMAGE_NAME}"

step "Enabling the Artifact Registry API"
gcloud_retry gcloud services enable artifactregistry.googleapis.com --project "${PROJECT_ID}" >/dev/null
ok "Enabled"

step "Creating the repository ${AR_REPO} in ${REGION}"
if gcloud artifacts repositories describe "${AR_REPO}" --location "${REGION}" --project "${PROJECT_ID}" >/dev/null 2>&1; then
  skip "Repository already exists"
else
  gcloud_retry gcloud artifacts repositories create "${AR_REPO}" --repository-format=docker \
    --location "${REGION}" --project "${PROJECT_ID}" --labels devfest=true \
    --description "Public images for the DevFest codelab 'The Agent That Wouldn't Die'" >/dev/null
  ok "Created ${REGISTRY}/${PROJECT_ID}/${AR_REPO}"
fi

step "Making the repository public (anyone can pull, only you can push)"
readers="$(gcloud artifacts repositories get-iam-policy "${AR_REPO}" --location "${REGION}" --project "${PROJECT_ID}" \
  --flatten='bindings[].members' --filter='bindings.role=roles/artifactregistry.reader' \
  --format='value(bindings.members)' 2>/dev/null || true)"
if grep -qxF allUsers <<<"${readers}"; then
  skip "Already public"
else
  if ((!assume_yes)); then
    read -r -p "  Grant allUsers read access to ${AR_REPO}? Everything pushed there becomes public. [y/N] " answer
    [[ "${answer}" =~ ^[Yy]([Ee][Ss])?$ ]] || die "Stopped. Nothing was made public."
  fi
  out=""
  if ! out="$(gcloud artifacts repositories add-iam-policy-binding "${AR_REPO}" --location "${REGION}" \
    --project "${PROJECT_ID}" --member allUsers --role roles/artifactregistry.reader 2>&1)"; then
    case "${out}" in
      *constraints/iam.allowedPolicyMemberDomains*|*"Domain Restricted Sharing"*|*"not in permitted organization"*)
        die "Your organization policy blocks public access (Domain Restricted Sharing)." \
          "Use a project outside the organization, or ask an admin for an exception." ;;
      *) explain_gcloud_error "${out}" ;;
    esac
  fi
  ok "Repository is public"
fi

step "Building ${IMAGE}:${TAG} for linux/amd64 and pushing it"
gcloud auth configure-docker "${REGISTRY}" --quiet >/dev/null 2>&1
docker buildx build --platform linux/amd64 --provenance=false \
  --label "org.opencontainers.image.source=agent-that-wouldnt-die" \
  -t "${IMAGE}:${TAG}" --push "${REPO_ROOT}/agent"
DIGEST="$(gcloud artifacts docker images describe "${IMAGE}:${TAG}" --format='value(image_summary.digest)')"
[[ "${DIGEST}" == sha256:* ]] || die "Couldn't read the pushed image's digest."
ok "Pushed ${IMAGE}:${TAG}@${DIGEST}"

step "Checking that an anonymous user can pull it"
token="$(curl -fsS "https://${REGISTRY}/v2/token?scope=repository:${PROJECT_ID}/${AR_REPO}/${IMAGE_NAME}:pull&service=${REGISTRY}" 2>/dev/null |
  sed -n 's/.*"token"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' || true)"
code="$(curl -sS -o /dev/null -w '%{http_code}' -I ${token:+-H "Authorization: Bearer ${token}"} \
  -H 'Accept: application/vnd.docker.distribution.manifest.v2+json' \
  -H 'Accept: application/vnd.oci.image.manifest.v1+json' \
  "https://${REGISTRY}/v2/${PROJECT_ID}/${AR_REPO}/${IMAGE_NAME}/manifests/${DIGEST}" || true)"
if [[ "${code}" == "200" ]]; then
  ok "Anonymous pull works"
else
  warn "Anonymous manifest check returned HTTP ${code}. Verify from a logged-out machine:"
  warn "  docker pull ${IMAGE}:${TAG}"
fi

step "Pinning k8s/deployment.yaml to this exact image"
NEW_IMAGE="${IMAGE}:${TAG}@${DIGEST}"
sed -i.bak -E "s#^([[:space:]]*image:[[:space:]]*).*${IMAGE_NAME}:.*#\1${NEW_IMAGE}#" "${REPO_ROOT}/k8s/deployment.yaml"
rm -f "${REPO_ROOT}/k8s/deployment.yaml.bak"
grep -q "${DIGEST}" "${REPO_ROOT}/k8s/deployment.yaml" || die "Couldn't update k8s/deployment.yaml; set the image by hand:" "${NEW_IMAGE}"
ok "k8s/deployment.yaml now uses ${NEW_IMAGE}"

cat <<EOF

Done. Commit and push the updated manifest:
  git add k8s/deployment.yaml && git commit -m "Pin agent image ${TAG}" && git push
EOF
