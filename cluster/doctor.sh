#!/usr/bin/env bash
# doctor.sh — diagnose (and optionally repair) the local teaching kind cluster.
#
# ┌─ PROD SAFETY ───────────────────────────────────────────────────────────────┐
# │ Every command that talks to a cluster is PINNED to --context kind-local-      │
# │ cluster (the $KC variable below). This script can NOT touch your prod cluster,│
# │ no matter what `kubectl config current-context` currently points at. Cluster  │
# │ delete/create acts on the kind cluster BY NAME (local-cluster), also context- │
# │ independent. Nothing here ever runs against whatever kubectl defaults to.     │
# └──────────────────────────────────────────────────────────────────────────────┘
#
# Usage:
#   bash doctor.sh              # DIAGNOSE only — read-only, safe. (default)
#   bash doctor.sh --fix        # diagnose, then apply safe repairs (asks before each)
#   bash doctor.sh --fix -y     # ...without asking (non-interactive)
#   bash doctor.sh --rebuild    # delete & recreate the local cluster (the reliable reset)
#
# What it checks: docker · inotify limits · disk pressure · SSD/USB kernel errors ·
# the kind context · apiserver/node · kube-proxy & CoreDNS health · ingress + metrics ·
# host port 8080 · stray extra clusters.
set -uo pipefail

# ---------- constants ----------
EXPECTED_CONTEXT="kind-local-cluster"
CLUSTER="local-cluster"
NODE="local-cluster-control-plane"
KC="kubectl --context $EXPECTED_CONTEXT"      # <-- the prod guard: pinned, never current-context
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
KIND_CONFIG="$HERE/kind-config.yaml"
INGRESS_URL="https://raw.githubusercontent.com/kubernetes/ingress-nginx/controller-v1.11.3/deploy/static/provider/kind/deploy.yaml"
METRICS_URL="https://github.com/kubernetes-sigs/metrics-server/releases/download/v0.7.2/components.yaml"

# ---------- colours ----------
if [ -t 1 ]; then
  B=$'\033[1m'; D=$'\033[2m'; R=$'\033[0m'
  RED=$'\033[31m'; GRN=$'\033[32m'; YEL=$'\033[33m'; CYN=$'\033[36m'
else B=; D=; R=; RED=; GRN=; YEL=; CYN=; fi

# ---------- args ----------
MODE=check; YES=0
for a in "$@"; do
  case "$a" in
    --fix)     MODE=fix ;;
    --rebuild) MODE=rebuild ;;
    -y|--yes)  YES=1 ;;
    -h|--help)
      sed -n '2,25p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown arg: $a (try --help)"; exit 2 ;;
  esac
done

# ---------- state + output helpers ----------
PASS=0; WARN=0; FAILN=0
ISSUES=""                                   # space-separated tags of detected problems
IS_LINUX=0; [ "$(uname -s)" = "Linux" ] && IS_LINUX=1
DOCKER_OK=0; CLUSTER_REACHABLE=0

ok()   { printf '  %s✓%s %s\n' "$GRN" "$R" "$1"; PASS=$((PASS+1)); }
warn() { printf '  %s!%s %s\n' "$YEL" "$R" "$1"; WARN=$((WARN+1)); }
bad()  { printf '  %s✗%s %s\n' "$RED" "$R" "$1"; FAILN=$((FAILN+1)); }
info() { printf '    %s%s%s\n' "$D" "$1" "$R"; }
hdr()  { printf '\n%s%s%s\n' "$B" "$1" "$R"; }
flag() { ISSUES="$ISSUES $1"; }             # record an issue tag
has()  { case " $ISSUES " in *" $1 "*) return 0;; *) return 1;; esac; }

confirm() {   # $1 = prompt. yes -> 0
  [ "$YES" = 1 ] && return 0
  printf '  %s%s [y/N] %s' "$B" "$1" "$R"
  local ans=""; IFS= read -r ans || true
  case "$ans" in y|Y|yes|YES) return 0;; *) return 1;; esac
}

# ======================================================================
#  HOST CHECKS  (no kubectl — always safe, never touch any cluster)
# ======================================================================
check_docker() {
  hdr "Docker"
  if docker info >/dev/null 2>&1; then ok "docker daemon is running"; DOCKER_OK=1
  else bad "docker daemon not reachable"; info "start Docker (Docker Desktop, or: sudo systemctl start docker), then re-run"; flag no-docker; fi
}

check_inotify() {
  [ "$IS_LINUX" = 1 ] || return 0
  hdr "Kernel limits (inotify) — the classic kind wedge"
  local inst wat
  inst="$(sysctl -n fs.inotify.max_user_instances 2>/dev/null || echo 0)"
  wat="$(sysctl -n fs.inotify.max_user_watches 2>/dev/null || echo 0)"
  if [ "${inst:-0}" -lt 512 ]; then
    bad "fs.inotify.max_user_instances = $inst (too low — kubelet/kube-proxy restart abruptly)"; flag inotify-low
  else ok "fs.inotify.max_user_instances = $inst"; fi
  if [ "${wat:-0}" -lt 262144 ]; then
    warn "fs.inotify.max_user_watches = $wat (low)"; flag inotify-low
  else ok "fs.inotify.max_user_watches = $wat"; fi
}

check_ssd() {
  [ "$IS_LINUX" = 1 ] || return 0
  hdr "Disk / USB health (kernel log) — the #1 external-SSD killer"
  if ! dmesg >/dev/null 2>&1; then
    warn "can't read the kernel log without sudo"
    info "run: sudo dmesg -T | grep -iE 'usb.*reset|I/O error|EXT4-fs error|uas_'"
    return 0
  fi
  local out
  out="$(dmesg -T 2>/dev/null | grep -iE 'usb .*(reset|disconnect)|I/O error|EXT4-fs error|uas_eh|task abort|csum failed' | tail -n 6)"
  if [ -n "$out" ]; then
    bad "storage/USB errors present — this makes containerd stall, the node go NotReady, and kube-proxy+CoreDNS die together:"
    printf '%s\n' "$out" | sed "s/^/      /"
    info "This is HARDWARE, not Kubernetes — no script fixes it. Check the SSD cable/enclosure, disable USB autosuspend, or move off the external disk."
    flag ssd-io
  else ok "no USB-reset / I/O errors in the recent kernel log"; fi
}

check_disk() {
  [ "$DOCKER_OK" = 1 ] || return 0
  hdr "Disk pressure (kubelet evicts your images when this fills)"
  local root; root="$(docker info --format '{{.DockerRootDir}}' 2>/dev/null || echo /var/lib/docker)"
  if [ "$IS_LINUX" = 1 ] && [ -d "$root" ]; then
    local pct; pct="$(df -P "$root" 2>/dev/null | awk 'NR==2{gsub("%","",$5); print $5}')"
    if [ -n "$pct" ] && [ "$pct" -ge 85 ]; then
      bad "docker disk ${pct}% full ($root) — image GC kicks in and 'ImagePullBackOff' hits mid-lecture"; flag disk-full
    else ok "docker disk ${pct:-?}% used ($root)"; fi
    local fs; fs="$(findmnt -no FSTYPE -T "$root" 2>/dev/null || true)"
    case "$fs" in
      ext4|xfs|btrfs|overlay|"") [ -n "$fs" ] && ok "docker root filesystem: $fs" ;;
      *) warn "docker root filesystem is '$fs' — overlay2 wants ext4/xfs/btrfs; other FS can corrupt layers" ;;
    esac
  else
    info "host-kernel disk checks are Linux-only; docker's own view:"
    docker system df 2>/dev/null | sed "s/^/      /" || true
  fi
}

# ======================================================================
#  CLUSTER CHECKS  (all via $KC — pinned to the local context)
# ======================================================================
check_context() {
  hdr "kubectl context (the prod guard)"
  local cur; cur="$(kubectl config current-context 2>/dev/null || echo none)"
  info "your current context is '$cur' — but this script pins every cluster command to '$EXPECTED_CONTEXT' regardless."
  if kubectl config get-contexts -o name 2>/dev/null | grep -qx "$EXPECTED_CONTEXT"; then
    ok "context '$EXPECTED_CONTEXT' exists — cluster checks target ONLY it"
    return 0
  fi
  bad "context '$EXPECTED_CONTEXT' not found — the local teaching cluster isn't set up"
  info "create it: bash doctor.sh --rebuild"
  flag no-cluster
  return 1
}

check_cluster() {
  hdr "Cluster API + node"
  if ! kubectl --context "$EXPECTED_CONTEXT" cluster-info --request-timeout=8s >/dev/null 2>&1; then
    bad "cluster '$CLUSTER' not reachable (apiserver down, or cluster gone)"; info "fix: bash doctor.sh --rebuild"; flag api-down; return 0
  fi
  ok "apiserver reachable"; CLUSTER_REACHABLE=1
  local nodes; nodes="$($KC get nodes --no-headers 2>/dev/null || true)"
  if printf '%s' "$nodes" | grep -qE '(^|[[:space:]])Ready([[:space:]]|$)'; then
    ok "node Ready"
  else
    bad "node NOT Ready:"; printf '%s\n' "$nodes" | sed "s/^/      /"
    info "usually a containerd/disk stall — try --fix (restart node), else --rebuild"; flag node-notready
  fi
}

# name  podlines  issue-tag  hint
pod_health() {
  local name="$1" lines="$2" tag="$3" hint="$4"
  if [ -z "$lines" ]; then bad "$name: no pods found"; info "$hint"; flag "$tag"; return; fi
  if printf '%s\n' "$lines" | grep -qiE 'CrashLoop|Error|ImagePull|Pending|ContainerCreating|Init:'; then
    bad "$name unhealthy:"; printf '%s\n' "$lines" | sed "s/^/      /"; info "$hint"; flag "$tag"
  elif printf '%s\n' "$lines" | awk '{print $4}' | grep -qvxE '0'; then
    warn "$name Running but has RESTARTED (flapping — your recurring symptom):"; printf '%s\n' "$lines" | sed "s/^/      /"; info "$hint"; flag "$tag"
  else
    ok "$name Running, 0 restarts"
  fi
}

check_system_pods() {
  [ "$CLUSTER_REACHABLE" = 1 ] || return 0
  hdr "System pods — kube-proxy & CoreDNS (your recurring failure)"
  pod_health "kube-proxy" \
    "$($KC -n kube-system get pods -l k8s-app=kube-proxy --no-headers 2>/dev/null || true)" \
    kube-proxy-bad "conntrack sysctl write failure or inotify exhaustion — restart clears the symptom; fix inotify for the cause"
  pod_health "CoreDNS" \
    "$($KC -n kube-system get pods -l k8s-app=kube-dns --no-headers 2>/dev/null || true)" \
    coredns-bad "stale /etc/resolv.conf snapshot or a resolver loop — a restart almost always clears it"
}

check_addons() {
  [ "$CLUSTER_REACHABLE" = 1 ] || return 0
  hdr "Ingress controller + metrics-server"
  if $KC get ingressclass nginx >/dev/null 2>&1; then
    if $KC -n ingress-nginx get pods -l app.kubernetes.io/component=controller --no-headers 2>/dev/null | grep -q 'Running'; then
      ok "ingress-nginx controller Running"
    else bad "ingress-nginx installed but controller not Running (every ingress route 404s)"; flag ingress-bad; fi
  else bad "ingress-nginx NOT installed (ingress won't route)"; flag ingress-missing; fi

  if $KC -n kube-system get deploy metrics-server >/dev/null 2>&1; then
    if $KC -n kube-system get deploy metrics-server -o "jsonpath={.status.readyReplicas}" 2>/dev/null | grep -qE '[1-9]'; then
      ok "metrics-server ready"
    else warn "metrics-server present but not ready ('kubectl top' blank; autoscaling can't scale)"; flag metrics-bad; fi
  else warn "metrics-server NOT installed (needed for 'kubectl top' + autoscaling)"; flag metrics-missing; fi
}

check_port_and_extras() {
  hdr "Host port 8080 + stray clusters"
  if curl -s -o /dev/null --max-time 3 http://localhost:8080/ 2>/dev/null; then
    ok "http://localhost:8080 answered (port mapping + controller reachable)"
  else warn "localhost:8080 not answering (fine if nothing is deployed; otherwise port-mapping/controller issue)"; fi
  local extra; extra="$(kind get clusters 2>/dev/null | grep -vx "$CLUSTER" | grep -v '^$' || true)"
  if [ -n "$extra" ]; then
    warn "extra kind cluster(s) exist — two clusters exhaust inotify and wedge kind:"; printf '%s\n' "$extra" | sed "s/^/      /"; flag extra-clusters
  else ok "only the '$CLUSTER' cluster exists"; fi
}

# ======================================================================
#  REPAIRS  (--fix only; each is safe, reversible, and local-cluster-only)
# ======================================================================
apply_fixes() {
  hdr "Repairs"
  local did=0

  if has inotify-low; then
    if confirm "raise inotify limits now (sudo; persists via /etc/sysctl.d/99-kind.conf)?"; then
      if sudo sysctl -w fs.inotify.max_user_instances=1024 fs.inotify.max_user_watches=1048576 >/dev/null 2>&1 \
         && printf 'fs.inotify.max_user_instances = 1024\nfs.inotify.max_user_watches   = 1048576\n' | sudo tee /etc/sysctl.d/99-kind.conf >/dev/null 2>&1; then
        ok "inotify limits raised (now and on every boot)"; did=1
      else warn "couldn't set inotify limits (sudo declined?)"; fi
    fi
  fi

  if has disk-full; then
    if confirm "reclaim docker space (docker image prune -f + builder prune -f)?"; then
      docker image prune -f >/dev/null 2>&1 || true
      docker builder prune -f >/dev/null 2>&1 || true
      ok "pruned dangling images + build cache"; did=1
      info "if still full, remove old kind node images or 'docker system prune -a' (re-pulls later)"
    fi
  fi

  if has kube-proxy-bad; then
    if confirm "restart kube-proxy on '$CLUSTER'?"; then
      $KC -n kube-system delete pod -l k8s-app=kube-proxy >/dev/null 2>&1 && ok "kube-proxy pods deleted — the DaemonSet recreates them" && did=1
    fi
  fi
  if has coredns-bad; then
    if confirm "restart CoreDNS on '$CLUSTER'?"; then
      $KC -n kube-system rollout restart deploy/coredns >/dev/null 2>&1 && ok "CoreDNS restarted" && did=1
    fi
  fi

  if has node-notready; then
    if confirm "restart the kind node container '$NODE'? (brief; safe for the local cluster)"; then
      if docker restart "$NODE" >/dev/null 2>&1; then
        ok "node container restarted — waiting for Ready…"
        if $KC wait --for=condition=Ready node --all --timeout=120s >/dev/null 2>&1; then ok "node Ready"; else warn "node still not Ready — use --rebuild"; fi
        did=1
      else warn "couldn't restart the node container"; fi
    fi
  fi

  if has ingress-missing || has ingress-bad; then
    if confirm "install / repair ingress-nginx?"; then
      $KC apply -f "$INGRESS_URL" >/dev/null 2>&1
      if $KC -n ingress-nginx wait --for=condition=ready pod --selector=app.kubernetes.io/component=controller --timeout=180s >/dev/null 2>&1; then
        ok "ingress-nginx ready"; else warn "ingress-nginx applied but not ready yet — re-check in a minute"; fi
      did=1
    fi
  fi
  if has metrics-missing || has metrics-bad; then
    if confirm "install / repair metrics-server?"; then
      $KC apply -f "$METRICS_URL" >/dev/null 2>&1
      $KC patch deploy metrics-server -n kube-system --type=json \
        -p='[{"op":"add","path":"/spec/template/spec/containers/0/args/-","value":"--kubelet-insecure-tls"}]' >/dev/null 2>&1 || true
      if $KC -n kube-system rollout status deploy/metrics-server --timeout=180s >/dev/null 2>&1; then
        ok "metrics-server ready"; else warn "metrics-server applied but not ready yet"; fi
      did=1
    fi
  fi

  if has extra-clusters; then
    if confirm "delete stray kind clusters (keep only '$CLUSTER')?"; then
      local c
      for c in $(kind get clusters 2>/dev/null | grep -vx "$CLUSTER"); do
        kind delete cluster --name "$c" >/dev/null 2>&1 && ok "deleted stray cluster: $c"
      done
      did=1
    fi
  fi

  if has api-down || has no-cluster; then
    warn "the cluster is missing / its API is down — that needs a rebuild:"
    info "run: bash doctor.sh --rebuild"
  fi
  if has ssd-io; then
    warn "storage/USB errors are HARDWARE — no software fix (see the note above)."
  fi

  [ "$did" = 1 ] || info "no automatic repairs were applied."
  info "re-run 'bash doctor.sh' to confirm everything is green."
}

# ======================================================================
#  REBUILD  (delete + recreate the LOCAL cluster; by name, context-independent)
# ======================================================================
do_rebuild() {
  hdr "Rebuild the local cluster '$CLUSTER'"
  docker info >/dev/null 2>&1 || { bad "docker not running — start it and re-run"; exit 1; }
  [ -f "$KIND_CONFIG" ] || { bad "kind config not found at $KIND_CONFIG"; exit 1; }
  echo "  This DELETES and recreates the '$CLUSTER' kind cluster (targeted BY NAME — your prod cluster is untouched)."
  confirm "proceed with rebuild?" || { info "aborted."; exit 0; }

  if [ -f "$HERE/create-cluster.sh" ]; then
    info "using create-cluster.sh (cluster + ingress + metrics in one)…"
    bash "$HERE/create-cluster.sh"
  else
    kind delete cluster --name "$CLUSTER" >/dev/null 2>&1 || true
    kind create cluster --config "$KIND_CONFIG" || { bad "kind create failed"; exit 1; }
    info "installing ingress-nginx…"
    $KC apply -f "$INGRESS_URL"
    $KC -n ingress-nginx wait --for=condition=ready pod --selector=app.kubernetes.io/component=controller --timeout=180s || true
    info "installing metrics-server…"
    $KC apply -f "$METRICS_URL"
    $KC patch deploy metrics-server -n kube-system --type=json \
      -p='[{"op":"add","path":"/spec/template/spec/containers/0/args/-","value":"--kubelet-insecure-tls"}]' >/dev/null 2>&1 || true
    $KC -n kube-system rollout status deploy/metrics-server --timeout=180s || true
  fi
  ok "rebuild complete."
  info "app images (notes-api:*) are NOT rebuilt here — if a lecture needs them, run cluster/bootstrap.sh."
}

# ======================================================================
#  MAIN
# ======================================================================
printf '%s%s doctor.sh — teaching cluster health (%s only) %s\n' "$B" "$CYN" "$EXPECTED_CONTEXT" "$R"

check_docker
check_inotify
check_ssd
check_disk

if [ "$MODE" = rebuild ]; then
  do_rebuild
  exit 0
fi

if check_context; then
  check_cluster
  check_system_pods
  check_addons
fi
check_port_and_extras

hdr "Summary"
printf '  %s%d ok%s · %s%d warn%s · %s%d problem(s)%s\n' "$GRN" "$PASS" "$R" "$YEL" "$WARN" "$R" "$RED" "$FAILN" "$R"

if [ "$MODE" = fix ]; then
  apply_fixes
elif [ -n "$(echo "$ISSUES" | tr -d ' ')" ]; then
  info "run 'bash doctor.sh --fix' to apply safe repairs, or '--rebuild' for a clean cluster."
else
  ok "cluster looks healthy — you're ready to teach."
fi
