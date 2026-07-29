# TITLE: Horizontal Pod Autoscaler
#
# The live demo, beat by beat. Played by demo.sh (which defines
# step/say/note/run/wait_for and guards the cluster context). Commands here match
# verify.sh / TEACH.md exactly. Edit freely — it's just a list of beats.
#
# DSL:  step "title"  -> banner + pause     say "text" -> narration (no pause)
#       run 'cmd'      -> show cmd, pause, run, print output
#       wait_for host path needle "label"   -> retry curl through controller reload lag

step "Point kubectl at the app's namespace"
say "Everything in this lecture lives in the notes-api namespace — set it once so we never type -n."
run 'kubectl config set-context --current --namespace=notes-api'

step "Put the app AND its autoscaler on the cluster"
say "Since an earlier lab the replica count has been a number we guessed once and pinned forever. Today a controller owns it instead — the Deployment ships with NO static replicas."
run 'kubectl apply -f manifests/00-config.yaml -f manifests/05-pvc.yaml'
run 'kubectl apply -f manifests/10-notes-api.yaml -f manifests/20-ingress.yaml'
run 'kubectl apply -f manifests/30-hpa.yaml'
run 'kubectl rollout status deploy/notes-api --timeout=90s'
say "The load we drive later hits /work THROUGH the front door — so let the controller load the ingress rule first, and never show a scary transient 404."
wait_for notes.localhost / "notes-api" "notes.localhost -> the app is live through the ingress (pause here)"

step "The three things that make autoscaling possible — then watch it hold the floor"
say "One: the HPA's eyes. It reads live CPU from metrics-server — the same source as kubectl top. No metrics-server, no autoscaling."
run 'kubectl top nodes'
say "Two: the denominator. The HPA scales on utilisation = CPU used / requests.cpu. No CPU request -> no fraction -> <unknown> -> it never scales. That's the hard reason the Resources lab came before the Autoscaling lab."
run 'grep -A6 resources manifests/10-notes-api.yaml'
say "Three: the target and the guardrails — hold each Pod near 50% CPU, never fewer than 3, never more than 10 (maxReplicas is the fuse on your cloud bill)."
run 'grep -E "min|max|averageUtilization" manifests/30-hpa.yaml'
say "Now read the live HPA. Give it ~30s so metrics register — CPU may read <unknown> for the first few seconds, that's normal."
run 'kubectl get hpa notes-api'
say "TARGETS 1%/50% at idle. The raw formula wants 1 Pod (ceil(3 x 1/50)=1), but minReplicas clamps it to 3. Holding the floor is a DECISION, not inaction — the HPA is already working."

step "THE RUSH — drive CPU load and watch the lanes open (the centrepiece)"
say "15 concurrent curls at /work?n=3 — the CPU-burning handler — looping so the load stays sustained. We start it in the BACKGROUND so this pane stays free to observe."
run 'S=/tmp/l14-load.on; : > "$S"; ( while [ -f "$S" ]; do for _ in $(seq 1 15); do curl -s --max-time 30 -H "Host: notes.localhost" "http://localhost:8080/work?n=3" >/dev/null 2>&1 & done; wait; done ) >/dev/null 2>&1 & echo $! > /tmp/l14-load.pid; echo "load ON (PID $(cat /tmp/l14-load.pid)) — 15 concurrent /work?n=3, looping. The stop beat is below."'
say "In real class you would watch it live in two extra panes: kubectl get hpa -w and kubectl get pods -l app=notes-api -w. Give it ~30-60s, then advance to snapshot the result."

step "Snapshot the scale-up — TARGETS blows past 50%, REPLICAS climbs toward max"
run 'kubectl get hpa notes-api'
say "Utilisation blew past 50%, so the HPA patched spec.replicas upward. It can jump most of the way to the ceiling in one cycle — don't memorise a staircase, remember the SHAPE: idle at the floor, load pushes up toward 10."
run 'kubectl get pods -l app=notes-api'
say "New Pods appeared, passed their readiness probe, and took traffic — automatically, with you touching nothing. That is the whole point."

step "Stop the rush — watch the lanes close back to the floor"
say "End the load. Scale UP is instant (being short-staffed hurts users NOW); scale DOWN waits out a stabilisation window — 5 minutes in production, shortened to 15s here so it's visible in one lesson."
run 'rm -f /tmp/l14-load.on; kill "$(cat /tmp/l14-load.pid 2>/dev/null)" 2>/dev/null; rm -f /tmp/l14-load.pid; echo "load OFF — the rush is over."'
say "Give it the ~15s scale-down window, then look: utilisation falls back toward 1%, the HPA recomputes desired=3, and drains the extra Pods away."
run 'kubectl get hpa notes-api'
run 'kubectl get deploy notes-api'
say "Floor -> up under load -> back to floor. That round trip is the entire elastic cycle, and it ran without one kubectl scale."

step "BREAK IT — add lanes by hand the way a junior does"
say "You see 3 Pods, decide you want 8, and reach for kubectl scale. Watch what happens."
run 'kubectl scale deployment notes-api --replicas=8'
run 'kubectl get deploy notes-api'
say "It LOOKS like it worked — 8 Pods coming up. You ran no other command. Now wait about 30 seconds and look again."

step "...30 seconds later — who scaled it back to 3?"
run 'kubectl get deploy notes-api'
say "Back to 3. Nobody undid it by hand. Ask the class WHO before you answer."
run 'kubectl get hpa notes-api'
say "The HPA. On its next ~15s cycle it read the low utilisation, computed desired=3, saw the Deployment sitting at 8, and patched it back to its own answer. Your kubectl scale and the HPA are two writers fighting over spec.replicas — and the HPA, running forever, always wins."
note "kubectl scale not sticking = there's an HPA. Fix by raising minReplicas or deleting the HPA — never by re-running kubectl scale. Never fight a controller; change what it wants, or remove it."
