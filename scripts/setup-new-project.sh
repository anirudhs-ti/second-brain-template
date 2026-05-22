#!/usr/bin/env bash
# setup-new-project.sh — bootstrap a new Tier-2 project worker.
#
# Usage:
#   bash setup-new-project.sh <PROJECT_NAME> <WORKSPACE_PATH> [--dry-run]
#
# Idempotent: re-running on an existing project refreshes config without
# clobbering local edits. --dry-run prints what would happen without acting.
#
# Actions:
#   1. Ensure the workspace directory exists (create if missing).
#   2. Run `openclaw agents add` for the worker (skip if already present).
#   3. Append/update an entry in ~/.config/agent-projects.yaml.
#   4. Run `bd init` in the workspace (skip if .beads/ already exists).
#   5. Copy this template's AGENTS.md into the workspace (skip if present).
#   6. Print instructions for wiring loop-liveness-hook into ~/.claude/settings.json
#      (does NOT modify ~/.claude/settings.json — that is left to the operator).

set -euo pipefail

DRY_RUN=0
PROJECT_NAME=""
WORKSPACE=""

usage() {
  sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'
  exit "${1:-1}"
}

POSITIONAL=()
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage 0 ;;
    -*)        echo "unknown flag: $1" >&2; usage 1 ;;
    *)         POSITIONAL+=("$1"); shift ;;
  esac
done

if [ "${#POSITIONAL[@]}" -lt 2 ]; then
  echo "error: PROJECT_NAME and WORKSPACE_PATH are required" >&2
  usage 1
fi
PROJECT_NAME="${POSITIONAL[0]}"
WORKSPACE="${POSITIONAL[1]}"

# Resolve workspace to absolute path (without requiring it to exist yet).
case "$WORKSPACE" in
  /*) ;;
  *)  WORKSPACE="$(pwd)/$WORKSPACE" ;;
esac

WORKER_AGENT="${PROJECT_NAME}-worker"
REGISTRY="${HOME}/.config/agent-projects.yaml"
TEMPLATE_DIR="$(cd "$(dirname "$0")/.." && pwd)"

say()  { echo "→ $*"; }
do_or_print() {
  if [ "$DRY_RUN" -eq 1 ]; then
    echo "[dry-run] $*"
  else
    eval "$@"
  fi
}

say "project_name : $PROJECT_NAME"
say "workspace    : $WORKSPACE"
say "worker_agent : $WORKER_AGENT"
say "registry     : $REGISTRY"
say "template_dir : $TEMPLATE_DIR"
say "dry_run      : $DRY_RUN"
echo

# --- 1. workspace dir ---
if [ -d "$WORKSPACE" ]; then
  say "workspace exists: $WORKSPACE"
else
  say "creating workspace: $WORKSPACE"
  do_or_print "mkdir -p \"$WORKSPACE\""
fi

# --- 2. openclaw agent ---
if command -v openclaw >/dev/null 2>&1; then
  if openclaw agents list 2>/dev/null | grep -q -E "(^|[[:space:]])${WORKER_AGENT}([[:space:]]|$)"; then
    say "openclaw agent already present: $WORKER_AGENT"
  else
    say "adding openclaw agent: $WORKER_AGENT (cwd=$WORKSPACE)"
    do_or_print "openclaw agents add \"$WORKER_AGENT\" --cwd \"$WORKSPACE\""
  fi
else
  say "WARNING: openclaw CLI not found; skipping agent creation"
fi

# --- 3. registry entry ---
mkdir -p "$(dirname "$REGISTRY")"
if [ ! -f "$REGISTRY" ]; then
  say "creating empty registry: $REGISTRY"
  do_or_print "printf 'projects:\\n' > \"$REGISTRY\""
fi

if grep -qE "^[[:space:]]*${PROJECT_NAME}:[[:space:]]*$" "$REGISTRY" 2>/dev/null; then
  say "registry entry already present for: $PROJECT_NAME (leaving as-is)"
else
  say "appending registry entry for: $PROJECT_NAME"
  REGISTRY_BLOCK=$(cat <<EOF
  ${PROJECT_NAME}:
    worker_agent: ${WORKER_AGENT}
    workspace: ${WORKSPACE}
    beads_db: ${WORKSPACE}/.beads
    notes: "added by setup-new-project.sh on $(date -u +%FT%TZ)"
EOF
)
  if [ "$DRY_RUN" -eq 1 ]; then
    echo "[dry-run] append to $REGISTRY:"
    echo "$REGISTRY_BLOCK"
  else
    printf '%s\n' "$REGISTRY_BLOCK" >> "$REGISTRY"
  fi
fi

# --- 4. bd init ---
if command -v bd >/dev/null 2>&1; then
  if [ -d "$WORKSPACE/.beads" ]; then
    say "bd already initialized in: $WORKSPACE/.beads"
  else
    say "running bd init in: $WORKSPACE"
    do_or_print "(cd \"$WORKSPACE\" && bd init)"
  fi
else
  say "WARNING: bd CLI not found; skipping bd init"
fi

# --- 5. copy AGENTS.md template ---
TEMPLATE_AGENTS="$TEMPLATE_DIR/AGENTS.md"
DEST_AGENTS="$WORKSPACE/AGENTS.md"
if [ -f "$DEST_AGENTS" ]; then
  say "AGENTS.md already present in workspace (not overwriting)"
elif [ -f "$TEMPLATE_AGENTS" ]; then
  say "copying AGENTS.md template into workspace"
  if [ "$DRY_RUN" -eq 1 ]; then
    echo "[dry-run] cp \"$TEMPLATE_AGENTS\" \"$DEST_AGENTS\""
    echo "[dry-run] sed substitute <PROJECT_NAME> -> $PROJECT_NAME"
  else
    cp "$TEMPLATE_AGENTS" "$DEST_AGENTS"
    # macOS-compatible in-place sed
    sed -i.bak "s/<PROJECT_NAME>/${PROJECT_NAME}/g" "$DEST_AGENTS"
    rm -f "${DEST_AGENTS}.bak"
  fi
else
  say "WARNING: template AGENTS.md not found at $TEMPLATE_AGENTS"
fi

# Also copy a starter CLAUDE.md if absent (project-local guidance, not the
# meta-controller's CLAUDE.md). We only create a minimal stub.
DEST_CLAUDE="$WORKSPACE/CLAUDE.md"
if [ -f "$DEST_CLAUDE" ]; then
  say "CLAUDE.md already present in workspace (not overwriting)"
else
  say "creating starter CLAUDE.md in workspace"
  if [ "$DRY_RUN" -eq 1 ]; then
    echo "[dry-run] write minimal CLAUDE.md to $DEST_CLAUDE"
  else
    cat > "$DEST_CLAUDE" <<EOF
# CLAUDE.md — ${PROJECT_NAME} (project-local)

This is project-local guidance for the Tier-2 worker for ${PROJECT_NAME}.
It supplements AGENTS.md with project-specific commands, conventions, and
gotchas.

## Commands
- Test:   <fill in>
- Lint:   <fill in>
- Build:  <fill in>
- Run:    <fill in>

## Conventions
- <fill in>

## Gotchas
- <fill in>
EOF
  fi
fi

# --- 6. hook wiring instructions (do NOT modify ~/.claude/settings.json) ---
HOOK_PATH="$TEMPLATE_DIR/scripts/loop-liveness-hook.sh"
cat <<EOF

✓ setup complete for $PROJECT_NAME

To wire the loop-liveness hook into your Claude Code settings (one-time):

  Open  ~/.claude/settings.json
  Ensure hooks.UserPromptSubmit includes:

    {
      "command": "bash $HOOK_PATH"
    }

  See settings/claude-code-settings.json in this template for the full shape.

Next steps:
  - Dispatch your first task:
      openclaw agent --agent $WORKER_AGENT -p "Status report: bd ready queue."
EOF
