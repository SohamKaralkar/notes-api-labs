# TITLE: Helm: package the app, then install / upgrade / rollback it
#
# The live demo, beat by beat. Played by demo.sh (which defines
# step/say/note/run/wait_for AND guards the cluster context to kind-local-cluster).
# Commands here match TEACH.md / CONCEPTS-v2.md. Edit freely — it's just a list of beats.
#
# DSL:  step "title" -> banner + pause    say "text" -> narration (no pause)
#       run 'cmd'     -> show cmd, pause, run, print output
#       wait_for host path needle "label" -> retry curl through controller reload lag

step "Point kubectl at the app's namespace"
say "Everything lives in the notes-api namespace — set it once so we never type -n on kubectl."
run 'kubectl config set-context --current --namespace=notes-api'

step "There's no magic — render the chart LOCALLY first (no cluster touched)"
say "You've hand-edited notes-api's image tag in seven files. A chart pulls every knob into one values.yaml. Before installing anything, prove Helm just produces the manifests you already know:"
run 'helm template notes-api ./chart/notes-api | grep -E "image:|replicas:|host:"'
say "image, replicas, host — all filled from values.yaml. helm template ran on this laptop and touched nothing. Helm is a templating engine, not a black box."

step "Install the chart as a RELEASE"
say "One command replaces the four kubectl apply -f lines you used to type. The release name is how Helm remembers this install so it can upgrade and roll it back."
run 'helm install notes-api ./chart/notes-api -n notes-api'
run 'helm list -n notes-api'
say "NAME notes-api, REVISION 1, STATUS deployed. helm list is your inventory now: what's installed here and which app version."
run 'kubectl rollout status deploy/notes-api --timeout=90s'
wait_for notes.localhost / "notes-api" "notes.localhost -> the app is live, installed by Helm (pause here)"

step "Change ONE knob and upgrade — it rolls, exactly like the rolling-updates lab"
say "Product wants three copies. You don't open a file — you override one answer and re-run the merge."
run 'helm upgrade notes-api ./chart/notes-api --set replicaCount=3 -n notes-api'
run 'kubectl get pods -l app=notes-api'
say "A third Pod rolled in. Helm changed spec.replicas and let the Deployment do the ordinary rolling update — Helm drives machinery you already built."
run 'helm history notes-api -n notes-api'
say "REVISION 1 and 2, each timestamped. Helm kept the whole history for free."

step "One chart, TWO environments — the real reason Helm exists"
say "Dev and prod are the SAME chart. Only the answer sheet differs. values-prod.yaml lists just what changes: four replicas, warn logs, a prod host."
run 'cat chart/notes-api/values-prod.yaml'
run 'helm upgrade notes-api ./chart/notes-api -f chart/notes-api/values-prod.yaml -n notes-api'
run 'kubectl get deploy notes-api'
wait_for notes.prod.localhost / "notes-api" "notes.prod.localhost -> the prod front door answers (same chart, prod values)"
say "Four replicas, a prod host — and there's no second copy of the YAML to drift. One source of truth, many environments."

step "Undo instantly — rollback the whole release"
say "Say that prod upgrade was a mistake. Put the release back to revision 1 in one command."
run 'helm rollback notes-api 1 -n notes-api'
run 'helm history notes-api -n notes-api'
say "Rollback is itself a NEW revision, not an erase — the history stays honest and complete."
run 'kubectl get deploy notes-api'

step "BREAK IT — override a knob the chart doesn't have"
say "You want five replicas, and you type the obvious thing. Watch."
run 'helm upgrade notes-api ./chart/notes-api --set replicas=5 -n notes-api'
run 'kubectl get deploy notes-api'
say "STATUS deployed. Exit code zero. Still TWO Pods. No error. Ask the class what went wrong before you answer."

step "...find it the senior way — render it and READ the YAML"
run 'helm template notes-api ./chart/notes-api --set replicas=5 | grep -i replicas'
say "Still 2 — the wrong key was accepted and ignored."
run 'helm template notes-api ./chart/notes-api --set replicaCount=5 | grep -i replicas'
say "5. The chart's key is replicaCount, not replicas. Helm never checks that a --set key exists, so a wrong one lands where nothing reads it."
note "helm never validates --set keys. Render with helm template / --dry-run and READ the output before you ship. Same instinct as kubectl describe: don't assume, read what actually happened."

step "Close the loop, open the next (-> CI/Jenkins)"
say "You can now package an app, version it, ship it to any environment, and undo it — but you're still typing helm upgrade by hand. Next: a pipeline runs 'helm upgrade --install' for you on every commit. That's CI/CD — first GitHub Actions, then self-hosted with Jenkins."
