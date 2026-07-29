# TITLE: Rolling updates: change every tyre without stopping the car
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

step "Put v0.5.0 on the cluster — 3 replicas, already serving"
say "The story: ghcr.io/sohamkaralkar/notes-api:0.5.0 is live, serving real people right now. Product wants 0.6.0. How do you swap the code on a car doing 70 — without stopping?"
run 'kubectl apply -f manifests/00-config.yaml -f manifests/05-pvc.yaml'
run 'kubectl apply -f manifests/10-notes-api.yaml -f manifests/20-ingress.yaml'
run 'kubectl rollout status deploy/notes-api --timeout=120s'
say "3 replicas — you can't roll a single tyre 'gradually'. That's what makes a roll mean something."
run 'kubectl get deploy notes-api -o "jsonpath={.spec.replicas}"'
wait_for notes.localhost /version "0.5.0" "starting version through the front door — 0.5.0"

step "Swap 0.5.0 -> 0.6.0 while the car keeps rolling"
say "In another terminal you'd hammer /version in a 0.5s loop to SEE the crossover — 0.5.0, a brief mix, then all 0.6.0. Here we do the deploy and wait for it to land."
note "The container is named 'web' — not the deployment. That's the field set image patches."
run 'kubectl set image deploy/notes-api web=ghcr.io/sohamkaralkar/notes-api:0.6.0'
say "set image returned INSTANTLY — it just wrote one field. The Deployment controller does the real roll in the background, waiting on each new Pod's readiness probe before removing an old one. Overlap, confirm, then remove."
run 'kubectl rollout status deploy/notes-api --timeout=120s'
wait_for notes.localhost /version "0.6.0" "the swap landed — /version now 0.6.0 (THE PAYOFF — pause here)"

step "Prove the zero-downtime guarantee, then read the revision history"
run 'kubectl get deploy notes-api -o "jsonpath={.status.readyReplicas}"'
say "3 Ready throughout the roll (briefly 4 if you catch the surge peak) — never 2, never 1, never 0. maxSurge:1 / maxUnavailable:0 = a full set of backends always, zero downtime at the Service layer."
run 'kubectl rollout history deploy/notes-api'
say "Revision 1 = the parked 0.5.0 ReplicaSet; revision 2 = 0.6.0, serving now. A Deployment owns ReplicaSets, not Pods — a change makes a NEW one and parks the old at zero. That parked rack is the whole trick behind rollback."

step "BREAK IT — roll to a tag that doesn't exist"
say "The #1 rollout failure on Earth: a tag that isn't there — a typo, a CI job that never pushed, a registry hiccup. Cause it on purpose."
run 'kubectl set image deploy/notes-api web=ghcr.io/sohamkaralkar/notes-api:0.6.0-nope'
say "kubectl is happy — 'image updated'. The tag is a lie. Give it a few seconds to try the pull, then look."
run 'kubectl get pods -l app=notes-api'
say "3 old Pods 1/1 Running + one new Pod stuck ImagePullBackOff. The bad image never pulls, so its container never starts, so it never goes Ready, so its IP never enters the endpoints."
wait_for notes.localhost /version "0.6.0" "the deploy 'failed' — yet STILL serving 0.6.0, zero outage"
say "maxUnavailable:0 is the hero: removing ANY good Pod would drop Ready below 3, which the rule forbids — so the controller removes NOTHING. The bad tyre spins loose in the mechanic's hand; the car keeps its four good ones on the road."
note "In CI, 'kubectl rollout status' exits NON-ZERO once progressDeadlineSeconds (60s) trips — the deploy step fails loudly instead of reporting a green deploy that secretly never happened. K8s does NOT auto-rollback; YOU recover."

step "RECOVER with one command"
say "The most important command in the lecture."
run 'kubectl rollout undo deploy/notes-api'
run 'kubectl rollout status deploy/notes-api --timeout=120s'
wait_for notes.localhost /version "0.6.0" "one command, back to a healthy 3/3 serving 0.6.0"
say "undo re-adopts the PREVIOUS revision's parked ReplicaSet — the 0.6.0 template already sitting at zero — and runs a normal roll back to it. No rebuild, no re-pull, no git revert. It works even when the registry, the build, or your Git history is gone."
