# L11 — The three probes

**Do this yourself.** Every step has the command to run, the output you should see, and a
plain-English "what just happened". If your output matches, you understood it. Take your time.

> **Before you start**, the cluster should already be up from `bash cluster/create-cluster.sh`
> (that one-time setup created the cluster *and* installed the ingress controller and the metrics
> server — you don't install anything per lecture). Quick check it's ready:
> ```bash
> kubectl get ingressclass nginx   # should show:  nginx   (installed by setup)
> ```
> If that errors, run `bash cluster/create-cluster.sh` first.

---

## The idea first (read this once)

You open a restaurant. It's 8 AM. Lights on. Chef arrived. Ovens warming.

Would you unlock the front door and let customers in? **No.** The food isn't cooked yet.

The restaurant is **running**. It is not **ready**. Those are two different questions.

Now look at your app. For ten lectures you've trusted one thing: `1/1 Running`. That green light
answers *"is a process alive?"* — it does **not** answer *"can this app actually serve a request?"*
An app can print `1/1 Running` while every request to it returns `500` (it's still loading a cache).

So the cluster stops guessing and **asks the app, on a schedule**: *"Are you ready? Are you alive?"*
That repeated question is a **probe**. There are **three** of them, and the only thing that tells
them apart is **what the cluster DOES when the answer is "no":**

- **Readiness** — *"can I serve right now?"* → fails → Pod pulled **out of traffic**, **no restart**. (gentle)
- **Liveness** — *"am I wedged?"* → fails → container **killed & reborn**, `RESTARTS` ticks. (violent)
- **Startup** — *"have I finished booting?"* → while it runs, the other two are **paused**.

The whole lesson is the **contrast**: same app, two failures, opposite outcomes. Let's watch it.

---

## Step 1 — put the app on the cluster (v0.4.0, with health endpoints)

```bash
kubectl create namespace notes-api 2>/dev/null || true
kubectl config set-context --current --namespace=notes-api   # so you don't type -n every time

kubectl apply -f manifests/00-config.yaml -f manifests/05-pvc.yaml
kubectl apply -f manifests/10-notes-api.yaml -f manifests/20-ingress.yaml
kubectl rollout status deploy/notes-api --timeout=120s
```

**You should see:**
```
deployment "notes-api" successfully rolled out
```
Confirm it's up and reachable through the front door:
```bash
kubectl get pod -l app=notes-api
curl -H 'Host: notes.localhost' http://localhost:8080/
```
**You should see:**
```
NAME                         READY   STATUS    RESTARTS   AGE
notes-api-xxxxxxxxxx-xxxxx   1/1     Running   0          20s

notes-api running — try GET /notes
```

**What just happened:** this is v0.4.0. It has three new endpoints the probes talk to — `/healthz`
(liveness + startup), `/ready` (readiness), and `/admin/break` (the trip-wire we'll use later). The
Pod is `1/1 Running` — but as you're about to see, that green light isn't the whole story.

---

## Step 2 — see the probe config (30 seconds, then move on)

```bash
kubectl get deploy notes-api -o yaml | grep -A4 -iE 'startupProbe|readinessProbe|livenessProbe'
```
**You should see** (three blocks, near-identical shape):
```
        livenessProbe:
          httpGet:
            path: /healthz
            port: 8080
        readinessProbe:
          httpGet:
            path: /ready
            port: 8080
        startupProbe:
          httpGet:
            path: /healthz
            port: 8080
```

**What just happened:** three probes, almost identical YAML. Liveness and startup point at
`/healthz` (cheap, local — never checks anything external). Readiness points at `/ready` (the real
"should I get traffic" check). What separates the three isn't the YAML — it's the **action on
failure**. Time to trigger those failures by hand.

---

## Step 3 — Readiness: the gentle one (pull traffic, DON'T restart)

Our app is Ready only while the file `/data/ready` exists. Delete it and readiness starts failing —
a real failure you can toggle by hand. First grab the Pod name and its restart count:

```bash
POD=$(kubectl get pod -l app=notes-api -o jsonpath='{.items[0].metadata.name}')

kubectl exec "$POD" -- rm -f /data/ready
sleep 6
kubectl get pod "$POD"
```
**You should see** (about 6 seconds after the `rm`):
```
NAME                         READY   STATUS    RESTARTS   AGE
notes-api-xxxxxxxxxx-xxxxx   0/1     Running   0          5m
```

Now look at the Service's traffic list:
```bash
kubectl get endpoints notes-api
```
**You should see** (the Pod's IP is **gone**):
```
NAME        ENDPOINTS   AGE
notes-api   <none>      5m
```

**What just happened:** readiness failed, so the endpoints controller **removed the Pod's IP from
the Service's traffic list** and traffic stops flowing to it. But look at the Pod: it says `0/1` yet
**`RESTARTS` is still `0`** and `STATUS` is still `Running`. The container was *never touched* — it
still holds its memory, its connections, its files. It just stopped being a place traffic goes.
That `0` is the entire personality of readiness. Put the file back and it rejoins in a few seconds:

```bash
kubectl exec "$POD" -- touch /data/ready
sleep 5
kubectl get pod "$POD"                # back to 1/1, RESTARTS still 0
kubectl get endpoints notes-api       # the IP is back
```
**You should see:**
```
NAME                         READY   STATUS    RESTARTS   AGE
notes-api-xxxxxxxxxx-xxxxx   1/1     Running   0          6m
```
A transient problem pulled traffic **cleanly** and reversed itself — no restart, nothing lost.

---

## Step 4 — Liveness: the violent one (break /healthz, WATCH it restart)

Same app. Different failure. This time we wedge the health check itself. `POST /admin/break` (locked
behind the API key from L09) deletes the health file, so `/healthz` starts returning `500`.

```bash
curl -s -X POST -H 'Host: notes.localhost' -H 'X-API-Key: sk-DEMO-12345' \
  http://localhost:8080/admin/break
```
**You should see:**
```
healthz will now fail until the container restarts
```

Now **watch** the Pod (leave this running ~30–40 seconds — the liveness clock is real):
```bash
kubectl get pod -l app=notes-api -w
```
**You should see** the `RESTARTS` column tick from `0` to `1`:
```
NAME                         READY   STATUS    RESTARTS      AGE
notes-api-xxxxxxxxxx-xxxxx   1/1     Running   0             7m
notes-api-xxxxxxxxxx-xxxxx   0/1     Running   1 (2s ago)    7m   ← liveness killed it
notes-api-xxxxxxxxxx-xxxxx   1/1     Running   1             7m   ← fresh container, healthy again
```
Press `Ctrl-C` to stop watching once you see `1/1 ... 1`.

**What just happened:** liveness checks `/healthz` every 10s; after 3 misses (~30s) the kubelet
**killed the container and started a brand-new one** from the image — that's why `RESTARTS` went
`0 → 1`. It is the *same* Pod — same name, same IP, same node, same disk. **A restart is not a
delete; only the container inside got replaced.** And it **healed itself**: the reborn container
re-runs its boot code, re-creates the health file, and `/healthz` goes green on its own.

Confirm the reason is written down, and that it's serving again:
```bash
kubectl describe pod -l app=notes-api | grep -A1 Liveness
curl -H 'Host: notes.localhost' http://localhost:8080/healthz
```
**You should see:**
```
  Warning  Unhealthy  ...  Liveness probe failed: HTTP probe failed with statuscode: 500
ok
```

---

## Step 5 — the contrast (this is the whole lesson)

Say this out loud. Same app. Two failures. **Opposite** outcomes:

| You did | Probe that fired | What happened | `RESTARTS` |
|---|---|---|---|
| `rm /data/ready` | **readiness** | Pod pulled out of traffic, container untouched | stayed **0** |
| `POST /admin/break` | **liveness** | container killed & reborn from the image | ticked to **1** |

That's why there isn't one probe. A slow database for 20 seconds should **not** restart your app
(your app is fine — pull traffic and wait → readiness). An infinite loop **must** restart it
(waiting never helps → liveness). Different problems need different actions.

And the third one, **startup**, is the shield: liveness can't tell *"still booting"* from
*"wedged"* — both just look like `/healthz` not answering. So on a slow-booting app, liveness would
kill it mid-boot, over and over, forever (`CrashLoopBackOff`). The startup probe stands in front of
liveness during boot, **pausing it** until boot provably finishes. (notes-api boots in ~1s, so its
startup probe is real config that simply never has to fire — but it's there for the day boot gets
slow.)

---

## What you learned (say this out loud — it's a real interview answer)

- A **probe** lets the *app* define "healthy", instead of the cluster assuming "process exists" = "can serve".
- **Readiness gates traffic:** on failure the Pod's IP leaves the Service's endpoints — **no restart, no state lost**. For transient trouble (cold cache, slow dependency).
- **Liveness gates restarts:** on failure the kubelet **restarts the container in place** — `RESTARTS` ticks, but the Pod, IP, node, and PVC survive. Only for unrecoverable states (deadlock, wedged loop).
- **Startup protects a slow boot:** while it runs, liveness is paused, so a slow starter isn't killed before it finishes booting. Once it passes, it disables itself and a tight liveness takes over.
- **Same YAML shape, opposite action on failure** — that's the one sentence to say cold.
- **Never point liveness at a database:** one DB blip would restart your whole fleet at once. Dependency checks go in *readiness*; liveness stays cheap and local.

**Clean up when you're done** (frees the namespace for the next lecture):
```bash
kubectl delete ns notes-api
```

---

*Next: **L12 — Rolling updates & rollbacks.** That `Ready` signal you just learned to control? The
Deployment reads it too — when you ship a new version, it uses each new Pod's `Ready` condition to
decide whether to keep rolling forward or stop. So what happens when the new image never goes Ready?*
