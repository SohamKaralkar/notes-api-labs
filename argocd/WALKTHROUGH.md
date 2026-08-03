# Argo CD: make your cluster deploy itself from Git

Every lab so far ended with **you** running `kubectl apply`. Today you hand that job to a robot that
lives in your cluster and watches **your own** Git repo. By the end you'll change one line of Python,
push it, and watch it reach your cluster with no `kubectl` at all.

**You need:** your kind cluster up (`bash cluster/create-cluster.sh`), `git`, and a **GitHub account**.

> **Part A is SETUP — do it BEFORE class.** It's ~15 minutes of clicking, once. Part B is the actual
> lab. If Part A isn't green, Part B won't work, so don't leave it to the last minute.

---

# PART A — Setup (do this once, before class)

You are going to end up with **two repos of your own**:

| Repo | Holds | Changes |
|---|---|---|
| `notes-application` | **what to build** — the app, Dockerfile, CI pipeline | every time you code |
| `notes-gitops` | **what to run** — the manifests Argo CD applies | every deploy |

## A1. Create your two repos

Open each template and click **Use this template → Create a new repository**:

1. https://github.com/SohamKaralkar/notes-application → name it exactly **`notes-application`**
2. https://github.com/SohamKaralkar/notes-gitops → name it exactly **`notes-gitops`**

Keep both **Public**, and **keep those exact names** — the pipeline finds your gitops repo by name.

> **Use this template, not Fork.** Template repos get Actions **enabled**; forks have Actions
> **disabled** until you click through a warning banner.

## A2. Let your CI write to your GitOps repo (the one manual credential)

Your pipeline has to push a commit into a **different** repo. The token GitHub Actions gives you for
free (`GITHUB_TOKEN`) only works on the repo it's running in — so you must create one credential.

1. GitHub → **Settings → Developer settings → Personal access tokens → Fine-grained tokens → Generate new token**
2. **Repository access:** *Only select repositories* → choose **`notes-gitops`** (that one only)
3. **Permissions → Repository permissions → Contents → `Read and write`**

   > ⚠️ **Pick `Contents`, not `Administration`.** It's the most common mistake here.
   > `Administration` covers repo *deletion*, settings and collaborators — far too much power —
   > and it still **cannot write files**, so CI fails anyway. `Contents` is the one that means
   > "read and write the files in this repo".
   >
   > GitHub auto-adds **Metadata: Read-only (Required)** — that's normal, leave it. Your final list
   > should be exactly: **Contents = Read and write**, **Metadata = Read-only**.
4. **Generate token**, then **copy it** — GitHub shows it once
5. Go to your **`notes-application`** repo → **Settings → Secrets and variables → Actions → New repository secret**
   - Name: **`GITOPS_TOKEN`**
   - Secret: paste the token

> Scope it to `notes-gitops` only. A token that can write everything you own turns one leak into a
> very bad day.

## A3. Point your GitOps repo at your own account

In **your** `notes-gitops` repo, edit `argocd/application.yaml` and set `repoURL` to your repo:

```yaml
    repoURL: https://github.com/YOUR-GITHUB-USERNAME/notes-gitops.git
```

Leave `apps/notes-api/deployment.yaml` alone for now — it starts on the course's public image so your
very first sync works before you've built anything. Your CI takes over that line later.

## A4. Install Argo CD on your cluster

From your **labs repo** folder:

```bash
bash argocd/install-argocd.sh
```
```
==> installing Argo CD v3.4.5 into namespace 'argocd' ...
✅ Argo CD is ready.
   UI:       http://argocd.localhost:8080
   username: admin
   password: k8sX9...
```

It pulls several images the first time — give it 1–3 minutes. It only ever touches your local
`kind-local-cluster`.

Open **http://argocd.localhost:8080**, log in as `admin`. Lost the password?

```bash
kubectl -n argocd get secret argocd-initial-admin-secret \
  -o jsonpath='{.data.password}' | base64 -d; echo
```

**What just happened:** that password lives in a **Secret**, base64-encoded. Remember the ConfigMaps &
Secrets lab — **base64 is encoding, not encryption.** Here's that lesson in the wild.

## A5. Check your setup is green

```bash
kubectl -n argocd get pods          # all Running
git clone https://github.com/YOUR-GITHUB-USERNAME/notes-gitops.git ~/notes-gitops
git clone https://github.com/YOUR-GITHUB-USERNAME/notes-application.git ~/notes-application
```

You're ready when: both repos exist under **your** account, `GITOPS_TOKEN` is set in
`notes-application`, `repoURL` points at **your** `notes-gitops`, and Argo CD's UI loads.

---

# PART B — The lab

## B1. Subscribe Argo CD to your GitOps repo

```bash
kubectl apply -f ~/notes-gitops/argocd/application.yaml
kubectl -n argocd get application notes-api
```
```
NAME        SYNC STATUS   HEALTH STATUS
notes-api   OutOfSync     Missing
```

**What just happened:** you created an **Application** — Argo CD's subscription form. It says: *keep
the `apps/notes-api` folder of my repo, branch `main`, running in the `notes-api` namespace.*

`OutOfSync` is **not** an error. Argo CD read Git, compared it with your cluster, found nothing
running, and **changed nothing**. It's reporting the difference and waiting for permission.

## B2. Sync it once, by hand

Click **SYNC** in the UI (best — you *see* it), or:

```bash
kubectl -n argocd patch application notes-api --type merge \
  -p '{"operation":{"sync":{"revision":"main"}}}'
sleep 15
kubectl -n notes-api get pods,svc,ingress
curl -H 'Host: notes.localhost' http://localhost:8080/
```

**What just happened:** **sync = apply the difference between Git and the cluster.** You never ran
`kubectl apply` — a folder in Git became a running app.

Two different words in the UI: **Synced** = the cluster matches Git. **Healthy** = the objects actually
work. A broken image would be *Synced but Unhealthy* — they answer different questions.

## B3. Turn on automation

```bash
kubectl -n argocd patch application notes-api --type merge \
  -p '{"spec":{"syncPolicy":{"automated":{"prune":true,"selfHeal":true}}}}'
```

**`automated`** — when Git changes, sync it, no button. **`selfHeal`** — if the *cluster* drifts from
Git, put it back. From here Git is not a suggestion, it's enforced.

## B4. THE LOOP — change your app, watch it reach the cluster

This is the whole point. Edit the greeting in your app:

```bash
cd ~/notes-application
# in app/app.py find the line that returns the greeting and change the text
git commit -am "change the greeting"
git push
```

Now watch the pipeline (or open the **Actions** tab in your repo):

```bash
gh run watch          # build → smoke-test → push image → write the tag into notes-gitops
```

Watch the deploy land in the **other** repo:

```bash
git -C ~/notes-gitops pull
git -C ~/notes-gitops log --oneline -3        # "deploy notes-application:9f2c1a…"  ← written by CI
grep image: ~/notes-gitops/apps/notes-api/deployment.yaml   # now YOUR image
```

Then let Argo CD pick it up (it polls every ~3 min; nudge it so you don't wait):

```bash
kubectl -n argocd annotate application notes-api argocd.argoproj.io/refresh=hard --overwrite
sleep 20
curl -H 'Host: notes.localhost' http://localhost:8080/      # your new greeting, live
```

**What just happened — the complete loop:**
```
you pushed code → CI built + tested + published ghcr.io/you/notes-application:<sha>
                → CI committed that tag into notes-gitops
                → Argo CD saw the commit and synced your cluster
```
You changed one line of Python and it reached a running cluster **without touching `kubectl`**.

> ⚠️ **If the new Pod is stuck on `ImagePullBackOff`:** your GHCR package is private. A package
> published from a **public** repo is normally public too, so this often doesn't happen — but if it
> does: GitHub profile → **Packages → notes-application → Package settings → Change visibility →
> Public**. Your kind cluster pulls anonymously, so it can't read a private image.

## B5. THE BREAK — change the cluster by hand

It's 2am, the site feels slow, and you do what you've done all course. Run both on **one line** —
self-heal is fast (~2 seconds), so typing them separately means you'll miss it:

```bash
kubectl -n notes-api scale deploy notes-api --replicas=7 && kubectl -n notes-api get deploy notes-api
```
```
notes-api   1/7   7   1      # it looks like it worked
```

Now just read it again:

```bash
kubectl -n notes-api get deploy notes-api
```
```
notes-api   1/1   1   1      # back to 1 — who did that?
```

**What just happened:** Argo CD saw the cluster say **7** and Git say **1**. That disagreement is
**drift**, and **self-heal** corrected it. Nobody undid it by hand.

It cuts both ways:
- **Protection:** nobody can quietly change production and leave no trace.
- **Trap:** if that had been a real emergency fix, **your fix would vanish silently.**

> **To change the cluster, change Git.**

You've felt this before: in the autoscaling lab `kubectl scale` didn't stick because the **HPA** owned
that number. Same instinct, bigger scope — now a controller owns *everything in the folder*.

## B6. Rollback is `git revert`

```bash
cd ~/notes-gitops
git revert --no-edit HEAD        # undo the deploy commit CI made
git push
kubectl -n argocd annotate application notes-api argocd.argoproj.io/refresh=hard --overwrite
sleep 20
curl -H 'Host: notes.localhost' http://localhost:8080/     # the previous version is back
```

**What just happened:** undoing a deploy is undoing a commit. **The audit log and the undo button are
the same thing** — and the rollback is recorded too.

## B7. What Argo CD does NOT do (say this in an interview)

> **Argo CD does not build images, and it does not invent new tags. It only makes the cluster match Git.**

Something has to **write the new tag into Git** — that's your CI, and it's the join between CI and CD.
And notice Argo CD **pulls** from inside the cluster: your CI never receives cluster credentials.
You're not handing every build robot a key to production.

---

## Clean up

```bash
kubectl -n argocd delete application notes-api
kubectl delete ns notes-api
```
Leave Argo CD installed — it costs little and you'll want it again.

## Troubleshooting

| Symptom | Cause / fix |
|---|---|
| CI fails at "Push both tags" with `denied: permission_denied: write_package` | GHCR ties a package to the repo that first published it. If you published `notes-api` in the CI lab, this repo can't push to that name — it publishes `notes-application` instead, so make sure `IMAGE_NAME` wasn't changed back |
| CI fails at "Check out the GitOps repo" | `GITOPS_TOKEN` missing/expired, or not scoped to `notes-gitops` with Contents: write |
| CI green but nothing deploys | Argo CD hasn't polled yet → `kubectl -n argocd annotate application notes-api argocd.argoproj.io/refresh=hard --overwrite` |
| `ImagePullBackOff` | your GHCR package is private → Packages → notes-api → change visibility to Public |
| App stuck `OutOfSync` / "repository not found" | `repoURL` in `application.yaml` still says `YOUR-GITHUB-USERNAME`, or the repo is private |
| `kubectl` changes keep disappearing | working as designed — that's `selfHeal`. Change Git instead |
| `argocd.localhost` won't load | `kubectl -n argocd get pods`; re-run `bash argocd/install-argocd.sh` (it's idempotent) |

## What you can now say cold

- **GitOps** = desired state in Git + an in-cluster agent continuously reconciling the cluster to it.
- **Deploy = `git push`. Rollback = `git revert`.** Git history is the audit trail.
- **Drift + self-heal:** a manual `kubectl` change is reverted — to change the cluster, change Git.
- **Synced ≠ Healthy** — "matches Git" vs "actually works".
- **Two repos:** app = what to build, gitops = what to run (and its log is your deploy history).
- **The boundary:** Argo CD never builds images or picks tags; CI writes the tag into Git.
- **Pull-based** delivery means CI holds no cluster credentials.

*Next: **observability** — you just removed the human from deploys, so nobody is watching when the
robot ships at 3am. `Running` is not the same as healthy. Time to add gauges and an alarm.*
