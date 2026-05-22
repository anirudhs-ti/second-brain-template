#!/usr/bin/env bash
# health-watchdog.sh — the Tier-1 watchdog sweep.
#
# Usage:
#   bash health-watchdog.sh [--audit-log <path>] [--registry <path>] [--quiet]
#
# Checks (best-effort, individual failures are non-fatal):
#   - AWS SSO expiry
#   - OpenClaw gateway health
#   - All registered workers respond to a ping
#   - bd queue depths per project
#   - Any stalled background processes (long-running pgrep matches)
#   - Any completed-unsurfaced .out files in /tmp
#   - Any "enabled: true" OpenClaw cron jobs referencing stale /tmp/*.pid paths
#
# Appends a one-line tick to the audit log on each run.
# Prints the digest to stdout. With --quiet, only writes the audit line.

set -euo pipefail

AUDIT_LOG="${HOME}/.claude/projects/second-brain/memory/watchdog.tsv"
REGISTRY="${HOME}/.config/agent-projects.yaml"
QUIET=0

usage() {
  sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'
  exit "${1:-1}"
}

while [ $# -gt 0 ]; do
  case "$1" in
    --audit-log) AUDIT_LOG="${2:-}"; shift 2 ;;
    --registry)  REGISTRY="${2:-}"; shift 2 ;;
    --quiet)     QUIET=1; shift ;;
    -h|--help)   usage 0 ;;
    *) echo "unknown arg: $1" >&2; usage 1 ;;
  esac
done

mkdir -p "$(dirname "$AUDIT_LOG")"
TIMESTAMP="$(date -u +%FT%TZ)"

# --- check functions (each prints a single short line, never fails the script) ---

check_aws_sso() {
  if ! command -v aws >/dev/null 2>&1; then
    echo "aws_sso: aws-cli not installed"; return
  fi
  if aws sts get-caller-identity >/dev/null 2>&1; then
    echo "aws_sso: valid"
  else
    echo "aws_sso: EXPIRED_OR_MISSING"
  fi
}

check_openclaw_gateway() {
  if ! command -v openclaw >/dev/null 2>&1; then
    echo "openclaw_gateway: openclaw not installed"; return
  fi
  if openclaw gateway status >/dev/null 2>&1; then
    echo "openclaw_gateway: healthy"
  else
    echo "openclaw_gateway: UNHEALTHY"
  fi
}

check_registered_workers() {
  if [ ! -f "$REGISTRY" ]; then
    echo "workers: no registry at $REGISTRY"; return
  fi
  # Parse worker_agent names. We tolerate missing yq/python by falling back to grep.
  local workers
  if command -v python3 >/dev/null 2>&1; then
    workers=$(python3 -c '
import sys
try:
    import yaml
except Exception:
    sys.exit(0)
with open("'"$REGISTRY"'") as f:
    data = yaml.safe_load(f) or {}
for name, cfg in (data.get("projects") or {}).items():
    wa = (cfg or {}).get("worker_agent")
    if wa: print(wa)
' 2>/dev/null || true)
  fi
  if [ -z "${workers:-}" ]; then
    workers=$(grep -E '^\s*worker_agent:' "$REGISTRY" 2>/dev/null \
      | sed -E 's/.*worker_agent:\s*//; s/\s*#.*//' || true)
  fi
  if [ -z "${workers:-}" ]; then
    echo "workers: registry empty or unparseable"; return
  fi
  local total=0 ok=0
  while IFS= read -r w; do
    [ -z "$w" ] && continue
    total=$((total + 1))
    # Best-effort: a timed-out ping counts as not-ok. Real impl can be richer.
    if openclaw agent --agent "$w" -p "ping" >/dev/null 2>&1; then
      ok=$((ok + 1))
    fi
  done <<<"$workers"
  echo "workers: $ok/$total responsive"
}

check_bd_queues() {
  if [ ! -f "$REGISTRY" ] || ! command -v bd >/dev/null 2>&1; then
    echo "bd_queues: (skipped)"; return
  fi
  local total_ready=0 total_inprog=0
  # Extract workspace paths
  local workspaces
  workspaces=$(grep -E '^\s*workspace:' "$REGISTRY" 2>/dev/null \
    | sed -E 's/.*workspace:\s*//; s/\s*#.*//' || true)
  while IFS= read -r ws; do
    [ -z "$ws" ] && continue
    [ ! -d "$ws" ] && continue
    local r i
    r=$( (cd "$ws" && bd ready 2>/dev/null | wc -l) || echo 0)
    i=$( (cd "$ws" && bd list --status in_progress 2>/dev/null | wc -l) || echo 0)
    total_ready=$((total_ready + r))
    total_inprog=$((total_inprog + i))
  done <<<"$workspaces"
  echo "bd_queues: ready=$total_ready in_progress=$total_inprog"
}

check_stalled_processes() {
  # Heuristic: any process older than 24h whose name suggests a writer/data-gen.
  # Tune to your environment.
  local stalled
  stalled=$(ps -axo etimes,pid,command 2>/dev/null \
    | awk '$1 > 86400 && $3 ~ /(writer|gen|batch|sweep)/ { print $2 }' \
    | wc -l | tr -d ' ')
  echo "stalled_processes: ${stalled:-0}"
}

check_unsurfaced_outputs() {
  # Look for *.out files in /tmp owned by current user, modified in last 24h,
  # with a corresponding .completed sentinel or non-zero size.
  local count
  count=$(find /tmp -maxdepth 2 -user "$(id -un)" -name '*.out' -mtime -1 2>/dev/null \
    | wc -l | tr -d ' ')
  echo "unsurfaced_outputs: ${count:-0}"
}

check_openclaw_cron_traps() {
  local cron_json="${HOME}/.openclaw/cron/jobs.json"
  if [ ! -f "$cron_json" ]; then
    echo "openclaw_cron_traps: 0 (no registry)"; return
  fi
  if ! command -v python3 >/dev/null 2>&1; then
    echo "openclaw_cron_traps: (python3 missing, cannot audit)"; return
  fi
  local suspicious
  suspicious=$(python3 -c '
import json, sys, pathlib
p = pathlib.Path("'"$cron_json"'")
try:
    data = json.loads(p.read_text())
except Exception as e:
    print(0); sys.exit(0)
n = 0
for job in (data.get("jobs") or []):
    if not job.get("enabled"):
        continue
    cmd = job.get("command", "") or ""
    if "/tmp/" in cmd and ".pid" in cmd:
        n += 1
print(n)
' 2>/dev/null || echo 0)
  echo "openclaw_cron_traps: ${suspicious:-0}"
}

# --- run checks ---

AWS="$(check_aws_sso)"
GW="$(check_openclaw_gateway)"
WORKERS="$(check_registered_workers)"
BDQ="$(check_bd_queues)"
STALL="$(check_stalled_processes)"
UNSURF="$(check_unsurfaced_outputs)"
TRAPS="$(check_openclaw_cron_traps)"

# --- write audit line ---

# tab-separated for easy parsing later
printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
  "$TIMESTAMP" "$AWS" "$GW" "$WORKERS" "$BDQ" "$STALL" "$UNSURF" "$TRAPS" \
  >> "$AUDIT_LOG"

# --- print digest unless quiet ---

if [ "$QUIET" -eq 0 ]; then
  cat <<EOF
=== watchdog tick @ $TIMESTAMP ===
1. Active dispatches:        (see ~/.claude/projects/*/memory/dispatches.tsv)
2. Unsurfaced outputs:       $UNSURF
3. State changes:
     $AWS
     $GW
     $WORKERS
     $BDQ
     $STALL
     $TRAPS
4. Awaiting user input:      (none from automated checks; see active dispatches)
5. Routine:                  audit line appended to $AUDIT_LOG
EOF
fi
