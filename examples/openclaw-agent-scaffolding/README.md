# OpenClaw Agent Identity Scaffolding

When you create a new OpenClaw worker (`openclaw agents add <name>`), it drops
these five files into the workspace as **empty placeholder templates** for the
agent's identity:

| File | Purpose |
|------|---------|
| `IDENTITY.md`  | Who the agent IS (name, vibe, avatar) |
| `SOUL.md`      | Personality & operating principles |
| `USER.md`      | What the agent knows about its human |
| `TOOLS.md`     | Environment-specific tool notes (cameras, SSH hosts, etc.) |
| `HEARTBEAT.md` | Heartbeat config (empty = no periodic check-ins) |

These are **separate from** the Claude Code identity files at the project root
(`CLAUDE.md`, `AGENTS.md`). OpenClaw's scaffolding is for the **worker agent's
self-concept**; Claude Code's `AGENTS.md` is for **operating instructions** the
worker reads each session.

You can leave them empty (sensible defaults apply) or customize per-worker.
These copies are kept here purely for reference — they get auto-installed
by `openclaw agents add` and don't need to be in your project repo.
