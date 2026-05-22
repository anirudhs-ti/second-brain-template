# Architecture

This document describes the three-tier orchestration pattern used by this template. Read [README.md](../README.md) first for the elevator pitch; this doc is the full writeup.

## 1. The three tiers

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

Each tier has:

- a distinct **memory boundary** (what it can read/write),
- a distinct **cost profile** (Tier 3 is the most expensive per task),
- a distinct **failure mode** (Tier 1 stalls silently, Tier 2 fakes closure, Tier 3 silently downgrades).

The separations are load-bearing. Collapsing two tiers into one always seems to simplify and always causes a regression within a week.

## 2. State boundaries

| State | Owned by | Location | Mutable by |
|-------|----------|----------|------------|
| Project registry | Tier 1 | `~/.config/agent-projects.yaml` | Tier 1 only |
| Cross-project dispatch log | Tier 1 | `~/.claude/projects/<id>/memory/dispatches.tsv` | Tier 1 only |
| Watchdog tick history | Tier 1 | `~/.claude/projects/<id>/memory/watchdog.tsv` | Tier 1 only |
| OpenClaw agent configs | Tier 1 (meta-infra) | `~/.openclaw/openclaw.json`, `~/.openclaw/agents/<name>/` | Tier 1 only |
| OpenClaw cron registry | Tier 1 | `~/.openclaw/cron/jobs.json` | Tier 1 only |
| Project code | Tier 2 | `<workspace>/` | Worker for that project only |
| Project tasks | Tier 2 | `<workspace>/.beads/` | Worker for that project only |
| Project memory | Tier 2 | `<workspace>/MEMORY.md`, `<workspace>/memory/` | Worker for that project only |
| Subagent transcripts | Tier 3 (ephemeral) | `/tmp/*-subagent-*.log` | Tier 3 writes; Tier 2 reads |

If Tier 1 ever writes to a tier-2 location (or vice versa) that's a bug — the layering is broken. Audit grep for cross-tier writes once a month.

## 3. Communication channels

- **Tier 1 → Tier 2:** `openclaw agent --agent <WORKER_AGENT> -p "<prompt>"`. Synchronous for short tasks, backgrounded for long ones (with the dispatch logged in `dispatches.tsv`).
- **Tier 2 → Tier 1:** the worker's stdout. The meta-controller parses the structured response block (see `AGENTS.md` §10).
- **Tier 2 → Tier 3:** `bash scripts/dispatch-subagent.sh ...`. Always wrapped — never call `claude -p` directly. The wrapper enforces the audit trail.
- **Tier 3 → Tier 2:** transcript file on disk. The worker reads it and decides whether to trust the result.
- **Tier 1 ↔ Human:** the chat surface (terminal, web UI, channel). Tier 1 speaks in human-register.
- **Tier 2 ↔ Human:** *never directly*. The human always goes through Tier 1. If the human is talking directly to a worker, that's a debugging session, not normal flow.

## 4. Worked example A — implement feature X in project Y

Human says: *"Add a `--dry-run` flag to project Y's `ingest` command and write a test."*

1. **Tier 1 parses intent.** Verb: `implement`. Object: `project Y`, feature: dry-run flag on `ingest`.
2. **Tier 1 looks up the worker.** Reads `~/.config/agent-projects.yaml`, finds `Y → worker_agent: Y-worker`.
3. **Tier 1 crafts the prompt** at the task level, not implementation level:

   ```
   Add a --dry-run flag to the `ingest` CLI in this project. Behavior: 
   parse and validate inputs, log what would be written, but do not 
   write. Add a unit test that exercises both modes. Open a bd ticket, 
   close it when committed + pushed + tests pass. Report back.
   ```

4. **Tier 1 dispatches:**

   ```bash
   openclaw agent --agent Y-worker -p "<prompt above>"
   ```

5. **Tier 2 worker session** in project Y's workspace:
   - Reads its `AGENTS.md` (Tier-2 identity).
   - `bd create -t "ingest --dry-run flag"` → gets a ticket id (say `Y-17`).
   - `bd start Y-17`.
   - Reads the `ingest` source. Decides this is < 30 min inline work, no Mode E needed.
   - Edits the source, adds a test, runs the test suite locally.
   - Commits, pushes.
   - `bd close Y-17` (closure invariant satisfied: committed, pushed, tests pass).
   - Returns the structured response block.
6. **Tier 1 synthesizes** and tells the human: "Done. `--dry-run` flag added to `ingest`, tested, committed as `<sha>`. bd ticket Y-17 closed."

At no point did Tier 1 read project Y's source code, and at no point did Tier 2 know that any other project exists.

## 5. Worked example B — status of all my projects

Human says: *"What's the status of all my projects?"*

1. **Tier 1 reads the registry** and gets the list of projects: `A, B, C, D`.
2. **Tier 1 dispatches in parallel** (because the dispatches are independent):

   ```bash
   openclaw agent --agent A-worker -p "Status report: bd ready count, in_progress count, last commit, dirty?" &
   openclaw agent --agent B-worker -p "Status report: ..." &
   openclaw agent --agent C-worker -p "Status report: ..." &
   openclaw agent --agent D-worker -p "Status report: ..." &
   wait
   ```

3. **Each Tier-2 worker** runs `bd ready | wc -l`, `bd in_progress | wc -l`, `git log -1 --oneline`, `git status --porcelain | wc -l`, returns a one-line summary.
4. **Tier 1 collates** the four lines into a table and presents it to the human.

Note: Tier 1 does **not** itself walk the registry's workspace paths and run `bd` or `git` directly. That would skip Tier 2 and break the layering. Workers run those commands in their own sessions.

## 6. Worked example C — long-running data-gen task with watchdog intervention

Human says: *"Kick off the nightly data-gen run for project D."*

1. **Tier 1 dispatches** with a long-running expectation (annotates the dispatch as backgrounded, expected runtime 4 hours).
2. **Tier 2 worker D** starts the data-gen process, writes its PID to a pidfile at a *stable, ever-updated* path (see [nuances-learned.md](nuances-learned.md) item 2), records the run in `bd`, returns "started, PID=12345" to Tier 1.
3. **Tier 1 logs the dispatch** in `dispatches.tsv` with the expected completion time.
4. **Watchdog tick at +30m:** Tier 1 checks `~/.claude/projects/<id>/memory/dispatches.tsv`, sees the dispatch is in-flight, dispatches `openclaw agent --agent D-worker -p "ping: is PID 12345 alive and making progress?"`.
5. **Worker D** runs `ps -p 12345`, checks the output JSONL line count delta, returns "alive, +1200 rows since last tick."
6. **Watchdog tick at +90m:** worker reports "alive, +0 rows since last tick" — a stall.
7. **Tier 1's digest** surfaces this under §3 "state changes": "Project D data-gen stalled at row 4500/10000 for >30m." Awaiting user input → yes, human needs to decide kill/wait.
8. **Human says kill.** Tier 1 dispatches `openclaw agent --agent D-worker -p "kill PID 12345, mark bd ticket as blocked with reason 'stalled — needs investigation'"`. Worker does so, returns confirmation. Tier 1 announces.

The watchdog's job is to *notice* and *surface*, not to silently kill. The intervention decision is the human's.

## 7. Worked example D — multi-file refactor delegated to Mode E

Human says: *"In project A, refactor the `auth` module so the token store is pluggable."*

1. **Tier 1 dispatches** to `A-worker`: "Refactor auth module to make token store pluggable. This touches several files; use Mode E if appropriate. Open a bd ticket, return audit trail."
2. **Worker A** triages: this touches > 5 files, benefits from a fresh large context window, is well-scoped. Mode E is appropriate.
3. **Worker A** writes a task file at `/tmp/A-refactor-task-<ts>.md`:

   ```markdown
   Refactor `<workspace>/src/auth/` so the token store is a pluggable 
   interface. Default impl: existing in-memory store. Add a `RedisStore` 
   impl skeleton (no Redis client wiring yet, just the interface).
   Update tests. Do not change public auth API surface.
   ```

4. **Worker A** invokes the wrapper:

   ```bash
   bash <template>/scripts/dispatch-subagent.sh \
     --task-file /tmp/A-refactor-task-<ts>.md \
     --transcript /tmp/A-subagent-<ts>.log
   ```

5. **Wrapper** spawns `claude -p` with explicit `--model claude-opus-4-7` and high thinking budget. Before returning, it greps the transcript for the model-and-thinking signature. If absent, exits non-zero.
6. **Wrapper exits 0**, transcript shows Opus 4.7 + 8K thinking tokens, refactor diff is in the transcript.
7. **Worker A** reviews the diff (does not blindly apply), applies it to the workspace, runs tests, fixes the inevitable two test failures, commits, pushes.
8. **Worker A** closes the `bd` ticket with a close-comment that includes the transcript path: `/tmp/A-subagent-<ts>.log`.
9. **Worker A** returns the structured response block to Tier 1, including `ARTIFACTS: /tmp/A-subagent-<ts>.log`.
10. **Tier 1 synthesizes** for the human: "Done. Refactor applied across 7 files, tests green, audit trail at `/tmp/A-subagent-<ts>.log` (Opus 4.7, 8K thinking tokens)."

If the wrapper had exited non-zero (Sonnet fallback), the worker would *not* apply the diff. It would either re-run or escalate.

## 8. Why these specific separations

- **Tier 1 thin / Tier 2 thick:** the human wants one conversational entry point, but each project has too much specific context to fit a single agent's working memory across all projects.
- **Tier 2 → Tier 3 wrapped:** `claude -p` is great but has three documented silent-fallback failure modes (see [headless-subagents.md](headless-subagents.md)). The wrapper makes them noisy.
- **Watchdog at Tier 1, not Tier 2:** workers don't know about other projects, and a per-project watchdog can't notice "all workers idle, AWS expired, OpenClaw gateway down."
- **`bd` at Tier 2, not Tier 1:** a centralized task queue would couple projects. `bd` per project keeps the queue near the work; Tier 1 reads across queues read-only.

## 9. Failure modes (cross-tier)

| Symptom | Likely cause | Remediation |
|---------|--------------|-------------|
| Watchdog tick stops arriving | `ScheduleWakeup` cron died; OS shut down between ticks | Re-arm at session start; see `docs/cron-watchdog.md` |
| Duplicate worker processes on same project | OpenClaw cron registry holding a stale "resume" job | See `docs/supervisor-cron-trap.md` |
| Subagent output looks suspiciously Sonnet-shaped | Silent fallback (3 modes) | Wrapper should have caught it; if not, audit wrapper invocation |
| Worker reports "done" but `bd` shows ticket still open | Worker forgot to close; or closure invariant not met | Tier 1 surfaces; worker re-confirms |
| Two workers claim the same project | Registry has duplicate entry | Tier 1 owns the registry; dedupe |

## 10. Beyond the template

This template encodes one specific orchestration shape. Variations that have been tried and the tradeoffs:

- **Per-project Tier-1 instead of one global Tier-1:** simpler boundaries, but loses the cross-project digest. Worth it only if you have one big project and several small ones.
- **Skip Tier 2 entirely and have Tier 1 dispatch to Tier 3 directly:** loses the project-memory layer; Tier 3 is one-shot and has no `bd` to track ongoing work. Only viable for truly stateless tasks.
- **Tier 2 workers running on remote machines:** works, but adds an SSH hop to the dispatch latency. Use a tunnel and a shared OpenClaw gateway.

## Related

- [nuances-learned.md](nuances-learned.md)
- [headless-subagents.md](headless-subagents.md)
- [cron-watchdog.md](cron-watchdog.md)
- [supervisor-cron-trap.md](supervisor-cron-trap.md)
