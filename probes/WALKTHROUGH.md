# The three probes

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
`Running` is a **kernel** fact wearing an **application** fact's clothes.

So the cluster stops guessing and **asks the app, on a schedule**: *"Are you ready? Are you alive?"*
That repeated question is a **probe**. There are **three** of them, and the only thing that tells
them apart is **what the cluster DOES when the answer is "no":**

- **Readiness** — *"can I serve right now?"* → fails → Pod pulled **out of traffic**, **no restart**. (gentle)
- **Liveness** — *"am I wedged?"* → fails → container **killed & reborn**, `RESTARTS` ticks. (violent)
- **Startup** — *"have I finished booting?"* → while it runs, the other two are **paused**.

The whole lesson is the **contrast**: same app, two failures, opposite outcomes. Let's watch it.

---

## Step 1 — put the app on the cluster (v0.4.0, with health endpoints)

Everything in this lecture lives in the `notes-api` namespace — set it once so you never type `-n`:

```bash
kubectl create namespace notes-api 2>/dev/null || true
kubectl config set-context --current --namespace=notes-api

kubectl apply -f manifests/00-config.yaml -f manifests/05-pvc.yaml
kubectl apply -f manifests/10-notes-api.yaml -f manifests/20-ingress.yaml
kubectl rollout status deploy/notes-api --timeout=120s
```

**You should see:**
```
deployment "notes-api" successfully rolled out
```
Confirm it's up and genuinely serving through the front door — this is the **healthy baseline** we're
about to break two different ways:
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
*(If the curl 404s for a second or two, run it again — the ingress controller takes a moment to load
the rule.)*

**What just happened:** this is v0.4.0. It has three new endpoints the probes talk to — `/healthz`
(liveness + startup), `/ready` (readiness), and `/admin/break` (the trip-wire we'll use later). The
Pod is `1/1 Running` with `RESTARTS 0`, and it really is serving. But `Running` means only *"a process
exists."* Ship a v2 that reads a 200 MB cache for 30 seconds on boot and you get: process execs →
`Running` → the Service adds its IP → your first customer gets a `500`, for thirty seconds, while the
column still cheerfully says `Running`.

---

## Step 2 — the fix has a name: a probe

A restaurant host doesn't seat you the second the kitchen lights turn on. He calls back — *"ready to
take orders?"* — and seats you only when the kitchen says yes. That recurring question is a **probe**:
a periodic check the kubelet runs against your container, on a schedule you set, **whose answer
drives an action.** A probe turns *"a process is running"* into *"the app **says** it can serve."*

> **The kubelet can ask four ways:** `httpGet` (2xx/3xx = pass), `tcpSocket` (can I open a
> connection?), `exec` (does this command exit 0?), and `grpc`. We use `httpGet` everywhere here
> because `notes-api` speaks HTTP.

There isn't one probe — there are **three**, and they look nearly identical in YAML. The only thing
that separates them is what the cluster **does** when the answer is no:

- **Readiness** — *"can I serve NOW?"* Fail → your IP is pulled from the Service's endpoints. No
  traffic. The container is **never touched** — it keeps its memory, connections, PVC. *The gentle one.*
- **Liveness** — *"am I wedged?"* Fail enough times → the kubelet **kills** the container, a fresh one
  is born from the image, `RESTARTS` ticks. *The violent one.*
- **Startup** — *"have I finished booting?"* While it runs, the other two are **paused**. First
  success → it switches off forever. It shields a slow boot from being killed by liveness.

Look at the three blocks on your running Deployment:

```bash
kubectl get deploy notes-api -o yaml | grep -A4 -iE "startupProbe|readinessProbe|livenessProbe"
```
**You should see** three near-identical blocks (`kubectl get -o yaml` sorts keys alphabetically, and
`-A4` shows only the first four lines of each; `--` is grep's separator between matches):
```
        livenessProbe:
          failureThreshold: 3
          httpGet:
            path: /healthz
            port: 8080
--
        readinessProbe:
          failureThreshold: 2
          httpGet:
            path: /ready
            port: 8080
--
        startupProbe:
          failureThreshold: 24
          httpGet:
            path: /healthz
            port: 8080
```
*(The very first match may be one enormous line of JSON — that's the
`kubectl.kubernetes.io/last-applied-configuration` annotation `kubectl apply` writes, not a mistake.
Scroll past it.)*

**What just happened:** three probes, almost identical YAML. Liveness and startup point at
`/healthz` (cheap, local — never checks anything external). Readiness points at `/ready` (the real
"should I get traffic" check). **Same YAML shape, opposite consequences on failure. That difference
IS the whole topic.**

> **The memory hook — say it out loud, twice:**
> **Readiness gates traffic. Liveness gates life.**
>
> This is the single most-asked Kubernetes health question in interviews. Get it backwards and you
> either send traffic to a not-ready Pod, or restart-loop a healthy-but-busy one.

Words are cheap. Time to trigger both failures by hand.

---

## Step 3 — Demo A: readiness, the gentle one (pull traffic, DON'T restart)

`notes-api` is Ready only while the file `/data/ready` exists. Delete it and readiness starts failing
— a real, reversible failure you can toggle by hand. First, look at the Service's traffic list
**before** you break anything:

```bash
kubectl get endpoints notes-api
```
**You should see** the Pod's IP listed:
```
NAME        ENDPOINTS          AGE
notes-api   10.244.0.x:8080    5m
```

The Service is routing to that Pod right now. Watch it vanish when readiness flips (2 failures ×
3s ≈ 6 seconds):

```bash
kubectl exec "$(kubectl get pod -l app=notes-api -o "jsonpath={.items[0].metadata.name}")" -- rm -f /data/ready
sleep 6; kubectl get pod -l app=notes-api
```
**You should see:**
```
NAME                         READY   STATUS    RESTARTS   AGE
notes-api-xxxxxxxxxx-xxxxx   0/1     Running   0          5m
```

> `0/1` — but `STATUS` is still `Running` and `RESTARTS` is still **`0`**. The container was **never
> touched.** That zero is the entire personality of readiness.

Now look at the traffic list again:
```bash
kubectl get endpoints notes-api
```
**You should see** the Pod's IP is **gone**:
```
NAME        ENDPOINTS   AGE
notes-api   <none>      5m
```

**What just happened:** readiness failed, so the endpoints controller **removed the Pod's IP from the
Service's traffic list** — no traffic reaches it. Yet it keeps its memory, its connections, its PVC.
It just stopped being a place traffic goes. Put the file back and it rejoins in seconds:

```bash
kubectl exec "$(kubectl get pod -l app=notes-api -o "jsonpath={.items[0].metadata.name}")" -- touch /data/ready
sleep 5; kubectl get pod -l app=notes-api
kubectl get endpoints notes-api
```
**You should see** `1/1`, `RESTARTS` still `0`, and the Pod's IP back in `ENDPOINTS`.

A transient problem pulled traffic **cleanly** and reversed itself — nothing killed, nothing lost.

> In a real class you'd run `kubectl get endpoints notes-api -w` in a second terminal to watch this
> live. Here we just read it before and after, because a `-w` watch blocks until you `Ctrl-C` it.

---

## Step 4 — Demo B: liveness, the violent one (break /healthz, watch it restart)

Same app. Different failure. `POST /admin/break` (Secret-gated with the API key from the Config lab) deletes the
health file, so `/healthz` starts returning `500`.

```bash
curl -s -X POST -H "Host: notes.localhost" -H "X-API-Key: sk-DEMO-12345" http://localhost:8080/admin/break
```
**You should see:**
```
healthz will now fail until the container restarts
```

Liveness checks `/healthz` every 10s; after 3 misses (~30s) the kubelet kills the container.
Realistically that lands **30–60 seconds** out, depending where in the 10-second probe cycle your
break fell. Wait for the `RESTARTS` counter to tick:

```bash
for i in $(seq 1 30); do
  rc=$(kubectl get pod -l app=notes-api -o jsonpath='{.items[0].status.containerStatuses[0].restartCount}' 2>/dev/null)
  [ "${rc:-0}" -ge 1 ] && break
  sleep 3
done
kubectl get pod -l app=notes-api
```
**You should see** `RESTARTS` at `1`, and the Pod back at `1/1`:
```
NAME                         READY   STATUS    RESTARTS      AGE
notes-api-xxxxxxxxxx-xxxxx   1/1     Running   1 (20s ago)   7m
```

> In a real class you'd watch this live with `kubectl get pod -l app=notes-api -w` in a second
> terminal (`Ctrl-C` to stop). The loop above does the same job without blocking your only terminal.

**What just happened:** `RESTARTS` ticked `0 → 1` — liveness **restarted the container**. It is the
*same* Pod: same name, same IP, same node, same PVC. **Only the container inside was replaced. A
restart is not a delete.** And it's `1/1` again all by itself: the reborn container re-touched the
health file on boot, so `/healthz` went green on its own.

The reason is always written down — never a mystery:
```bash
kubectl describe pod -l app=notes-api | grep -A1 Liveness
curl -H 'Host: notes.localhost' http://localhost:8080/healthz
```
**You should see** the container's `Liveness:` probe spec line, and — from the Events section — a
`Warning Unhealthy ... Liveness probe failed: HTTP probe failed with statuscode: 500`. The curl
confirms it's serving health again:
```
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

## Step 6 — the foot-gun: liveness must NEVER check a dependency

This is the money point, and the one question that separates people who've *run* production from
people who've *read about* it.

The seductive idea: *"my liveness probe should be thorough — let it check the database too."* It
feels responsible. **It's a time bomb.**

Picture several replicas, one database, and liveness checking that database. The DB hiccups for 30
seconds — a routine failover. Now **every** replica fails liveness **at once**. **Every** replica is
killed **at once**. **Every** replica restarts into the same still-sick database. You just turned a
30-second partial blip into a **full outage** — and a restarting fleet is *harder* on a recovering
database, not easier. **A local restart cannot fix a remote dependency.**

> **Liveness checks only itself** — cheap, local, no dependencies. **Dependency checks go in
> readiness**, where the consequence is "stop sending me traffic until it's better," not "kill me."
> That's exactly why `notes-api` points liveness at `/healthz` (a local file) and **never** at
> `/ready`.

---

## What you learned (say this out loud — it's a real interview answer)

- A **probe** lets the *app* define "healthy", instead of the cluster assuming "process exists" = "can serve".
- **Readiness gates traffic:** on failure the Pod's IP leaves the Service's endpoints — **no restart, no state lost**. For transient trouble (cold cache, slow dependency).
- **Liveness gates life:** on failure the kubelet **restarts the container in place** — `RESTARTS` ticks, but the Pod, IP, node, and PVC survive. Only for unrecoverable states (deadlock, wedged loop).
- **Startup protects a slow boot:** while it runs, liveness is paused, so a slow starter isn't killed before it finishes booting. Once it passes, it disables itself and a tight liveness takes over.
- **Same YAML shape, opposite action on failure** — that's the one sentence to say cold.
- **Never point liveness at a database:** one DB blip would restart your whole fleet at once. Dependency checks go in *readiness*; liveness stays cheap and local.
- The reason a probe fired is always in **`kubectl describe pod` → Events** — you never have to guess.

**Clean up when you're done** (frees the namespace for the next lecture):
```bash
kubectl delete ns notes-api
```

---

*Next: **Rolling updates & rollbacks.** That `Ready` signal you just learned to control? The
Deployment reads it too — when you ship v0.5.0 with `kubectl set image`, it swaps Pods one batch at a
time and uses each new Pod's `Ready` condition to decide whether to keep going. So what happens when
the new image is broken and never goes Ready — does the rollout stop, or grind forward and take the
service down? Probes weren't a side-quest; they're the signal the whole deployment machinery runs on.*
