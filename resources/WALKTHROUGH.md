# Requests & limits: reserve your seat, or get thrown off

**Do this yourself.** Every step has the command to run, the output you should see, and a
plain-English "what just happened". If your output matches, you understood it. Take your time.

> **Before you start**, run the one-time setup if you haven't: `bash cluster/create-cluster.sh`.
> It creates the cluster *and* installs the ingress controller *and* the metrics-server for you (so
> `kubectl top` works out of the box — you don't install a meter per app). Quick check both are ready:
> ```bash
> kubectl get ingressclass nginx   # should show:  nginx   (installed by setup)
> kubectl top nodes                # should show real CPU/MEMORY numbers, not <unknown>
> ```
> If either errors, run `bash cluster/create-cluster.sh` first.

---

## The idea first (read this once)

You have an app running on the cluster. The problem: **it can die at midnight and you did nothing wrong.**

Picture a packed long-distance train. That's a **node** — one machine. The point of Kubernetes is to
cram many apps onto one machine, like cramming many passengers onto one train. Your `notes-api` is on
that train, behaving perfectly. Then another team boards with a memory leak, fills the luggage racks,
and the train goes over its weight limit. Now someone gets thrown off — and the Linux kernel, not
Kubernetes, picks who. It might pick you.

Tell the train two things, kept by two different staff:

- A **request** = the seat you *reserve*. The **booking office** (the scheduler) sets it aside once,
  when your Pod is placed. Guaranteed to be there.
- A **limit** = the hard cap on your baggage. The **conductor** (the kernel) enforces it the whole
  ride. Blow past the memory limit and you're thrown off the train — **OOMKilled**.

**Requests reserve. Limits enforce.** Keep that one sentence in mind. Now let's build it.

---

## Step 1 — put the app on the cluster (now with a resources block)

Everything in this lecture lives in the `notes-api` namespace — set it once so you never type `-n`:

```bash
kubectl create namespace notes-api 2>/dev/null || true
kubectl config set-context --current --namespace=notes-api
```

Same app as the Rolling-updates lab, but the manifest now carries `requests: {cpu: 100m, memory: 128Mi}` and
`limits: {cpu: 500m, memory: 256Mi}`:

```bash
kubectl apply -f manifests/
kubectl rollout status deploy/notes-api --timeout=120s
```

**You should see** (after ~10–20 seconds):
```
deployment "notes-api" successfully rolled out
```

Confirm the front door is open before you start curling at it:
```bash
curl -H 'Host: notes.localhost' http://localhost:8080/
```
**You should see:**
```
notes-api running — try GET /notes
```
*(If you get a `404` for the first second or two, wait and run it again — the ingress controller
takes a moment to load the rule.)*

**What just happened:** the app is up and reachable, and it now declares what it needs. **Requests
are the seat the scheduler RESERVES. Limits are the cap the kernel ENFORCES.** Reserve vs enforce —
hold that sentence; the next four steps are just the two halves of it doing their jobs.

---

## Step 2 — read back the QoS class Kubernetes stamped on you

You never typed the word — Kubernetes **derives** a class from your numbers. Read what it stamped:

```bash
kubectl get pod -l app=notes-api -o jsonpath="{.items[0].status.qosClass}"
```
**You should see:**
```
Burstable
```
*(`jsonpath` prints no trailing newline, so your prompt lands on the same line — that's normal.)*

**What just happened:** because some request is set but **below** its limit, Kubernetes derived the
class `Burstable`. You never declared it — it read your numbers and decided. That one label decides
**who the kernel throws off first when the node is in trouble:**

```
  Guaranteed   requests == limits, for BOTH cpu and memory   (first class — last to die)
  Burstable    a request is set, but below its limit somewhere (standard — the middle)
  BestEffort   nothing set at all                             (stowaway — first to die)
```

`Burstable` is right for a stateless web app: it reserves a floor so the scheduler always seats it,
but can burst into idle capacity. A database you'd pin to `Guaranteed` (`requests == limits`) so it's
never the victim. **QoS is how you stop being the bystander the OOM killer reaches for.**

---

## Step 3 — `kubectl top`: what the Pod is actually USING right now

`requests` and `limits` are the numbers you **promised**. `kubectl top` is **live usage**, read
through metrics-server — the same source the autoscaler uses in the Autoscaling lab. You don't install a meter per
app; the cluster came with one.

```bash
kubectl top pod -l app=notes-api
```
**You should see** a small table with the Pod's live CPU and memory:
```
NAME                         CPU(cores)   MEMORY(bytes)
notes-api-xxxxxxxxxx-xxxxx   1m           30Mi
```

> For the first ~15 seconds after a Pod starts, `top` may say **"metrics not available yet."** That's
> the meter warming up, not a failure. Give it a moment and re-run.

**What just happened:** you can now see all three numbers that matter — what you **reserved**
(request), what you're **capped at** (limit), and what you're actually **using** (top). Everything
that follows is what happens when usage collides with the cap.

---

## Step 4 — CPU over the limit: same work, just slower

CPU is **compressible.** `GET /work?n=N` does a **fixed** amount of CPU work and reports
`elapsed_ms` — the work is nailed down, the only free variable is the clock. Get a baseline at the
deployed `500m` limit (this takes a moment):

```bash
curl -s --max-time 90 -H "Host: notes.localhost" "http://localhost:8080/work?n=2"
```
**You should see** a baseline — a few hundred ms, the exact number depends on your machine:
```
work n=2M elapsed_ms=...
```

Now strangle CPU to a tenth of a core — no code change, just tighten the cap:

```bash
kubectl set resources deployment/notes-api -c web --limits=cpu=100m
kubectl rollout status deploy/notes-api --timeout=120s
```
**You should see:**
```
deployment.apps/notes-api resource requirements updated
deployment "notes-api" successfully rolled out
```

Wait for the new Pod to be serving before you re-run the **same** work (otherwise your curl hits a
502 while the ingress endpoints catch up):
```bash
curl -H 'Host: notes.localhost' http://localhost:8080/
curl -s --max-time 90 -H "Host: notes.localhost" "http://localhost:8080/work?n=2"
```
**You should see** the greeting, then the same `work n=2M elapsed_ms=...` line — but the number is
**much larger, roughly 5× the baseline** (the tested green-check asserts at least 2.5×).

**What just happened:** CPU is *compressible* — the kernel just handed the process less CPU time, so
the **same** work took longer. **No error, no restart, no OOMKill — the Pod stayed `1/1 Running`.**
That is the sneaky bug: nothing turns red, your latency just quietly craters.

Put the limit back before the next step:
```bash
kubectl set resources deployment/notes-api -c web --limits=cpu=500m
kubectl rollout status deploy/notes-api --timeout=120s
```

---

## Step 5 — BREAK IT: memory over the limit (thrown off the train, exit 137)

Now the **incompressible** one. `GET /mem?mb=M` allocates `M` mebibytes of **real** memory and holds
it. The limit is `256Mi`. Ask for **300** — deliberately over the ceiling. There is no "memory
throttle": the kernel's only lever is to **kill**.

First make sure the app is reachable after that reset roll, so `/mem` actually allocates instead of
hitting a 502:
```bash
curl -H 'Host: notes.localhost' http://localhost:8080/
```
**You should see** the greeting: `notes-api running — try GET /notes`

Now go over the ceiling:
```bash
curl -s --max-time 35 -H "Host: notes.localhost" "http://localhost:8080/mem?mb=300"
```
**You should see:** *nothing useful* — the connection just dies mid-request, because the container was
killed underneath it.

Now ask the cluster **why** it died:
```bash
kubectl get pod -l app=notes-api -o jsonpath="{.items[*].status.containerStatuses[*].lastState.terminated.reason}"
```
**You should see:**
```
OOMKilled
```

**Now think:** the app is fine, the code is fine — so **why did it die?** Because it asked for 300 MiB
inside a 256 MiB cap. It broke *its own* rule, so the kernel killed it (scoped to this container's
cgroup, so no neighbour was touched), and the kubelet restarted it. Read the exit code the way you
will at 2 a.m.:

```bash
kubectl describe pod -l app=notes-api | grep -A3 "Last State"
```
**You should see:**
```
Last State:     Terminated
  Reason:       OOMKilled
  Exit Code:    137
  Started:      ...
```

> **Here's the trap this exists to defuse.** In the Probes lab the `RESTARTS` counter ticked when a *liveness*
> probe failed. An OOM kill ticks the **exact same counter** — from `kubectl get pod` alone they're
> indistinguishable. Only **`Last State`** tells them apart: a liveness restart shows
> `Reason: Error`; an OOM shows `Reason: OOMKilled`, `Exit Code: 137`. Memorise the trio:
> **`OOMKilled`, exit `137`, memory limit too small (or a leak).** `137 = 128 + 9` = killed by `SIGKILL`.

---

## Step 6 — the second break: a reservation no train can seat → Pending

You've felt the conductor's cap (**limits**). Now break **placement** (**requests**): demand a seat
bigger than any machine on earth. A request may never exceed its limit, so you raise **both**
together:

```bash
kubectl set resources deployment/notes-api -c web --requests=memory=1000Gi --limits=memory=1000Gi
kubectl get pod -l app=notes-api
```
**You should see** (give it a few seconds — this Deployment uses `Recreate`, so the old Pod fully
terminates *before* the new one is born, and the new one settles to `Pending`, not `Running`):
```
NAME                         READY   STATUS    RESTARTS   AGE
notes-api-xxxxxxxxxx-xxxxx   0/1     Pending   0          15s
```

A Pending Pod is never a mystery — the reason sits in its Events (same `describe` reflex as in earlier labs):
```bash
kubectl describe pod -l app=notes-api | grep -i "Insufficient memory"
```
**You should see** a `FailedScheduling` message whose key phrase is `Insufficient memory`, e.g.:
```
0/1 nodes are available: 1 Insufficient memory. ...
```

**What just happened:** `Pending` means "the scheduler accepted this Pod but found no node to seat it."
The booking office computed `seats − already-reserved`, found far less than 1000 GiB, and refused to
seat it. The passenger waits on the platform — loud, and located exactly where the last three lectures
trained you to look.

Recover to a healthy Pod:
```bash
kubectl apply -f manifests/10-notes-api.yaml
kubectl rollout status deploy/notes-api --timeout=120s
```
**You should see:** `deployment "notes-api" successfully rolled out`.

> **The whole lecture in one line:** **requests reserve** (the scheduler, once, at placement);
> **limits enforce** (the kernel, continuously, via cgroups). CPU over-limit → **throttled**;
> memory over-limit → **OOMKilled**.

---

## What you learned (say this out loud — it's a real interview answer)

- **`requests` reserve, `limits` enforce** — the scheduler reads requests *once* at placement; the
  kernel enforces limits *continuously* at runtime via cgroups.
- **CPU is compressible → throttled** (slower, no crash); **memory is incompressible → OOMKilled**
  (exit `137`, restart). Different symptom, different fix.
- A restarting Pod: run `kubectl describe pod`, read **`Last State`** — `Reason: OOMKilled`,
  `Exit Code: 137` is the OOM fingerprint; `RESTARTS` alone can't tell it from a liveness restart.
- **QoS is derived, never declared**: `Guaranteed` (requests == limits), `Burstable` (a request below
  its limit), `BestEffort` (nothing set) — it sets the OOM-victim order.
- **`kubectl top`** shows live usage from metrics-server — the reality check against the numbers you
  promised.
- **Pod stuck `Pending`** → `describe pod`, read Events: `Insufficient memory` = your request exceeds
  any node's free capacity. Lower the request or add a node.

**Clean up when you're done** (frees the namespace for the next lecture):
```bash
kubectl delete ns notes-api
```

---

*Next: **the Horizontal Pod Autoscaler.** That replica count is still a number you typed by
hand; next you'll make three replicas become ten, or one, on their own — off the exact `requests` you
wired up today (utilisation = usage ÷ request), read through the same metrics-server.*
