# /bootstrap-project

**Slash command for the Tier-1 meta-controller.** Registers a new project and creates its Tier-2 worker.

## Trigger

```
/bootstrap-project <PROJECT_NAME> <WORKSPACE_PATH>
```

Example:

```
/bootstrap-project billing /Users/me/code/billing
```

## What this skill does

1. **Validate inputs.**
   - `PROJECT_NAME` is a short slug (lowercase, dashes ok, no spaces).
   - `WORKSPACE_PATH` is an absolute path. If it doesn't exist, confirm with the human that creating an empty directory is intended.

2. **Run a dry-run first.**

   ```bash
   bash <template>/scripts/setup-new-project.sh <PROJECT_NAME> <WORKSPACE_PATH> --dry-run
   ```

   Show the human what would happen.

3. **On confirmation, run for real.**

   ```bash
   bash <template>/scripts/setup-new-project.sh <PROJECT_NAME> <WORKSPACE_PATH>
   ```

   The script:
   - Ensures the workspace exists
   - Runs `openclaw agents add <PROJECT_NAME>-worker --cwd <WORKSPACE_PATH>`
   - Appends to `~/.config/agent-projects.yaml`
   - Runs `bd init` in the workspace
   - Copies `AGENTS.md` (substituting `<PROJECT_NAME>`) and a starter `CLAUDE.md`

4. **Confirm registration.** Print the updated registry entry to the human.

5. **Print follow-up steps.**
   - Wire the loop-liveness hook in `~/.claude/settings.json` (if not already).
   - Suggest a first dispatch to verify: `/dispatch-worker <PROJECT_NAME> "Status report: bd ready queue."`

## Constraints

- **Idempotent.** Re-running on an already-registered project should refresh, not clobber. The script handles this.
- **Do not modify `~/.claude/settings.json` automatically.** The hook wiring is documented in the output but left for the operator to apply, because settings.json is a personal file.
- **Do not use `openclaw agents delete`** to retire a project — it trashes the workspace. To retire, edit `~/.openclaw/openclaw.json` directly and remove the entry from `~/.config/agent-projects.yaml`. (This is in `docs/nuances-learned.md` item #6.)

## When to use

- A new project enters the rotation.
- An existing project needs its worker config refreshed (e.g., after a workspace move).

## Related skills

- `/dispatch-worker` — dispatch a task to the newly-registered worker
- `/audit-watchdog` — verify the new worker shows up in the next health sweep
