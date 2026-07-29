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

## Step 1 — put the app on the cluster and read its class back

```bash
kubectl create namespace notes-api
kubectl apply -n notes-api -f manifests/
kubectl rollout status -n notes-api deploy/notes-api --timeout=120s
```

**You should see** (after ~10–20 seconds — it pulls the image the first time):
```
deployment "notes-api" successfully rolled out
```

Now read the class Kubernetes stamped on your Pod — you never typed it:

```bash
kubectl get pod -l app=notes-api -n notes-api -o jsonpath='{.items[0].status.qosClass}'
```
**You should see:**
```
Burstable
```

**What just happened:** the manifest sets `requests: {cpu: 100m, memory: 128Mi}` and
`limits: {cpu: 500m, memory: 256Mi}`. Because some request is *below* its limit, Kubernetes
**derives** the QoS class `Burstable`. You never declared it — it read your numbers and decided.

---

## Step 2 — CPU over the limit: same work, just slower

The app ships `GET /work?n=N` — it does a **fixed** amount of CPU work and reports `elapsed_ms`.
The work is nailed down; the only free variable is how long the clock takes. Get a baseline first
(the deployed CPU limit is `500m` = half a core):

```bash
curl -s --max-time 90 -H 'Host: notes.localhost' "http://localhost:8080/work?n=2"
```
**You should see** (a baseline — a few hundred ms, the exact number depends on your machine):
```
work n=2M elapsed_ms=...
```

Now strangle CPU to a tenth of a core — no code change, just tighten the cap — and re-run the **same** work:

```bash
kubectl set resources -n notes-api deploy/notes-api -c web --limits=cpu=100m
kubectl rollout status -n notes-api deploy/notes-api --timeout=120s
curl -s --max-time 90 -H 'Host: notes.localhost' "http://localhost:8080/work?n=2"
```
**You should see:** the same `work n=2M elapsed_ms=...` line, but the number is **much larger —
roughly 5× the baseline** (verify.sh asserts at least 2.5×).

**What just happened:** CPU is *compressible* — the kernel just handed the process less CPU time, so
the same work took longer. **No error, no restart, no OOMKilled — the Pod stayed `1/1 Running`.** That
is the sneaky bug: nothing turns red, your latency just quietly craters.

Put the limit back before the next step:
```bash
kubectl set resources -n notes-api deploy/notes-api -c web --limits=cpu=500m
kubectl rollout status -n notes-api deploy/notes-api --timeout=120s
```

---

## Step 3 — BREAK IT: memory over the limit (thrown off the train, exit 137)

Now the *incompressible* one. `GET /mem?mb=M` allocates `M` mebibytes of **real** memory and holds
it. The limit is `256Mi`. Ask for **300** — deliberately over the ceiling. There is no "memory
throttle": the kernel's only lever is to kill the container.

```bash
curl -s --max-time 35 -H 'Host: notes.localhost' "http://localhost:8080/mem?mb=300"
```
**You should see:** *nothing useful* — the connection just dies, because the container was killed
mid-request.

Now ask the cluster **why** it died:
```bash
kubectl get pods -l app=notes-api -n notes-api -o jsonpath='{.items[*].status.containerStatuses[*].lastState.terminated.reason}'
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
kubectl describe pod -l app=notes-api -n notes-api | grep -A3 'Last State'
```
**You should see:**
```
Last State:     Terminated
  Reason:       OOMKilled
  Exit Code:    137
```

**Here's the trap this exists to defuse.** In the Probes lab the `RESTARTS` counter ticked when a *liveness*
probe failed. An OOM kill ticks the **exact same counter** — from `kubectl get pod` alone they're
indistinguishable. Only `Last State` tells them apart: a liveness restart shows `Reason: Error`; an
OOM shows `Reason: OOMKilled`, `Exit Code: 137`. Memorise the trio: **`OOMKilled`, exit `137`,
memory limit too small (or a leak).** `137 = 128 + 9` = killed by `SIGKILL`.

---

## Step 4 — the three QoS classes (derived, not declared)

You never type the word, but the instant you apply a `resources:` block, Kubernetes stamps the Pod
with a class that answers one question: when the node is in trouble, **who gets thrown off first?**

```
  Guaranteed   requests == limits, for BOTH cpu and memory   (first class — last to be touched)
  Burstable    a request is set, but below its limit somewhere (standard — the middle)
  BestEffort   no requests, no limits anywhere               (stowaway — first to be killed)
```

Your `notes-api` has requests `{100m, 128Mi}` *below* limits `{500m, 256Mi}` → **Burstable**, exactly
what Step 1 read back. Right for a stateless web app: it reserves a floor so the scheduler always
seats it, but can burst into idle capacity. A database you'd pin to `Guaranteed` (`requests == limits`)
so it's never the victim. When the *node* runs out, the OOM killer picks by QoS — **BestEffort first,
Guaranteed last.** QoS is how you stop being the bystander the OOM killer reaches for.

---

## Step 5 — the second break: a reservation no train can seat → Pending

You've felt the conductor's cap (limits). Now break *placement* (requests). Demand a seat bigger than
any machine on earth. Note: a request may never exceed its limit, so you raise **both** together:

```bash
kubectl set resources -n notes-api deploy/notes-api -c web --requests=memory=1000Gi --limits=memory=1000Gi
kubectl get pod -l app=notes-api -n notes-api -o jsonpath='{.items[*].status.phase}'
```
**You should see:**
```
Pending
```

A Pending Pod is never a mystery — the reason sits in its Events (same describe reflex as in earlier labs):
```bash
kubectl describe pod -l app=notes-api -n notes-api | grep -i 'Insufficient memory'
```
**You should see:**
```
0/1 nodes are available: 1 Insufficient memory. ...
```

**What just happened:** `Pending` means "the scheduler accepted this Pod but found no node to seat it."
The booking office computed `seats − already-reserved`, found far less than 1000 GiB, and refused.
The passenger waits on the platform — loud, and located exactly where the last three lectures trained
you to look.

Recover to a healthy Pod:
```bash
kubectl apply -n notes-api -f manifests/10-notes-api.yaml
kubectl rollout status -n notes-api deploy/notes-api --timeout=120s
```
**You should see:** `deployment "notes-api" successfully rolled out`.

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
