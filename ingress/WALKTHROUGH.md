# Ingress: one door for the whole cluster

**Do this yourself.** Every step has the command to run, the output you should see, and a
plain-English "what just happened". If your output matches, you understood it. Take your time.

> **Before you start**, run the one-time setup if you haven't: `bash cluster/create-cluster.sh`.
> It creates the cluster *and* installs the ingress controller for you (a cluster arrives with its
> ingress controller already set up — you don't install one per app). Quick check it's ready:
> ```bash
> kubectl get ingressclass nginx   # should show:  nginx   (installed by setup)
> ```
> If that errors, run `bash cluster/create-cluster.sh` first.

---

## The idea first (read this once)

You have an app running inside the cluster. The problem: **nobody outside can reach it.**

Imagine a building with many rooms. The expensive way to let visitors in is to cut a separate
outside door for every room. The sane way is **one front door** with a **receptionist** who reads
where each visitor wants to go and sends them down the right hallway.

That receptionist is called an **Ingress controller** (you installed it in setup — it's one nginx
Pod). The note you hand the receptionist that says *"send visitors for `notes.localhost` to the
notes-api room"* is called an **Ingress object**. You write one of those per app.

**One door. Many rooms.** Keep that picture in mind. Now let's build it.

---

## Step 1 — put the app on the cluster

Everything in this lecture lives in the `notes-api` namespace — set it once so you never type `-n`:

```bash
kubectl create namespace notes-api 2>/dev/null || true
kubectl config set-context --current --namespace=notes-api
```

Now deploy the app and wait for it:

```bash
kubectl apply -f manifests/00-notes-api.yaml
kubectl rollout status deploy/notes-api --timeout=90s
kubectl get pods
```

**You should see** (after ~10–20 seconds — it pulls the image from GHCR the first time):
```
deployment.apps/notes-api created
service/notes-api created
deployment "notes-api" successfully rolled out
NAME                         READY   STATUS    RESTARTS   AGE
notes-api-xxxxxxxxxx-xxxxx   1/1     Running   0          15s
```

**What just happened:** you deployed the app. `1/1 Running` means the Pod is up. But it's only
reachable *inside* the cluster right now — prove that to yourself. There is no door yet:

```bash
curl -s -o /dev/null -w "HTTP %{http_code}\n" -H "Host: notes.localhost" http://localhost:8080/
```
**You should see:**
```
HTTP 404
```
A 404, or nothing useful. **That's the point** — no front door exists. Let's open one.

---

## Step 2 — add the one Ingress object (the front door opens)

Look at the rule first — it's short:
```bash
cat manifests/10-ingress.yaml
```
Read it as a sentence: *"for host `notes.localhost`, any path, send it to the `notes-api` Service
on port 80."* Now apply it and reach your app **from your own terminal**:

```bash
kubectl apply -f manifests/10-ingress.yaml
curl -H 'Host: notes.localhost' http://localhost:8080/
```

**You should see:**
```
ingress.networking.k8s.io/notes-api created
notes-api — try GET /notes or POST /notes with {"text":"..."}
```
*(If you get a `404` for the first second or two, wait and run the `curl` again — the controller
takes a moment to load the new rule. The live demo waits for exactly this, so you never see a
scary transient 404.)*

**What just happened:** you added **one** small YAML object and your app went from
cluster-only to reachable from your laptop. You didn't change the app or its Service at all — the
Ingress just added a routing rule for the receptionist to follow.

---

## Step 3 — prove it's the real app (write and read a note)

```bash
curl -s -X POST -H "Host: notes.localhost" -H "Content-Type: application/json" \
  -d "{\"text\":\"first note through ingress\"}" http://localhost:8080/notes
```
**You should see:**
```
{"id":1,"text":"first note through ingress"}
```
Now read it back:
```bash
curl -s -H "Host: notes.localhost" http://localhost:8080/notes
```
**You should see:**
```
[{"id":1,"text":"first note through ingress"}]
```
**What just happened:** a real request travelled your laptop → front door → the app → back. This
is the whole point of Ingress.

---

## Step 4 — BREAK IT (this is where you really learn)

The Pod is Running, the app is fine, the Ingress exists. Watch what **one wrong letter** does —
`notez` instead of `notes`:

```bash
curl -s -o /dev/null -w "HTTP %{http_code}\n" -H "Host: notez.localhost" http://localhost:8080/
```
**You should see:**
```
HTTP 404
```

**Now think:** the Pod is Running, the app is fine, the Ingress exists — so **why 404?**

Because the receptionist read the host `notez.localhost`, looked through its notes, found **no rule
that matches it**, and turned you away. Your request never reached the app. It died at the front
desk because no note named that room.

Prove exactly that with two commands:
```bash
# 1. Who answered? "Server: nginx" + 404 = the controller's own default backend, not your app.
curl -sv -H "Host: notez.localhost" http://localhost:8080/ 2>&1 | head -n 15
# 2. What host is the Ingress ACTUALLY configured for? Compare it to what you sent.
kubectl get ingress notes-api -o "jsonpath={.spec.rules[*].host}"
```
**Command 1 shows** the connection trace, then a response whose status line is `HTTP/1.1 404 Not
Found` and whose headers include `Server: nginx` — the **controller's own default backend** replying.
The request never reached a backend at all.

**Command 2 shows:**
```
notes.localhost
```
*(jsonpath prints no trailing newline, so your prompt lands on the same line — that's normal.)*

You sent `notez.localhost`. One letter off, no rule matches, 404. **This is the #1 Ingress bug in
real life:** compare *configured host* vs *host you sent*.

> **404 vs 503 — remember the difference:**
> - **404** = no rule matched your host/path. The request never reached a backend. *(what you just saw)*
> - **503** = a rule matched, but the app behind it has no ready Pods. Different problem — check
>   `kubectl get endpoints notes-api`; if it's empty, it's an app problem, not an Ingress problem.

---

## Step 5 — one door, many rooms (add a second app)

The whole point of a front door is that it serves *many* rooms. Add a second tiny app and route to
it — **not** with a second Ingress or a second load balancer, but a **second rule on the same
Ingress object**:

```bash
kubectl apply -f manifests/20-helloworld.yaml
kubectl rollout status deploy/helloworld --timeout=90s
kubectl apply -f manifests/21-ingress-with-helloworld.yaml

curl -H 'Host: notes.localhost' http://localhost:8080/     # still your app
curl -H 'Host: hello.localhost' http://localhost:8080/     # the new app
```
**You should see:**
```
notes-api — try GET /notes or POST /notes with {"text":"..."}
hello from helloworld
```
*(Again, give the controller a couple of seconds to load the new rule before the `hello.localhost`
curl answers.)*

**What just happened:** two apps, **one** controller, **one** Ingress object with two rules, and
**zero** extra load balancers. That's why we don't give every app its own — one front door serves
them all.

---

## What you learned (say this out loud — it's a real interview answer)

- An **Ingress controller** is the running proxy (one per cluster) — the receptionist with the address.
- An **Ingress object** is just a routing rule (host/path → Service) — a note for the receptionist.
- Routing happens by **Host header**, then path.
- **Wrong host → 404** from the controller; the fix is comparing the host you *sent* to the host the
  Ingress is *configured for*.
- To add an app, you add a **rule**, not a new load balancer.

**Clean up when you're done** (frees the namespace for the next lecture):
```bash
kubectl delete ns notes-api
```

---

*Next: **ConfigMaps & Secrets.** Right now the app's settings are baked into the image; next
you'll pull them out so you can change them without rebuilding anything.*
