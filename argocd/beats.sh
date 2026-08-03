# TITLE: Argo CD: your cluster deploys itself from Git
#
# The live demo, beat by beat. Played by demo.sh (which defines
# step/say/note/run/wait_for AND guards the cluster context to kind-local-cluster).
# Commands match TEACH.md / WALKTHROUGH.md.
#
# NEEDS: `gh` logged in, Argo CD installed (the demo installs it if missing), and
#        YOUR two repos: notes-application (code+CI) and notes-gitops (what runs).
#        The CI beat needs .github/workflows/ci.yml present in notes-application.
#
# DSL:  step "title" -> banner + pause    say "text" -> narration (no pause)
#       run 'cmd'     -> show cmd, pause, run, print output
#       wait_for host path needle "label" -> retry curl through controller reload lag

OWNER="${OWNER:-SohamKaralkar}"

# NB: these MUST be set here, at beats.sh top level — NOT inside a `run '...'`.
# demo.sh's run() does `eval "$cmd" | sed ...`, and the left side of a pipeline is a
# SUBSHELL: anything assigned in there is gone by the next beat, and demo.sh runs with
# `set -u`, so the next reference aborts with "unbound variable". Top-level assignments
# live in the parent shell, which the subshell inherits.
GITOPS="${GITOPS:-/tmp/demo-notes-gitops}"
APP="${APP:-/tmp/demo-notes-application}"
# A unique marker per run, so the "is my change live?" check cannot pass on the
# PREVIOUS run's text (a green tick with nothing happening is worse than a failure).
MARK="build-$(date +%H%M%S)"

step "The pain: CI built the image… and then nothing happened"
say "In the CI lecture your pipeline built, tested and published an image. Then it sat in the registry, because a HUMAN still had to run kubectl or helm. And ask the room: what is running right now, and who changed it last? The cluster cannot tell you."
run 'kubectl get deploy -A --no-headers 2>/dev/null | head -5'
say "The cluster stores WHAT is running — never who meant it, or why. Today we fix both with one idea: write the desired state in Git and let a robot keep the cluster matching it."

# ─────────────────────────────────────────────────────────────────────────────
# CI HALF. These four beats exist because this lecture replaces the separate CI
# lecture: students have never seen a pipeline. Teach what CI *is* before you
# watch one run, and end on the cliffhanger that motivates the whole CD half.
# ─────────────────────────────────────────────────────────────────────────────
step "CI · 1 — what a pipeline actually IS: event -> runner -> steps"
say "Before we automate the deploy, automate the BUILD. A pipeline is three words: an EVENT (a push to main), a RUNNER (a fresh throwaway machine GitHub gives you), and STEPS (the commands you would have typed yourself). Nothing more mystical than that."
run 'gh api repos/'"$OWNER"'/notes-application/contents/.github/workflows/ci.yml --jq .content | base64 -d | grep -nE "^on:|^  push:|^jobs:|runs-on:|^      - name:" | head -20'
say "Read the step names aloud — that IS the pipeline: check out, work out the image path, build, smoke-test, log in, push, then two steps that hand off to CD. A human used to do every one of those."

step "CI · 2 — THE GATE: the test runs BEFORE the push"
say "This is the single most important line in continuous integration, and most people miss it. Look at the ORDER of the steps."
run 'gh api repos/'"$OWNER"'/notes-application/contents/.github/workflows/ci.yml --jq .content | base64 -d | grep -nE "Smoke-test|curl -fsS|Push both tags"'
say "The container is started and curled BEFORE anything is published. If /healthz does not answer, the job stops and NOTHING reaches the registry."
note "That ordering is the difference between 'CI runs my tests' and 'CI is a GATE'. A broken image cannot reach the registry to be deployed by accident. Break the app on purpose and the pipeline goes red at the smoke-test — the artifact never exists."

step "CI · 3 — two tags, and only ONE is safe to deploy"
run 'gh api repos/'"$OWNER"'/notes-application/contents/.github/workflows/ci.yml --jq .content | base64 -d | grep -nE "docker push|IMAGE=|GITHUB_SHA"'
say "Every build is pushed twice: once tagged with the commit SHA, once as latest. The SHA tag is IMMUTABLE — it means exactly this code, forever. latest is a moving pointer."
note "Ask the class what 'latest' means. The answer is 'latest as of WHEN?' — you cannot roll back to it, reproduce it, or say what is running. You deploy SHAs. latest is for humans poking around."

step "CI · 4 — the pipeline is green… and NOTHING is deployed"
say "The build passed. The image is in the registry, tested and labelled. Now go look at the cluster."
run 'kubectl get deploy -A --no-headers 2>/dev/null | head -5'
note "Your new version is nowhere. That is not a bug — that is exactly where CI's job ENDS: 'a trustworthy artifact exists'. Getting it RUNNING is a different problem, with a different name: CD. Everything from here is the second half."

step "Make sure Argo CD is running (installs pinned v3.4.5 if missing)"
run 'kubectl -n argocd get deploy argocd-server >/dev/null 2>&1 && echo "Argo CD already installed" || bash install-argocd.sh'
say "Argo CD runs INSIDE the cluster. That matters later: nothing outside ever needs cluster credentials."

step "Log in to the UI — and meet an old friend, base64"
say "The first password sits in a Secret. Remember the Config lecture: base64 is ENCODING, not encryption. Here is that lesson used for real."
run 'kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath="{.data.password}" | base64 -d; echo'
note "Open http://argocd.localhost:8080 — user 'admin', that password. Keep the UI on screen: it draws this whole lecture live."

step "TWO repos: one says what to BUILD, the other what to RUN"
say "This is the shape real teams deploy with. notes-application holds the code and the pipeline. notes-gitops holds the manifests — and Argo CD watches THAT one."
run 'for r in notes-gitops notes-application; do d=/tmp/demo-$r; [ -d "$d/.git" ] || git -c credential.helper="!gh auth git-credential" clone -q "https://github.com/'"$OWNER"'/$r" "$d"; git -C "$d" fetch -q origin main && git -C "$d" reset -q --hard origin/main; done; echo "app:    $APP"; ls "$APP"; echo; echo "gitops: $GITOPS"; ls "$GITOPS/apps/notes-api"'
say "Three ordinary YAML files — Deployment, Service, Ingress. Nothing new. What IS new is their status: from now on that folder is the authority. To change the cluster you change that file."
run 'grep -n "replicas:\|image:" "$GITOPS/apps/notes-api/deployment.yaml"'

step "Subscribe Argo CD to the GitOps repo — the Application"
say "One object, read as a sentence: keep the apps/notes-api folder of THIS repo, on branch main, running in the notes-api namespace of THIS cluster. Four fields: which repo, which folder, which branch, which namespace."
say "Start from a clean slate so you SEE the state Argo CD reports before it is allowed to touch anything."
run 'kubectl -n argocd delete application notes-api --ignore-not-found --wait=true >/dev/null 2>&1; kubectl delete ns notes-api --ignore-not-found --wait=true >/dev/null 2>&1; echo "clean slate — no Application, no namespace"'
run 'grep -vE "^\s*#|^\s*$" manifests/20-application.yaml'
run 'sed "s#repoURL: .*#repoURL: https://github.com/'"$OWNER"'/notes-gitops.git#" manifests/20-application.yaml | kubectl apply -f -'
run 'kubectl -n argocd get application notes-api'
say "SYNC STATUS: OutOfSync. Argo CD read Git, compared it to the cluster, found nothing running — and changed NOTHING. It is telling you the truth and waiting for permission."

step "Press Sync by hand — see what 'sync' actually means"
say "Sync = apply the difference between Git and the cluster. Do it once by hand so the word means something concrete."
run 'kubectl -n argocd patch application notes-api --type merge -p "{\"operation\":{\"sync\":{\"revision\":\"main\"}}}"'
run 'sleep 12; kubectl -n argocd get application notes-api'
run 'kubectl -n notes-api get pods,svc,ingress'
wait_for notes.localhost / "notes-api" "notes.localhost -> deployed from Git, with NO kubectl apply (pause here)"
say "You never ran kubectl apply. A folder in Git became a running app. THAT is GitOps."

step "Turn on automation — auto-sync and self-heal"
say "Pressing Sync is still a human in the loop. Two switches remove them: automated applies Git changes as they land, selfHeal undoes anything that drifts from Git."
run 'kubectl -n argocd patch application notes-api --type merge -p "{\"spec\":{\"syncPolicy\":{\"automated\":{\"prune\":true,\"selfHeal\":true}}}}"'
say "From here Git is not a suggestion — it is enforced."

step "The short link: change GITOPS, and the cluster follows"
say "First the simple half of the loop. Edit the manifest directly — no code, no CI — just to prove Git drives the cluster."
run 'sed -i.bak "s/replicas: 1/replicas: 3/" "$GITOPS/apps/notes-api/deployment.yaml"; rm -f "$GITOPS/apps/notes-api/deployment.yaml.bak"; grep -n "replicas:" "$GITOPS/apps/notes-api/deployment.yaml"'
run 'git -C "$GITOPS" commit -aqm "scale notes-api to 3 replicas" && git -c credential.helper="!gh auth git-credential" -C "$GITOPS" push -q origin main && echo "pushed."'
say "Argo CD polls every ~3 minutes; production uses a webhook. In class we nudge it rather than watch a progress bar."
run 'kubectl -n argocd annotate application notes-api argocd.argoproj.io/refresh=hard --overwrite'
run 'sleep 20; kubectl -n notes-api get pods -l app=notes-api'
say "Three Pods. You deployed by typing git push — and the commit message is the deploy record, forever."

step "THE FULL LOOP: change the CODE and let the pipeline deploy it"
say "Now the real thing. We change Python in the OTHER repo. CI builds it, tests it, publishes it, and then writes the new tag into the gitops repo — and that commit is the deploy."
run 'bash demo-set-greeting.sh "$APP" "'"$MARK"'" && grep -n "return \"notes-api" "$APP/app/app.py"'
run 'git -C "$APP" commit -aqm "change the greeting" && git -c credential.helper="!gh auth git-credential" -C "$APP" push -q origin main && echo "pushed to notes-application."'
say "Watch the pipeline. Talk over it: build, smoke-test (the gate), push to GHCR tagged with the commit SHA, then check out notes-gitops and rewrite one line."
run 'echo "waiting for the new run to appear…"; for i in $(seq 1 15); do RID=$(gh run list -R '"$OWNER"'/notes-application -L1 --json databaseId,status --jq ".[0] | select(.status!=\"completed\") | .databaseId"); [ -n "$RID" ] && break; sleep 4; done; RID=${RID:-$(gh run list -R '"$OWNER"'/notes-application -L1 --json databaseId --jq ".[0].databaseId")}; echo "watching run $RID"; gh run watch "$RID" -R '"$OWNER"'/notes-application --exit-status --interval 10'
say "Now look at the OTHER repo — CI has committed there. This is the join between CI and CD that most people cannot explain."
run 'git -C "$GITOPS" pull -q; git -C "$GITOPS" log --oneline -2; grep -n "image:" "$GITOPS/apps/notes-api/deployment.yaml"'
run 'kubectl -n argocd annotate application notes-api argocd.argoproj.io/refresh=hard --overwrite'
wait_for notes.localhost / "$MARK" "notes.localhost -> YOUR code change ($MARK) is live, and nobody ran kubectl"
say "Code push to running cluster, no human touching Kubernetes. That is CI/CD."

step "BREAK IT — change the cluster by hand, like a junior at 2am"
say "Production feels slow. You panic and scale it directly, the way you have all course."
# NB: self-heal is FAST — measured ~2s. Scale and read in ONE command, or the revert
# lands before you press ENTER and the "it worked!" beat is lost.
run 'kubectl -n notes-api scale deploy notes-api --replicas=7 && kubectl -n notes-api get deploy notes-api'
say "Seven. It looks like it worked — ask the class whether it will LAST, then just read the same line again."

step "…who put it back?"
run 'kubectl -n notes-api get deploy notes-api'
run 'kubectl -n argocd get application notes-api'
say "Back to what Git says. Argo CD saw the cluster disagree with Git, called that drift, and healed it in about two seconds. Nobody undid it by hand."
note "Your manual change is GONE. To change the cluster you must change Git. Same lesson as the HPA overwriting kubectl scale — never fight a controller — but now it is a whole deployment philosophy: the cluster is a copy, Git is the original."

step "Undo a bad deploy — git revert IS your rollback button"
say "No console, no snapshot, no runbook. You revert the commit in the gitops repo and push. The cluster follows."
run 'git -C "$GITOPS" pull -q --ff-only && git -C "$GITOPS" revert --no-edit HEAD && git -c credential.helper="!gh auth git-credential" -C "$GITOPS" push -q origin main && echo "reverted and pushed."'
run 'kubectl -n argocd annotate application notes-api argocd.argoproj.io/refresh=hard --overwrite'
run 'sleep 20; kubectl -n notes-api get deploy notes-api'
say "Git history is your audit log AND your rollback button — the same log tells you what changed and lets you undo it."

step "Close the loop — and be honest about what Argo CD does NOT do"
note "Argo CD does NOT build images and does NOT invent tags. It only makes the cluster match Git. CI produces the image and writes the tag; that hand-off is the join between CI and CD."
say "And the security point people miss: Argo CD PULLS from Git, from inside the cluster. Your CI never holds cluster credentials — you are not handing every build robot a key to production."
say "But now nobody watches a deploy happen. The robot ships at 3am while you sleep. So how do you know it is actually healthy? That is the next lecture: observability."
