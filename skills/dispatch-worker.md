# /dispatch-worker

**Slash command for the Tier-1 meta-controller.** Routes a task to a project's Tier-2 worker via OpenClaw.

## Trigger

```
/dispatch-worker <PROJECT_NAME> <task description>
```

Example:

```
/dispatch-worker billing "Add a --dry-run flag to the refund CLI and write a test."
```

## What this skill does

1. **Look up the worker.** Read `~/.config/agent-projects.yaml`. Find the `projects.<PROJECT_NAME>` entry. Extract `worker_agent` and `workspace`.
2. **Validate.** If the project isn't registered, stop and ask the human whether to register it (do not guess the workspace path).
3. **Compose a task-level prompt.** The prompt should be high-level, not implementation-level. The worker knows the codebase.
4. **Dispatch.**

   ```bash
   openclaw agent --agent <worker_agent> -p "<task prompt>"
   ```

   For tasks expected to take > 5 minutes, dispatch in the background and log to `~/.claude/projects/<id>/memory/dispatches.tsv`.
5. **Synthesize the response** for the human in the meta-controller's voice.

## Constraints

- **Never `cd` into the workspace yourself.** The meta-controller stays out of project workspaces. The worker handles all in-workspace operations.
- **Never read project source.** If the human's request requires source inspection to disambiguate, dispatch a quick "what does X look like?" probe to the worker first, then dispatch the real task.
- **Always log the dispatch** for the watchdog to track. Background dispatches in particular: PID, expected end, output path.

## Prompt-crafting guidance

Good prompts are:

- **Task-level**, not line-level. "Refactor auth so the token store is pluggable" ≫ "edit `auth.py` line 47".
- **Goal-stated**, not just verb-stated. "Add `--dry-run` to `refund` CLI so we can preview without writing" beats "add `--dry-run` to `refund`".
- **Closure-explicit.** Tell the worker how to close the loop: "open a bd ticket, close it when committed + tests pass + pushed".
- **Audit-explicit when Mode E is appropriate.** "This touches multiple files — consider Mode E. Return the transcript path in the bd close comment."

## Output to the human

After the dispatch returns:

- Lead with the outcome (done / in-flight / blocked).
- Include the `bd` ticket id and commit sha if applicable.
- If Mode E was used, mention it ("worker used a Tier-3 subagent, audit at `<path>`").
- If something blocked, state the blocker and the ask.

## Related skills

- `/audit-watchdog` — run the periodic health sweep
- `/bootstrap-project` — register a new project
