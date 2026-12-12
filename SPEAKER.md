# Speaker notes

For the speaker only. This covers:
- [Publishing the repo](#publish-the-repo-and-checkpoint-branches)
- [Pre-event checklist](#pre-event-checklist)
- [Full rehearsal on a fresh project](#full-rehearsal-on-a-fresh-project)
- [Spare clusters](#spare-clusters)
- [The live demo script](#live-demo-script)

Attendees follow [README.md](README.md).

---

## Publish the repo and checkpoint branches

Run this once, after `./scripts/build-and-push.sh` has pinned the image in `k8s/deployment.yaml` (see the checklist).

```bash
cd agent-that-wouldnt-die

# 1. Fill in your GitHub username everywhere (README clone and fork links).
GH=KaveeshaG
grep -rl --exclude=SPEAKER.md KaveeshaG . | xargs sed -i.bak "s/KaveeshaG/${GH}/g" && find . -name '*.bak' -delete

# 2. First commit on main.
git init -b main
git add .
git commit -m "Starter repo for The Agent That Wouldn't Die codelab"

# 3. Checkpoint branches (see the README's "Catch up" table for what each one means).
git branch step-1
git branch step-2
git switch -c step-3
sed -i.bak -E 's/^  replicas: 1 /  replicas: 3 /' k8s/deployment.yaml && rm k8s/deployment.yaml.bak
git commit -am "Checkpoint: end of Step 3 (Ship), 3 replicas"
git branch step-4
git switch main

# 4. A branch for YOUR live demo, so your demo commits never change attendees' main.
git branch live-demo

# 5. Push (create the empty public repo agent-that-wouldnt-die on GitHub first).
git remote add origin "https://github.com/${GH}/agent-that-wouldnt-die.git"
git push -u origin main step-1 step-2 step-3 step-4 live-demo
```

If you change `main` later, move the checkpoints with it:

```bash
git branch -f step-1 main && git branch -f step-2 main
git switch step-3 && git reset --hard main
sed -i.bak -E 's/^  replicas: 1 /  replicas: 3 /' k8s/deployment.yaml && rm k8s/deployment.yaml.bak
git commit -am "Checkpoint: end of Step 3 (Ship), 3 replicas"
git branch -f step-4 step-3 && git switch main
git push --force origin step-1 step-2 step-3 step-4
```

---

## Pre-event checklist

### One week before (by 12 December)

- [ ] **Build and publish the image** from your own machine (Docker Desktop running):
  ```bash
  gcloud config set project YOUR_SPEAKER_PROJECT
  ./scripts/build-and-push.sh
  ```
  - It creates the `devfest` repository in us-central1 and asks before making it public.
  - It pushes `gemini-agent:1.0.0` for linux/amd64 and rewrites `k8s/deployment.yaml` to the image's digest. Commit that change, then [publish the repo](#publish-the-repo-and-checkpoint-branches).
  - The repository is in **us-central1**, the same region as attendees' clusters, because pulls within a region are free. You pay egress for cross-region pulls from a public repository.
- [ ] **Budget alert** on the billing account you'll use for your demo and spare clusters:
  ```bash
  gcloud billing accounts list
  ./scripts/budget-alert.sh 0X0X0X-0X0X0X-0X0X0X
  ```
- [ ] **[Full rehearsal on a fresh project](#full-rehearsal-on-a-fresh-project)** as an attendee would do it, timed.
- [ ] **Check that the Gemini model still answers.** Models get retired; this was verified GA on 11 Dec 2026:
  ```bash
  curl -s -X POST -H "Authorization: Bearer $(gcloud auth print-access-token)" -H "Content-Type: application/json" \
    "https://aiplatform.googleapis.com/v1/projects/$(gcloud config get-value project)/locations/global/publishers/google/models/gemini-3.8-flash:generateContent" \
    -d '{"contents":[{"role":"user","parts":[{"text":"Say ok"}]}]}' | grep -o '"modelVersion": *"[^"]*"'
  ```
- [ ] **Don't bump versions** (chart 10.20.6, google-adk 2.16.0) after the rehearsal unless something is broken.

### The day before

- [ ] **Create your demo cluster and the spares** ([commands](#spare-clusters)).
- [ ] **Point your demo cluster at the `live-demo` branch** (not `main`):
  ```bash
  sed -e "s#<your-fork-url>#https://github.com/${GH}/agent-that-wouldnt-die.git#" \
      -e "s#targetRevision: main#targetRevision: live-demo#" argocd/application.yaml | kubectl apply -f -
  ```
- [ ] **In Cloud Shell, open both UIs through Web Preview** (`./scripts/port-forward.sh`, ports 8080 and 8081) and **chat with the agent**. This is the one path that couldn't be tested before the event (see the rehearsal notes).
- [ ] **Record a screen capture of the whole demo** as a fallback if the venue Wi-Fi dies.

### On the morning (19 December)

- [ ] **Check that everything is up:**
  ```bash
  for c in devfest-agent devfest-spare-1 devfest-spare-2 devfest-spare-3; do CLUSTER_NAME=$c ./setup.sh --status; done
  ```
- [ ] **Reset the demo:** set `replicas: 1` on the `live-demo` branch and wait for Argo CD to sync.
- [ ] **Warm up Autopilot** about 15 minutes before the talk: scale to 3 through Git and back to 1. Nodes added for the warm-up tend to stay for a while, so Pods schedule faster in the live demo.
- [ ] **Screen layout:**
  - Argo CD app tree (left)
  - `kubectl -n agent get pods -w` (top right)
  - A command prompt with big fonts (bottom right)
  - Argo CD password copied
- [ ] **Phone hotspot** ready as a backup connection.

### After the event

- [ ] **Delete your clusters:**
  ```bash
  for c in devfest-spare-1 devfest-spare-2 devfest-spare-3 devfest-agent; do CLUSTER_NAME=$c ./cleanup.sh --yes; done
  ```
  The shared Gemini IAM grant is removed with the last cluster.
- [ ] **Remove spare-cluster access** you granted to attendees (`gcloud projects remove-iam-policy-binding ...`).
- [ ] **Check billing** the next day: <https://console.cloud.google.com/billing>.

---

## Full rehearsal on a fresh project

This is the only test that covers everything end to end. It costs roughly US$0.30.

```bash
# On your machine or in Cloud Shell: a throwaway project with billing.
P=devfest-rehearsal-$RANDOM
gcloud projects create "$P"
gcloud billing projects link "$P" --billing-account=0X0X0X-0X0X0X-0X0X0X
```

Then, **in Cloud Shell**, exactly as an attendee:

```bash
gcloud config set project "$P"
git clone "https://github.com/${GH}/agent-that-wouldnt-die.git" && cd agent-that-wouldnt-die
time ./setup.sh --foreground          # note the total time
```

Follow README Steps 1–5. Use a second GitHub account for the fork if you have one; your own `live-demo` branch also works. Check these things, which the local rehearsal couldn't:

```bash
# 1. Autopilot accepted our small requests without bumping them (empty output = good).
#    Non-empty means the cluster raised them (e.g. no bursting support): costs go up a little.
kubectl get pods -A -o jsonpath='{range .items[*]}{.metadata.namespace}/{.metadata.name}{"\t"}{.metadata.annotations.autopilot\.gke\.io/resource-adjustment}{"\n"}{end}' | awk -F'\t' '$2!=""'

# 2. The agent reaches Gemini through Workload Identity (ask it something in the chat UI), and nothing failed:
kubectl -n agent logs deploy/gemini-agent | grep -iE 'error|denied|403' || echo "no errors"

# 3. The image pulled anonymously from the public registry:
kubectl -n agent get pods -o jsonpath='{.items[0].status.containerStatuses[0].imageID}{"\n"}'
```

Finish with `./cleanup.sh`, then `gcloud projects delete "$P"`.

**Rehearsal results so far** (11 Dec 2026, local kind cluster with Argo CD 10.20.6 and the real agent image; GKE adds node-provisioning time):

| What | Time |
|---|---|
| Helm install of Argo CD with the slim values | 38 s |
| Application created → Synced / Healthy | 2 s / 5 s |
| Git commit (replicas 1 → 3) → Argo CD synced | 17 s (30 s polling) |
| `kubectl scale --replicas=0` → restored | < 1 s (3 Pods ready after 2 s) |
| `kubectl set env GEMINI_MODEL=...` → reverted | 2 s |
| `kubectl delete deployment` → recreated | 8 s (third heal in a row, so backoff applies) |
| Agent tunnel back after its Pod was killed | 4 s |

The agent itself was tested against Gemini 3.8 Flash on the global endpoint. It called its tool, answered with its Pod name, and took 2–4 s per model call. The project was discovered automatically, not configured.

---

## Spare clusters

Spares cover attendees whose setup fails (billing, quota, a corporate account). Create them in **your** project the day before. Each costs about US$0.11 an hour, of which US$0.10 is the cluster fee. The GKE free tier gives each billing account US$74.40 of cluster-fee credit per month (Autopilot and zonal clusters), so a few clusters for a few hours are usually fully covered. You pay only for the Pods.

```bash
gcloud config set project YOUR_SPEAKER_PROJECT
for i in 1 2 3; do CLUSTER_NAME=devfest-spare-$i ./setup.sh; done    # three runs in parallel, in the background
for i in 1 2 3; do CLUSTER_NAME=devfest-spare-$i ./setup.sh --status; done
```

Each spare keeps its own state and log (`~/agent-that-wouldnt-die-setup-devfest-spare-N.log`), and the background installs can't step on each other's kubectl context.

**Hand a spare to an attendee:**

```bash
# You: give the attendee access to Kubernetes in your project.
gcloud projects add-iam-policy-binding YOUR_SPEAKER_PROJECT \
  --member=user:ATTENDEE_EMAIL --role=roles/container.developer
```

The attendee then works in their own Cloud Shell, skipping `./setup.sh` and `./cleanup.sh`:

```bash
gcloud container clusters get-credentials devfest-spare-1 --region us-central1 --project YOUR_SPEAKER_PROJECT
./scripts/port-forward.sh
```

They carry on with README Step 1 (password command) and Step 2.

Their agent calls Gemini through **your** project; that's fine for one session. After the event, remove the access and delete the spares (see the checklist).

---

## Live demo script

Run it on your own cluster, with your Application following the **`live-demo` branch**, so attendees' `main` stays at `replicas: 1`.

**Before you start:**
- Argo CD app tree open (left).
- Pods watch running (top right): `kubectl -n agent get pods -w`
- Command prompt (bottom right).
- GitHub open on `live-demo` → `k8s/deployment.yaml`.

### 1. Ship it: a commit is a deploy (≈2 min)

*"Nobody runs kubectl apply here. Git is the only way in."*

1. In GitHub's web editor on `live-demo`, change `replicas: 1` to `replicas: 3` and commit with the message *"Scale the agent to 3"*.
2. In Argo CD, click **Refresh** on the app. Don't wait for the 30-second poll on stage.
3. Point at the app tree: the ReplicaSet grows from 1 to 3 Pods, and the pods pane shows them going `Pending → Running`.
   - If they sit in `Pending`, narrate it: *"Autopilot is adding a node for us. That's the part of the cluster I don't manage."*
4. Show the commit SHA in Argo CD (**Last Sync**) matching GitHub.

### 2. Break it: scale to zero (≈1 min)

*"Now I'm the 2 a.m. engineer who 'just quickly' fixes production by hand."*

1. Say *"watch the right side"* **before** you press Enter, because it heals in about a second:
   ```bash
   kubectl -n agent scale deployment gemini-agent --replicas=0
   ```
2. The pods pane shows `Terminating`, then new Pods. Argo CD shows a brief **OutOfSync** and then a self-heal sync back to Synced.
3. Prove it: `kubectl -n agent get deployment gemini-agent` shows 3/3.

### 3. Break it harder: delete the Deployment (≈1 min)

1. Run:
   ```bash
   kubectl -n agent delete deployment gemini-agent
   ```
2. The Deployment, ReplicaSet and Pods disappear from the tree, then come back on their own.
   - Rehearsal: 8 s, because this is the third heal in a row and the backoff of 2 → 4 → 8 s applies (capped at 10 s).
3. *"Kubernetes heals Pods. Argo CD heals the things that heal Pods."*

### 4. Optional: edit it by hand (≈1 min)

1. Run:
   ```bash
   kubectl -n agent set env deployment/gemini-agent GEMINI_MODEL=not-a-real-model
   ```
2. Argo CD reverts it in about 2 seconds. *"Any field Git sets, Git wins."*

### 5. Close the loop (≈1 min)

1. Open the agent's chat (Web Preview 8080) and ask *"Which Pod are you running in?"* It answers with a new Pod name and has no memory of earlier chats.
2. *"The agent wouldn't die. Its memory did, because sessions live in the Pod. That's your homework: put state outside the Pod."*

### Reset after the demo

Set `replicas: 1` on `live-demo` again through GitHub, so you can run the demo again.

### If something goes wrong

| Problem | Move on with |
|---|---|
| Argo CD is slow to see the commit | Click **Refresh**, or **Sync** |
| Pods stuck `Pending` | Narrate the Autopilot scale-up; meanwhile show the `scale --replicas=0` heal on the Pods that are already running |
| Web Preview tunnel dropped | `./scripts/port-forward.sh` (it restarts both tunnels) |
| Venue network fails | Play the recording |
