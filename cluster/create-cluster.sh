#!/usr/bin/env bash
# Create the course cluster and install its ingress controller + metrics-server.
# One command -> a ready-to-use cluster. Deletes any existing kind clusters first
# (an old course cluster is the wrong shape, and two clusters at once exhaust the
# kernel's inotify limits and wedge kind).
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if ! docker info >/dev/null 2>&1; then
  echo "❌ Docker isn't running. Start Docker (Docker Desktop) and re-run."; exit 1
fi

CLUSTERS="$(kind get clusters 2>/dev/null || true)"
if [ -n "$CLUSTERS" ]; then
  echo "This will DELETE these existing kind clusters:"
  for c in $CLUSTERS; do echo "    - $c"; done
  printf "Proceed? [y/N] "; read -r ans
  case "$ans" in y|Y) ;; *) echo "Aborted."; exit 1 ;; esac
  for c in $CLUSTERS; do kind delete cluster --name "$c" >/dev/null 2>&1 || true; done
fi

echo "==> creating cluster..."
kind create cluster --config "$HERE/kind-config.yaml"

echo "==> installing the ingress controller (one per cluster)..."
kubectl apply -f https://raw.githubusercontent.com/kubernetes/ingress-nginx/controller-v1.11.3/deploy/static/provider/kind/deploy.yaml
kubectl wait -n ingress-nginx --for=condition=ready pod \
  --selector=app.kubernetes.io/component=controller --timeout=180s

echo "==> installing metrics-server (needed for L13 'kubectl top' + L14 autoscaling)..."
kubectl apply -f https://github.com/kubernetes-sigs/metrics-server/releases/download/v0.7.2/components.yaml
# kind's kubelet serves a self-signed cert, so metrics-server must skip TLS verify or it scrapes nothing:
kubectl patch deploy metrics-server -n kube-system --type=json \
  -p='[{"op":"add","path":"/spec/template/spec/containers/0/args/-","value":"--kubelet-insecure-tls"}]'
kubectl -n kube-system rollout status deploy/metrics-server --timeout=180s

echo
echo "✅ cluster 'local-cluster' is ready — ingress controller + metrics-server installed."
echo "   Reach apps at:  curl -H 'Host: notes.localhost' http://localhost:8080/   (no port-forward)"
echo "   If it breaks:   bash cluster/doctor.sh        (--fix repairs · --rebuild = clean cluster)"
echo "   Next: open the first lecture folder's WALKTHROUGH.md (see STUDENT.md for the order) and start."
