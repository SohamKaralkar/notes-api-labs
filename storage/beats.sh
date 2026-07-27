# TITLE: PersistentVolumes & PVCs: storage that outlives the Pod
#
# The live demo, beat by beat. Played by demo.sh (which defines
# step/say/note/run/wait_for and guards the cluster context). Commands here match
# TEACH.md / verify.sh exactly. Edit freely — it's just a list of beats.
#
# DSL:  step "title"  -> banner + pause     say "text" -> narration (no pause)
#       run 'cmd'      -> show cmd, pause, run, print output
#       wait_for host path needle "label"   -> retry curl through controller reload lag

step "Point kubectl at the namespace, carry the config forward"
say "Everything lives in the notes-api namespace — set it once so we never type -n."
run 'kubectl config set-context --current --namespace=notes-api'
say "Nothing new here — the ConfigMap + Secret the app still reads for its settings and API key."
run 'kubectl apply -f manifests/00-config.yaml'

step "Meet the cloakroom — the StorageClass the cluster ships with"
say "Before you claim storage, read the house rules. You never wrote this — it came with the cluster."
run 'kubectl get storageclass'
say "Three facts, each bites later: provisioner local-path makes a directory on the node; reclaim policy Delete destroys storage with the claim; binding mode WaitForFirstConsumer explains the next beat."

step "Hand in the claim ticket ALONE — it just sits there"
say "Read the PVC as a sentence: I claim 1Gi, read-write by one node, from the standard class, ticket name notes-data. No Pod yet."
run 'kubectl apply -f manifests/05-pvc.yaml'
run 'kubectl get pvc notes-data'
say "Pending. No volume, no capacity. It is NOT broken — this is WaitForFirstConsumer working as designed."
say "The storage is node-local, so the cloakroom waits to learn which node the Pod lands on before making the coat. A lone PVC on this class is SUPPOSED to be Pending."

step "Hand over the ticket — the consumer makes the coat appear"
say "The Deployment (v0.3.0) sets DATA_DIR=/data, mounts a volume there, and sources it from the notes-data PVC. Look at the three lines that are new versus the earlier lab:"
run 'cat manifests/10-notes-api.yaml | grep -A6 volumeMounts'
run 'kubectl apply -f manifests/10-notes-api.yaml -f manifests/20-ingress.yaml'
run 'kubectl rollout status deploy/notes-api --timeout=90s'
run 'kubectl get pvc notes-data'
say "Bound. The scheduler placed the Pod, the provisioner made a real directory and wrote a PV, the binder paired them, the kubelet mounted it. Binding is triggered by the CONSUMER, not the claim."
say "The controller needs a second to load the Ingress rule — we WAIT for it, so you never flash a scary transient 404."
wait_for notes.localhost / "notes-api" "the front door is open — the app answers through ingress"

step "THE PAYOFF — write a note, kill the Pod on purpose, the note lives"
say "Write a note. It lands in /data/notes.json on the mounted volume (POST needs the API key)."
run 'curl -s -X POST -H "Host: notes.localhost" -H "X-API-Key: sk-DEMO-12345" -H "Content-Type: application/json" -d "{\"text\":\"survive me\"}" http://localhost:8080/notes'
say "Now do the destructive thing — delete the exact Pod that handled it. A whiteboard-wipe, on purpose."
run 'kubectl delete pod -l app=notes-api'
run 'kubectl rollout status deploy/notes-api --timeout=90s'
say "Read it back from a COMPLETELY different Pod. The old process is gone — fresh container, fresh Python, fresh disposable whiteboard."
wait_for notes.localhost /notes "survive me" "the note SURVIVED kubectl delete pod (THE PAYOFF — pause here)"
say "Why is it still here? The new Pod presented the same ticket and got the same coat — mounted the same PVC, read the same /data/notes.json. The bytes never lived in the container. Your app is finally stateful."

step "Prove the coat is real — the bytes are on the node's disk"
say "The volume isn't a metaphor. Follow the PVC to its PV, to the directory on the node, and cat the file. The kind node is itself a Docker container named local-cluster-control-plane."
run 'PV=$(kubectl get pvc notes-data -o "jsonpath={.spec.volumeName}"); HOST_PATH=$(kubectl get pv "$PV" -o "jsonpath={.spec.hostPath.path}"); docker exec local-cluster-control-plane sh -c "cat \"$HOST_PATH/notes.json\""'
say "A file, on a disk, exactly like every database you've ever used. On this kind build the node path is under .spec.hostPath.path — not .spec.local.path, which other provisioners use."

step "BREAK IT — delete the PVC, the data is gone"
say "Pod is Running, the app is fine. Watch what deleting the CLAIM does — reclaim policy is Delete."
say "Real-life gotcha first: you CANNOT delete a PVC while a Pod mounts it — the pvc-protection finalizer blocks it (the delete just hangs on 'Terminating'). Release it by scaling the app to zero."
run 'kubectl scale deploy/notes-api --replicas=0'
run 'kubectl delete pvc notes-data --timeout=90s'
say "Gone — reclaim policy Delete destroyed the underlying volume WITH the claim. Now bring the app back:"
run 'kubectl scale deploy/notes-api --replicas=1'
say "The new Pod names a claim that no longer exists — give it a few seconds, it cannot start:"
run 'kubectl get pod -l app=notes-api'
say "Stuck. Ask the class WHERE to look before you explain — same reflex every time:"
run 'kubectl describe pod -l app=notes-api | grep -iE "persistentvolumeclaim|unbound|not found|FailedScheduling" | tail -4'
say "Events: persistentvolumeclaim \"notes-data\" not found. Stuck Pod -> describe -> Events. That is the reflex."
say "Fix: re-create the PVC. But the old data is LOST — Delete destroyed the storage with the claim."
run 'kubectl apply -f manifests/05-pvc.yaml'
run 'kubectl rollout status deploy/notes-api --timeout=90s'
note "Irreplaceable data? Set the PV reclaimPolicy: Retain. And deleting a Deployment never deletes its PVC."
