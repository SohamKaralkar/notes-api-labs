#!/usr/bin/env bash
# install-argocd.sh — install Argo CD into the LOCAL teaching cluster, pinned.
#
# ┌─ PROD SAFETY ───────────────────────────────────────────────────────────────┐
# │ Every cluster command is PINNED to --context kind-local-cluster ($KC). This  │
# │ script can NOT touch your prod cluster, whatever kubectl currently points at.│
# │ It refuses to run if that local context doesn't exist.                       │
# └─────────────────────────────────────────────────────────────────────────────┘
#
# Usage: bash install-argocd.sh
# Idempotent — safe to re-run.
set -uo pipefail

CTX="kind-local-cluster"
KC="kubectl --context $CTX"
VERSION="v3.4.5"                       # pinned (never 'stable' — reproducible for every student)
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INSTALL_URL="https://raw.githubusercontent.com/argoproj/argo-cd/${VERSION}/manifests/install.yaml"

die() { printf '\033[31m%s\033[0m\n' "$*"; exit 1; }
say() { printf '\033[1m==>\033[0m %s\n' "$*"; }

# Find the local cluster. On a teaching machine it may live in its OWN kubeconfig so
# everyday kubectl can stay pointed at a real cluster; students have it in the default
# one, where this is a no-op. If we can't PROVE we're local, we stop.
TEACHING_KUBECONFIG="${TEACHING_KUBECONFIG:-$HOME/.kube/test-teaching.yaml}"
if ! kubectl config get-contexts -o name 2>/dev/null | grep -qx "$CTX"; then
  if [ -f "$TEACHING_KUBECONFIG" ] \
     && KUBECONFIG="$TEACHING_KUBECONFIG" kubectl config get-contexts -o name 2>/dev/null | grep -qx "$CTX"; then
    export KUBECONFIG="$TEACHING_KUBECONFIG"
  fi
fi
kubectl config get-contexts -o name 2>/dev/null | grep -qx "$CTX" \
  || die "refusing: context '$CTX' not found (current: $(kubectl config current-context 2>/dev/null || echo none)).
        This installs ONLY into the local kind cluster.
        try:  export KUBECONFIG=$TEACHING_KUBECONFIG
        or :  bash cluster/create-cluster.sh"
docker info >/dev/null 2>&1 || die "Docker isn't running."

say "installing Argo CD ${VERSION} into namespace 'argocd' (this pulls several images — 1-3 min)"
$KC create namespace argocd --dry-run=client -o yaml | $KC apply -f - >/dev/null
# NOTE: --server-side is REQUIRED here, not a style choice. Plain `kubectl apply` stores the
# whole manifest in the last-applied-configuration annotation, which is capped at 256KB, and
# Argo CD's ApplicationSet CRD is bigger than that:
#   CustomResourceDefinition "applicationsets.argoproj.io" is invalid:
#   metadata.annotations: Too long: may not be more than 262144 bytes
# Server-side apply keeps field ownership on the API server instead, so there's no annotation.
$KC apply --server-side --force-conflicts -n argocd -f "$INSTALL_URL" >/dev/null \
  || die "argocd install failed"

# argocd-server serves HTTPS by default; behind ingress-nginx that's a redirect loop / 502.
# Tell it to speak plain HTTP so the ingress can front it. (Prod: terminate TLS at the ingress.)
say "setting server.insecure=true so the UI works behind ingress-nginx"
$KC -n argocd patch configmap argocd-cmd-params-cm --type merge \
  -p '{"data":{"server.insecure":"true"}}' >/dev/null
$KC -n argocd rollout restart deploy argocd-server >/dev/null

say "waiting for Argo CD to come up"
# NB: do NOT use `wait --for=condition=Ready pods --all` here. The rollout restart above
# leaves the OLD argocd-server pod Terminating, `--all` selects it too, and a dying pod
# never turns Ready — so the wait times out even though the install is fine.
# Deployment "Available" / rollout status track the NEW revision and ignore the old pods.
$KC -n argocd wait --for=condition=Available deploy --all --timeout=300s >/dev/null 2>&1 \
  || die "Argo CD deployments did not become Available — check: kubectl -n argocd get pods"
$KC -n argocd rollout status statefulset/argocd-application-controller --timeout=300s >/dev/null 2>&1 \
  || die "argocd-application-controller did not come up — check: kubectl -n argocd get pods"

say "exposing the UI at http://argocd.localhost:8080"
$KC apply -f "$HERE/manifests/10-argocd-ingress.yaml" >/dev/null

# The initial admin password lives in a Secret — base64, which is ENCODING, not encryption.
PW=""
for _ in $(seq 1 30); do
  PW="$($KC -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' 2>/dev/null | base64 -d 2>/dev/null)"
  [ -n "$PW" ] && break; sleep 2
done

echo
printf '\033[32m✅ Argo CD is ready.\033[0m\n'
echo "   UI:       http://argocd.localhost:8080"
echo "   username: admin"
echo "   password: ${PW:-<run: kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d>}"
echo
echo "   Next: point it at YOUR fork — edit repoURL in manifests/20-application.yaml, then:"
echo "         kubectl apply -f manifests/20-application.yaml"
