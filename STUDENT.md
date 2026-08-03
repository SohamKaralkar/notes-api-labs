# notes-api — student labs

Everything you need to run the course practicals yourself. The app is delivered as a
**public, pre-built, multi-arch image** ([`ghcr.io/sohamkaralkar/notes-api`](https://github.com/sohamkaralkar?tab=packages)) —
you never build it. Intel and Apple-Silicon machines both pull a native image automatically.

You need: **docker**, **kind**, **kubectl** installed, on a machine with a normal SSD/NVMe disk.

---

## Setup (once)

```bash
bash cluster/create-cluster.sh
```

This deletes any old kind clusters, creates the course cluster, and installs the **ingress
controller** + **metrics-server** for you — a ready-to-use cluster in one command (~1–2 min). A real
cluster arrives with its ingress controller already installed; you don't install one per app.

> If kind fails with "kubelet is not healthy", raise the inotify limits once:
> `sudo sysctl -w fs.inotify.max_user_instances=512 fs.inotify.max_user_watches=524288`

## If your cluster misbehaves — run the doctor

One script diagnoses (and optionally repairs) the whole rig — Docker, the cluster and
its node, kube-proxy/CoreDNS, the ingress controller, metrics-server, and host port 8080.
It only ever touches the local `kind-local-cluster`, so it's always safe to run:

```bash
bash cluster/doctor.sh            # read-only diagnosis (safe — start here)
bash cluster/doctor.sh --fix      # apply safe repairs, asking before each
bash cluster/doctor.sh --rebuild  # delete & recreate the cluster — the reliable reset
```

90% of "it worked yesterday, now it's broken" is fixed by `--fix`; the rest by `--rebuild`.

## Lectures, in order

Folders are named by **topic**, not number — so follow this order. The app grows one step per
lecture, each building on the last:

1. **ingress/** — Ingress
2. **configmaps-secrets/** — ConfigMaps & Secrets
3. **storage/** — Storage (PersistentVolumes & PVCs)
4. **probes/** — Probes
5. **rolling-updates/** — Rolling updates
6. **resources/** — Resources & limits
7. **autoscaling/** — Autoscaling (HPA)
8. **helm/** — Helm (packaging)
9. **argocd/** — GitOps with Argo CD

## Each lecture

Open that lecture's **`WALKTHROUGH.md`** and follow it top to bottom — every step has the command to
run, the exact output you should see, and a plain-English "what just happened". That's how you learn
it by doing. The short version of the loop:

```bash
kubectl config set-context --current --namespace=notes-api   # once; keeps commands clean
kubectl create namespace notes-api 2>/dev/null || true

cd ingress && kubectl apply -f manifests/                    # the first lecture's folder (see the order above)
curl -H 'Host: notes.localhost' http://localhost:8080/       # reach the app, no port-forward
```

Reset between lectures: `kubectl delete ns notes-api` (then recreate it).

**Prefer to watch it run first?** From the repo root, `bash demo.sh <topic>` plays that lecture
beat-by-beat — pass the lecture's **folder name** (e.g. `bash demo.sh ingress`, `bash demo.sh storage`),
**not** a number. It shows each command, waits for you to press ENTER, then
runs it and prints the output with a one-line explanation. It refuses to run against anything but your
local `kind-local-cluster`, so it can never touch another cluster. Use it when you're stuck or want the
guided version — but do the `WALKTHROUGH.md` by hand too; typing it yourself is what builds the muscle.


## One lab is different: `argocd/` needs TWO repos of your own

Every other lab applies files straight from this repo. **Argo CD deploys *from* Git**, so it needs
repos **you can push to**. Before that lab you create two, each from a template (one click):

| Repo | Holds | Template |
| ---- | ----- | -------- |
| `notes-application` | the app + the CI pipeline — **what to build** | [use this template](https://github.com/SohamKaralkar/notes-application) |
| `notes-gitops` | the manifests Argo CD applies — **what to run** | [use this template](https://github.com/SohamKaralkar/notes-gitops) |

Then one credential (a fine-grained token so CI can write to your gitops repo), and Argo CD on your
cluster. **Do this before class — it is about 15 minutes.**

```bash
open argocd/setup-steps.html      # the click-by-click runbook — start here
bash argocd/install-argocd.sh     # installs Argo CD on your local cluster
bash argocd/doctor.sh             # checks your setup and tells you exactly what to fix
```

Keep running `argocd/doctor.sh` until every line is green — then you are ready. Full steps are in
`argocd/WALKTHROUGH.md`; `argocd/argocd-explained.html` explains what Argo CD actually does.

## The app versions (one per lecture — the app grows)

| Folder | Image tag | What it adds |
| ------ | --------- | ------------ |
| **ingress/** | ghcr.io/sohamkaralkar/notes-api:0.1.0 | the base app behind an Ingress |
| **configmaps-secrets/** | ghcr.io/sohamkaralkar/notes-api:0.2.0 | reads config from a ConfigMap + Secret |
| **storage/** | ghcr.io/sohamkaralkar/notes-api:0.3.0 | persists notes to a volume |
| **probes/** | ghcr.io/sohamkaralkar/notes-api:0.4.0 | health endpoints (/healthz, /ready) |
| **rolling-updates/** | ghcr.io/sohamkaralkar/notes-api:0.5.0 → 0.6.0 | the rolling-update target |
| **resources/** | ghcr.io/sohamkaralkar/notes-api:0.6.0 | /work (CPU) + /mem (memory) for limits |
| **autoscaling/** | ghcr.io/sohamkaralkar/notes-api:0.6.0 | same app, driven by an autoscaler |
| **helm/** | ghcr.io/sohamkaralkar/notes-api:0.6.0 | packaged as a Helm chart |
| **argocd/** | ghcr.io/sohamkaralkar/notes-api:0.6.0 | deployed from Git by Argo CD |


## The four debugging commands (the actual interview skill)

```bash
kubectl get pods                    # READY, STATUS, RESTARTS — the first look
kubectl describe pod <name>         # Events at the bottom = what actually happened
kubectl logs <name>                 # what the app itself said
kubectl get events --sort-by=.lastTimestamp   # cluster-level timeline
```
