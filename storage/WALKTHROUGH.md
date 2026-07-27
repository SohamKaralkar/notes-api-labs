# PersistentVolumes & PVCs: storage that outlives the Pod

**Do this yourself.** Every step has the command to run, the output you should see, and a
plain-English "what just happened". If your output matches, you understood it. Take your time.

> **Before you start**, the cluster is already set up from `bash cluster/create-cluster.sh` — it
> installed the ingress controller *and* metrics-server for you (a cluster arrives with these ready
> — you don't install them per app). No install steps here. Quick check it's ready:
> ```bash
> kubectl get ingressclass nginx   # should show:  nginx   (installed by setup)
> ```
> If that errors, run `bash cluster/create-cluster.sh` first.

---

## The idea first (read this once)

Since the Ingress lab your app has kept notes in a plain Python list, in memory, inside one running process. You
never noticed a problem — because you never restarted the Pod between writing a note and reading it back.

But Kubernetes restarts your Pod *for* you, all the time: a node reboots, you ship a new image, the
scheduler moves the Pod to another node. **Every restart is a brand-new process with an empty list.
Every note — gone.**

Think of a **whiteboard** in a meeting room. You scribble your notes on it; it works all afternoon.
Then the cleaners come through at night and wipe it blank — not because they're cruel, but because
that's what the whiteboard is *for*. **A container's filesystem is that whiteboard.** Writing to a
*file* (`/data/notes.json`) doesn't save you either — it's on the whiteboard too.

So the blunt question of the whole hour: **how do you make data survive the death of the Pod that
wrote it?** You keep it in a **drawer that lives outside the room** — a volume. Now let's build it.

---

## Step 1 — meet the cloakroom (the StorageClass)

Before you claim any storage, look at the rules the cluster ships with:

```bash
kubectl get storageclass
```

**You should see:**
```
NAME                 PROVISIONER             RECLAIMPOLICY   VOLUMEBINDINGMODE      ...
standard (default)   rancher.io/local-path   Delete          WaitForFirstConsumer   ...
```

**What just happened:** three facts in one row, and each one bites later. The **provisioner** is
`rancher.io/local-path` — it makes a plain directory on the node. The **reclaim policy** is `Delete`
— delete the claim and the storage is destroyed. The **binding mode** is `WaitForFirstConsumer` —
which explains the puzzle in the next step. You never wrote this; it came with the cluster.

---

## Step 2 — pin the namespace and carry the config forward

```bash
kubectl config set-context --current --namespace=notes-api   # so you don't type -n every time
kubectl create namespace notes-api 2>/dev/null || true

kubectl apply -f manifests/00-config.yaml
```

**You should see:**
```
configmap/notes-config created
secret/notes-secret created
```

**What just happened:** nothing new — this is the ConfigMap + Secret the app still reads. You're
just carrying it forward so the app has its settings and API key when it starts.

---

## Step 3 — hand in the claim ticket, alone (it just sits there)

Apply the PVC **on its own** — no Pod yet. Read it as one sentence: *"I claim 1Gi, mountable
read-write by one node, from the `standard` class, and I'll call my ticket `notes-data`."*

```bash
kubectl apply -f manifests/05-pvc.yaml
kubectl get pvc notes-data
```

**You should see** (after a few seconds):
```
NAME         STATUS    VOLUME   CAPACITY   ACCESS MODES   STORAGECLASS   AGE
notes-data   Pending                                      standard       3s
```

**What just happened:** `Pending`. No volume, no capacity, no binding. **It is not broken.** Remember
`WaitForFirstConsumer` from Step 1? This is it, working exactly as designed. The storage is
node-local — a directory on one node's disk — so the cloakroom *waits* to learn which node the Pod
lands on before making the coat. If it made the disk on node A but the Pod ran on node B, the Pod
could never reach its own data. **A lone PVC on this class is *supposed* to be Pending.**

---

## Step 4 — hand over the ticket, and the coat appears

Now apply the consumer — the Deployment (`ghcr.io/sohamkaralkar/notes-api:0.3.0`, which persists) and the same Ingress.
Look at the three lines that are new versus the earlier lab:

```bash
cat manifests/10-notes-api.yaml | grep -A6 volumeMounts
```
The Deployment now sets `DATA_DIR=/data` (the on-switch — v0.3.0 writes to disk *only* when it's set),
mounts a volume at `/data`, and sources that volume from the `notes-data` PVC. Apply it:

```bash
kubectl apply -f manifests/10-notes-api.yaml -f manifests/20-ingress.yaml
kubectl rollout status deploy/notes-api
kubectl get pvc notes-data
```

**You should see:**
```
deployment "notes-api" successfully rolled out
NAME         STATUS   VOLUME                                     CAPACITY   ACCESS MODES   STORAGECLASS   AGE
notes-data   Bound    pvc-xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx   1Gi        RWO            standard       30s
```

**What just happened:** `Bound`. The scheduler placed the Pod, the provisioner made a real directory
on that node and wrote a PV, the binder paired PV to PVC, and the kubelet mounted it at `/data`.
"Apply the PVC and watch it bind" is a myth on this class — **binding is triggered by the consumer**,
not by the claim.

> The Deployment also sets `strategy: Recreate` — it kills the old Pod fully *before* starting the
> new one, so two Pods never fight over the same single read-write volume during a rollout.

---

## Step 5 — THE PAYOFF: kill the Pod on purpose, the note lives

This is the whole hour in three welded commands. First write a note — it lands in `/data/notes.json`
on the mounted volume:

```bash
curl -s -X POST -H 'Host: notes.localhost' -H 'X-API-Key: sk-DEMO-12345' \
  -H 'Content-Type: application/json' \
  -d '{"text":"hello coat-check — will I survive?"}' http://localhost:8080/notes
```
**You should see:**
```
{"id":1,"text":"hello coat-check — will I survive?"}
```

Now do the destructive thing — **delete the exact Pod that handled it** (a whiteboard-wipe, on purpose):

```bash
POD=$(kubectl get pod -l app=notes-api -o jsonpath='{.items[0].metadata.name}')
kubectl delete pod "$POD"
kubectl rollout status deploy/notes-api
```
**You should see:**
```
pod "notes-api-xxxxxxxxxx-xxxxx" deleted
deployment "notes-api" successfully rolled out
```

**Now read the note back — from a completely different Pod:**

```bash
curl -s -H 'Host: notes.localhost' http://localhost:8080/notes
```
**You should see:**
```
[{"id":1,"text":"hello coat-check — will I survive?"}]
```

**Now think:** the Pod that wrote that note is **gone**. Fresh container, fresh Python process, fresh
disposable whiteboard — *so why is the note still here?*

Because everything about the new Pod is new **except the one thing that matters:** it presented the
same ticket and got the same coat. It mounted the same PVC and read the same `/data/notes.json`. The
bytes never lived in the container — they lived on the volume. **Your app is finally stateful.**

---

## Step 6 — prove the coat is real (bytes on the node's disk)

The volume isn't a metaphor. Go look at the actual file on the node's disk:

```bash
PV=$(kubectl get pvc notes-data -o jsonpath='{.spec.volumeName}')
HOST_PATH=$(kubectl get pv "$PV" -o jsonpath='{.spec.hostPath.path}')
docker exec local-cluster-control-plane sh -c "cat '$HOST_PATH/notes.json'"
```

**You should see:**
```
[{"id": 1, "text": "hello coat-check — will I survive?"}]
```

**What just happened:** there it is — a file, on a disk, exactly like every database you've ever used.
Two details people get wrong: on this `kind` build the node path is under `.spec.hostPath.path` (not
`.spec.local.path`, which other provisioners use), and the `kind` node is itself a Docker container
named `local-cluster-control-plane` — which is why `docker exec` reaches its disk. Kubernetes didn't
restart the *Pod*; it made a **new Pod** that **binds the same PVC**. Storage is just Linux; K8s is
the bookkeeping that makes "the storage follows the workload" a reliable property.

---

## The trio to keep straight (say this out loud)

Three objects whose names blur together for a week. The coat-check keeps them apart:

- **PersistentVolumeClaim (PVC)** — the claim ticket. *The only one you write.* Namespaced. A request:
  "I want 1Gi, RWO, from the `standard` class." It is **not** the storage.
- **PersistentVolume (PV)** — the actual coat. Real, cluster-scoped storage, named `pvc-<uuid>`,
  written by the provisioner. It has bytes and a capacity.
- **StorageClass** — the cloakroom's house rules plus the attendant (the **provisioner**) who makes a
  coat when a ticket arrives. Pre-installed per cluster.

When Kubernetes pairs a PVC to a PV, both flip to `Bound`. That pairing is the whole game.

---

## What you learned (say this out loud — it's a real interview answer)

- A container's filesystem is a **disposable whiteboard** — the image layers plus a read-write layer
  rebuilt on every restart. Files inside it die with the Pod.
- A **volume** is a directory inside the container whose contents come from *outside* the image — so
  they outlive it. Wired by `spec.volumes` (what it is) + `volumeMounts` (where it shows up), linked
  by a matching `name:`.
- You write a **PVC** (namespaced request); the StorageClass's **provisioner** makes the **PV**
  (cluster-scoped real storage). That's **dynamic provisioning** — your PVC is identical on kind, EKS,
  GKE; only the StorageClass differs.
- On a **`WaitForFirstConsumer`** class, a lone PVC is *supposed* to sit `Pending` until a Pod uses it
  — that looks broken but is correct. Only suspect a fault if it's Pending *with* a consumer present.
- **`ReadWriteOnce` is per node, not per Pod.** We run one replica because the file store isn't
  multi-writer-safe, *not* because RWO forbids a second Pod (`ReadWriteOncePod`, GA 1.29, does that).
- To prove persistence: **write a note → `kubectl delete pod` → read it back.** It survives because
  the new Pod mounts the same PVC.
- **Reclaim policy** matters: `Delete` (kind's default) destroys the storage with the PVC —
  irreversible. `Retain` keeps it. And deleting a *Deployment* never deletes its PVC.

**Clean up when you're done** (frees the namespace for the next lecture):
```bash
kubectl delete ns notes-api
```

---

*Next: **the three probes** (`startupProbe`, `readinessProbe`, `livenessProbe`). Watch the
survival demo closely and you'll catch a gap: the replacement Pod reports `Running` — and gets traffic
— a few seconds *before* the app has finished loading `notes.json` off the PVC and can actually answer.
**`Running` is not the same as `Ready`.** That's the next pain.*
