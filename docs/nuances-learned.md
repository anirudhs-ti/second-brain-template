# Nuances Learned

The most important file in this repo. Every item here is a lesson that cost real time or money to learn. Read it before changing defaults.

Each item follows the same shape:

- **What** — the failure symptom.
- **Why** — the root cause.
- **Fix** — what to do.
- **Smell** — how to recognize it next time.

---

## 1. OpenClaw internal cron registry is not crontab

**What.** A long-running background process keeps spawning duplicates every hour. You restart cleanly, the new run is fine, but an hour later a *second* process appears writing to the same output file. You check `crontab -l` — empty. You check the obvious places. Nothing.

**Why.** OpenClaw maintains its own cron-style scheduler at `~/.openclaw/cron/jobs.json`. It is **separate from OS crontab** and from the macOS launchd registry. A monitor job set up days ago — with a hardcoded path to a PID file that no longer exists — keeps firing on its interval. When the PID file doesn't exist, the job "helpfully" treats this as "the process died, let me resume it," and spawns a new instance of the writer. That new instance is the duplicate.

**Fix.**

1. List the OpenClaw cron registry:

   ```bash
   cat ~/.openclaw/cron/jobs.json | python3 -m json.tool
   ```

2. Find any job whose command references a stale PID file path or a one-shot-resume pattern.
3. Set `enabled: false` on it (do not delete — keep the audit trail). OpenClaw picks up the change without a restart, but a restart is cheap and certain.
4. **Always**: when you restart a long-running process under a *new* PID file path (because the old PID file was hardcoded into the job), disable the old cron first. The old cron will outlive the old process.

**Smell.** Hourly duplicates. Or "process magically restarts after I kill it." Look at the OpenClaw cron registry *before* looking at crontab.

See [supervisor-cron-trap.md](supervisor-cron-trap.md) for the full postmortem.

---

## 2. Concurrent-writer race on output JSONL files

**What.** A data-gen pipeline uses `--resume` to skip already-written rows. Resume is computed by building a set of `done_keys` from the existing JSONL on startup. Two processes start within a second of each other (because the supervisor-cron trap above, or because two humans hit "go"). Each sees the same `done_keys` set and starts working on the same un-done keys. Duplicates appear.

**Why.** The `done_keys` set is computed once at process startup. Anything in-flight in *another* process is not yet written to disk, so it's not in either process's `done_keys`. Both processes happily produce the same row.

**Fix.** Add a **pidfile + liveness check** to the writer entrypoint:

```bash
PIDFILE="/tmp/<PROJECT_NAME>-writer.pid"
if [ -f "$PIDFILE" ] && kill -0 "$(cat "$PIDFILE")" 2>/dev/null; then
  echo "writer already alive (pid $(cat "$PIDFILE")); refusing to launch" >&2
  exit 1
fi
echo $$ > "$PIDFILE"
trap 'rm -f "$PIDFILE"' EXIT
```

`--resume`-based skip-on-startup is not sufficient by itself. The pidfile is the actual mutex.

**Smell.** Duplicates in the output JSONL despite "obvious" resume logic. Especially if the cluster of duplicates is grouped near a process-start timestamp.

---

## 3. `--resume` offset bugs in nested/parallel loops

**What.** Resume is computed as `start_row_index = len(existing)` and used to seek into a nested generator. The generator's structure is: outer loop over configs (parallel), inner loop over candidate indices per config (sequential, with early-exit on retry-cap). After a crash, resume picks up at "row 4500" but the (config, candidate) coordinate it actually corresponds to is wrong — work is repeated for some configs and skipped for others.

**Why.** Count-based resume assumes a flat, deterministic iteration order. The actual order is `interleaved-by-config × early-exit-by-candidate`. The map from row-count to (config, candidate) is not injective and not monotonic.

**Fix.** Use a **set-based `done_keys`**:

```python
done_keys: set[tuple[str, int]] = set()
for line in existing_jsonl_lines:
    rec = json.loads(line)
    done_keys.add((rec["config_id"], rec["candidate_index"]))

for cfg in configs:
    for cand_idx in candidates_for(cfg):
        if (cfg.id, cand_idx) in done_keys:
            continue
        ...
```

This is also what feeds rule #2's `done_keys` set; the pidfile from #2 is what makes #3's set-based skip *correct under concurrency*.

**Smell.** Off-by-one resume errors, or resume that "works most of the time." It works most of the time because most iteration orders are mostly-flat.

---

## 4. Headless subagent silent fallback to Sonnet

**What.** You spawn a subagent with `claude -p ...` intending to get Opus 4.7 + high-thinking. The output comes back looking… fine. Quality is fine. But it's actually Sonnet 4.6 with default thinking, and you would never know unless you checked the audit trail.

**Why — three documented modes**, in increasing subtlety:

1. **No `--model` flag.** `claude -p` defaults to whatever the local config says, which on a fresh install or after a config drift is Sonnet. Always pass `--model claude-opus-4-7` explicitly.
2. **Model alias not recognized.** If your `claude` CLI is older than the model alias, it falls back rather than erroring. Pin the CLI version, or use the full provider path (`anthropic/claude-opus-4-7`).
3. **High-thinking budget not honored on Tier-3.** Some headless invocations accept `--thinking` flags but the runtime silently drops them when the model isn't on a plan that supports thinking, or when concurrent quota is exceeded. The transcript header still says "thinking: requested" but actual `thinking_tokens` in the usage block is 0.

**Fix.** Use `scripts/dispatch-subagent.sh`. It:

1. Passes `--model` explicitly.
2. Captures the transcript and the usage block.
3. **Greps the usage block** for `model: claude-opus-4-7` *and* `thinking_tokens: > 0`.
4. Exits non-zero if either is missing, with a loud message.

The wrapper is the audit trail. Without it, fallbacks are silent.

**Smell.** Subagent output that is good but somehow lighter than expected. Or token usage that seems too cheap. Or transcripts that lack a `<thinking>` block.

---

## 5. Worktree hygiene: one task, one worktree

**What.** You spawn a git worktree for task `bd-42`. After finishing, you decide to "save time" and reuse the worktree for `bd-43` — same project, same branch family, different task. Things go wrong: `bd-43` accidentally picks up stale changes from `bd-42`'s scratch files; or you create a new branch on the old worktree and the branch carries history that `bd-43` shouldn't have; or the worktree's local env (env vars, half-applied migrations) silently contaminates `bd-43`.

**Why.** A worktree is not just a directory — it carries: branch state, untracked scratch files, stale `node_modules`, partial test caches, a half-set `.env`, possibly a stray background process. None of this is captured in any commit. Reusing it imports all of that into the next task.

**Fix.**

1. One task = one worktree. Name it after the `bd` id: `wt-<PROJECT>-bd-42`.
2. Never `git checkout -b new-branch` inside an old worktree. Create a new worktree.
3. When the `bd` ticket closes, `git worktree remove wt-<PROJECT>-bd-42`. Don't accumulate.
4. If you need to cross-reference work from a prior task, *read* its worktree — don't *work in* it.

**Smell.** Test failures that don't reproduce in a fresh checkout. Or "I swear I deleted that file."

See [worktree-hygiene.md](worktree-hygiene.md).

---

## 6. `openclaw agents delete` destroys the workspace

**What.** You retire a worker with `openclaw agents delete <name>` expecting it to remove the agent config. It also **trashes the agent's workspace directory** — which, for a real project worker, *is your project*.

**Why.** OpenClaw treats an agent as a unit comprising config + workspace. Delete deletes the unit. This is fine for ephemeral agents whose workspace was scaffolded by OpenClaw; catastrophic for agents bound to a pre-existing project directory.

**Fix.** For any worker whose workspace is a real project, **do not** use `openclaw agents delete`. Instead, edit `~/.openclaw/openclaw.json` directly and remove (or comment out) the agent entry. The workspace stays untouched.

Document this in the project's `MEMORY.md` so future-you doesn't undo it.

**Smell.** A confidently typed `openclaw agents delete worker-X` followed by `ls` showing an empty directory where the project used to be.

---

## 7. AWS SSO sessions expire ~hourly

**What.** A worker is running a long task that touches AWS (S3, Bedrock, anything). About an hour in, every AWS call starts returning `ExpiredToken`. The task fails noisily *or* — worse — fails quietly because the calling code swallows the error and retries forever.

**Why.** AWS SSO sessions have a short TTL (default ~1 hour). Long-running workers outlive a single SSO session by design.

**Fix.**

- Bake `aws sso login` (or `aws-vault refresh`) into the **watchdog's routine state checks**. The watchdog should refresh proactively, not reactively.
- For tasks that span multiple ticks, have the worker check `aws sts get-caller-identity` at the top of each `bd` iteration and re-auth if needed.
- Log SSO expiry as a digest §3 state-change item: "AWS SSO expires in 12 minutes."

**Smell.** Failures that cluster at the top of the hour. Or "it worked, then stopped working, then I restarted it and it worked again."

---

## 8. `setsid` doesn't exist on macOS

**What.** You copy a Linux-flavored "detach this process" recipe that uses `setsid`. On macOS, you get `setsid: command not found` and the process either fails to start or runs without the detachment you expected — meaning it dies when the parent session ends.

**Why.** `setsid` is Linux-util-linux. macOS doesn't ship it.

**Fix.** On macOS, detach with:

```bash
nohup <command> >/tmp/<name>.out 2>&1 &
disown
```

The `nohup` survives SIGHUP, the `&` backgrounds, the `disown` removes the job from the shell's job table. Together they approximate `setsid` for typical "fire and forget" cases.

If you genuinely need a new session (e.g., to escape a TTY), you can use:

```bash
( <command> </dev/null >/tmp/<name>.out 2>&1 & )
```

The subshell + redirect detaches cleanly without `setsid`.

**Smell.** "Why did my background job die when I closed the terminal?" on macOS, after a successful test on Linux.

---

## 9. Sequential candidates + early-exit on give-up

**What.** A data-gen pipeline retries each (config, candidate) up to 10 times before giving up. For one bad config, all candidates fail their retry cap one after another. You burn dollars before noticing.

**Why.** "Try every candidate, retry each up to N" without a give-up signal means you pay full price even when the model can't handle this config at all.

**Fix.** Semantic: **when any (config, candidate_index) hits the retry cap, abort the remaining candidates for that config**. Specifically:

```
for cfg in configs:
    for cand_idx in candidates_for(cfg):
        attempts = 0
        while attempts < CAP:
            ...
        if attempts >= CAP:
            mark_config_gave_up(cfg)
            break  # skip remaining candidates for this cfg
```

The give-up gate saves you the cost of `(remaining_candidates × retry_cap × per_attempt_cost)` per bad config. On a 100-config sweep with a 5% bad rate, this is a meaningful number.

**Smell.** Bills that don't track output volume. Or logs full of "candidate 7/10 failed, retrying" for the same config in a tight loop.

---

## 10. Watchdog digests must not be terse

**What.** The watchdog tick fires every 30 minutes. It logs a one-liner: "All green." The human sees "All green" and feels reassured. Three ticks later there's an actual problem, the watchdog still says "All green" because the check it relied on was itself silently broken.

**Why.** A terse "all green" tick is indistinguishable from a tick that didn't actually check anything. The cost of saying "all green" is the same whether you checked or you stubbed.

**Fix.** Every tick produces a digest with **five sections, all populated explicitly**:

1. **Active dispatches.** "0 active" if none — but say so.
2. **Completed-unsurfaced outputs.** "0 unsurfaced" if none.
3. **State changes since last tick.** "AWS SSO valid 45m. OpenClaw gateway healthy. 0 new bd ready items across 4 projects." Specific numbers.
4. **Awaiting user input.** "None." (Or the actual blocker, with the question.)
5. **Routine state.** One-liner.

If §5 is the only populated section across multiple ticks, the watchdog is fine — but you have to *see* §1–§4 populated with concrete "0 / healthy / N" values to know §5 is trustworthy.

Never ship a tick that is *only* §5. That's the watchdog equivalent of saying "I trust me."

**Smell.** Watchdog logs you stop reading because they all say the same thing. That's the bug.

---

## Appendix: lessons you'll want to add yourself

The patterns above are the universal-ish ones. As you run this template you'll learn more. Add them here with the same shape (What / Why / Fix / Smell). The shape is the point — postmortem-style notes that future-you can scan quickly.

A note on the discipline: most of these lessons cost an outage to learn. Writing them down is the cheapest insurance against re-learning them.
