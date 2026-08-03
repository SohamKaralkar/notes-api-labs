#!/usr/bin/env bash
# doctor.sh — check YOUR Argo CD lab setup and tell you exactly what to fix.
#
# Run this until everything is green, BEFORE class. Every ✗ prints the fix.
#
#   bash argocd/doctor.sh                 # figures out your GitHub username via gh
#   bash argocd/doctor.sh <your-username> # if you don't have the gh CLI
#
# This is the LAB doctor (your two repos, your token, your Argo CD).
# For the cluster itself — Docker, the node, ingress — use cluster/doctor.sh.
#
# PROD SAFETY: every cluster command is pinned to the local kind context. This
# script only ever READS; it changes nothing, anywhere.
set -uo pipefail

CTX="kind-local-cluster"
APP_REPO="notes-application"
GITOPS_REPO="notes-gitops"
KC="kubectl --context $CTX"

# The local teaching cluster may live in its own kubeconfig.
TEACHING_KUBECONFIG="${TEACHING_KUBECONFIG:-$HOME/.kube/test-teaching.yaml}"
if ! kubectl config get-contexts -o name 2>/dev/null | grep -qx "$CTX"; then
  if [ -f "$TEACHING_KUBECONFIG" ] \
     && KUBECONFIG="$TEACHING_KUBECONFIG" kubectl config get-contexts -o name 2>/dev/null | grep -qx "$CTX"; then
    export KUBECONFIG="$TEACHING_KUBECONFIG"
  fi
fi

if [ -t 1 ]; then
  B=$'\033[1m'; R=$'\033[0m'; RED=$'\033[31m'; GRN=$'\033[32m'; YEL=$'\033[33m'; DIM=$'\033[2m'
else B=; R=; RED=; GRN=; YEL=; DIM=; fi

PASS=0; PROB=0; SKIP=0
ok()   { printf '  %s✓%s %s\n' "$GRN" "$R" "$1"; PASS=$((PASS+1)); }
bad()  { printf '  %s✗%s %s\n' "$RED" "$R" "$1"; PROB=$((PROB+1)); }
fix()  { printf '      %s→ %s%s\n' "$YEL" "$1" "$R"; }
skip() { printf '  %s·%s %s\n' "$DIM" "$R" "$1"; SKIP=$((SKIP+1)); }
hdr()  { printf '\n%s%s%s\n' "$B" "$1" "$R"; }

printf '%s%s Argo CD lab — setup check %s\n' "$B" "🔄" "$R"

# ---------------------------------------------------------------- who are you
OWNER="${1:-${GITHUB_OWNER:-}}"
HAVE_GH=0
if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
  HAVE_GH=1
  [ -n "$OWNER" ] || OWNER="$(gh api user --jq .login 2>/dev/null)"
fi

hdr "You"
if [ -n "$OWNER" ]; then
  ok "GitHub user: $OWNER"
else
  bad "don't know your GitHub username"
  fix "install + log in:  gh auth login"
  fix "or pass it:        bash argocd/doctor.sh <your-github-username>"
fi
[ "$HAVE_GH" = 1 ] && ok "gh CLI logged in (can check your repos automatically)" \
  || skip "gh CLI not logged in — GitHub checks will be manual (see the notes below)"

# ------------------------------------------------------------------- cluster
hdr "Your cluster"
if kubectl config get-contexts -o name 2>/dev/null | grep -qx "$CTX"; then
  ok "context '$CTX' exists"
  if $KC get nodes --no-headers 2>/dev/null | grep -q ' Ready'; then
    ok "cluster is up and the node is Ready"
  else
    bad "cluster '$CTX' is not responding"
    fix "start Docker, then:  bash cluster/create-cluster.sh"
  fi
else
  bad "no '$CTX' context — the course cluster isn't set up"
  fix "bash cluster/create-cluster.sh"
fi

if $KC get ingressclass nginx >/dev/null 2>&1; then
  ok "ingress controller installed"
else
  bad "ingress-nginx missing — nothing will answer on localhost:8080"
  fix "bash cluster/create-cluster.sh"
fi

# ------------------------------------------------------------------- argo cd
hdr "Argo CD"
if $KC get ns argocd >/dev/null 2>&1; then
  NOTREADY="$($KC -n argocd get pods --no-headers 2>/dev/null | grep -cv ' Running ')"
  TOTAL="$($KC -n argocd get pods --no-headers 2>/dev/null | wc -l | tr -d ' ')"
  if [ "${TOTAL:-0}" -gt 0 ] && [ "${NOTREADY:-1}" -eq 0 ]; then
    ok "Argo CD is running ($TOTAL/$TOTAL pods)"
  else
    bad "Argo CD installed but $NOTREADY of $TOTAL pods aren't Running"
    fix "give it a minute, then:  kubectl -n argocd get pods"
    fix "still stuck?             bash argocd/install-argocd.sh   (safe to re-run)"
  fi
  code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 -H 'Host: argocd.localhost' http://localhost:8080/ 2>/dev/null)"
  if [ "$code" = "200" ]; then ok "UI reachable at http://argocd.localhost:8080"
  else bad "UI not answering (got HTTP ${code:-none})"; fix "bash argocd/install-argocd.sh"; fi
else
  bad "Argo CD is not installed"
  fix "bash argocd/install-argocd.sh    (takes 1-3 min the first time)"
fi

# -------------------------------------------------------------- your 2 repos
hdr "Your two repos"
if [ "$HAVE_GH" = 1 ] && [ -n "$OWNER" ]; then
  for r in "$APP_REPO" "$GITOPS_REPO"; do
    if gh repo view "$OWNER/$r" --json name >/dev/null 2>&1; then
      ok "$OWNER/$r exists"
    else
      bad "$OWNER/$r does not exist"
      fix "open https://github.com/SohamKaralkar/$r  →  Use this template  →  name it exactly '$r'"
    fi
  done

  # the pipeline file must be there, or nothing ever builds
  if gh api "repos/$OWNER/$APP_REPO/contents/.github/workflows/ci.yml" >/dev/null 2>&1; then
    ok "$APP_REPO has .github/workflows/ci.yml"
  else
    bad "$APP_REPO has no .github/workflows/ci.yml — nothing will build"
    fix "you probably created the repo from the wrong template, or used Fork instead of"
    fix "'Use this template'. Recreate it from https://github.com/SohamKaralkar/$APP_REPO"
  fi
else
  skip "can't check your repos without gh — confirm by eye that these exist:"
  fix "https://github.com/${OWNER:-<you>}/$APP_REPO"
  fix "https://github.com/${OWNER:-<you>}/$GITOPS_REPO"
fi

# ------------------------------------------------------------------ the token
hdr "The token (the one manual step)"
if [ "$HAVE_GH" = 1 ] && [ -n "$OWNER" ]; then
  if gh secret list -R "$OWNER/$APP_REPO" 2>/dev/null | grep -q '^GITOPS_TOKEN'; then
    ok "GITOPS_TOKEN is set in $APP_REPO"
  else
    bad "GITOPS_TOKEN is missing in $APP_REPO — CI cannot write to your gitops repo"
    fix "1. https://github.com/settings/personal-access-tokens/new"
    fix "   Repository access: Only select repositories → $GITOPS_REPO"
    fix "   Permissions → Contents → Read and write   (NOT Administration)"
    fix "2. https://github.com/$OWNER/$APP_REPO/settings/secrets/actions/new"
    fix "   Name it exactly: GITOPS_TOKEN"
  fi
else
  skip "can't check the secret without gh — confirm GITOPS_TOKEN exists at:"
  fix "https://github.com/${OWNER:-<you>}/$APP_REPO/settings/secrets/actions"
fi

# --------------------------------------------------- did you point it at YOU?
hdr "Pointing Argo CD at your repo"
REPO_URL=""
if [ "$HAVE_GH" = 1 ] && [ -n "$OWNER" ]; then
  REPO_URL="$(gh api "repos/$OWNER/$GITOPS_REPO/contents/argocd/application.yaml" --jq .content 2>/dev/null \
              | base64 -d 2>/dev/null | grep -m1 'repoURL:' | sed 's/.*repoURL: *//')"
fi
if [ -n "$REPO_URL" ]; then
  case "$REPO_URL" in
    *YOUR-GITHUB-USERNAME*)
      bad "application.yaml still says YOUR-GITHUB-USERNAME"
      fix "edit argocd/application.yaml in your $GITOPS_REPO and set:"
      fix "  repoURL: https://github.com/$OWNER/$GITOPS_REPO.git" ;;
    *"$OWNER/$GITOPS_REPO"*)
      ok "application.yaml points at your own repo" ;;
    *)
      bad "application.yaml points somewhere unexpected: $REPO_URL"
      fix "set it to: https://github.com/$OWNER/$GITOPS_REPO.git" ;;
  esac
else
  skip "couldn't read argocd/application.yaml from your $GITOPS_REPO"
  fix "check its repoURL says https://github.com/${OWNER:-<you>}/$GITOPS_REPO.git"
fi

# ------------------------------------------------- the Application (optional)
hdr "The Application (only after you start the lab)"
if $KC -n argocd get application notes-api >/dev/null 2>&1; then
  S="$($KC -n argocd get application notes-api -o jsonpath='{.status.sync.status}' 2>/dev/null)"
  H="$($KC -n argocd get application notes-api -o jsonpath='{.status.health.status}' 2>/dev/null)"
  ok "Application 'notes-api' exists — sync=${S:-?} health=${H:-?}"
  [ "$S" = "Unknown" ] && fix "sync=Unknown usually means Argo CD can't read the repo — is repoURL right, and the repo public?"
else
  skip "no Application yet — that's step B1 of the lab, not a setup problem"
fi

# ----------------------------------------------------------------- summary
echo
if [ "$PROB" -eq 0 ]; then
  printf '%s%s ✓ %d checks passed%s' "$B" "$GRN" "$PASS" "$R"
  [ "$SKIP" -gt 0 ] && printf ' %s(%d skipped)%s' "$DIM" "$SKIP" "$R"
  printf '\n%s  You are ready for class.%s\n' "$GRN" "$R"
  exit 0
else
  printf '%s%s %d problem(s)%s — fix the %s✗%s lines above, then run this again.\n' \
    "$B" "$RED" "$PROB" "$R" "$RED" "$R"
  printf '  %s(%d passed%s)\n' "$DIM" "$PASS" "$([ "$SKIP" -gt 0 ] && echo ", $SKIP skipped")$R"
  exit 1
fi
