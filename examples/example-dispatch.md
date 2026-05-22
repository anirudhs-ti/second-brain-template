# Example: End-to-End Dispatch

A worked example showing every command and message in a typical dispatch flow.

## Scenario

- Project `<PROJECT_NAME>` = `billing`
- Worker agent = `billing-worker`
- Workspace = `/Users/me/code/billing`
- Task: *"Add a `--dry-run` flag to the `refund` CLI and write a test."*

## Step 1 — Human → Meta-controller

> **Human:** Add a `--dry-run` flag to the `refund` CLI in billing, with a test.

The meta-controller parses:
- Verb: `implement`
- Project: `billing`
- Subject: `refund` CLI

## Step 2 — Meta-controller looks up the worker

```bash
$ cat ~/.config/agent-projects.yaml
projects:
  billing:
    worker_agent: billing-worker
    workspace: /Users/me/code/billing
    beads_db: /Users/me/code/billing/.beads
    notes: "added by setup-new-project.sh on 2025-04-01T12:00:00Z"
```

Worker found: `billing-worker`.

## Step 3 — Meta-controller dispatches

```bash
$ openclaw agent --agent billing-worker -p "$(cat <<'PROMPT'
Add a --dry-run flag to the `refund` CLI.
Behavior: parse and validate inputs, log what would be refunded, but do not
call the payment provider. Add a unit test exercising both modes.
Workflow: open a bd ticket, close it only when committed + pushed + tests
pass. Return the standard structured response block.
PROMPT
)"
```

The dispatch is logged:

```
$ tail -1 ~/.claude/projects/second-brain/memory/dispatches.tsv
2025-04-12T10:14:03Z	billing-worker	(pending)	(session)	2025-04-12T10:30:00Z	in_flight	-	0
```

## Step 4 — Worker session (Tier 2)

The worker, inside `/Users/me/code/billing`:

```bash
# Read identity
$ cat AGENTS.md    # the worker's identity file
$ cat CLAUDE.md    # project-local guidance

# Open ticket
$ bd create -t "refund --dry-run flag" \
            -d "Parse + validate inputs, log instead of charge. Test both modes."
created BILLING-31

$ bd start BILLING-31

# Read the relevant source (only what's needed)
$ cat src/refund_cli.py
$ cat tests/test_refund_cli.py

# Edit
$ vim src/refund_cli.py    # add --dry-run flag
$ vim tests/test_refund_cli.py    # add coverage

# Verify
$ pytest tests/test_refund_cli.py -q
.. 2 passed in 0.4s

# Commit + push
$ git add -A
$ git commit -m "feat(refund): add --dry-run flag (BILLING-31)"
[main 7a8b9c2] feat(refund): add --dry-run flag (BILLING-31)
$ git push
To github.com:<ORG>/billing.git
   abc1234..7a8b9c2  main -> main

# Close the ticket — closure invariant met
$ bd close BILLING-31 "Committed 7a8b9c2. Tests green (2/2). No artifacts beyond the commit."
$ bd dolt push
```

The worker returns the structured response block:

```
SUMMARY: Added --dry-run flag to refund CLI with full test coverage.
COMPLETED: BILLING-31
IN_FLIGHT: (none)
BLOCKED: (none)
NEXT: (none unless follow-up requested)
ARTIFACTS: commit 7a8b9c2
```

## Step 5 — Meta-controller synthesizes

The dispatch log is updated:

```
2025-04-12T10:14:03Z	billing-worker	BILLING-31	(session)	-	completed	-	1
                                                                              ^
                                                          surfaced=1 because we're about to surface it now
```

The meta-controller replies to the human in its own voice:

> Done. `--dry-run` flag added to the refund CLI in billing with test coverage. Committed as `7a8b9c2` on main, pushed. bd ticket `BILLING-31` closed.

## Variant: long-running task

If the task were instead "regenerate the nightly billing dataset" (a 4-hour job), the dispatch would be backgrounded:

```bash
$ openclaw agent --agent billing-worker -p "Kick off nightly dataset regen. Write PID to /tmp/billing-current.pid. Return when started." &
$ DISP_PID=$!
$ echo "dispatched (host PID $DISP_PID)"
```

The dispatch log row would be:

```
2025-04-12T22:00:00Z	billing-worker	BILLING-32	host:12345	2025-04-13T02:00:00Z	in_flight	/tmp/billing-nightly.out	0
```

The watchdog at each 30-min tick would dispatch a ping:

```bash
$ openclaw agent --agent billing-worker -p "ping: is /tmp/billing-current.pid alive and progressing?"
```

Worker reports back per-tick. Once complete, the worker writes a final line including the output path; the meta-controller surfaces it (§2 of the next digest), flips `surfaced=1`, and announces to the human.

## Variant: Mode E delegation

If the worker decided the task warranted Mode E (e.g., it touches 7 files and could use a fresh context window):

```bash
$ cat > /tmp/billing-task-1712913243.md <<'EOF'
Refactor src/refund/ so the payment-provider backend is pluggable...
EOF

$ bash /Users/me/second-brain-template/scripts/dispatch-subagent.sh \
    --task-file /tmp/billing-task-1712913243.md \
    --transcript /tmp/billing-subagent-1712913243.log

✓ model=claude-opus-4-7 thinking_tokens=8123 transcript=/tmp/billing-subagent-1712913243.log
```

The worker reviews the diff in the transcript, applies it, runs tests, commits, and includes the transcript path in the `bd close` comment. The structured response block's `ARTIFACTS` line would be:

```
ARTIFACTS: commit 7a8b9c2; subagent transcript /tmp/billing-subagent-1712913243.log
```

The meta-controller's reply to the human notes Mode E was used:

> Done. Refactor applied across 7 files (used a Tier-3 subagent, audit at `/tmp/billing-subagent-1712913243.log`: Opus 4.7, 8123 thinking tokens). Tests green. Committed and pushed.

## Variant: ambiguity → ask, don't guess

If the human said *"Add a dry-run to refund"* and there are two CLIs called `refund` (one in `billing`, one in `invoicing`), the meta-controller asks:

> Which project do you mean — `billing` or `invoicing`? Both have a `refund` CLI.

It does **not** guess based on recency, alphabet, or vibe.
