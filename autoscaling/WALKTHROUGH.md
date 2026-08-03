# Autoscaling: the cluster opens its own checkout lanes

**Do this yourself.** Every step has the command to run, the output you should see, and a
plain-English "what just happened". If your output matches, you understood it. Take your time.

> **Before you start**, run the one-time setup if you haven't: `bash cluster/create-cluster.sh`.
> It creates the cluster *and* installs **metrics-server** for you — the small service that reads
> every Pod's live CPU. The HPA needs it; without it the HPA shows `<unknown>` CPU and never scales.
> You do **not** install metrics-server per app — it's already there from setup. Quick check it's ready:
> ```bash
> kubectl top nodes   # should print a table with real CPU%/MEMORY% (not an error)
> ```
> If that errors or hangs, run `bash cluster/create-cluster.sh` first and fix it before going on.

---

## The idea first (read this once)

Since an earlier lab your Deployment has said `replicas: 3` — a number you **guessed once and pinned forever.**

Picture a supermarket with **three** checkout lanes open. Always three. At 6 PM the after-work rush
hits, the queues back up past the frozen aisles, and three lanes can't cope. At 3 AM the store is
empty and those same three cashiers stand idle, being paid to watch nobody. **Under-staffed at the
peak. Over-staffed in the lull. The exact same number both times.**

A good store puts a **shift manager** on the floor with one job: watch the queues, open another lane
the moment the cashiers get slammed, and close lanes back down when it goes quiet. You give the
manager one **target** — *"keep each cashier about half-busy"* — and they chase it forever.

That manager is the **Horizontal Pod Autoscaler** — almost always written **HPA**. It watches the
Pods' live CPU, compares it to the target you set, and automatically changes the Deployment's replica
count to hold it. **You set the goal once. The HPA chases it forever.** And "horizontal" means *more
lanes, never bigger tills* — it changes *how many* Pods, never how big each one is.

Keep that picture in mind. Now let's build it.

---

## Step 1 — put the app AND its autoscaler on the cluster

Everything in this lecture lives in the `notes-api` namespace — set it once so you never type `-n`:

```bash
kubectl create namespace notes-api 2>/dev/null || true
kubectl config set-context --current --namespace=notes-api

kubectl apply -f manifests/00-config.yaml -f manifests/05-pvc.yaml
kubectl apply -f manifests/10-notes-api.yaml -f manifests/20-ingress.yaml
kubectl apply -f manifests/30-hpa.yaml
kubectl rollout status deploy/notes-api --timeout=90s
```

**You should see:**
```
horizontalpodautoscaler.autoscaling/notes-api created
deployment "notes-api" successfully rolled out
```

The load you drive later hits `/work` **through the front door**, so confirm the ingress rule is
loaded before you go on:
```bash
curl -H 'Host: notes.localhost' http://localhost:8080/
```
**You should see:**
```
notes-api running — try GET /notes
```
*(If you get a `404` for the first second or two, wait and run it again — the ingress controller
takes a moment to load the rule.)*

**What just happened:** you deployed the app (v0.6.0 — it has a `/work` endpoint that burns CPU) and
then the **HPA** on top of it. Note what the Deployment does *not* have: a static `replicas` field.
Since an earlier lab that count was a number you guessed and pinned; from now on a **controller owns it.**

---

## Step 2 — the three things that make autoscaling possible

**One: the HPA's eyes.** It reads live CPU from **metrics-server** — the same source as `kubectl top`.
No metrics-server, no autoscaling:

```bash
kubectl top nodes
```
**You should see** a table with real CPU and MEMORY numbers for the node (not `<unknown>`).

**Two: the denominator.** The HPA scales on *utilisation = CPU used ÷ `requests.cpu`*. No CPU request
→ no fraction → `<unknown>` → it never scales. That is the hard reason the Resources lab came before the Autoscaling lab:

```bash
grep -A6 resources manifests/10-notes-api.yaml
```
**You should see:**
```
        resources:
          requests:
            cpu: 100m
            memory: 128Mi
          limits:
            cpu: 500m
            memory: 256Mi
```

**Three: the target and the guardrails** — hold each Pod near 50% CPU, never fewer than 3, never more
than 10 (`maxReplicas` is the fuse on your cloud bill):

```bash
grep -E "min|max|averageUtilization" manifests/30-hpa.yaml
```
**You should see** `minReplicas: 3`, `maxReplicas: 10` and `averageUtilization: 50` (plus one comment
line that happens to contain the letters "min").

Now read the live HPA — give it about 30 seconds so metrics register:

```bash
kubectl get hpa notes-api
```
**You should see** (CPU may read `<unknown>` for the first few seconds — that's normal, re-run it):
```
NAME        REFERENCE              TARGETS       MINPODS   MAXPODS   REPLICAS   AGE
notes-api   Deployment/notes-api   cpu: 1%/50%   3         10        3          45s
```

**What just happened:** read `TARGETS: 1%/50%` aloud — current CPU utilisation is ~1%, the target is
50%. The raw formula wants **1** Pod (`ceil(3 × 1/50) = 1`), but `minReplicas: 3` clamps it up to the
floor. **Holding the floor is a decision, not inaction — the HPA is already working.** The `REPLICAS`
column is the one number the HPA writes; everything downstream is the machinery you already know.

---

## Step 3 — THE RUSH: drive load and watch lanes open (the centrepiece)

Open **three panes**. In pane 1, start the load — `bench/load.sh` fires **15 concurrent** `curl`s at
`/work?n=3` (the CPU-burning handler), waits, and loops, so the traffic stays sustained. (That's
exactly the load the live demo drives; it just runs it in the background.)

```bash
# PANE 1 — the rush. 15 concurrent /work?n=3, looping. Ctrl-C to stop.
bash bench/load.sh
```
**You should see:**
```
Load: http://localhost:8080/work?n=3 x15 concurrent. Ctrl-C to stop.
```

Now watch it react. In pane 2 watch the thermostat, in pane 3 watch the Pods appear:

```bash
# PANE 2 — the thermostat, live
kubectl get hpa -w
```
```bash
# PANE 3 — the lanes opening
kubectl get pods -l app=notes-api -w
```

**You should see** (within roughly 30–60 seconds):
```
# pane 2 — TARGETS blows past 50%, REPLICAS climbs up toward the ceiling
notes-api   ...   cpu: 210%/50%   3   10   3
notes-api   ...   cpu: 210%/50%   3   10   6
# pane 3 — new Pods appear
notes-api-xxxx-aaaaa   0/1   ContainerCreating   0   4s
notes-api-xxxx-bbbbb   1/1   Running             0   20s
```

**What just happened:** utilisation blew past 50%, so the HPA computed it needs more Pods and patched
`spec.replicas` upward. New Pods spun up, **passed their readiness probe**, and took traffic —
**automatically, with you touching nothing.** How far it climbs depends on how hard the load pushes
CPU and how much the node can give; it can jump most of the way to the ceiling in a single cycle.
Don't memorise a staircase — remember the **shape**: idle holds at the floor, load pushes up toward 10.

---

## Step 4 — stop the rush and watch the lanes close

Go to **pane 1 and press Ctrl-C** to end the load. Then give it the ~15s scale-down window and look:

```bash
kubectl get hpa notes-api
kubectl get deploy notes-api
```

**You should see** utilisation fallen back toward `1%/50%`, and the Deployment drained back to the
floor of 3:
```
NAME        REFERENCE              TARGETS       MINPODS   MAXPODS   REPLICAS   AGE
notes-api   Deployment/notes-api   cpu: 1%/50%   3         10        3          8m

NAME        READY   UP-TO-DATE   AVAILABLE   AGE
notes-api   3/3     3            3           8m
```

**What just happened:** with the load gone, utilisation fell back toward 1%, the HPA recomputed
`desired = 3`, and drained the extra Pods away. That round trip — **floor → up under load → back to
floor** — is the entire elastic cycle, and it ran without you running `kubectl scale` once.

> **Scale up fast, scale down slow — on purpose.** Being short-staffed hurts users *now*, so scale-up
> has no waiting period. Scale-down waits out a **stabilisation window** so a brief lull doesn't close
> a lane you'll reopen in 30 seconds. Its real default is **300 seconds (five minutes)** — the right
> production value. This rig sets it to **15s** purely so the scale-down is visible in one lesson.

---

## Step 5 — BREAK IT: `kubectl scale` won't stick (this is where you really learn)

Pretend you see three Pods and decide to add lanes **by hand**, the way a junior does:

```bash
kubectl scale deployment notes-api --replicas=8
kubectl get deploy notes-api
```
**You should see:** it *looks* like it worked — 8 Pods coming up:
```
NAME        READY   UP-TO-DATE   AVAILABLE   AGE
notes-api   3/8     8            3           9m
```

**Now wait about 30 seconds and look again:**
```bash
kubectl get deploy notes-api
```
**You should see:**
```
NAME        READY   UP-TO-DATE   AVAILABLE   AGE
notes-api   3/3     3            3           10m
```

**Now think:** you ran no other command. Nobody undid it. So **who scaled it back to 3?**

```bash
# Any time kubectl scale "doesn't stick," check for an HPA on that workload FIRST.
kubectl get hpa notes-api
```
**You should see** the `REFERENCE` column pointing at `Deployment/notes-api` with `TARGETS` around
`1%/50%` — proof an HPA owns this Deployment, and *why* it wants 3 (utilisation far below target).

The **HPA**. On its next ~15s cycle it read the low utilisation, computed `desired = 3`, saw the
Deployment sitting at 8, and *patched it back to its own answer*. Your `kubectl scale` and the HPA are
two writers fighting over `spec.replicas` — and the HPA, running forever, **always wins.**

**The fix is never to re-run `kubectl scale`.** Change what the controller *wants*, or remove it:
```bash
# (1) Want a permanent higher floor?  Raise minReplicas — the HPA enforces it, won't revert.
kubectl patch hpa notes-api -p '{"spec":{"minReplicas":8}}'
# (2) Want a one-time manual override?  Delete the HPA, then scale.
kubectl delete hpa notes-api && kubectl scale deployment notes-api --replicas=8
```
**Never fight a controller — change what it wants, or remove it.** Fighting it by hand loops forever,
because the controller never gets tired.

---

## What you learned (say this out loud — it's a real interview answer)

- The **HPA** patches **one number** — `Deployment.spec.replicas` — between a floor and a ceiling to
  keep average CPU near a target. It never creates Pods itself.
- It scales on **utilisation = CPU used ÷ `requests.cpu`**. No request → `<unknown>` → it never
  scales — the hard reason the Resources lab comes before the Autoscaling lab. Its eyes are **metrics-server** (same source as `kubectl top`).
- **"Horizontal"** = more Pods of the same size; it never changes how big a Pod is (that's the VPA).
- **Always set `maxReplicas`** — it's the fuse on your cloud bill. An HPA with no ceiling is a blank cheque.
- **Omit `replicas` from a Deployment under an HPA** — two controllers writing one field flap;
  `minReplicas` is the floor now.
- **`kubectl scale` snapping back = there's an HPA.** Fix it by raising `minReplicas` or deleting the
  HPA — never by re-running `kubectl scale`.

**Clean up when you're done** (frees the namespace for the next lecture):
```bash
kubectl delete ns notes-api
```

---

*Next: **Continuous Integration with GitHub Actions.** Today you `kubectl apply`-ed everything
by hand from your laptop; next you'll take yourself out of the *deploy* loop the same way the HPA just
took you out of the *scaling* loop — a merge to `main` runs the tests, builds the image, and rolls it
out, with no human running `kubectl` at all.*
