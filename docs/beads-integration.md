# Beads (`bd`) Integration

This template uses **`bd`** (beads) as the canonical per-project task store at Tier 2. This doc explains how, and why we don't use markdown TODOs.

## Why `bd` over markdown TODOs

| Concern | Markdown TODO | `bd` |
|---------|---------------|------|
| Single source of truth | Spreads across `TODO.md`, comments, chat | One `.beads/` DB per project |
| Dependency graph | Implicit / undocumented | First-class `bd link --blocks` |
| Ready queue | Manual scan | `bd ready` filters out blocked items |
| Status lifecycle | Strikethroughs, deletions | `created → started → blocked → closed` with audit trail |
| Cross-session resume | "Where was I?" | `bd ready` + `bd show <id>` |
| Cross-project read by Tier 1 | Each project has a different TODO format | Uniform schema |
| Closure auditability | "Looks done?" | Close requires explicit `bd close <id>`; comments persist |

The Tier-1 meta-controller reads `bd` queues across projects when generating its watchdog digest. If projects used ad-hoc markdown TODOs, the meta-controller would need a parser per project. `bd` standardizes the interface.

## Setup per project

`scripts/setup-new-project.sh` runs `bd init` in the project workspace. If you bootstrap manually:

```bash
cd <workspace>
bd init
# optionally configure a sync backend (e.g., dolt) if multiple machines
```

The `.beads/` directory should be committed to git so the queue is visible across machines.

## Day-to-day workflow

```bash
# Add a task
bd create -t "Implement --dry-run flag for ingest" \
          -d "Parse and validate, log instead of write. Add a test for both modes."

# What's ready?
bd ready

# Pick one up
bd start <id>

# Add a dependency
bd link <new-id> --blocks <existing-id>

# Add a comment / progress note (instead of editing the body)
bd comment <id> "Spec confirmed with user. Starting impl."

# Block it (waiting on something external)
bd block <id> "Waiting on infra team to provision the dev S3 bucket."

# Unblock
bd unblock <id>

# Close (only when closure invariant met)
bd close <id> "Committed in <sha>. Tests green. Output: /tmp/dry-run-demo.log."

# Sync (if using a remote backend)
bd dolt push
```

The exact subcommands depend on your `bd` version. Workers should run `bd help` once per session if uncertain — never assume.

## The closure invariant (repeated)

A `bd` ticket closes when **all** of:

- code committed,
- code pushed,
- relevant tests pass (and exist),
- artifacts have their paths recorded in the close comment,
- background processes have terminated cleanly or their PIDs/logs are recorded.

Quoted again here because it's the most-cheated rule in practice. If a ticket isn't *actually* done, leave it open with a comment explaining what's missing. "Close it and open a follow-up" is rarely actually followed up on.

See [AGENTS.md §6](../AGENTS.md) for the canonical phrasing.

## Patterns workers should follow

- **One ticket per dispatch.** When the meta-controller dispatches a task, the worker opens one ticket for it. Don't conflate dispatches into a single rolling ticket.
- **Subagent dispatches get their own ticket.** Mode E creates `bd-<id>-subagent` (or whatever naming) so the audit trail is queryable later.
- **Block early.** If you discover a dependency mid-task, `bd link --blocks` immediately. Don't wait until end-of-session to surface the graph.
- **Comment on important decisions.** Future-you (or another worker) reading the ticket should be able to reconstruct why.

## Patterns Tier 1 (meta-controller) follows

- **Never `bd create` from Tier 1.** Dispatch a worker who creates the ticket. Tickets created by Tier 1 don't have the worker's context.
- **Read-only `bd ready` across projects** in the watchdog digest. If queue depth is unusual (e.g., > 20 ready, 0 in_progress for > 24h), surface it as a §3 state-change item.
- **Don't `bd close` from Tier 1.** Workers close their own tickets.

## When `bd` isn't a fit

There are tasks that genuinely don't belong in `bd`:

- **Single-turn questions.** "What's in this file?" — no ticket needed.
- **Exploration spikes.** When you don't yet know the right ticket to open. Spike, then open the real ticket.
- **Meta-controller infra changes.** Things that affect *all* projects (e.g., updating the watchdog cadence). These belong in the Tier-1 memory notes, not in any project's `bd`.

Be honest about which is which. The opposite failure mode — creating a `bd` ticket for every micro-action — is also costly.

## Related

- [AGENTS.md](../AGENTS.md) — worker identity, §3 (task tracking) and §6 (closure invariant)
- [architecture.md](architecture.md) — state boundaries table
