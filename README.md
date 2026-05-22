# second-brain-template

A starter kit for the **Second-Brain + OpenClaw + headless-subagent** orchestration pattern: a thin meta-controller that watches everything, project-scoped workers that own their codebases, and one-shot headless subagents for deep work.

This template is meant to be cloned and customized. The contents are deliberately opinionated — they encode the lessons from running this pattern in production, including the failure modes that aren't obvious until you hit them.

## What this is

A three-tier orchestration pattern for long-running, multi-project assistant work:

```
┌─────────────────────────────────────────────────────────────┐
│  Tier 1: Second Brain Claude Code (Meta-Controller)         │
│  - Thin reasoning + dispatch layer                          │
│  - Maintains project registry, holds NO project context     │
│  - Routes intent → project worker via OpenClaw              │
│  - Watches via cron (ScheduleWakeup every 30 min)           │
│  - Owns auto-memory at ~/.claude/projects/<id>/memory/      │
└────────────────────────┬────────────────────────────────────┘
                         │ openclaw agent --agent <WORKER_AGENT>
                         ▼
┌─────────────────────────────────────────────────────────────┐
│  Tier 2: OpenClaw Project Workers (per-project)             │
│  - One worker per project, lives in its workspace           │
│  - Reads project CLAUDE.md/AGENTS.md, knows its codebase    │
│  - Uses bd (beads) for in-project task tracking             │
│  - Can spawn Tier-3 headless subagents for deep work        │
│  - Identity stored at ~/.openclaw/agents/<name>/            │
└────────────────────────┬────────────────────────────────────┘
                         │ bash scripts/dispatch-subagent.sh
                         ▼
┌─────────────────────────────────────────────────────────────┐
│  Tier 3: Headless Claude Code Subagents (verified Opus 4.7) │
│  - Spawned via `claude -p` with explicit model + thinking   │
│  - Wrapped by dispatch-subagent.sh which proves Opus + Hi   │
│  - Produces audit trail (otherwise silently falls back to   │
│    Sonnet under three failure modes — DOCUMENT these)       │
│  - Use for: multi-file refactors, expert review, deep work  │
└─────────────────────────────────────────────────────────────┘
```

The pattern separates **reasoning about projects** (Tier 1) from **acting on projects** (Tier 2) from **expensive deep work** (Tier 3). Each tier has a different memory boundary, a different cost profile, and a different failure mode.

## Quickstart

```bash
# 1. Clone the template
git clone <this-repo> ~/my-second-brain
cd ~/my-second-brain

# 2. Bootstrap a new project worker
bash scripts/setup-new-project.sh <PROJECT_NAME> ~/code/<PROJECT_NAME>

# 3. Inspect the registry
cat ~/.config/agent-projects.yaml

# 4. Dispatch your first task
openclaw agent --agent <PROJECT_NAME>-worker -p "Status report: list bd ready queue."
```

The setup script is idempotent. Re-running it on an existing project will refresh the worker config without clobbering local edits, and supports `--dry-run` to preview what it will do.

## When to use this pattern

Use it when **all** of the following are true:

- You have 3+ active projects and switching context between them is expensive.
- Tasks run for minutes-to-hours, not seconds — you need a watchdog to notice stalls.
- You want a single conversational entry point (the meta-controller) but isolated per-project state.
- You need an audit trail of what model + thinking budget actually ran.
- You're comfortable with `bd` (beads) or another structured task store; you do not want TODOs scattered across markdown files.

## When NOT to use this pattern

- One-off scripting or single-project work — the overhead is not worth it.
- Anything requiring sub-second latency — the dispatch hop adds seconds.
- Environments where you can't run background processes (locked-down CI, ephemeral sandboxes).
- If you want a fully autonomous agent loop with no human supervision — this pattern explicitly assumes a human in the loop, and the watchdog is tuned to surface things to that human rather than self-resolve.

## Key terms

| Term | Meaning |
|------|---------|
| **Meta-Controller** / Second Brain | Tier-1 Claude Code instance. Owns the project registry, dispatches to workers, runs the watchdog cron. |
| **Worker** | Tier-2 OpenClaw agent bound to a project workspace. Owns `bd` queue and project memory. |
| **Headless subagent** | Tier-3 one-shot `claude -p` invocation, wrapped to prove Opus 4.7 + high-thinking ran. |
| **Dispatch** | Meta-controller → worker call via `openclaw agent --agent <name> -p <prompt>`. |
| **Watchdog tick** | One iteration of the 30-min ScheduleWakeup loop. Produces a digest. |
| **`bd`** | beads — structured task DB stored in `.beads/`. The project's source of truth for work-in-flight. |
| **Mode E** | The worker is permitted to spawn a Tier-3 subagent. Distinguished from inline work. |
| **Surfaced output** | A completed background task whose result the meta-controller has shown to the user. The closure invariant is "no completed `.out` left unsurfaced." |

## Repository layout

```
.
├── README.md                       ← you are here
├── CLAUDE.md                       ← Tier-1 meta-controller identity
├── AGENTS.md                       ← Tier-2 worker identity (template)
├── LICENSE                         ← MIT
├── docs/
│   ├── architecture.md             ← full 3-tier writeup + 4 worked examples
│   ├── nuances-learned.md          ← 10 hard-won lessons (READ THIS FIRST)
│   ├── beads-integration.md        ← why bd, not markdown TODOs
│   ├── cron-watchdog.md            ← ScheduleWakeup + 30-min cadence + digest
│   ├── headless-subagents.md       ← Opus 4.7 audit + 3 silent-fallback modes
│   ├── supervisor-cron-trap.md     ← postmortem of the duplicate-writer bug
│   └── worktree-hygiene.md         ← one task, one worktree
├── scripts/
│   ├── setup-new-project.sh        ← bootstrap a new worker
│   ├── dispatch-subagent.sh        ← Tier-3 wrapper with audit trail
│   ├── health-watchdog.sh          ← the watchdog sweep
│   └── loop-liveness-hook.sh       ← UserPromptSubmit hook
├── skills/
│   ├── dispatch-worker.md          ← /dispatch-worker slash command
│   ├── audit-watchdog.md           ← /audit-watchdog slash command
│   └── bootstrap-project.md        ← /bootstrap-project slash command
├── examples/
│   ├── example-cron-jobs.json      ← safe OpenClaw cron registry shape
│   └── example-dispatch.md         ← end-to-end annotated walkthrough
└── settings/
    └── claude-code-settings.json   ← recommended Claude Code settings
```

## Documentation index

Start with the architecture overview, then read the nuances doc before doing anything in production:

- [docs/architecture.md](docs/architecture.md) — the 3-tier model in full
- [docs/nuances-learned.md](docs/nuances-learned.md) — every hard-won lesson; **read this**
- [docs/beads-integration.md](docs/beads-integration.md) — `bd` task tracking
- [docs/cron-watchdog.md](docs/cron-watchdog.md) — the 30-min watchdog loop
- [docs/headless-subagents.md](docs/headless-subagents.md) — Tier-3 wrapper + audit
- [docs/supervisor-cron-trap.md](docs/supervisor-cron-trap.md) — postmortem of duplicate-writer bug
- [docs/worktree-hygiene.md](docs/worktree-hygiene.md) — one task, one worktree

## Honest limitations

- **Not autonomous.** The watchdog is tuned to interrupt the human when something is off, not to silently self-heal. If you want a hands-off agent, this isn't it.
- **macOS-first.** Scripts avoid `setsid` and other Linux-isms, but the watchdog cron assumes BSD `launchd`/`crontab` semantics. Linux works but is less battle-tested here.
- **OpenClaw-specific.** Tier-2 assumes OpenClaw. You could swap in another agent runtime, but the cron-registry quirk documented in `supervisor-cron-trap.md` is OpenClaw-specific.
- **Claude-specific.** Tier-3 uses `claude -p` and verifies Opus 4.7. Adapting to another model requires rewriting `dispatch-subagent.sh` and re-deriving the silent-fallback failure modes.
- **Cost.** Tier-3 dispatches with high-thinking budgets are not cheap. The wrapper prints token usage so you can audit, but you have to look at it.

## Contributing

This template is opinionated and the opinions are load-bearing. Before changing a default, read the nuance it encodes — most of the seemingly-weird choices are the result of a specific outage. PRs that add a lesson to `docs/nuances-learned.md` are welcome.

## License

[MIT](LICENSE).
