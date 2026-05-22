#!/usr/bin/env bash
# dispatch-subagent.sh — Tier-3 headless Claude Code wrapper with audit trail.
#
# Usage:
#   bash dispatch-subagent.sh \
#     --task-file <path-to-task.md> \
#     --transcript <path-to-transcript.log> \
#     [--model claude-opus-4-7] \
#     [--thinking high] \
#     [--min-thinking-tokens 100]
#
# Exits 0 if the audit shows model=claude-opus-4-7 AND thinking_tokens
# >= min-thinking-tokens. Exits non-zero on any audit failure.
#
# See docs/headless-subagents.md for the three silent-fallback failure modes
# this wrapper exists to make loud.

set -euo pipefail

MODEL="claude-opus-4-7"
THINKING="high"
MIN_THINKING_TOKENS=100
TASK_FILE=""
TRANSCRIPT=""

usage() {
  sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'
  exit "${1:-1}"
}

while [ $# -gt 0 ]; do
  case "$1" in
    --task-file)            TASK_FILE="${2:-}"; shift 2 ;;
    --transcript)           TRANSCRIPT="${2:-}"; shift 2 ;;
    --model)                MODEL="${2:-}"; shift 2 ;;
    --thinking)             THINKING="${2:-}"; shift 2 ;;
    --min-thinking-tokens)  MIN_THINKING_TOKENS="${2:-}"; shift 2 ;;
    -h|--help)              usage 0 ;;
    *)                      echo "unknown arg: $1" >&2; usage 1 ;;
  esac
done

if [ -z "$TASK_FILE" ] || [ -z "$TRANSCRIPT" ]; then
  echo "error: --task-file and --transcript are required" >&2
  usage 1
fi
if [ ! -f "$TASK_FILE" ]; then
  echo "error: task file not found: $TASK_FILE" >&2
  exit 2
fi

TRANSCRIPT_DIR="$(dirname "$TRANSCRIPT")"
mkdir -p "$TRANSCRIPT_DIR"

# Record invocation context to the transcript header.
{
  echo "=== dispatch-subagent.sh invocation ==="
  echo "timestamp: $(date -u +%FT%TZ)"
  echo "model: $MODEL"
  echo "thinking: $THINKING"
  echo "min_thinking_tokens: $MIN_THINKING_TOKENS"
  echo "task_file: $TASK_FILE"
  echo "transcript: $TRANSCRIPT"
  echo "--- claude --version ---"
  if command -v claude >/dev/null 2>&1; then
    claude --version 2>&1 || true
  else
    echo "ERROR: 'claude' CLI not found on PATH" >&2
    exit 3
  fi
  echo "--- task file contents ---"
  cat "$TASK_FILE"
  echo "--- begin claude -p output ---"
} >"$TRANSCRIPT"

# Invoke. We pass the task via stdin to avoid argv length issues on large prompts.
# Note: --thinking flag spelling may vary by CLI version; the wrapper still audits the
# usage block after the fact, which is the load-bearing check.
set +e
claude -p \
  --model "$MODEL" \
  --thinking "$THINKING" \
  --output-format json \
  < "$TASK_FILE" \
  >>"$TRANSCRIPT" 2>&1
CLAUDE_RC=$?
set -e

{
  echo "--- end claude -p output ---"
  echo "claude_exit_code: $CLAUDE_RC"
} >>"$TRANSCRIPT"

if [ "$CLAUDE_RC" -ne 0 ]; then
  echo "✗ AUDIT FAILED: claude -p exited $CLAUDE_RC (see $TRANSCRIPT)" >&2
  exit 10
fi

# Audit 1: model name. Look for the canonical opus-4-7 alias in the transcript.
# We're forgiving on dashes/dots so e.g. claude-opus-4.7 also passes.
if ! grep -Ei 'claude[-_]?opus[-_]?4[-._]?7' "$TRANSCRIPT" >/dev/null; then
  echo "✗ AUDIT FAILED: transcript does not show model=claude-opus-4-7" >&2
  echo "   See: $TRANSCRIPT" >&2
  exit 11
fi

# Audit 2: thinking tokens. Look for a thinking_tokens / thinkingTokens field
# and parse the integer following it. If absent or below threshold, fail.
THINKING_TOKENS=$(
  grep -Eio '"?thinking[_-]?tokens"?[[:space:]]*[:=][[:space:]]*[0-9]+' "$TRANSCRIPT" \
    | grep -Eo '[0-9]+' \
    | sort -n \
    | tail -1 \
    || true
)
if [ -z "$THINKING_TOKENS" ]; then
  echo "✗ AUDIT FAILED: no thinking_tokens field in transcript" >&2
  echo "   See: $TRANSCRIPT" >&2
  exit 12
fi
if [ "$THINKING_TOKENS" -lt "$MIN_THINKING_TOKENS" ]; then
  echo "✗ AUDIT FAILED: thinking_tokens=$THINKING_TOKENS < min=$MIN_THINKING_TOKENS" >&2
  echo "   Likely a silent thinking-budget drop; see docs/headless-subagents.md" >&2
  echo "   Transcript: $TRANSCRIPT" >&2
  exit 13
fi

echo "✓ model=$MODEL thinking_tokens=$THINKING_TOKENS transcript=$TRANSCRIPT" >&2
exit 0
