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

## Step 1 — put the app + the autoscaler on the cluster

```bash
kubectl config set-context --current --namespace=notes-api   # so you don't type -n every time
kubectl create namespace notes-api 2>/dev/null || true

kubectl apply -f manifests/00-config.yaml -f manifests/05-pvc.yaml
kubectl apply -f manifests/10-notes-api.yaml -f manifests/20-ingress.yaml
kubectl apply -f manifests/30-hpa.yaml
```

**What just happened:** you deployed the app (v0.6.0 — it has a `/work` endpoint that burns CPU) and
then the **HPA** on top of it. Two facts make the whole lecture work, and they're worth a look:

```bash
grep -A6 resources manifests/10-notes-api.yaml   # each Pod REQUESTS cpu: 100m
grep -E 'min|max|averageUtilization' manifests/30-hpa.yaml   # 3 / 10 / 50
```
**You should see:** `requests.cpu: 100m` in the Deployment, and `minReplicas: 3`, `maxReplicas: 10`,
`averageUtilization: 50` in the HPA. That request is the **denominator**: the HPA scales on
*utilisation = CPU used ÷ requests.cpu*. No request → no fraction → `<unknown>` → it never scales.
That's why the Resources lab (requests) had to come before the Autoscaling lab.

---

## Step 2 — confirm it holds at the floor while idle

```bash
kubectl get hpa notes-api
```

**You should see** (give it ~30 seconds so metrics register — CPU may read `<unknown>` for the first
few seconds, that's normal):
```
NAME        REFERENCE              TARGETS       MINPODS   MAXPODS   REPLICAS
notes-api   Deployment/notes-api   cpu: 1%/50%   3         10        3
```

**What just happened:** read `TARGETS: 1%/50%` aloud — current CPU utilisation is ~1%, the target is
50%. The raw formula wants **1** Pod (`ceil(3 × 1/50) = 1`), but `minReplicas: 3` clamps it up to the
floor. **Holding the floor is a decision, not inaction — the HPA is already working.** The `REPLICAS`
column is the one number the HPA writes; everything downstream is the machinery you already know.

---

## Step 3 — THE RUSH: drive load and watch lanes open (the centrepiece)

Open **three panes**. In pane 1, start the load — `bench/load.sh` fires **15 concurrent** `curl`s at
`/work?n=3` (the CPU-burning handler), waits, and loops, so the traffic stays sustained:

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

**You should see** (within roughly a minute):
```
# pane 2 — TARGETS blows past 50%, REPLICAS climbs up toward the ceiling
notes-api   ...   cpu: 210%/50%   3   10   3
notes-api   ...   cpu: 210%/50%   3   10   6
# pane 3 — new Pods appear
notes-api-xxxx-aaaaa   0/1   ContainerCreating   0   4s
notes-api-xxxx-bbbbb   1/1   Running             0   20s
```

**What just happened:** utilisation blew past 50%, so the HPA computed it needs more Pods and patched
`spec.replicas` upward. New Pods spun up, passed their readiness probe, and took traffic —
**automatically, with you touching nothing.** How far it climbs depends on how hard the load pushes
CPU and how much the node can give; it settles somewhere **up toward the max of 10** and can jump
there in one cycle. Don't memorise a number — remember the **shape**: idle holds at the floor, load
pushes up toward max.

---

## Step 4 — stop the rush and watch the lanes close

Go to **pane 1 and press Ctrl-C** to end the load. Then watch the count drain back:

```bash
# PANE 2 or a new pane — watch replicas drain back to the floor
kubectl get deploy notes-api -w
```

**You should see** (after the scale-down window — this rig shortens it to 15s so you don't wait):
```
NAME        READY   UP-TO-DATE   AVAILABLE
notes-api   6/6     6            6
notes-api   3/3     3            3
```

**What just happened:** with the load gone, utilisation fell back toward 1%, the HPA recomputed
`desired = 3`, and scaled the extra Pods away. That round trip — **floor → up under load → back to
floor** — is the entire elastic cycle, and it ran without you running `kubectl scale` once.

> **Scale up fast, scale down slow — on purpose.** Being short hurts users *now*, so scale-up has no
> waiting period. Scale-down waits out a **stabilisation window** so a brief lull doesn't close a
> lane you'll reopen in 30 seconds. Its real default is **300 seconds (five minutes)** — the right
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
NAME        READY   UP-TO-DATE   AVAILABLE
notes-api   3/8     8            3
```

**Now wait about 30 seconds and look again:**
```bash
kubectl get deploy notes-api
```
**You should see:**
```
NAME        READY   UP-TO-DATE   AVAILABLE
notes-api   3/3     3            3
```

**Now think:** you ran no other command. Nobody undid it. So **who scaled it back to 3?**

The **HPA**. On its next ~15s cycle it read the low utilisation, computed `desired = 3`, saw the
Deployment sitting at 8, and *patched it back to its own answer*. Your `kubectl scale` and the HPA are
two writers fighting over `spec.replicas` — and the HPA, running every 15 seconds forever, **always
wins.** Prove exactly that with one command:

```bash
# Any time kubectl scale "doesn't stick," check for an HPA on that workload FIRST.
kubectl get hpa notes-api
```
**You should see** the `REFERENCE` column pointing at `Deployment/notes-api` with `TARGETS 1%/50%` —
proof an HPA owns this Deployment and *why* it wants 3 (utilisation far below target).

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
