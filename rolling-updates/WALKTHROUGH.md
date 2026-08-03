# Rolling updates: change every tyre without stopping the car

**Do this yourself.** Every step has the command to run, the output you should see, and a
plain-English "what just happened". If your output matches, you understood it. Take your time.

> **Before you start**, run the one-time setup if you haven't: `bash cluster/create-cluster.sh`.
> It creates the cluster *and* installs the ingress controller and metrics for you — you don't
> install anything per app. Quick check it's ready:
> ```bash
> kubectl get ingressclass nginx   # should show:  nginx   (installed by setup)
> ```
> If that errors, run `bash cluster/create-cluster.sh` first.

---

## The idea first (read this once)

You shipped `ghcr.io/sohamkaralkar/notes-api:0.5.0`. It works. It's serving real people **right now.** Product wants
`0.6.0` live. The whole lecture hangs on one question: **how does the new code replace the old code
on a cluster that is serving traffic this very second?**

Picture the hardest version of that in the real world. A car doing 70 on the motorway, and you have
to change **all four tyres** — *without stopping.* Stop the car and it's easy. But "stop the car" is
the one thing you're not allowed to do — stopping is downtime, a dead page, a customer at your shop
finding the shutters down.

The safe way is not to yank a tyre and hope. It's: mount the fresh tyre alongside the worn one → wait
for the mechanic's **thumbs-up** that it's bolted on and holding the road → and only **then** pull the
old one off. **Overlap, confirm, then remove.**

Kubernetes calls this a **rolling update**, and it's the **default** for a Deployment. That
thumbs-up is the **readiness probe you built in the Probes lab**: the Service only routes to Pods whose `Ready`
is `True`, and the controller never removes an old Pod until a new one reports `Ready`.

> **Honest teaching note.** `0.6.0` is **behaviour-identical** to `0.5.0` — the *only* difference is
> the `/version` string. That's deliberate: it strips away "new features" so the demo isolates the
> rollout **mechanism**, with nothing else moving. In real life `0.6.0` would carry real changes;
> here it's a clean marker so you watch the *machine*.

**Swap every tyre while the car keeps rolling.** Keep that picture. Now let's do it.

---

## Step 1 — put the app on the cluster (3 replicas, at `0.5.0`)

Everything in this lecture lives in the `notes-api` namespace — set it once so you never type `-n`:

```bash
kubectl create namespace notes-api 2>/dev/null || true
kubectl config set-context --current --namespace=notes-api

kubectl apply -f manifests/00-config.yaml -f manifests/05-pvc.yaml
kubectl apply -f manifests/10-notes-api.yaml -f manifests/20-ingress.yaml
kubectl rollout status deploy/notes-api --timeout=120s
```

**You should see** (after ~20–40 seconds — it pulls the image and each Pod must go Ready):
```
deployment "notes-api" successfully rolled out
```

Now confirm rolling has room to mean something, and read the starting version through the front door:

```bash
kubectl get deploy notes-api -o "jsonpath={.spec.replicas}"
curl -s -H 'Host: notes.localhost' http://localhost:8080/version
```
**You should see:**
```
3
0.5.0
```
*(`jsonpath` prints no trailing newline, so the `3` and your next line may run together. And if the
curl 404s for a second or two, run it again — the ingress controller takes a moment to load the
rule.)*

**What just happened:** you deployed the app with **3 replicas** (you can't roll a single tyre
"gradually" — that's what makes a roll mean something). The `/version` endpoint returns the version
baked into the running image, so when the image changes, this string changes. That's the trick that
makes a roll *visible*.

---

## Step 2 — watch the swap `0.5.0 → 0.6.0` (no downtime)

Open a **second terminal** and hammer `/version` so you *see* the crossover, not just the end state:

```bash
while true; do curl -s -H 'Host: notes.localhost' http://localhost:8080/version; sleep 0.5; done
```

Back in your first terminal, do the deploy and then wait for it to land:

```bash
kubectl set image deploy/notes-api web=ghcr.io/sohamkaralkar/notes-api:0.6.0
kubectl rollout status deploy/notes-api --timeout=120s
curl -s -H 'Host: notes.localhost' http://localhost:8080/version
```

**You should see:**
```
deployment.apps/notes-api image updated
deployment "notes-api" successfully rolled out
0.6.0
```

Watch the loop terminal: it prints `0.5.0`, then a **brief mix** of `0.5.0` and `0.6.0` as the
Service round-robins across both versions, then settles on `0.6.0`. Stop the loop with `Ctrl-C`.

> **`web` is the container name, not the Deployment name.** That's the field `kubectl set image`
> patches — `<container>=<image>`. Get it wrong and kubectl tells you it found no container to update.

**What just happened:** the new tyres came on **one at a time**, and the car never dropped below a
full set. Note that `kubectl set image` returned *instantly* — it just wrote one field. The
**Deployment controller** did the actual roll in the background: **overlap, confirm, then remove**,
waiting on each new Pod's readiness probe before removing an old one.

---

## Step 3 — prove the zero-downtime guarantee (the one number that matters)

The strategy in `10-notes-api.yaml` is `maxSurge: 1, maxUnavailable: 0` — "you may run one spare
tyre, but never fewer than 3 good tyres on the road." Measure that directly:

```bash
kubectl get deploy notes-api -o "jsonpath={.status.readyReplicas}"
```
**You should see:**
```
3
```
*(and briefly `4` if you catch it at the surge peak — never 2, never 1, never 0.)*

**What just happened:** `readyReplicas` never dipped below 3 during the roll. Because kube-proxy is
only ever told about Ready Pods, the Service always had a full set of backends. That's **zero
downtime at the Service layer** — the whole point.

Now prove the old version didn't get destroyed — it's parked, and it's your revision history:

```bash
kubectl rollout history deploy/notes-api
```
**You should see:**
```
REVISION  CHANGE-CAUSE
1         <none>
2         <none>
```
Revision 1 is the parked `0.5.0` ReplicaSet; revision 2 is `0.6.0`, now serving. A Deployment owns
**ReplicaSets**, not Pods — a change creates a *new* one and parks the old at zero; it never edits in
place. **That parked rack is the entire trick behind rollback** in the next step.

---

## Step 4 — BREAK IT (this is where you really learn)

The most common rollout failure on Earth is a tag that doesn't exist — a typo, a CI job that didn't
push, a registry hiccup. Cause it on purpose:

```bash
kubectl set image deploy/notes-api web=ghcr.io/sohamkaralkar/notes-api:0.6.0-nope
```
**You should see:** `deployment.apps/notes-api image updated` — kubectl is happy; the tag is a lie.

Give it a few seconds to try the pull, then look at the Pods and the still-live version:
```bash
kubectl get pods -l app=notes-api
curl -s -H 'Host: notes.localhost' http://localhost:8080/version
```
**You should see:**
```
NAME                         READY   STATUS             RESTARTS   AGE
notes-api-xxxxxxxxxx-aaaaa   1/1     Running            0          5m
notes-api-xxxxxxxxxx-bbbbb   1/1     Running            0          5m
notes-api-xxxxxxxxxx-ccccc   1/1     Running            0          5m
notes-api-yyyyyyyyyy-ddddd   0/1     ImagePullBackOff   0          25s
0.6.0
```

**Now think:** the deploy "failed" — so why is the service still up, still serving `0.6.0`?

The controller surged **one** new Pod (`maxSurge: 1`). Its image can't be pulled, so the container
never starts, so it never becomes `Ready`, so its IP never enters the endpoints. Now
`maxUnavailable: 0` is the hero: removing **any** of the 3 good Pods would drop Ready below 3, which
the rule forbids — so the controller **removes nothing.** The bad tyre spins loose in the mechanic's
hand; the car keeps its four good ones on the road. **Zero outage from a failed deploy.**

Confirm *why* the new Pod is stuck — same muscle as every earlier failure:
```bash
kubectl describe pod -l app=notes-api | tail
```
**You should see**, among the Events, a `Failed`/`ErrImagePull` entry naming
`ghcr.io/sohamkaralkar/notes-api:0.6.0-nope` — the registry has no such tag. (The exact wording depends on your registry.)

> **In CI this fails loudly, which is the point.** After 60 seconds of no progress
> `progressDeadlineSeconds` trips, the Deployment is marked failed, and `kubectl rollout status`
> **exits non-zero** — so a pipeline's deploy step *fails* instead of reporting a green deploy that
> secretly never happened. Kubernetes does **not** auto-rollback: **you** recover.

---

## Step 5 — recover with one command

This is the most important command in the lecture:

```bash
kubectl rollout undo deploy/notes-api
kubectl rollout status deploy/notes-api --timeout=120s
curl -s -H 'Host: notes.localhost' http://localhost:8080/version
```
**You should see:**
```
deployment.apps/notes-api rolled back
deployment "notes-api" successfully rolled out
0.6.0
```
One command, back to a healthy 3/3 serving `0.6.0`.

**What just happened:** `rollout undo` re-adopts the **previous revision's parked ReplicaSet** —
the `0.6.0` template that already exists at zero — and runs a *normal* rolling update back to it.
No rebuild, no re-pull, no git revert. It recovers in under a minute and works even when the
registry, the build, or your Git history is unavailable. (`--to-revision=N` goes further back; by
default Kubernetes keeps the last 10 revisions.)

---

## What you learned (say this out loud — it's a real interview answer)

- A **rolling update** brings up a new Pod, waits for the **readiness probe** to say `Ready`,
  then removes one old Pod — overlap, confirm, then remove. It's the *default* Deployment strategy.
- `maxSurge` / `maxUnavailable` are the two knobs. `maxUnavailable: 0` = never fewer than N Ready =
  **zero downtime at the Service.** Pin both explicitly so the behaviour holds at any replica count.
- **`kubectl set image` doesn't do the rollout** — it patches one field (on the *container* name,
  `web`) and returns; the *Deployment controller* reconciles in the background, waiting on `Ready`
  between steps.
- A Deployment owns **ReplicaSets**, not Pods. A change creates a *new* RS and parks the old at zero.
  Those parked RSs *are* your revision history.
- **A bad image fails safe:** the new Pod never goes Ready, the old Pods serve throughout, and
  `kubectl rollout undo` recovers in one command. `progressDeadlineSeconds` flags it; it never yanks
  good Pods.

**Clean up when you're done** (frees the namespace for the next lecture):
```bash
kubectl delete ns notes-api
```

---

*Next: **resource requests and limits.** Those three Pods happily shared the node because
`notes-api` is tiny. Next you'll size a Pod so a greedy container can't starve the node — or wedge
your rollout `Pending` for want of capacity.*
