# L09 — ConfigMaps & Secrets: config that lives outside the image

**Do this yourself.** Every step has the command to run, the output you should see, and a
plain-English "what just happened". If your output matches, you understood it. Take your time.

> **Before you start**, the cluster is already set up from `bash cluster/create-cluster.sh` — that
> one command built the cluster *and* installed the ingress controller and metrics-server, so you
> don't install anything today. Quick check it's ready:
> ```bash
> kubectl get ingressclass nginx   # should show:  nginx   (installed by setup)
> ```
> If that errors, run `bash cluster/create-cluster.sh` first.

---

## The idea first (read this once)

Your app has settings — a log level, a greeting, an API key. Right now those are **baked into the
image.**

Picture a coffee machine shipped to a chain of cafés. The metal, the pump, the heating element are
**identical** in every café. Nobody builds a *new machine* just to make the coffee stronger. What
changes per café is a little **settings card** you slot in the side: how strong, how hot, what
greeting shows on the screen.

Now feel the pain of *not* having that card. It's 2:14 AM, you're on call, and you want to flip the
log level from `info` to `debug` for thirty seconds. But that setting is soldered to the board. To
change it you edit the source, **rebuild the image, reload it, re-point the Deployment, apply, wait
for the rollout** — fifteen minutes for a one-line change you'll revert by morning.

**One machine. A settings card poured in from outside.** That's the whole idea. The machine is your
**code, in the image.** The card is your **config.** Code baked in, config poured in at deploy time.

Kubernetes gives you two objects for that card: a **ConfigMap** (a named bag of key-value pairs) for
plain settings, and a **Secret** for sensitive ones. Let's wire them in.

---

## Step 1 — put the settings card on the shelf FIRST

```bash
kubectl config set-context --current --namespace=notes-api   # so you don't type -n every time
kubectl create namespace notes-api 2>/dev/null || true

cat manifests/00-config.yaml          # read the card + the sealed envelope before applying
kubectl apply -f manifests/00-config.yaml
```

**You should see:**
```
configmap/notes-config created
secret/notes-secret created
```

**What just happened:** you created a **ConfigMap** (`log_level`, `greeting`) and a **Secret**
(`api_key`). But here's the thing to get straight — **they do nothing yet.** The values landed in
the cluster's database and are just *sitting there*, like a settings card dropped in a drawer instead
of slotted into the machine. Nothing reads them until a Pod references them. That's next.

---

## Step 2 — deploy the app that READS the card

```bash
kubectl apply -f manifests/10-notes-api.yaml -f manifests/20-ingress.yaml
kubectl rollout status deploy/notes-api --timeout=90s
```

**You should see:**
```
deployment "notes-api" successfully rolled out
```

**What just happened:** this is v0.2.0 of the app, and its `env:` block reaches out and grabs the
config — `LOG_LEVEL` and `GREETING` from the ConfigMap, `API_KEY` from the Secret. No `rollout
restart` needed: the Pod you just created boots *fresh*, so it reads the current values at start.
Nothing in the image knows the words `info` or `notes-api running` — those arrive from the cluster.
**You changed what the app reads without changing the thing that runs it.**

---

## Step 3 — prove the config actually drives the app

Two objects on the shelf are just theory until they *do* something. The greeting drives `GET /`; the
API key gates `POST /notes`.

```bash
curl -H 'Host: notes.localhost' http://localhost:8080/
```
**You should see:**
```
notes-api running — try GET /notes
```
That `notes-api running` came from the **ConfigMap**, not the image. Change the ConfigMap and the
page changes — no rebuild. Now watch the **Secret** gate a write. First without the key:

```bash
curl -s -o /dev/null -w '%{http_code}' -X POST -H 'Host: notes.localhost' \
  -H 'Content-Type: application/json' -d '{"text":"no key"}' http://localhost:8080/notes
```
**You should see:**
```
401
```
Now send the key the Secret holds:
```bash
curl -s -X POST -H 'Host: notes.localhost' -H 'X-API-Key: sk-DEMO-12345' \
  -H 'Content-Type: application/json' -d '{"text":"with key"}' http://localhost:8080/notes
```
**You should see:**
```
{"id":1,"text":"with key"}
```
**What just happened:** the key in your header matched the value the Secret holds, so the gate
opened. The Secret isn't decoration — it's the credential the running app checks on every write.

---

## Step 4 — the reveal: base64 is encoding, not encryption

This is the two seconds that change how you treat secrets forever. Look at what the cluster
*actually* stored:

```bash
kubectl get secret notes-secret -o jsonpath='{.data.api_key}' ; echo
```
**You should see:**
```
c2stREVNTy0xMjM0NQ==
```
Gibberish — feels safe. It isn't. Unfold it with one command that's on every laptop:
```bash
kubectl get secret notes-secret -o jsonpath='{.data.api_key}' | base64 -d ; echo
```
**You should see:**
```
sk-DEMO-12345
```
**What just happened:** the "sealed envelope" was just folded paper. **base64 is a reversible text
encoding, not a cipher** — no key, no special tool. Anyone who can `get secrets` in this namespace
can do exactly what you just did. That's why you **never** commit a Secret with a real value, public
repo *or* private. Real protection is RBAC on secrets, encryption-at-rest, and an external secrets
manager — not the word "Secret."

---

## Step 5 — BREAK IT (this is where you really learn)

You can *see* the config arrive at boot — the app prints its `LOG_LEVEL` once, the instant it starts:

```bash
kubectl logs -l app=notes-api --tail=-1 | grep LOG_LEVEL
```
**You should see:**
```
[boot] notes-api starting — LOG_LEVEL=info
```
That word `info` came from the cluster. Hold onto *"read once at start."* Now do the bug on purpose:
edit the log level in the **running** ConfigMap.

```bash
kubectl edit configmap notes-config       # change log_level: info → log_level: debug, save
kubectl get configmap notes-config -o jsonpath='{.data.log_level}' ; echo
```
**You should see:**
```
debug
```
The ConfigMap really changed. Now look at what the **running process** actually has:
```bash
kubectl exec deploy/notes-api -- env | grep LOG_LEVEL
```
**You should see:**
```
LOG_LEVEL=info
```

**Now think:** the ConfigMap says `debug`, the Pod says `info` — **is Kubernetes broken?**

No. The Python process was *born* with `LOG_LEVEL=info` copied into its memory at `execve()`. Linux
gives you no syscall to rewrite a live process's environment, so the kubelet — which *did* notice the
change — has no way to reach in and update it, and it won't kill your Pod over one edit. **Env vars
freeze.** The coffee machine copied the old card onto its screen at power-on; swapping the card
mid-brew changes nothing until you power-cycle it. The only fix is to re-birth the Pod:

```bash
kubectl rollout restart deployment/notes-api
kubectl rollout status  deployment/notes-api
kubectl exec deploy/notes-api -- env | grep LOG_LEVEL
```
**You should see:**
```
LOG_LEVEL=debug
```
The fresh process read the current value at *its* `execve()`. This is the bug a junior loses
forty-five minutes to and a senior fixes in thirty seconds: compare what the *ConfigMap* says, what
the *running Pod* says, and *how it's consumed*. If they disagree and it's an env var, the answer is
almost always **"you never restarted."**

> **The other failure, so you know both:** reference a key that *doesn't exist* (a typo like
> `log_levl`) and the Pod won't start at all — it sits in **`CreateContainerConfigError`**, and
> `kubectl describe pod` names the missing key. A *missing* value fails **loudly** at boot; a *stale*
> value fails **silently** until you restart. Opposite symptoms — recognise both.

---

## What you learned (say this out loud — it's a real interview answer)

- A **ConfigMap** is a named bag of non-secret key-value pairs; a **Secret** is the same shape for
  sensitive values. Both are **inert data** until a Pod references them.
- You wire them in with **`valueFrom` / `configMapKeyRef` / `secretKeyRef`** — and `name:` must match
  what your code reads (`os.environ.get("LOG_LEVEL")`), **case and all**.
- The **same image ships everywhere** and behaves differently by injecting config, not by rebuilding
  — that's the Twelve-Factor rule: *store config in the environment, not the code.*
- **Env vars freeze:** they're read once at `execve()` and can't change in a live process, so a
  ConfigMap edit does nothing until **`kubectl rollout restart`**. (Mount config as a *file* instead
  and it updates live — files flow.)
- A default **Secret is base64 — encoding, not encryption.** `base64 -d` reverses it instantly, so
  never commit one with a real value.

**Clean up when you're done** (frees the namespace for the next lecture):
```bash
kubectl delete ns notes-api
```

---

*Next: **L10 — Volumes & PersistentVolumeClaims.** Config now survives outside the image — but post a
note, run the `rollout restart` you just learned, then `GET /notes`: **empty.** The notes live in a
plain Python list inside the one Pod, so every restart erases them. Next you give a Pod storage that
outlives its own death.*
