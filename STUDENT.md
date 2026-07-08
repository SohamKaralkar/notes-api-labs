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

## Each lecture

Open that lecture's **`WALKTHROUGH.md`** and follow it top to bottom — every step has the command to
run, the exact output you should see, and a plain-English "what just happened". That's how you learn
it by doing. The short version of the loop:

```bash
kubectl config set-context --current --namespace=notes-api   # once; keeps commands clean
kubectl create namespace notes-api 2>/dev/null || true

cd L08 && kubectl apply -f manifests/
curl -H 'Host: notes.localhost' http://localhost:8080/       # reach the app, no port-forward
```

Reset between lectures: `kubectl delete ns notes-api` (then recreate it).

## The app versions (one per lecture — the app grows)

| Lecture | Image tag | What it adds |
| ------- | --------- | ------------ |
| L08 | `ghcr.io/sohamkaralkar/notes-api:0.1.0` | the base app behind an Ingress |
| L09 | `ghcr.io/sohamkaralkar/notes-api:0.2.0` | reads config from a ConfigMap + Secret |
| L10 | `ghcr.io/sohamkaralkar/notes-api:0.3.0` | persists notes to a volume |
| L11 | `ghcr.io/sohamkaralkar/notes-api:0.4.0` | health endpoints (`/healthz`, `/ready`) |
| L12 | `ghcr.io/sohamkaralkar/notes-api:0.5.0` → `:0.6.0` | rolling update target |
| L13–L14 | `ghcr.io/sohamkaralkar/notes-api:0.6.0` | `/work` (CPU) + `/mem` (memory) for limits & autoscaling |

## The four debugging commands (the actual interview skill)

```bash
kubectl get pods                    # READY, STATUS, RESTARTS — the first look
kubectl describe pod <name>         # Events at the bottom = what actually happened
kubectl logs <name>                 # what the app itself said
kubectl get events --sort-by=.lastTimestamp   # cluster-level timeline
```
