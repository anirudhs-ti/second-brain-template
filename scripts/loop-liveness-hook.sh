#!/usr/bin/env bash
# loop-liveness-hook.sh — UserPromptSubmit hook for the Tier-1 meta-controller.
#
# Usage (wired by Claude Code, not invoked directly):
#   Configured in ~/.claude/settings.json under hooks.UserPromptSubmit
#   The hook emits text on stdout, which Claude Code prepends to the user's
#   prompt as context. Keep output small (a few lines).
#
# Injects three things into the meta-controller's context on every prompt:
#   1. Watchdog freshness  — warn if last tick is > 35 min old
#   2. Running dispatches  — lightly filtered pgrep openclaw
#   3. Unsurfaced outputs  — *.out files in /tmp matching dispatch log entries
#
# Designed to be cheap (sub-second) and silent on the happy path.

set -euo pipefail

AUDIT_LOG="${AUDIT_LOG:-${HOME}/.claude/projects/second-brain/memory/watchdog.tsv}"
DISPATCH_LOG_GLOB="${HOME}/.claude/projects/*/memory/dispatches.tsv"
STALE_THRESHOLD_MIN="${STALE_THRESHOLD_MIN:-35}"

now_epoch() { date +%s; }

# --- 1. watchdog freshness ---
if [ -f "$AUDIT_LOG" ]; then
  last_line="$(tail -n 1 "$AUDIT_LOG" 2>/dev/null || true)"
  last_ts="$(echo "$last_line" | awk -F'\t' '{print $1}')"
  if [ -n "$last_ts" ]; then
    # parse ISO-8601 UTC timestamp; fall back to skip on parse failure
    if last_epoch=$(date -j -u -f "%Y-%m-%dT%H:%M:%SZ" "$last_ts" +%s 2>/dev/null); then
      age_sec=$(( $(now_epoch) - last_epoch ))
      age_min=$(( age_sec / 60 ))
      if [ "$age_min" -gt "$STALE_THRESHOLD_MIN" ]; then
        echo "⚠️  watchdog STALE — last tick $age_min min ago (threshold ${STALE_THRESHOLD_MIN}m)"
      fi
    fi
  fi
else
  echo "ℹ️  watchdog audit log not found at $AUDIT_LOG (first run?)"
fi

# --- 2. running dispatches ---
if command -v pgrep >/dev/null 2>&1; then
  running=$(pgrep -af 'openclaw agent' 2>/dev/null || true)
  if [ -n "$running" ]; then
    count=$(printf '%s\n' "$running" | wc -l | tr -d ' ')
    echo "🔄 running openclaw dispatches: $count"
    # Show up to 3 lines for context, trimmed
    printf '%s\n' "$running" | head -n 3 | sed 's/^/   /'
  fi
fi

# --- 3. unsurfaced completed outputs ---
# Heuristic: any *.out file in /tmp owned by current user, modified in last 6h,
# size > 0. Tier-1 should compare against dispatch log; we surface filenames only.
if command -v find >/dev/null 2>&1; then
  while IFS= read -r f; do
    [ -z "$f" ] && continue
    size=$(stat -f '%z' "$f" 2>/dev/null || stat -c '%s' "$f" 2>/dev/null || echo 0)
    if [ "${size:-0}" -gt 0 ]; then
      echo "📦 unsurfaced output: $f (${size} bytes)"
    fi
  done < <(find /tmp -maxdepth 2 -user "$(id -un)" -name '*.out' -mmin -360 2>/dev/null | head -n 5)
fi

# Always exit 0 — never block prompt submission on a hook failure.
exit 0
