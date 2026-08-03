#!/usr/bin/env bash
# demo.sh — run a lecture as a LIVE, beat-by-beat demo on the TEACHER's laptop.
#
# One command plays the whole practical:
#   • every command is shown BEFORE it runs (students see exactly what's executed),
#   • you press ENTER to run it (you control the pace — explain, then advance),
#   • output is printed indented, so you just talk over it.
#
# It REFUSES to start unless kubectl is pointed at the local teaching cluster
# (kind-local-cluster). It can never touch a prod cluster.
#
# Usage:
#   bash demo.sh 08          # play L08 beat-by-beat (ENTER advances)
#   bash demo.sh 08 --auto   # rehearse hands-free (auto-advances every 2s)
#
# Add a lecture by writing teaching/L<NN>/beats.sh (see L08/beats.sh for the shape).
set -uo pipefail   # NOT -e: a beat may intentionally exit non-zero (e.g. the 404 break)

EXPECTED_CONTEXT="kind-local-cluster"     # the ONLY context this script will run against
NS="notes-api"                            # the app namespace every lecture uses
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# ---------- colours (disabled when not a terminal) ----------
if [ -t 1 ]; then
  BOLD=$'\033[1m'; DIM=$'\033[2m'; RESET=$'\033[0m'
  RED=$'\033[31m'; GREEN=$'\033[32m'; YELLOW=$'\033[33m'; BLUE=$'\033[34m'; CYAN=$'\033[36m'
else
  BOLD=; DIM=; RESET=; RED=; GREEN=; YELLOW=; BLUE=; CYAN=
fi
trap 'printf "%s" "$RESET"; echo; exit 130' INT   # Ctrl-C: restore colours, exit cleanly

# ---------- args ----------
USAGE="usage: bash demo.sh <lecture> [--auto]   e.g. bash demo.sh 08   (or a topic name: bash demo.sh ingress)"
NN=""; AUTO="${AUTO:-0}"
for a in "$@"; do
  case "$a" in
    --auto)    AUTO=1 ;;
    -h|--help) echo "$USAGE"; exit 0 ;;
    *)         NN="$a" ;;
  esac
done
[ -n "$NN" ] || { echo "$USAGE"; exit 2; }
# Resolve the lecture FOLDER from the argument, so ONE script serves both repos:
#   • teaching repo → folders are L08/L09/…    → `bash demo.sh 09`  (a number)
#   • student repo  → folders are topic names   → `bash demo.sh configmaps-secrets`
if [ -f "$HERE/$NN/beats.sh" ]; then
  LDIR="$NN"                                                    # arg is an existing folder name
else
  PAD="$(printf '%02d' "$((10#${NN//[^0-9]/}))" 2>/dev/null || echo "$NN")"
  LDIR="L$PAD"                                                  # arg is a number → L<NN>
fi
BEATS="$HERE/$LDIR/beats.sh"
if [ ! -f "$BEATS" ]; then
  echo "${RED}no lecture '$NN' here${RESET} — expected a folder with a beats.sh. Available:"
  for d in "$HERE"/*/beats.sh; do [ -f "$d" ] && echo "    - $(basename "$(dirname "$d")")"; done
  exit 2
fi
TITLE="$(sed -n 's/^# TITLE: //p' "$BEATS" | head -n1)"; [ -n "$TITLE" ] || TITLE="Lecture $LDIR"

# ---------- pacing ----------
pause() {   # wait for ENTER, or auto-advance in --auto mode
  if [ "$AUTO" = "1" ]; then sleep "${AUTO_DELAY:-2}"; return; fi
  printf '%s  ⏎%s' "$DIM" "$RESET"
  IFS= read -r _ || true
  printf '\033[1A\033[2K'   # erase the "⏎" hint line so the transcript stays clean
}

# ---------- beat DSL (used by the beats file) ----------
BEAT=0
line() { printf '%s%s%s\n' "$1" "$2" "$RESET"; }

step() {   # a chapter marker — banner, then wait
  BEAT=$((BEAT+1))
  echo
  line "${BOLD}${BLUE}" "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
  line "${BOLD}${BLUE}" "  BEAT $BEAT · $*"
  line "${BOLD}${BLUE}" "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
  pause
}

say()  { echo "${DIM}  ▸ $*${RESET}"; }             # narration, no pause
note() { echo "${YELLOW}  ┃ $*${RESET}"; }          # a callout, no pause

run() {    # show the command, wait, then execute it and print output indented
  local cmd="$1"
  echo
  echo "  ${CYAN}${BOLD}❯ ${cmd}${RESET}"
  pause
  eval "$cmd" 2>&1 | sed "s/^/    /"
  local rc=${PIPESTATUS[0]}
  echo
  return "$rc"
}

wait_for() {   # host path needle [label] — retry curl through controller reload lag
  local host="$1" path="$2" needle="$3" label="${4:-$host$path}" out=""
  echo
  echo "  ${CYAN}${BOLD}❯ curl -H 'Host: ${host}' http://localhost:8080${path}${RESET}  ${DIM}(waiting for the controller to load the rule)${RESET}"
  pause
  local i
  for i in $(seq 1 15); do
    out="$(curl -s -H "Host: $host" "http://localhost:8080$path" 2>/dev/null)"
    if [[ "$out" == *"$needle"* ]]; then
      echo "$out" | sed "s/^/    /"
      echo "  ${GREEN}✓ ${label}${RESET}"; echo
      return 0
    fi
    printf '    %s.%s' "$DIM" "$RESET"; sleep 2
  done
  echo; echo "  ${RED}✗ ${label} — not matching after 30s (last: ${out:0:60})${RESET}"; echo
  return 1
}

wait_restarts() {   # wait until the app container's restartCount >= 1 (liveness restarted it), then show the pod
  local sel="${1:-app=notes-api}" rc="" i
  echo
  echo "  ${CYAN}${BOLD}❯ (waiting for the liveness probe to fail 3× and restart the container — up to ~90s)${RESET}"
  pause
  for i in $(seq 1 30); do
    rc="$(kubectl get pod -l "$sel" -o jsonpath='{.items[0].status.containerStatuses[0].restartCount}' 2>/dev/null)"
    [ "${rc:-0}" -ge 1 ] && break
    printf '    %s.%s' "$DIM" "$RESET"; sleep 3
  done
  echo
  kubectl get pod -l "$sel" 2>&1 | sed "s/^/    /"
  echo
}

# ---------- pre-flight (the gate) ----------
die() { echo "${RED}${BOLD}$*${RESET}"; exit 1; }

preflight() {
  echo "${BOLD}Pre-flight — checking the cluster before we start…${RESET}"

  # 1) THE PROD GUARD. Refuse unless pointed at the local teaching cluster.
  local ctx; ctx="$(kubectl config current-context 2>/dev/null || true)"
  if [ "$ctx" != "$EXPECTED_CONTEXT" ]; then
    echo "${RED}${BOLD}REFUSING TO RUN.${RESET}"
    echo "  kubectl context is:   ${YELLOW}${ctx:-<none>}${RESET}"
    echo "  this demo only runs:   ${GREEN}${EXPECTED_CONTEXT}${RESET}"
    echo "  switch with:           ${BOLD}kubectl config use-context ${EXPECTED_CONTEXT}${RESET}"
    exit 1
  fi
  echo "  ${GREEN}✓${RESET} context is ${EXPECTED_CONTEXT} (not prod)"

  # 2) Docker + cluster reachable + node Ready.
  docker info >/dev/null 2>&1 || die "✗ Docker isn't running. Start Docker and re-run."
  echo "  ${GREEN}✓${RESET} docker is running"
  kubectl cluster-info >/dev/null 2>&1 || die "✗ cluster API not reachable — try: bash cluster/create-cluster.sh"
  echo "  ${GREEN}✓${RESET} cluster API reachable"
  kubectl wait --for=condition=Ready node --all --timeout=10s >/dev/null 2>&1 \
    && echo "  ${GREEN}✓${RESET} node(s) Ready" \
    || die "✗ node not Ready — the cluster is unhealthy. Rebuild: bash cluster/create-cluster.sh"

  # 3) Ingress controller installed + ready (every lecture curls through it).
  kubectl get ingressclass nginx >/dev/null 2>&1 \
    || die "✗ ingress-nginx not installed — run: bash cluster/create-cluster.sh"
  kubectl -n ingress-nginx wait --for=condition=ready pod \
    --selector=app.kubernetes.io/component=controller --timeout=20s >/dev/null 2>&1 \
    && echo "  ${GREEN}✓${RESET} ingress controller ready" \
    || die "✗ ingress controller not ready — wait a moment, or rebuild the cluster."

  # 3b) THE ARGO CD HIJACK CHECK.
  # If a leftover Argo CD Application owns this namespace with selfHeal, every
  # `kubectl apply` in the demo is silently reverted seconds later — you get the
  # WRONG app, wrong image, missing probes, and no error anywhere. Baffling live.
  # Skip it for the Argo CD lecture itself, which legitimately creates one.
  if [ "$LDIR" != "L17" ] && [ "$LDIR" != "argocd" ] \
     && kubectl get ns argocd >/dev/null 2>&1; then
    local owner
    owner="$(kubectl -n argocd get applications.argoproj.io \
      -o jsonpath="{range .items[?(@.spec.destination.namespace=='${NS}')]}{.metadata.name}{'\n'}{end}" 2>/dev/null | head -n1)"
    if [ -n "$owner" ]; then
      echo "${RED}${BOLD}REFUSING TO RUN.${RESET}"
      echo "  An Argo CD Application (${YELLOW}${owner}${RESET}) owns namespace ${BOLD}${NS}${RESET}."
      echo "  With selfHeal on it will silently revert every 'kubectl apply' this demo makes,"
      echo "  and you'd teach the wrong app without any error appearing."
      echo "  remove it first:  ${BOLD}kubectl -n argocd delete application ${owner}${RESET}"
      exit 1
    fi
    echo "  ${GREEN}✓${RESET} no Argo CD Application owns '${NS}'"
  fi

  # 4) Host port 8080 mapped (404 is fine — it means the controller answered).
  if curl -s -o /dev/null --max-time 3 http://localhost:8080/ 2>/dev/null; then
    echo "  ${GREEN}✓${RESET} http://localhost:8080 reachable"
  else
    echo "  ${YELLOW}!${RESET} localhost:8080 not answering (ok if nothing is deployed yet)"
  fi
}

reset_demo_ns() {   # clean slate so outputs are deterministic (ids start at 1, no leftovers)
  # context is already verified == kind-local-cluster above, so this delete is safe.
  if kubectl get ns "$NS" >/dev/null 2>&1; then
    if [ "$AUTO" = "1" ]; then
      kubectl delete ns "$NS" --wait=true >/dev/null 2>&1 || true
    else
      printf "  ${BOLD}namespace '%s' already exists — reset it for a clean demo? [Y/n] ${RESET}" "$NS"
      local a; IFS= read -r a || true
      case "$a" in
        n|N) echo "  keeping the existing namespace";;
        *)   printf "  deleting…"; kubectl delete ns "$NS" --wait=true >/dev/null 2>&1; echo " done";;
      esac
    fi
  fi
  kubectl create namespace "$NS" >/dev/null 2>&1 || true
}

# ---------- run ----------
clear 2>/dev/null || true
line "${BOLD}${GREEN}" "════════════════════════════════════════════════════════════════"
line "${BOLD}${GREEN}" "  ${TITLE}"
line "${BOLD}${GREEN}" "════════════════════════════════════════════════════════════════"
echo
preflight
echo
reset_demo_ns
echo
echo "${GREEN}${BOLD}Ready.${RESET} ${DIM}(ENTER advances each beat; Ctrl-C to stop)${RESET}"
[ "$AUTO" = "1" ] && echo "${YELLOW}running in --auto rehearsal mode${RESET}"
pause

cd "$HERE/$LDIR"          # so 'manifests/…' resolves in the beats
source "$BEATS"

echo
line "${BOLD}${GREEN}" "════════════════════════════════════════════════════════════════"
echo "${GREEN}${BOLD}✓ ${TITLE} — demo complete.${RESET}"
echo "  clean up with: ${BOLD}kubectl delete ns ${NS}${RESET}"
