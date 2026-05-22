# Supervisor Cron Trap — Postmortem

A specific outage class worth its own writeup, because it took an embarrassingly long time to diagnose the first time.

## Symptom

A long-running writer process (data-gen pipeline, batch generator, etc.) keeps producing **duplicate output rows every ~1 hour**, despite:

- Resume logic that builds a `done_keys` set on startup and skips already-written keys.
- A clean single-process launch.
- No obvious supervisor in `crontab -l`.
- No obvious supervisor in `launchctl list`.

The duplicates cluster around timestamps that are roughly hourly. You kill the writer. An hour later, a new writer appears with a fresh PID, writing more duplicates. You did not start it.

## Root cause

**OpenClaw maintains its own internal cron registry**, separate from OS crontab, at:

```
~/.openclaw/cron/jobs.json
```

A monitor cron job had been installed days earlier. Its command was something like:

```json
{
  "id": "monitor-writer",
  "interval_minutes": 60,
  "enabled": true,
  "command": "bash /Users/<user>/scripts/check-writer.sh /tmp/writer-2024-11-15-run-A.pid"
}
```

Note the hardcoded path: `/tmp/writer-2024-11-15-run-A.pid`. That PID file corresponded to a *specific historical run*. The `check-writer.sh` script is "smart": if the PID file's process is dead, **it relaunches the writer**, intending to be a supervisor.

Sequence of events:

1. Original run completes. PID file goes stale.
2. New run launches under a *different* PID file path (because someone — possibly the original operator — changed the convention).
3. The new run is healthy and producing output to the same JSONL.
4. The cron fires hourly. Looks at the *old* PID file path. Process is dead. "Resumes" — launches a duplicate writer with no awareness of the new run.
5. The duplicate writer starts up, reads the JSONL, builds its `done_keys` from the on-disk state — but the *currently in-flight* writes from the legitimate writer aren't on disk yet, so the duplicate happily reproduces them. Duplicates ensue.
6. The duplicate completes its work and exits. An hour later, the cron fires again. PID file path is *still* stale. Process is *still* dead (the duplicate exited). The cron resumes again. Another duplicate. And so on.

## Diagnosis

The decisive step was reading the *cron-spawned session's transcript*. OpenClaw logs each cron-triggered session, and the session-history view showed an unattributed writer process being launched on the hour, with a `triggered_by: cron job-id=monitor-writer` annotation. That eliminated the human-error hypothesis.

A faster path to the same answer, the second time you hit this:

```bash
cat ~/.openclaw/cron/jobs.json | python3 -m json.tool
```

and inspect every `enabled: true` job. Anything referencing a hardcoded PID path, a hardcoded run name, or a "resume if dead" command is suspect.

## Fix

1. Find the offending job in `~/.openclaw/cron/jobs.json`.
2. **Set `enabled: false`.** Do not delete the entry — keep the record. Restart the OpenClaw gateway if needed for the change to apply (it usually picks up edits without restart, but restarting is safe and definitive).
3. Kill any duplicate writers still alive (`pgrep -af writer` then `kill`).
4. Restart the legitimate writer under its new pidfile.
5. **Add a routine watchdog check** (in `health-watchdog.sh` or equivalent) that inspects `~/.openclaw/cron/jobs.json` for `enabled: true` jobs whose commands reference paths that don't exist on disk. Surface these as §3 state-change items.

## The general lesson

When you restart a long-running process **under a new PID file path** (or new convention, new naming scheme, new directory), you must:

- Disable any supervisor cron that was bound to the old path.
- Confirm the disable took effect (`cat the JSON, verify enabled:false`).
- Only then start the new process.

Conversely, when you *set up* a supervisor cron, prefer:

- A **stable PID file path** that is always updated by the current process (e.g., `/tmp/<PROJECT>-current.pid`, owned by whichever writer is currently legitimate).
- A "check if the process is the *expected* one" step, not just "is *something* alive at this PID."
- An explicit allowlist of writer identifiers, not just any-process-found.

The example cron registry in `examples/example-cron-jobs.json` shows the safe shape.

## Why this is OpenClaw-specific

Other agent runtimes don't have an internal cron registry in this shape. The OpenClaw cron registry is powerful (you can schedule agent invocations, file watches, monitor jobs all in one place) but it's also a footgun because:

- It's not visible from `crontab -l` / `launchctl list` — operators looking for "what cron is running this" don't think to check it.
- Jobs persist across OpenClaw restarts (which is normally what you want).
- "Smart" supervisor patterns (relaunch-if-dead) interact badly with operational changes (new PID file paths).

The fix isn't to avoid OpenClaw cron — it's to know it exists, audit it routinely, and prefer stable PID paths.

## Quick audit command

Drop this into your watchdog or run it manually:

```bash
python3 -c '
import json, os, pathlib
p = pathlib.Path.home() / ".openclaw" / "cron" / "jobs.json"
if not p.exists():
    print("no cron registry"); raise SystemExit
data = json.loads(p.read_text())
for job in data.get("jobs", []):
    if not job.get("enabled"):
        continue
    cmd = job.get("command", "")
    # Heuristic: flag any hardcoded /tmp/*.pid references
    if "/tmp/" in cmd and ".pid" in cmd:
        print(f"REVIEW: {job.get(\"id\")} -> {cmd}")
'
```

This won't catch every variant of the trap, but it catches the most common shape.

## Related

- [nuances-learned.md](nuances-learned.md) item #1 — same lesson in the postmortem-template shape
- [cron-watchdog.md](cron-watchdog.md) — distinguishes ScheduleWakeup from OpenClaw cron from OS crontab
- `examples/example-cron-jobs.json` — safe cron registry shape
