# TITLE: The three probes: readiness, liveness, startup
#
# The live demo, beat by beat. Played by demo.sh (which defines
# step/say/note/run/wait_for and guards the cluster context). Commands here match
# verify.sh / TEACH.md exactly. Edit freely — it's just a list of beats.
#
# DSL:  step "title"  -> banner + pause     say "text" -> narration (no pause)
#       run 'cmd'      -> show cmd, pause, run, print output
#       wait_for host path needle "label"   -> retry curl through controller reload lag
#
# NOTE ON -w: FLOW.md stages Demo A/B with `kubectl get ... -w` watches for drama, but
#   a -w watch BLOCKS FOREVER — it would hang the demo. So this script mirrors what
#   verify.sh actually does: non-blocking gets after a short sleep (endpoints before/after,
#   RESTARTS after the liveness clock). The live `-w` option is flagged in a say each time.
#   No beat ever runs a blocking watch.

step "Point kubectl at the app's namespace"
say "Everything in this lecture lives in the notes-api namespace — set it once so we never type -n."
run 'kubectl config set-context --current --namespace=notes-api'

step "'1/1 Running' is a lie — stand up v0.4.0 and look at it"
say "For ten lectures you read 1/1 Running as 'the app is fine'. Today I show you it's a lie: Running answers a question you never asked."
run 'kubectl apply -f manifests/00-config.yaml -f manifests/05-pvc.yaml'
run 'kubectl apply -f manifests/10-notes-api.yaml -f manifests/20-ingress.yaml'
run 'kubectl rollout status deploy/notes-api --timeout=120s'
run 'kubectl get pod -l app=notes-api'
say "1/1 Running, RESTARTS 0. But Running means only 'a process exists' — a kernel fact wearing an application fact's clothes."
say "Ship a v2 that reads a 200MB cache for 30s on boot: process execs -> Running -> Service adds its IP -> first customer gets a 500, for 30s, while the column still says Running."
say "Right now it genuinely serves — that's our healthy baseline, the thing we're about to break two different ways."
wait_for notes.localhost / "notes-api" "notes.localhost -> the greeting: it IS serving right now (healthy baseline)"

step "The fix has a name: a probe"
say "A restaurant host doesn't seat you the second the kitchen lights turn on — he calls back: 'ready to take orders?' and seats you only when the kitchen says yes."
say "That recurring question is a probe: a periodic check the kubelet runs against your container, on a schedule you set, whose ANSWER DRIVES AN ACTION."
note "The kubelet can ask four ways: httpGet (2xx/3xx = pass), tcpSocket, exec (exit 0), grpc. We use httpGet everywhere because notes-api speaks HTTP."
say "A probe turns 'a process is running' into 'the app SAYS it can serve.'"

step "Three probes, three jobs (the core — draw the board here)"
say "There isn't one probe — there are three, and they look identical in YAML. The only thing that separates them is what the cluster DOES when the answer is no."
say "Readiness: 'can I serve NOW?' Fail -> your IP is pulled from the Service's endpoints. No traffic. The container is NEVER touched — keeps memory, connections, PVC. The gentle one."
say "Liveness: 'am I wedged?' Fail enough times -> the kubelet KILLS the container, a fresh one is born from the image, RESTARTS ticks. The violent one."
say "Startup: 'have I finished booting?' While it runs, the other two are PAUSED. First success -> it switches off forever. It shields a slow boot from being killed by liveness."
run 'kubectl get deploy notes-api -o yaml | grep -A4 -iE "startupProbe|readinessProbe|livenessProbe"'
say "Three blocks, near-identical shape. Same YAML, opposite consequences on failure. That difference IS the whole topic."

step "The memory hook (say it, make them repeat it)"
note "Readiness gates traffic. Liveness gates life."
say "This is the single most-asked Kubernetes health question in interviews. Get it backwards and you either send traffic to a not-ready Pod, or restart-loop a healthy-but-busy one."
say "Words are cheap — let me SHOW you. Same app, two failures, two completely different outcomes."

step "Demo A — kill readiness: leaves traffic, does NOT restart (gentle)"
say "notes-api is Ready only while /data/ready exists. Delete it and readiness starts failing — a real, reversible failure I toggle by hand."
say "In class you'd run 'kubectl get endpoints notes-api -w' in a second terminal to watch this live; here we just get it before and after."
run 'kubectl get endpoints notes-api'
say "The Service is routing to that Pod IP right now. Watch it vanish when readiness flips (2 fails x 3s ~ 6s)."
run 'kubectl exec "$(kubectl get pod -l app=notes-api -o "jsonpath={.items[0].metadata.name}")" -- rm -f /data/ready'
run 'sleep 6; kubectl get pod -l app=notes-api'
note "0/1 — but STATUS is Running and RESTARTS is still 0. The container was NEVER touched. That zero is the entire personality of readiness."
run 'kubectl get endpoints notes-api'
say "The Pod's IP is gone from the Service: no traffic reaches it, yet it keeps its memory, its connections, its PVC. It just stopped being a place traffic goes."
run 'kubectl exec "$(kubectl get pod -l app=notes-api -o "jsonpath={.items[0].metadata.name}")" -- touch /data/ready'
run 'sleep 5; kubectl get pod -l app=notes-api'
run 'kubectl get endpoints notes-api'
say "Put the file back and it rejoins in seconds. A transient problem pulled traffic CLEANLY and reversed itself — nothing killed, nothing lost."

step "Demo B — break liveness: restart, then self-heal (violent)"
say "POST /admin/break (Secret-gated with the API key from the Config lab) deletes the HEALTH_FILE, so /healthz starts returning 500."
run 'curl -s -X POST -H "Host: notes.localhost" -H "X-API-Key: sk-DEMO-12345" http://localhost:8080/admin/break'
say "Liveness checks /healthz every 10s; after 3 misses (~30s) the kubelet kills the container. In class you'd watch with 'kubectl get pod -l app=notes-api -w'."
say "We WAIT for RESTARTS to tick (realistically ~30-60s — depends where in the 10s probe cycle the break lands). Same Pod — same name, IP, node, PVC — only the CONTAINER INSIDE is replaced. Restart != delete."
wait_restarts app=notes-api
note "RESTARTS ticked 0 -> 1: liveness RESTARTED the container. And it's 1/1 again — the reborn container re-touched HEALTH_FILE on boot, so /healthz went green on its own."
run 'kubectl describe pod -l app=notes-api | grep -A1 Liveness'
say "The reason is always written down in describe -> Events ('Liveness probe failed: ... 500'), never a mystery. Now confirm it's actually serving health again through the front door:"
wait_for notes.localhost /healthz "ok" "container self-healed after restart (/healthz ok)"

step "The foot-gun: liveness must never check a dependency (the money point)"
say "The seductive idea: 'my liveness probe should be thorough — let it check the database too.' It feels responsible. It's a time bomb."
say "Several replicas, one database, liveness checks the DB. The DB hiccups for 30s — a failover. Now EVERY replica fails liveness at once, EVERY replica is killed at once, EVERY replica restarts into the same sick database."
say "You just turned a 30s partial blip into a full outage — and a restarting fleet is HARDER on a recovering DB, not easier. A local restart can't fix a remote dependency."
note "Liveness checks only itself — cheap, local, no dependencies. Dependency checks go in readiness. That's why notes-api points liveness at /healthz (a local file) and never at /ready."
say "This one question separates people who've run production from people who've read about it."

step "Close the loop, open the next (-> the Rolling-updates lab)"
say "You walked in trusting 1/1 Running. You walk out with three probes that make Ready mean 'the app can actually serve' — and you can trigger each effect on demand and read the reason out of describe."
say "The hook for next time: when you ship v0.5.0 with 'kubectl set image', the Deployment swaps Pods one batch at a time — and it uses each new Pod's Ready condition to decide whether to keep going."
say "So what happens when the new image is broken and never goes Ready? Does the rollout stop, or grind forward and take the service down? That's the Rolling-updates lab — probes weren't a side-quest, they're the signal the whole deployment machinery runs on."
