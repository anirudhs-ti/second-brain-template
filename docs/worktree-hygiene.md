# Worktree Hygiene

**One task, one worktree.** No reuse, no rebranching, no accumulation.

## The rule

For projects that use git worktrees:

1. **One worktree per `bd` ticket.** Name it after the ticket id (e.g., `wt-<PROJECT>-bd-42`).
2. **Never reuse a worktree** from a prior task.
3. **Never create a new branch inside an old worktree.** If you need a new branch, create a new worktree.
4. **Remove the worktree** (`git worktree remove`) when the `bd` ticket closes.

## Why

A worktree is more than a checkout. It carries:

- **Branch state.** The branch the worktree is on; any uncommitted edits.
- **Untracked scratch files.** Logs, notes, temp scripts you wrote during the task.
- **Stale dependency state.** `node_modules`, Python `__pycache__`, pre-built artifacts, partially applied migrations.
- **Local environment.** Half-set `.env`, AWS profile overrides, exported shell variables in a long-running session.
- **Possibly stray background processes** that you forgot to kill before "closing" the task.

None of this is captured in any commit. None of it is visible from `git log`. Reusing the worktree for the next task imports all of it implicitly, and the contamination shows up as:

- Tests failing that don't fail in a fresh checkout.
- Files "magically reappearing" that you thought you deleted.
- Configuration that "must have been picked up from somewhere."
- The new task's branch carrying history items from the old task.

Each instance is small. Together they erode trust in your test results, which is the whole point of having tests.

## Examples

### Bad — reuse

```bash
cd ~/code/myproj
git worktree add ../myproj-wt main
cd ../myproj-wt
# work on bd-42, finish
git checkout -b bd-43-feature   # ❌ new branch on old worktree
# now bd-43 has stale node_modules, half a leftover .env, untracked files...
```

### Good — fresh worktree per task

```bash
cd ~/code/myproj
git worktree add ../myproj-wt-bd-42 -b feat/bd-42 main
cd ../myproj-wt-bd-42
# work on bd-42, commit, push, close ticket

cd ~/code/myproj
git worktree remove ../myproj-wt-bd-42  # clean up

git worktree add ../myproj-wt-bd-43 -b feat/bd-43 main  # fresh
cd ../myproj-wt-bd-43
# work on bd-43 starting from a clean state
```

### Bad — accumulation

```bash
$ git worktree list
~/code/myproj           <sha> [main]
~/code/myproj-wt-bd-10  <sha> [feat/bd-10]   # closed weeks ago
~/code/myproj-wt-bd-17  <sha> [feat/bd-17]   # closed weeks ago
~/code/myproj-wt-bd-23  <sha> [feat/bd-23]   # closed weeks ago
~/code/myproj-wt-bd-42  <sha> [feat/bd-42]   # current
```

Three stale worktrees taking up disk, with their own `node_modules`, sitting on branches that are merged or abandoned. Remove them as part of the closure ritual.

## When you genuinely need to cross-reference

Sometimes a new task references work done in a prior task — you want to look at how `bd-17` solved a similar problem. Do this:

- **Read** the prior worktree's files (or, better, read the merged commit on `main`).
- **Do not work in** the prior worktree.
- If the prior worktree is closed (removed), the commit on `main` (or the merged branch) is the durable artifact — read that.

## Interaction with `bd`

The closure ritual:

1. `bd close <id>` — but only after the closure invariant is met.
2. `git worktree remove ../<workspace>-wt-<id>` — clean up the directory.
3. Append the close to `memory/$(date +%F).md` with the commit sha and the worktree path that was removed.

A `bd` ticket should not be considered closed if its worktree is still on disk. Inverse: a worktree should not remain on disk for a ticket that's closed.

## Disk-usage hygiene

Once a quarter (or whenever disk pressure shows up):

```bash
git worktree list
# audit each entry; remove anything not actively in use
```

`git worktree prune` cleans up worktrees that were removed but not pruned. Run it after a manual cleanup.

## When not to use worktrees at all

If a project's per-task overhead of creating + destroying a worktree exceeds the benefit (very small projects, very short tasks), use ordinary branches in the single checkout. The same hygiene applies: one task per branch, don't reuse branches across tasks, delete branches when their tickets close.

The principle is the same. Worktrees are just one common implementation.

## Related

- [AGENTS.md](../AGENTS.md) §7 — worktree section of the worker identity
- [beads-integration.md](beads-integration.md) — closure ritual and `bd close`
- [nuances-learned.md](nuances-learned.md) item #5 — same lesson in postmortem shape
