# Headless Subagents (Tier 3)

How Tier-2 workers delegate deep work to one-shot `claude -p` subagents — and how to make sure they *actually* get Opus 4.7 + high-thinking, not a silent Sonnet fallback.

## What a Tier-3 subagent is

A **headless Claude Code subagent** is a single `claude -p "<prompt>"` invocation that runs to completion, writes a transcript, and exits. It has no chat session, no streaming UI, no follow-up turn. The Tier-2 worker:

1. Writes a self-contained task file.
2. Invokes `scripts/dispatch-subagent.sh` (the wrapper).
3. Reads the transcript.
4. Decides whether to apply the diff or escalate.

The whole point is to get a *fresh, large context window* for work that doesn't benefit from the worker's accumulated state — multi-file refactors, expert review, deep analysis.

## Why we wrap it

You cannot call `claude -p` directly and trust the result. Three documented silent-fallback failure modes:

### Mode 1 — No `--model` flag

```bash
# DON'T do this
claude -p "$(cat task.md)"
```

Without `--model`, `claude -p` uses the local CLI's default model. On a fresh install this is Sonnet. After a CLI upgrade or config drift, it can silently become Sonnet even if you previously had it pointed at Opus. The invocation succeeds, the output is *plausible*, and you never know.

**Wrapper behavior:** always passes `--model claude-opus-4-7` explicitly.

### Mode 2 — Model alias not recognized by CLI

```bash
# Looks fine — except the CLI is old
claude -p --model claude-opus-4-7 "$(cat task.md)"
```

If the local `claude` CLI is older than the model alias, *some versions* fall back rather than erroring. You get Sonnet output and a successful exit.

**Wrapper behavior:**

1. Logs `claude --version` to the transcript.
2. After the run, greps the transcript's usage block for `model: claude-opus-4-7` (or `claude-opus-4-*` if you want a forgiving match). Missing → exit non-zero.

### Mode 3 — High-thinking budget silently dropped

```bash
# Looks fine — the thinking flag is just decoration
claude -p --model claude-opus-4-7 --thinking high "$(cat task.md)"
```

Some headless invocations *accept* the flag but the runtime drops it under certain conditions (plan limits, concurrent quota, regional availability). The transcript may even say `thinking: requested` in a header. But the actual `thinking_tokens` in the usage block is 0.

**Wrapper behavior:** after the run, parses the usage block. If `thinking_tokens` ≤ a low threshold (say 100), exits non-zero. This isn't a perfect signal — a trivial task might genuinely use few thinking tokens — but combined with task complexity (and the worker's own judgment) it catches the silent drop.

## The wrapper: `scripts/dispatch-subagent.sh`

Usage:

```bash
bash scripts/dispatch-subagent.sh \
  --task-file /tmp/<PROJECT_NAME>-task-<ts>.md \
  --transcript /tmp/<PROJECT_NAME>-subagent-<ts>.log \
  [--model claude-opus-4-7] \
  [--thinking high]
```

Behavior:

1. Validates inputs (task file exists, transcript dir writable).
2. Logs `claude --version` and the invocation to stderr.
3. Runs `claude -p --model "$MODEL" --thinking "$THINKING" "$(cat "$TASK_FILE")"` with stdout+stderr tee'd to the transcript.
4. Greps the transcript for the model + thinking-token signature.
5. If both present, prints a summary to stderr (`✓ model=claude-opus-4-7 thinking_tokens=8123`) and exits 0.
6. If either missing, prints a loud `✗ AUDIT FAILED:` message naming which check failed and exits non-zero.

The wrapper does **not** parse the diff or apply it. That's the worker's job. The wrapper just gives the worker enough audit signal to decide whether to trust the output.

## When to use a subagent vs do it inline

| Situation | Inline | Mode E |
|-----------|--------|--------|
| Single-file edit, < 50 lines diff | ✓ | |
| Multi-file refactor, 5+ files | | ✓ |
| Expert review (security, architecture, perf) | | ✓ |
| Test debugging requiring iterative runs | ✓ (iteration breaks Mode E) | |
| Spike / exploration where you don't yet know the shape | ✓ | |
| Well-scoped task you can write a 1-paragraph prompt for | depends on size | ✓ |
| Quick fact-lookup in the codebase | ✓ | |
| Generating boilerplate across many files | | ✓ |

Default to inline. Mode E is an upgrade for specific cases, not a default.

## Worker discipline around Mode E

A few rules workers should follow when using Mode E:

1. **Write the task file deliberately.** It must contain everything the subagent needs — the subagent has no chat history. Treat the task file as a spec.
2. **Don't blindly apply the diff.** Always review. The subagent's output is usually good; "usually good" is not "applies without reading."
3. **Audit trail = transcript path in the `bd` close-comment.** When the ticket closes, the comment includes the transcript path. Future audits depend on this.
4. **Re-run on audit failure.** If the wrapper exits non-zero, do not "use it anyway." Either re-run (often a one-time transient) or escalate to the human ("model was Sonnet, want me to retry on Opus?").
5. **One subagent per `bd` ticket.** If a task needs two Mode-E rounds, that's a smell — the task is probably under-specified.

## Cost and latency expectations

These are ballpark; actual numbers depend on input size, thinking budget, and current pricing:

- **Latency:** 30–180 seconds for typical multi-file refactor tasks. Larger tasks scale roughly with output tokens.
- **Cost:** Opus 4.7 with high-thinking is the most expensive Tier-3 call you can make. A typical Mode-E invocation on a real refactor task can cost $0.50–$3. Pricing changes; check current rates.
- **Quality:** for tasks that fit the criteria above, qualitatively better than the worker doing it inline — primarily because of the fresh context window and the thinking budget.

The cost is the reason for the wrapper. Paying Opus prices and getting Sonnet output is the worst outcome; the wrapper makes that case loud.

## Failure recovery

If the wrapper exits non-zero:

1. **Read the failure message.** It will say which audit check failed (model mismatch, thinking too low, no transcript).
2. **Decide:**
   - If model mismatch: re-run with explicit `--model`. If still mismatched, the CLI is too old → upgrade.
   - If thinking too low: re-run. If repeatedly low, you may be hitting a quota; escalate.
   - If no transcript: probably a `claude` CLI crash. Check stderr; re-run.
3. **Do not silently fall back.** "Use what we got" defeats the wrapper.

If the wrapper exits 0 but the diff is obviously wrong:

1. The audit passed (Opus + thinking actually ran).
2. The model just produced a bad answer.
3. Re-prompt with more constraints, or escalate.

## A worked invocation

From a Tier-2 worker session:

```bash
# 1. Worker writes a task file
cat > /tmp/myproj-refactor-1700000000.md <<'EOF'
Refactor src/auth/ to make the token store pluggable. 
Default impl: existing in-memory.
Add a RedisStore skeleton (interface only, no client wiring).
Preserve public API. Update tests.
Repo state: clean main branch at <sha>.
Return: unified diff only.
EOF

# 2. Worker invokes the wrapper
bash /path/to/scripts/dispatch-subagent.sh \
  --task-file /tmp/myproj-refactor-1700000000.md \
  --transcript /tmp/myproj-subagent-1700000000.log

# stderr will print one of:
#   ✓ model=claude-opus-4-7 thinking_tokens=8123  (apply with confidence)
#   ✗ AUDIT FAILED: thinking_tokens=0             (re-run or escalate)

# 3. Worker reads the transcript, reviews diff, applies, tests, commits
# 4. Worker closes the bd ticket with the transcript path
```

## Related

- [nuances-learned.md](nuances-learned.md) item #4 — the three silent-fallback modes
- [architecture.md](architecture.md) example D — end-to-end Mode E walkthrough
- `scripts/dispatch-subagent.sh` — the wrapper itself
