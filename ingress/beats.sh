# TITLE: Ingress: one door for the whole cluster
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

step "Put the app on the cluster"
say "One door, many rooms. The app is a room inside the building — nobody outside can reach it yet."
run 'kubectl apply -f manifests/00-notes-api.yaml'
run 'kubectl rollout status deploy/notes-api --timeout=90s'
run 'kubectl get pods'
say "1/1 Running = the Pod is up. But it's only reachable INSIDE the cluster. Prove it — there's no door yet:"
run 'curl -s -o /dev/null -w "HTTP %{http_code}\n" -H "Host: notes.localhost" http://localhost:8080/'
say "404 / nothing useful. That's the point — no front door exists. Let's open one."

step "Read the Ingress rule, then open the front door"
run 'cat manifests/10-ingress.yaml'
say "Read it as a sentence: for host notes.localhost, any path, send it to the notes-api Service on port 80."
run 'kubectl apply -f manifests/10-ingress.yaml'
say "The controller needs a second to load the new rule — we WAIT for it, so you never show a scary transient 404."
wait_for notes.localhost / "notes-api" "notes.localhost -> the app greeting (THE PAYOFF — pause here)"

step "Prove it's a real app — write a note, read it back"
run 'curl -s -X POST -H "Host: notes.localhost" -H "Content-Type: application/json" -d "{\"text\":\"first note through ingress\"}" http://localhost:8080/notes'
run 'curl -s -H "Host: notes.localhost" http://localhost:8080/notes'
say "A real request travelled laptop -> front door -> app -> back. That's the whole point of Ingress."

step "BREAK IT — one wrong letter in the host (notez, not notes)"
say "Pod is Running, the app is fine, the Ingress exists. Watch what ONE wrong letter does."
run 'curl -s -o /dev/null -w "HTTP %{http_code}\n" -H "Host: notez.localhost" http://localhost:8080/'
say "404. Ask the class WHY before you explain: the receptionist found no rule for notez.localhost and turned it away."
run 'curl -sv -H "Host: notez.localhost" http://localhost:8080/ 2>&1 | head -n 15'
say "Server: nginx + 404 = the controller's OWN default backend — not your app. The request never reached a backend."
run 'kubectl get ingress notes-api -o "jsonpath={.spec.rules[*].host}"'
say "Configured host = notes.localhost; we sent notez.localhost. Compare configured-vs-sent — the #1 Ingress bug in real life."
note "404 = no rule matched the host/path.  503 = a rule matched but the app has no Ready Pods. Different problems."

step "One door, many rooms — add a SECOND app to the SAME Ingress"
say "The point of a front door is that it serves many rooms — with a second RULE, not a second load balancer."
run 'kubectl apply -f manifests/20-helloworld.yaml'
run 'kubectl rollout status deploy/helloworld --timeout=90s'
run 'kubectl apply -f manifests/21-ingress-with-helloworld.yaml'
wait_for notes.localhost / "notes-api" "notes.localhost STILL -> notes-api"
wait_for hello.localhost / "hello from helloworld" "hello.localhost -> helloworld (second rule, same controller)"
say "Two apps, one controller, one Ingress object with two rules, zero extra load balancers. That's why we don't give each app its own."
