# Cron Watchdog

How the Tier-1 meta-controller stays awake.

## Two distinct cron registries — know which is which

This is the single most confused thing about this pattern. There are **two** scheduling systems in play, and they look superficially similar:

| | Used for | Location | Schema |
|--|----------|----------|--------|
| Claude Code `ScheduleWakeup` | The meta-controller's own 30-min tick | `~/.claude/...` runtime state | Internal to Claude Code |
| OpenClaw cron registry | Periodic OpenClaw-side jobs (worker pings, file-watch triggers) | `~/.openclaw/cron/jobs.json` | OpenClaw's own JSON schema |

The Tier-1 watchdog uses **`ScheduleWakeup`**, not OpenClaw cron. The OpenClaw cron registry is used for narrower OpenClaw-side jobs and is famously footgun-prone (see [supervisor-cron-trap.md](supervisor-cron-trap.md)).

Neither is the OS-level `crontab`. We avoid OS crontab entirely for this pattern because:

- OS crontab can't carry chat context.
- `launchd` on macOS adds another layer of confusion.
- We want the cron's *behavior* (wake up, look around, decide what to do) to live inside the same model that owns the dispatch logic.

## ScheduleWakeup cadence

- **Default:** every 30 minutes.
- **Identity-level mandate.** If the cron isn't armed, the meta-controller is not fully operational and says so.
- **Arming:** at the start of every session, the meta-controller checks for an existing wakeup; if absent, arms one. The check is cheap; the cost of skipping it is a multi-hour outage.

Why 30 minutes specifically:

- Long enough that the per-tick token cost is bounded.
- Short enough to catch AWS SSO expiry (which is ~1h) before it hits.
- Short enough that a stall surfaces within a single human work-block.

Override only with a reason. If you go to 15 min, you're paying double. If you go to 60, you'll miss AWS expiry and the watchdog becomes useless for stall detection.

## The standard tick prompt

The wakeup fires a deterministic prompt. The meta-controller's response to it is the **digest**. The prompt is roughly:

```
Watchdog tick. Produce the standard 5-section digest:
1. Active dispatches (worker, start, expected end, last-known status)
2. Completed-unsurfaced outputs (paths and one-line summaries)
3. State changes since last tick (bd ready deltas per project, AWS SSO TTL,
   OpenClaw gateway health, any unexpected dead processes)
4. Awaiting user input (blockers + the actual question + cost of waiting)
5. Routine state (one-liner)

If §1–§4 are all empty, say so explicitly with the concrete values checked.
Never ship a tick containing only §5.
```

The wakeup itself doesn't render to the human surface; the meta-controller decides whether the digest is interesting enough to surface. Rules of thumb:

- **Always surface** if §1, §2, or §4 are nonempty.
- **Surface §3** if it includes anything actionable ("AWS expires in 8m", "new urgent bd item").
- **Don't surface** a tick whose only content is §5 unless it's been > 4 ticks since the last surfacing (in which case, surface anyway — silence is suspicious).

## The `.dispatch-surfaced.tsv` closure invariant

When the meta-controller dispatches a background task, it appends to `~/.claude/projects/<id>/memory/dispatches.tsv`:

```
<timestamp>    <worker>    <bd_id>    <pid_or_session>    <expected_end>    <status>    <output_path>    <surfaced?>
```

`surfaced?` is `0` or `1`. The watchdog enforces:

- Any row with `status=completed` and `surfaced?=0` for more than **two consecutive ticks** is a §2 entry in the digest, and the digest *must* be surfaced.
- The meta-controller flips `surfaced?` to `1` only after showing the human.

This makes "I forgot to tell you it finished" structurally impossible — or at least loud.

## UserPromptSubmit hook: `loop-liveness-hook.sh`

Independent of the cron, every time the human submits a prompt to the meta-controller, the hook (`scripts/loop-liveness-hook.sh`) injects three pieces of context:

1. **Watchdog freshness.** Time since last tick. If > 35 min, prepend "⚠️ watchdog STALE — last tick X min ago" so the meta-controller surfaces it immediately.
2. **Running dispatches.** `pgrep -af openclaw` output, lightly filtered.
3. **Unsurfaced completed outputs.** Glob `/tmp/*.out` for files that match the dispatch log's pending entries.

The hook is wired in `~/.claude/settings.json` under `hooks.UserPromptSubmit`. The template ships a recommended `settings/claude-code-settings.json` you can copy.

## Debugging the watchdog

### "watchdog STALE — last tick X min ago"

Means: the hook's freshness check failed.

Steps:

1. Check whether `ScheduleWakeup` is armed. If not, re-arm.
2. Check whether the previous tick errored (look at the tick history in `~/.claude/projects/<id>/memory/watchdog.tsv` or equivalent).
3. If the OS was asleep, that's expected — note it and move on.
4. If the cron is armed but ticks aren't firing, it's a Claude Code runtime issue; surface to the human.

### Watchdog ticks fire but produce only §5

That's the [nuances-learned #10](nuances-learned.md) failure mode. The model is taking the easy way out. Adjust the prompt to require explicit values in §3 ("AWS SSO TTL: 47m", not "AWS SSO: fine").

### Watchdog ticks fire twice

Almost certainly the supervisor-cron trap. You have a second wakeup armed somewhere — either a leftover from a prior session, or (if you've foolishly migrated to OpenClaw cron) a hardcoded path that's still active. See [supervisor-cron-trap.md](supervisor-cron-trap.md).

### Watchdog surfaces too aggressively

Tune the surface-decision rules. The defaults err on the side of surfacing; in low-volume periods the human gets a notification per tick. Options:

- Bundle multiple ticks' worth of §3 changes before surfacing.
- Only surface §3 when the deltas exceed a threshold (configurable).
- Don't change the *check* cadence — only the *surface* cadence.

## A note on calendar drift

If you keep the laptop closed for hours, the cron doesn't fire while the OS sleeps. On wake, the meta-controller should:

1. Notice the gap in tick history.
2. Run a single "catch-up tick" that aggregates state changes since the gap.
3. Resume the normal cadence.

This catch-up logic lives in the watchdog prompt; the meta-controller should treat a long gap as a §3 state change ("system was asleep N minutes; rechecking everything").

## Related

- [supervisor-cron-trap.md](supervisor-cron-trap.md) — what *not* to do with OpenClaw's cron registry
- [nuances-learned.md](nuances-learned.md) item #10 — terse-tick failure mode
- `scripts/health-watchdog.sh` — the actual sweep
- `scripts/loop-liveness-hook.sh` — the UserPromptSubmit hook
- `settings/claude-code-settings.json` — recommended hook wiring
