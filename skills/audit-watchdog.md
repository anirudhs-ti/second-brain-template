# /audit-watchdog

**Slash command for the Tier-1 meta-controller.** Runs the health-watchdog sweep on demand and renders the digest.

## Trigger

```
/audit-watchdog
```

## What this skill does

1. **Run the sweep.**

   ```bash
   bash <template>/scripts/health-watchdog.sh
   ```

   The script appends a tick line to `~/.claude/projects/<id>/memory/watchdog.tsv` and prints a digest to stdout.

2. **Augment with dispatch state.** Read `~/.claude/projects/<id>/memory/dispatches.tsv`. Identify:
   - rows with `status=in_flight` (Active dispatches → §1)
   - rows with `status=completed` and `surfaced=0` (Unsurfaced outputs → §2)

3. **Render the 5-section digest** to the human:
   1. Active dispatches
   2. Completed-unsurfaced outputs
   3. State changes (from the sweep output)
   4. Awaiting user input
   5. Routine state (one-liner)

4. **Never ship §5-only.** If sections 1–4 are all empty, say so *explicitly* with the concrete values that were checked (e.g., "0 active dispatches, 0 unsurfaced outputs, AWS SSO valid 47m, OpenClaw gateway healthy, 4/4 workers responsive, bd ready totals: 12 across 4 projects"). Silence is indistinguishable from a hung watchdog.

5. **Flip `surfaced` to 1** for any unsurfaced outputs that were just shown to the human.

## When to use

- The human asks "what's going on?" / "any updates?" / "status?"
- A scheduled tick has fired (this skill is also the body of the scheduled wakeup).
- After a long external event (laptop sleep, network outage) to recheck state.

## Constraints

- **Read-only across projects.** The meta-controller does not enter workspaces; the sweep uses `bd` etc. but reports aggregates.
- **Cheap.** The sweep should complete in seconds. If it takes longer, something is wrong (often a worker timing out on a ping).
- **Honest about what was checked.** If `aws-cli` isn't installed, say "AWS check skipped (no aws-cli)". Don't silently pass.

## Related skills

- `/dispatch-worker` — dispatch a task to a project worker
- `/bootstrap-project` — register a new project
