# The Agent That Wouldn't Die

**Self-healing Gemini agents on GKE with Argo CD.** A hands-on codelab from DevFest Sri Lanka 2026 (cloud track).

You'll run a small AI agent (Google's Agent Development Kit + Gemini) on GKE Autopilot, hand it over to Argo CD, ship a change with a Git commit, and then try to kill it. Argo CD keeps putting it back.

```
 your GitHub fork ──(Argo CD watches k8s/)──▶ Argo CD ──(sync + self-heal)──▶ Deployment gemini-agent
                                                                                    │
                                     Workload Identity Federation (no keys) ◀───────┘──▶ Gemini 3.8 Flash
```

Everything runs in your browser through Google Cloud Shell. There's nothing to install, no API keys, and no public IP addresses.

---

## Before you start

You need:

- A **Google Cloud project with billing enabled** where you're an Owner. A new project on free-trial credits is ideal.
- A **GitHub account** (you'll fork this repo).
- About **US$0.15–0.40** of cloud usage for the whole session, as long as you run `./cleanup.sh` at the end. See [Cost notes](#cost-notes).

## Kick off setup (during the talk)

Open [Cloud Shell](https://shell.cloud.google.com) and run:

```bash
gcloud config set project YOUR_PROJECT_ID
git clone https://github.com/KaveeshaG/agent-that-wouldnt-die.git
cd agent-that-wouldnt-die
./setup.sh
```

If Cloud Shell asks you to **Authorize** gcloud, click Authorize.

`setup.sh` does the quick checks in front of you (about a minute), then carries on in the background while you listen to the talk:

```text
[10:02:11] Checking your environment
  ✓ Project my-devfest-project, region us-central1, cluster devfest-agent
  ✓ Billing is enabled
[10:02:14] Enabling Google Cloud APIs (up to a minute on a new project)
  ✓ Enabled: container.googleapis.com aiplatform.googleapis.com
[10:02:52] Checking quota in us-central1
  ✓ vCPU quota OK (24 available)
[10:02:55] Creating the GKE Autopilot cluster
  Asking GKE for an Autopilot cluster. This takes 5 to 8 minutes on Google's side.
  ✓ Cluster creation started

The rest of setup is running in the background (about 10 minutes). Enjoy the talk!
  Follow along:  tail -f ~/agent-that-wouldnt-die-setup.log   (Ctrl+C stops watching, not setup)
  Check later:   ./setup.sh --status
```

What it builds:

1. **Enables the Kubernetes Engine and Vertex AI (Gemini) APIs.**
2. **Creates a GKE Autopilot cluster** `devfest-agent` in `us-central1`, one of Google Cloud's lowest-priced regions.
3. **Creates the `agent` namespace and the `gemini-agent` Kubernetes ServiceAccount.**
4. **Grants that ServiceAccount Gemini access** through [Workload Identity Federation for GKE](#how-it-works). No key files are involved.
5. **Installs a slimmed-down Argo CD** with Helm.

`setup.sh` is safe to re-run. If Cloud Shell disconnects, run `./setup.sh` again and it picks up where it left off.

---

## The codelab

| Step | Time | You will |
|---|---|---|
| [1. Connect](#step-1--connect-04-min) | 0–4 min | connect to your cluster and open the Argo CD UI |
| [2. Deploy](#step-2--deploy-412-min) | 4–12 min | fork this repo, point Argo CD at your fork, chat with the agent |
| [3. Ship](#step-3--ship-1219-min) | 12–19 min | change `replicas` in Git and watch Argo CD roll it out |
| [4. Break it](#step-4--break-it-1926-min) | 19–26 min | scale, edit and delete the agent by hand and watch it heal |
| [5. Clean up](#step-5--clean-up-2630-min) | 26–30 min | delete everything with one command |

Fell behind? See [Catch up](#fell-behind-catch-up). Sample outputs below come from a rehearsal: your Pod names, ages and timings will differ.

### Step 1 · Connect (0–4 min)

Check that setup has finished:

```bash
./setup.sh --status
```

```text
Setup status: done: cluster devfest-agent in us-central1 with Argo CD 10.20.6
```

If it still says `running`, wait a minute and check again. Now connect kubectl and look at Argo CD:

```bash
gcloud container clusters get-credentials devfest-agent --region us-central1
kubectl get pods -n argocd
```

```text
NAME                                 READY   STATUS      RESTARTS   AGE
argocd-application-controller-0      1/1     Running     0          3m
argocd-redis-5b979656cd-mlknw        1/1     Running     0          3m
argocd-redis-secret-init-gzplt       0/1     Completed   0          3m
argocd-repo-server-c688c78cf-sz4dx   1/1     Running     0          3m
argocd-server-554447b7d9-rj9q8       1/1     Running     0          3m
```

Open tunnels to both UIs. There are no public IPs: `kubectl port-forward` brings each UI to Cloud Shell, and Web Preview brings it to your browser.

```bash
./scripts/port-forward.sh
```

```text
  – agent: port 8080 not answering yet
  ✓ argocd: http://localhost:8081 is up (Web Preview → port 8081)
```

The agent isn't deployed yet; that's Step 2. Get the Argo CD admin password:

```bash
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo
```

In Cloud Shell, click **Web Preview** (the eye icon, top right) → **Change port** → type `8081` → **Change and Preview**. Log in as `admin` with that password. There are no applications yet.

### Step 2 · Deploy (4–12 min)

**1. Fork this repo.** Open <https://github.com/KaveeshaG/agent-that-wouldnt-die> → **Fork**.
- Keep the name `agent-that-wouldnt-die` and keep the fork **public**: Argo CD reads it without credentials.
- **Untick "Copy the `main` branch only"** so you also get the checkpoint branches.

**2. Point Argo CD at your fork.** This is the whole Application ([argocd/application.yaml](argocd/application.yaml)):

```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata: {name: gemini-agent, namespace: argocd, labels: {devfest: "true"}}
spec:
  project: default
  source: {repoURL: <your-fork-url>, path: k8s, targetRevision: main}
  destination: {name: in-cluster, namespace: agent}
  syncPolicy:
    automated: {prune: true, selfHeal: true}
    syncOptions: [CreateNamespace=true]
```

It reads: *keep namespace `agent` in this cluster identical to the `k8s/` folder of my fork.*
- `prune` deletes what you remove from Git.
- `selfHeal` undoes what anyone changes by hand.

Fill in your fork's URL and apply it:

```bash
export GITHUB_USER=your-github-username
sed "s#<your-fork-url>#https://github.com/${GITHUB_USER}/agent-that-wouldnt-die.git#" \
  argocd/application.yaml | kubectl apply -f -
```

```text
application.argoproj.io/gemini-agent created
```

**3. Watch it sync.** In the Argo CD UI the `gemini-agent` card turns **Synced** and **Healthy**, usually within a minute. Click it to see the tree: Deployment → ReplicaSet → Pod, plus the Service and ServiceAccount. Or check from the terminal:

```bash
kubectl -n argocd get application gemini-agent
kubectl -n agent get pods
```

```text
NAME           SYNC STATUS   HEALTH STATUS
gemini-agent   Synced        Healthy

NAME                            READY   STATUS    RESTARTS   AGE
gemini-agent-5757796477-bhw7x   1/1     Running   0          40s
```

If the Pod is `Pending` for a minute, that's Autopilot adding a node for it. That's normal.

**4. Chat with the agent.** Open **Web Preview → Change port → `8080`**. In the ADK web UI, pick **devfest_agent** at the top left and try:
- *Which Pod are you running in?*
- *Give me a tip about Workload Identity.*
- *What does selfHeal do?*

The agent calls Gemini 3.8 Flash using the Kubernetes ServiceAccount's identity, with no key anywhere. Remember its Pod name.

### Step 3 · Ship (12–19 min)

Ship a change the GitOps way: **commit to Git, never `kubectl`**.

1. On GitHub, open **your fork** → `k8s/deployment.yaml` → the pencil icon (**Edit**).
2. Change `replicas: 1` to `replicas: 3` and click **Commit changes** (straight to `main`).
3. Watch the Pods arrive:

```bash
kubectl -n agent get pods -w     # Ctrl+C to stop watching
```

```text
NAME                            READY   STATUS    RESTARTS   AGE
gemini-agent-5757796477-bhw7x   1/1     Running   0          6m
gemini-agent-5757796477-pbh9c   0/1     Pending   0          0s
gemini-agent-5757796477-s5tmq   0/1     Pending   0          0s
...
gemini-agent-5757796477-pbh9c   1/1     Running   0          75s
gemini-agent-5757796477-s5tmq   1/1     Running   0          75s
```

- **Timing:** Argo CD checks Git about every 30 seconds. In rehearsal it picked up the commit after 17 s. Click **Refresh** on the app in the UI to make it look right away.
- **Pending Pods:** new Pods may stay `Pending` for a minute or two while Autopilot adds capacity.

Confirm that Argo CD deployed *your* commit:

```bash
kubectl -n argocd get application gemini-agent -o jsonpath='{.status.sync.revision}{"\n"}'
```

That's the SHA of your commit (compare it on GitHub).

### Step 4 · Break it (19–26 min)

Now try to kill the agent. Keep the Argo CD UI open next to the terminal, and run `kubectl -n agent get pods -w` in a second Cloud Shell tab (the **+** button) to watch the Pods.

**a. Scale it behind Git's back.**

```bash
kubectl -n agent scale deployment gemini-agent --replicas=0
kubectl -n agent get deployment gemini-agent
```

Within seconds it's back to 3. Git says 3, so Argo CD's **selfHeal** sets it back.

**b. Edit it by hand.** Point it at a model that doesn't exist:

```bash
kubectl -n agent set env deployment/gemini-agent GEMINI_MODEL=not-a-real-model
kubectl -n agent get deployment gemini-agent \
  -o jsonpath='{.spec.template.spec.containers[0].env[0].value}{"\n"}'
```

It prints `gemini-3.8-flash` again: Argo CD reverted the change (2 seconds in rehearsal). `kubectl -n agent edit deployment gemini-agent` works too; any change to a field that Git sets gets reverted.

**c. Delete it.**

```bash
kubectl -n agent delete deployment gemini-agent
kubectl -n agent get pods -w
```

The Deployment comes back on its own, with new Pods and new names. In the Argo CD UI, the app's **Events** show the automatic syncs.

**d. Ask the agent who it is now.** Refresh the chat UI and ask *Which Pod are you running in?* It answers with a new Pod name, and it has forgotten your earlier chat. The **agent** survived; its **memory** didn't, because sessions live in memory. Making state survive too means storing sessions outside the Pod, for example in a database.

> **What healed what?** If you delete a *Pod*, Kubernetes' own ReplicaSet replaces it, with no Argo CD involved. When you change or delete the *Deployment* itself, only Argo CD can put it back, because only Argo CD knows what Git says.

The `port-forward.sh` tunnels reconnect by themselves after Pods are replaced. If the chat UI shows an error, reload the page.

### Step 5 · Clean up (26–30 min)

```bash
./cleanup.sh
```

Answer `y`. Deleting the cluster takes 3–6 minutes, and it keeps going on Google's side even if you close Cloud Shell.

```text
Deleted:
  ✓ GKE cluster devfest-agent (us-central1)
  ✓ IAM grant roles/aiplatform.user → ns/agent/sa/gemini-agent
  ✓ local kubeconfig entry and setup files

All clean. Nothing from this codelab is costing you money.
```

Your fork costs nothing to keep. If you made a project just for today, you can also shut it down at <https://console.cloud.google.com/iam-admin/settings>.

---

## Fell behind? Catch up

**Jump to the end of Step 2 in one command.** Make sure setup is done (`./setup.sh --status`) and that you've forked the repo, then run:

```bash
./scripts/catch-up.sh https://github.com/YOUR_GITHUB_USER/agent-that-wouldnt-die.git
```

It connects kubectl, creates the Argo CD Application for your fork, waits until it's Synced and Healthy, and opens both UIs.

**Checkpoint branches.** These exist if you unticked "Copy the main branch only" when forking:

| Branch | State of the repo |
|---|---|
| `step-1` | end of Connect: same as `main` (Step 1 changes nothing in Git) |
| `step-2` | end of Deploy: same as `main` (the Application is created with your URL, not committed) |
| `step-3` | end of Ship: `replicas: 3` in `k8s/deployment.yaml` |
| `step-4` | end of Break it: same as `step-3` (breaking happens in the cluster, not in Git) |

To skip editing in Step 3, point Argo CD at the `step-3` branch. That's GitOps too: you change *what Git revision* the cluster follows.

```bash
kubectl -n argocd patch application gemini-agent --type merge \
  -p '{"spec":{"source":{"targetRevision":"step-3"}}}'
```

---

## Troubleshooting

| Symptom | Fix |
|---|---|
| `No Google Cloud project is selected` | `gcloud config set project YOUR_PROJECT_ID`, then `./setup.sh` |
| `Billing isn't enabled` | Link a billing account at the link printed, then re-run `./setup.sh` |
| `A Google Cloud API is still switching on` | Normal on new projects. Wait a minute and re-run `./setup.sh` |
| `out of quota in us-central1` | Use another low-cost region: `REGION=us-east1 ./setup.sh`. Use the same `REGION=` for every later command, including `./cleanup.sh` |
| `./setup.sh --status` says `FAILED` | Read the end of `~/agent-that-wouldnt-die-setup.log`, then run `./setup.sh` again |
| Cloud Shell disconnected or restarted | Open it again, `cd agent-that-wouldnt-die`, run `./setup.sh` (it resumes) |
| kubectl: `connection refused` or wrong cluster | `gcloud container clusters get-credentials devfest-agent --region us-central1` |
| Web Preview: "couldn't connect" | `./scripts/port-forward.sh status`; if a UI is down, run `./scripts/port-forward.sh` again |
| Argo CD app shows `ComparisonError` / `repository not found` | Check the fork URL and that the fork is **public**: `kubectl -n argocd get application gemini-agent -o jsonpath='{.status.conditions}'` |
| Agent Pods stay `Pending` for minutes | Autopilot is adding a node; give it 2–3 minutes. `kubectl -n agent describe pod <name>` shows the events |
| `ImagePullBackOff` | Your fork's `k8s/deployment.yaml` must keep the speaker's image line. Use **Sync fork** on GitHub to update it |
| Agent replies `403 PERMISSION_DENIED` | The Gemini grant can take a minute to apply. Re-run `./setup.sh` (it re-checks the grant), wait a minute, then `kubectl -n agent delete pod -l app=gemini-agent` |
| Agent replies `429 RESOURCE_EXHAUSTED` | A lot of people are calling Gemini at once. Wait a few seconds and ask again |
| Argo CD login fails | Re-run the password command and paste it carefully; the username is `admin` |

---

## Cost notes

Autopilot bills the CPU and memory that Pods **request**. That's why every container in this repo sets small, explicit requests: without them, Autopilot gives each container 0.5 vCPU and 2 GiB. Prices below are Cloud Billing list prices for **us-central1** (December 2026).

| What | Requests | Per hour |
|---|---|---|
| Argo CD (controller, repo-server, server, redis) | 250m CPU, 576 MiB | US$0.014 |
| The agent, 1 replica | 200m CPU, 512 MiB | US$0.011 |
| The agent, 3 replicas (after Step 3) | 600m CPU, 1.5 GiB | US$0.034 |
| Autopilot cluster management fee | n/a | US$0.10 (the GKE free tier gives each billing account US$74.40 of cluster-fee credit per month, enough for one cluster all month or several short-lived ones) |
| Gemini 3.8 Flash | n/a | ~US$0.002–0.005 per chat message (US$1.50 per million input tokens, US$7.50 per million output) |

Unit prices: US$0.0445 per vCPU-hour and US$0.004922 per GiB-hour.

**For a 2-hour session:**
- Pods: under US$0.10.
- Gemini: a few cents.
- Cluster fee: US$0.20, or US$0 if your billing account's free-tier credit isn't already used up by other clusters.
- **Total: about US$0.15–0.40.**

**Forgetting `./cleanup.sh` costs about US$3.50 a day**, so please run it.

Also kept small and free:
- **No load balancer or public IP**: you reach both UIs through `kubectl port-forward` and Cloud Shell Web Preview.
- **No image build on your side**: the image is pulled from a public registry in the same region as your cluster.
- Dex, notifications and the ApplicationSet controller are switched off.

---

## How it works

- **No keys anywhere.** GKE Autopilot clusters have Workload Identity Federation for GKE turned on. `setup.sh` grants `roles/aiplatform.user` directly to the Kubernetes ServiceAccount's IAM principal:

  ```
  principal://iam.googleapis.com/projects/PROJECT_NUMBER/locations/global/workloadIdentityPools/PROJECT_ID.svc.id.goog/subject/ns/agent/sa/gemini-agent
  ```

  Any Pod running as `gemini-agent` in namespace `agent` gets short-lived Google credentials from the GKE metadata server. There's no Google service account, no annotation and no JSON key.
- **No project ID in Git.** The Gen AI SDK reads your project from the metadata server, so the same manifests work in everyone's project. Your fork only ever differs in `replicas`.
- **Gemini via the global endpoint.** Gemini 3.8 Flash is served from Google Cloud's `global` endpoint (`GOOGLE_CLOUD_LOCATION=global` in the Deployment), while the cluster runs in a single low-cost region.
- **The agent** ([agent/](agent/)) is a single ADK `Agent` with one tool, `get_gke_tip`, served with ADK's web UI by `get_fast_api_app(web=True)` on port 8080. It runs as a non-root user with a read-only filesystem.

## What's in this repo

```
setup.sh / cleanup.sh       create / delete everything (safe to re-run)
k8s/                        what Argo CD deploys: Deployment, Service (ClusterIP), ServiceAccount
argocd/application.yaml     the Argo CD Application (Step 2)
argocd/argocd-values.yaml   slim Argo CD Helm values for Autopilot
agent/                      the ADK agent and its Dockerfile
scripts/port-forward.sh     self-reconnecting tunnels to both UIs
scripts/catch-up.sh         jump to the end of Step 2
scripts/build-and-push.sh   (speaker) build and publish the public image
scripts/budget-alert.sh     (speaker) US$10 budget with 50/90/100% alerts
SPEAKER.md                  demo script and event checklist
```

Versions: GKE Autopilot (Regular channel), Argo CD Helm chart 10.20.6 (Argo CD v3.6.4), google-adk 2.16.0, Python 3.13, Gemini model `gemini-3.8-flash`.

## License

[Apache 2.0](LICENSE)
