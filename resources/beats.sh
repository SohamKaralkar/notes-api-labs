# TITLE: Requests, limits, QoS
#
# The live demo, beat by beat. Played by demo.sh (which defines
# step/say/note/run/wait_for and guards the cluster context). Commands here match
# TEACH.md exactly. Edit freely — it's just a list of beats.
#
# DSL:  step "title"  -> banner + pause     say "text" -> narration (no pause)
#       run 'cmd'      -> show cmd, pause, run, print output
#       wait_for host path needle "label"   -> retry curl through controller reload lag

step "Point kubectl at the app's namespace"
say "Everything in this lecture lives in the notes-api namespace — set it once so we never type -n."
run 'kubectl config set-context --current --namespace=notes-api'

step "Put the app on the cluster — now with a resources block"
say "Same app as the Rolling-updates lab, but the manifest now carries requests {100m, 128Mi} and limits {500m, 256Mi}."
say "Requests = the seat the scheduler RESERVES. Limits = the cap the kernel ENFORCES. Reserve vs enforce — hold that sentence."
run 'kubectl apply -f manifests/'
run 'kubectl rollout status deploy/notes-api --timeout=120s'
say "The controller needs a second to load the Ingress rule — we WAIT for it, so you never show a scary transient 404."
wait_for notes.localhost / "notes-api" "notes.localhost -> the app is up and reachable (door open — pause here)"

step "Read back the QoS class Kubernetes stamped on you"
say "You never typed the word — Kubernetes DERIVES a class from your numbers. Read what it stamped:"
run 'kubectl get pod -l app=notes-api -o jsonpath="{.items[0].status.qosClass}"'
say "Burstable: some request is set but BELOW its limit. That one label decides who the kernel throws off first when the node is in trouble."
note "Guaranteed = requests == limits, both cpu+mem (last to die).  Burstable = a request below its limit (middle).  BestEffort = nothing set (first to die)."

step "kubectl top — what the Pod is actually USING right now"
say "requests/limits are the numbers you PROMISED. top is live usage, read through metrics-server — you don't install a meter per app."
say "First ~15s after a Pod starts, top may say 'metrics not available yet' — that's the meter warming up, not a failure. Give it a moment and re-run."
run 'kubectl top pod -l app=notes-api'

step "CPU over the limit — SAME work, just slower (throttled, never killed)"
say "CPU is COMPRESSIBLE. /work?n=2 does a FIXED amount of work and reports elapsed_ms — the work is nailed down, only the clock is free. Baseline at the deployed 500m limit (takes a moment):"
run 'curl -s --max-time 90 -H "Host: notes.localhost" "http://localhost:8080/work?n=2"'
say "Now strangle CPU to a tenth of a core — no code change, just tighten the cap:"
run 'kubectl set resources deployment/notes-api -c web --limits=cpu=100m'
run 'kubectl rollout status deploy/notes-api --timeout=120s'
wait_for notes.localhost / "notes-api" "new Pod serving after the roll (before we re-run the SAME work)"
run 'curl -s --max-time 90 -H "Host: notes.localhost" "http://localhost:8080/work?n=2"'
say "Same work, elapsed_ms roughly 5x bigger. No error, no restart — Pod stayed 1/1 Running. THAT is the sneaky bug: nothing turns red, latency just quietly craters."
say "Put the limit back before the next demo:"
run 'kubectl set resources deployment/notes-api -c web --limits=cpu=500m'
run 'kubectl rollout status deploy/notes-api --timeout=120s'

step "BREAK IT — memory over the limit (thrown off the train, exit 137)"
say "Now the INCOMPRESSIBLE one. /mem?mb=M allocates M real mebibytes and holds them. Limit is 256Mi — ask for 300, deliberately over. There is no memory throttle; the only lever is to kill."
wait_for notes.localhost / "notes-api" "app reachable after the reset roll (so /mem actually allocates, not a 502)"
run 'curl -s --max-time 35 -H "Host: notes.localhost" "http://localhost:8080/mem?mb=300"'
say "The connection just died mid-request — the container was killed. Ask the cluster WHY it died:"
run 'kubectl get pod -l app=notes-api -o jsonpath="{.items[*].status.containerStatuses[*].lastState.terminated.reason}"'
say "OOMKilled. Now read it the way you will at 2 a.m. — the exit code:"
run 'kubectl describe pod -l app=notes-api | grep -A3 "Last State"'
note "OOMKilled + exit 137 (=128+SIGKILL) = memory limit too small (or a leak). RESTARTS ticks for this AND for a liveness restart — only Last State tells them apart: OOMKilled vs Error."

step "The second break — a reservation no train can seat -> Pending"
say "You felt the conductor's cap (limits). Now break PLACEMENT (requests): demand a seat bigger than any machine. A request can't exceed its limit, so raise BOTH together."
run 'kubectl set resources deployment/notes-api -c web --requests=memory=1000Gi --limits=memory=1000Gi'
say "Recreate strategy: the old Pod terminates first, then the new one is born. Give it a few seconds — it settles to Pending, not Running:"
run 'kubectl get pod -l app=notes-api'
say "A Pending Pod is never a mystery — the reason sits in its Events, the same describe reflex as in earlier labs:"
run 'kubectl describe pod -l app=notes-api | grep -i "Insufficient memory"'
say "The booking office computed seats-minus-reserved, found far less than 1000Gi, and refused to seat it. Recover to a healthy Pod:"
run 'kubectl apply -f manifests/10-notes-api.yaml'
run 'kubectl rollout status deploy/notes-api --timeout=120s'
note "Requests reserve (scheduler, once at placement). Limits enforce (kernel, continuously via cgroups). CPU over-limit -> throttled; memory over-limit -> OOMKilled."
