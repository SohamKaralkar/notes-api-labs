# TITLE: ConfigMaps & Secrets: config that lives outside the image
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

step "Put the settings card on the shelf FIRST"
say "One image, many cafés. Code is baked into the image; config is the card you slot in from outside."
run 'cat manifests/00-config.yaml'
say "Read it: a ConfigMap (log_level, greeting) for plain settings, a Secret (api_key) for the sensitive one."
run 'kubectl apply -f manifests/00-config.yaml'
say "They do NOTHING yet — inert data sitting in the cluster's database. Nothing reads them until a Pod references them."

step "Deploy the app that READS the card"
say "This is v0.2.0. Its env block reaches out and grabs LOG_LEVEL + GREETING from the ConfigMap, API_KEY from the Secret."
run 'kubectl apply -f manifests/10-notes-api.yaml -f manifests/20-ingress.yaml'
run 'kubectl rollout status deploy/notes-api --timeout=90s'
say "Fresh Pod boots and reads the current values at start — no rollout restart needed. Now prove config drives the app:"
wait_for notes.localhost / "notes-api running" "notes.localhost -> the ConfigMap greeting drives GET / (THE PAYOFF — pause here)"
say "That 'notes-api running' came from the ConfigMap, not the image. Change the ConfigMap, the page changes — no rebuild."

step "The reveal: base64 is ENCODING, not encryption"
say "Look at what the cluster actually stored for the Secret — gibberish, feels safe."
run 'kubectl get secret notes-secret -o "jsonpath={.data.api_key}" ; echo'
say "It isn't safe. Unfold it with one command that's on every laptop — no key, no special tool:"
run 'kubectl get secret notes-secret -o "jsonpath={.data.api_key}" | base64 -d ; echo'
say "sk-DEMO-12345. Anyone who can 'get secrets' here can do exactly this. NEVER commit a Secret with a real value."
note "Real protection is RBAC on secrets + encryption-at-rest + an external secrets manager — not the word 'Secret'."

step "The Secret gates writes — prove it both ways"
say "The Secret isn't decoration — the running app checks it on every write. First POST with NO key:"
run 'curl -s -o /dev/null -w "HTTP %{http_code}\n" -X POST -H "Host: notes.localhost" -H "Content-Type: application/json" -d "{\"text\":\"no key\"}" http://localhost:8080/notes'
say "401 — the gate held. Now send the key the Secret holds:"
run 'curl -s -X POST -H "Host: notes.localhost" -H "X-API-Key: sk-DEMO-12345" -H "Content-Type: application/json" -d "{\"text\":\"with key\"}" http://localhost:8080/notes'
say "The header matched the Secret's value, so the gate opened and the note was created."

step "BREAK IT — env vars freeze (this is the lesson)"
say "You can SEE the config arrive at boot — the app prints its LOG_LEVEL once, the instant it starts:"
run 'kubectl logs -l app=notes-api --tail=-1 | grep LOG_LEVEL'
say "That 'info' came from the ConfigMap. Hold onto 'read once at start.' Now change the log level in the RUNNING ConfigMap — patched directly so the change is on screen, no editor to fumble in:"
run 'kubectl patch configmap notes-config --type merge -p "{\"data\":{\"log_level\":\"debug\"}}"'
run 'kubectl get configmap notes-config -o "jsonpath={.data.log_level}" ; echo'
say "The ConfigMap really says debug now. But look at what the running process actually has:"
run 'kubectl exec deploy/notes-api -- env | grep LOG_LEVEL'
say "ConfigMap says debug, Pod says info — is Kubernetes broken? Ask the class BEFORE you answer."
say "No. Env was copied into the process at execve() and Linux gives no syscall to rewrite a live process's env. Env vars FREEZE."
run 'kubectl rollout restart deployment/notes-api'
run 'kubectl rollout status deployment/notes-api --timeout=90s'
run 'kubectl exec deploy/notes-api -- env | grep LOG_LEVEL'
say "The re-born process read the current value at ITS execve(). If an env var and its ConfigMap disagree, you never restarted."
note "The other failure: reference a key that doesn't exist and the Pod won't start — CreateContainerConfigError. Missing fails LOUDLY at boot; stale fails SILENTLY until restart."

step "BONUS — mount the SAME config as FILES, and watch it FLOW (env froze; files don't)"
say "Env froze because Linux copies it once at execve(). A mounted ConfigMap is different — the kubelet keeps the files in sync. Same notes-config + notes-secret, now ALSO mounted as files. No app change."
run 'kubectl apply -f manifests/11-notes-api-filemount.yaml'
run 'kubectl rollout status deploy/notes-api --timeout=90s'
say "Each KEY became a FILE — the kubelet projects the ConfigMap as a little directory:"
run 'kubectl exec deploy/notes-api -- ls /etc/notes-config'
say "Read the SAME setting two ways on ONE pod — the env var and the mounted file agree right now:"
run 'kubectl exec deploy/notes-api -- env | grep LOG_LEVEL'
run 'kubectl exec deploy/notes-api -- cat /etc/notes-config/log_level; echo'
say "Now change the ConfigMap and DO NOT restart — watch which one moves."
run 'kubectl patch configmap notes-config --type merge -p "{\"data\":{\"log_level\":\"trace\"}}"'
say "The kubelet re-syncs mounted files within ~a minute; we poll the file until it flips (up to ~90s):"
run 'for i in $(seq 1 45); do [ "$(kubectl exec deploy/notes-api -- cat /etc/notes-config/log_level 2>/dev/null)" = "trace" ] && break; sleep 2; done; echo "file synced after ~$((i*2))s"'
say "Same pod, same ConfigMap — the FILE flowed, but the ENV is still frozen from boot:"
run 'kubectl exec deploy/notes-api -- cat /etc/notes-config/log_level; echo'
run 'kubectl exec deploy/notes-api -- env | grep LOG_LEVEL'
note "The mounted FILE flipped to trace with no restart; the ENV var stayed frozen at its boot value. Env-freeze vs files-flow, proven live on one Pod."
say "Rule: env vars for simple 12-factor config; a volume mount when you want reload-on-change and the app re-reads the file. (A subPath mount is the exception — it does NOT update.)"
