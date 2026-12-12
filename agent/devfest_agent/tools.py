"""The agent's one tool: a small, offline lookup of GKE and GitOps tips."""

GKE_TIPS = {
    "self-healing": (
        "A Deployment replaces Pods that crash or get deleted, so the replica "
        "count stays put. Argo CD's selfHeal goes one level higher: if someone "
        "changes or deletes the Deployment itself (kubectl scale, edit or "
        "delete), Argo CD puts it back the way Git says it should be."
    ),
    "argocd": (
        "Argo CD keeps comparing the live cluster with a path in Git. With "
        "automated sync it applies new commits by itself, prune removes "
        "resources you delete from Git, and selfHeal undoes changes made "
        "directly in the cluster. Git stays the single source of truth."
    ),
    "autopilot": (
        "GKE Autopilot bills for the CPU, memory and ephemeral storage your "
        "Pods request, not for nodes. Always set explicit requests: if you "
        "don't, Autopilot applies its defaults (0.5 vCPU and 2 GiB of memory "
        "for a general-purpose Pod), which is far more than a small app needs."
    ),
    "workload-identity": (
        "Workload Identity Federation for GKE lets a Kubernetes "
        "ServiceAccount call Google Cloud APIs with no key files. Grant the "
        "IAM role straight to the ServiceAccount's principal identifier: "
        "principal://iam.googleapis.com/projects/PROJECT_NUMBER/locations/"
        "global/workloadIdentityPools/PROJECT_ID.svc.id.goog/subject/ns/"
        "NAMESPACE/sa/SERVICEACCOUNT"
    ),
    "probes": (
        "A readiness probe keeps traffic away from a Pod until it can answer; "
        "a liveness probe restarts a Pod that has stopped answering. This "
        "agent uses ADK's built-in /health endpoint for both."
    ),
    "cost": (
        "Delete what you create. Autopilot bills Pods per second for what "
        "they request, and each cluster has a management fee of US$0.10 an "
        "hour (the GKE free tier covers one Autopilot cluster per billing "
        "account). When you're done, run ./cleanup.sh."
    ),
}


def get_gke_tip(topic: str) -> dict:
    """Returns a short, practical tip about running AI agents on GKE.

    Args:
        topic: The subject of the tip. One of: self-healing, argocd,
            autopilot, workload-identity, probes, cost.

    Returns:
        A dict with "status" ("success" or "error") and either the "tip"
        or an "error_message" listing the topics that exist.
    """
    key = topic.strip().lower().replace(" ", "-").replace("_", "-")
    key = {"argo-cd": "argocd", "self-heal": "self-healing", "selfheal": "self-healing",
           "wif": "workload-identity", "workload-identity-federation": "workload-identity",
           "pricing": "cost", "billing": "cost"}.get(key, key)
    if key in GKE_TIPS:
        return {"status": "success", "topic": key, "tip": GKE_TIPS[key]}
    return {
        "status": "error",
        "error_message": f"No tip about '{topic}'. Topics: {', '.join(GKE_TIPS)}.",
    }
