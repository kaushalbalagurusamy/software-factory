# Session continuity inventory (this Mac)

As of 2026-11-17. Read-only survey for two planned skills: (1) clearing context automatically inside a running
session, and (2) updating Claude Code and then either handing off to a new session or restarting the same one.
Both must carry the session flags and the task in flight across the change. Reference session: pid 11817, session
`3195e83b…`, cwd `~/router-server/RCT-capstone`. The process runs 2.1.325, while `~/.local/bin/claude` already
points at 2.1.326, so the update is installed and only the restart is missing.

Legend: Y = survives, N = lost, R = reset to a default, "unverified" = not checked (no guess). "New session" means
a fresh `claude` launched from the zsh wrapper or the plain binary in the same folder, with no `--resume`.

## Facts the table relies on

- **`/clear` starts a new conversation with a new session id and transcript.** This was not observed locally:
  `~/.claude/history.jsonl` holds no `/clear` entry. The evidence is the changelog, which says "sessions continued
  after `/clear`" (changelog.md:3567), "the name was kept for the new session" (:4899) and "transcript path after
  /clear" (:10303), plus wormhole's design note that after `/clear` the MCP server keeps the id it was started with
  (`~/wormhole-src/docs/design.md:198`). Hooks fire SessionStart with `source=clear` (the ponytail matcher
  `startup|resume|clear|compact`). That SessionEnd also fires with reason `clear` is unverified on this binary.
- **`--resume <id>` keeps the session id.** `--fork-session` exists to get a new id instead (`claude --help`).
- **Launch flags are not stored for resume.** The exit hint "repeat[s] the flags you launched with … ahead of
  `--resume`" (changelog.md:864). That hint exists because `--resume` does not restore them.
- **The live session record** is `~/.claude/sessions/<pid>.json`. It holds sessionId, cwd, name, version and
  bridgeSessionId, but not the launch flags. `~/.claude.json` `projects[cwd].lastSessionId` is not the live session
  (it reads `66d56fbf…`).
- **How sessions start.** The zsh function `claude` in `~/.zshrc:133-147` takes `-sf` (caffeinate on the shell pid,
  `--dangerously-skip-permissions --remote-control sf-<dir> --name sf-<dir> … /sf`) or `-lsf` (runs
  `~/.local/bin/claude-lsf` → `lsf/scripts/launch.py`). Nothing else launches Claude Code on this Mac: tmux is not
  installed, and `~/Library/LaunchAgents` has no Claude plist (only wormhole, versus and runner jobs). The VPS has
  its own path: tmux plus `claude-project-sessions.service`, rostered in `~/.claude/vultr/sessions.json`
  (`vultr-workflow/SKILL.md:14-20`).
- **Exact argv of pid 11817** (`ps`): `claude --dangerously-skip-permissions --remote-control sf-RCT-capstone-2
  --name sf-RCT-capstone-2 --dangerously-load-development-channels server:wormhole --model claude-opus-5-5 /sf
  <starter prompt>`. The session was later renamed "RCT" (`custom-title`).

## Inventory

| Item | Where it lives | Keyed by | /clear | /compact | --resume | New session | Evidence |
|---|---|---|---|---|---|---|---|
| Permission mode (bypassPermissions) | `~/.claude/settings.json` `permissions.defaultMode` and `skipDangerousModePermissionPrompt`; launch flag `--dangerously-skip-permissions`; transcript `permission-mode` record | user settings | Y | Y | Y | Y (from settings) | settings.json; transcript line 8560 `"permissionMode":"bypassPermissions"` |
| Plan mode | in session; transcript `mode` record | session | unverified | Y | Y (fixed in 2.1.x) | N | changelog.md:2216, :2394; transcript `"mode":"normal"` |
| Model (claude-opus-5-5) | launch flag `--model` only. The setting is `"model": "sonnet"` | process argv | Y (same process) | Y | Y: "Resumed sessions now keep the model" | **N → sonnet** | ps argv; settings.json `model`; changelog.md:6860 |
| Effort | `modelSettings.claude-sonnet-5.effortLevel=medium` in settings. Requests on opus-5-5 send `effort: medium`, source unverified | settings per model | Y | Y | unverified | unverified for Opus (no Opus entry) | settings.json; transcript api-request params |
| Advisor model | settings `advisorModel: "fable"` | user | Y | Y | Y | Y | settings.json |
| Fast mode | not set in any settings file seen | — | unverified | unverified | unverified | off (not configured) | settings.json, ~/.claude.json (no key) |
| Output style | not set (default) | — | Y (default) | Y | Y | Y | settings.json (no `outputStyle`) |
| Remote Control | launch flag `--remote-control <name>`; settings `remoteControlAtStartup: true`; transcript `bridge-session` record; `sessions/11817.json` `bridgeSessionId` | session (bridge id) | unverified whether the same bridge id is kept (changelog.md:1811 implies the post-clear conversation has its own RC session) | Y | likely Y (it reattaches to the conversation's bridge, :1811); the phone side is unverified | Y, connects at startup, but as a **new** RC session/name | ps argv; settings.json; transcript line 8564 |
| Session name ("RCT") | transcript `custom-title` and `agent-name`; `~/.claude/projects/<slug>/<id>/custom-title.json`; `sessions/<pid>.json` | session id | Y (the name is kept, changelog.md:4899) | Y | Y | N (the wrapper names it `sf-<dir>`) | files listed |
| Wormhole channel push | launch flag `--dangerously-load-development-channels server:wormhole` only | process argv | Y (process), but pushes go to the **old id** | Y | **N unless the flag is repeated** | **N unless the flag is passed** (the zsh `-sf` wrapper does not pass it) | ps argv; `~/.zshrc:142`; RCT `docs/ops/wormhole.md:31` |
| Wormhole MCP server (`wormhole mcp-channel`) | `~/.claude.json` `projects[RCT].mcpServers.wormhole` | its session = `CLAUDE_CODE_SESSION_ID` read once at start | **N: keeps the old id** until restart | Y | Y (respawned with the same id) | Y (new id) | `src/mcp.rs:275`; design.md:198 |
| Wormhole session task (`wormhole_set_task`) | wormhole **daemon memory**, `st.sess(session).task`, sent in hello; hub in-memory `sessions` map | session id | **N** (new id starts empty, and the old id is sent Bye) | Y | **N** (SessionEnd on exit sends Bye; the task is not persisted) | N | `src/daemon/sock.rs:528-537`; `src/hub/mod.rs:66`; `src/daemon/hooks.rs:219-229` |
| Wormhole leases | hub SQLite `~/.wormhole/hub.sqlite` (table `leases`), TTL 600 s | session id | **N** (SessionEnd → Bye → `release_session` deletes all) | Y | **N** (released at exit) | N | `src/hub/mod.rs:903-911`; `src/hub/store.rs:999-1004`; `src/daemon/mod.rs:62` |
| Wormhole queued inbox | daemon memory per session (`take_inbox`) | session id | N for the new id (old-id items are stranded) | Y | Y if the daemon is still running (same id) | N | `src/daemon/hooks.rs:197-207, 236` |
| Wormhole hooks (SessionStart, Pre/PostToolUse, UserPromptSubmit, SessionEnd) | RCT `.claude/settings.local.json` (holds a bearer token, not reproduced here) | project | Y (config) | Y | Y | Y | file |
| Ponytail level | `~/.claude/ponytail-modes/<sha256(CLAUDE_PROJECT_DIR)>` plus the shared `~/.claude/.ponytail-active`; default `full` (no `~/.config/ponytail/config.json`, `PONYTAIL_DEFAULT_MODE` unset) | **project dir**, not session | **R** to default | Y (only `compact` keeps the live level) | **R** to default | **R** to default | `ponytail-activate.js:193`; `ponytail-runtime.js:50-57` |
| Away mode (caffeinate) | `$TMPDIR/claude-away-mode/<claude_pid>` = `"caff_pid start until"`; `caffeinate -ims -w <claude_pid>` | **Claude pid** | Y | Y | **N** (a new pid; the old caffeinate exits with the old pid) | N | `away-mode/scripts/start.sh` (`find_claude_pid`, `caffeinate -w`); live: `/tmp/claude-away-mode/11817` → caffeinate 18489 |
| `-sf` wrapper caffeinate | `caffeinate -ims -w $$` on the **zsh** pid | shell pid | Y | Y | Y while that shell lives | N | `~/.zshrc:139-141` |
| /sf invariants re-injection | `~/.claude/hooks/sf-reminder.py` (SessionStart, all sources; output dropped on PreCompact); opted in by `.claude/build-loop.md` | project (profile walk-up) | Y | Y | Y | Y | the hook file, `main()` |
| Mechanical snapshot | `<repo>/.claude/state-snapshot.json`, written by `~/.claude/hooks/state-snapshot.py` on SessionStart and PreCompact: branch, head, 8 commits, porcelain, last-3-commit diff names, test count, state.md staleness | repo root (nearest `.claude/`) | Y (rewritten) | Y | Y | Y | the hook file, `collect()`/`_staleness()`. Note: `~/.claude/state-snapshot.json` is a stale copy from 2026-11-06 at `$HOME` |
| Semantic state / task in flight | `<repo>/.claude/state.md`, **agent-written** (the hook only demands it); git-excluded | repo | Y if written before | Y | Y | Y | `.git/info/exclude:18`; state-snapshot.py ACTION REQUIRED text |
| Subagent results | `<repo>/.claude/subagent-ledger.jsonl` (SubagentStop hook, final message ≤700 chars plus changed paths) | repo | Y | Y | Y | Y | `~/.claude/hooks/subagent-ledger.py` |
| Starter prompt / standing rules | argv of the launch (`/sf Resume … Rules: …`) plus `~/router-server/HANDOFF-2026-11-16b.md` | process argv / file | Y in context until cleared; **N after /clear** (the prompt text is gone, the file remains) | summarised | Y (in the transcript) | N unless re-passed | ps argv; file exists |
| Handoff doc | repo file found by `session-handoff/scripts/find-handoff-doc.sh` (git-tracked `*handoff*`); RCT team note `.claude/state/resume.md` | repo | Y | Y | Y | Y | the script |
| Overnight run | `<repo>/.claude/overnight/<stamp>/{journal,decisions}.md` plus `active`; spend `~/.claude/vultr/state/spend/<UTC date>.tsv` | repo / host-day | Y | Y | Y | Y (the sf skill runs `overnight.sh status` on each invocation) | `good-night/scripts/overnight.sh:13-50, 25`; none open in RCT now |
| "Running /sf, /asf, /alsf, /lsf" (which loop and which mode) | in context only. /asf writes `.sf/auto-charter.md`, /alsf `.lsf/auto-charter.md`, lsf `.lsf/` state and `lsf hitl` stops | context / repo | **N** (re-invocation is needed; the sf-reminder only nudges) | Y (invoked_skills attachment) | Y (transcript) | N | `asf/SKILL.md` "Input contract"; `alsf/SKILL.md`; `lsf/SKILL.md:50-80` |
| Orchestration roles / parallel manifests | in context and in briefs; no state file | context | N | Y | Y | N | `orchestration/SKILL.md:28-70` |
| Background run registry | `<repo>/.claude/run-registry.tsv` (pid, start, cmd, label); git-excluded | repo | Y | Y | Y | Y | `.git/info/exclude:21` |
| Background Bash / subagents / Monitors | Claude process memory; output under the session's tool-results / tasks dirs | process | Y (since the fix, `/clear` kills only foreground tasks) | Y | **N** for running ones (resume reports them lost); finished subagents can be reopened from `/tasks` | N | changelog.md:8535, :630, :584; Monitor across resume unverified |
| `/loop` with interval, cron reminders | `<repo>/.claude/scheduled_tasks.json` (saved tasks) | folder plus session | Y (fixed, :2217) | Y (fixed, :2316) | Y | unverified (scoped to the owning session) | changelog.md:2217, :2316, :2421, :3862 |
| Self-paced `/loop` / ScheduleWakeup | process memory (pending wakeup) | process | unverified | Y | **N** on process restart (:2218) | N | changelog.md:2218, :2452 |
| MCP connections | `~/.claude.json` (user and project `mcpServers`), plugins, claude.ai connectors | config | Y (CLI) | Y | Y (reconnect) | Y | ~/.claude.json keys |
| Auto-memory | `~/.claude/projects/<slug>/memory/MEMORY.md` | project slug | Y | Y | Y | Y | file |
| Transcript | `~/.claude/projects/-Users-kaushal-router-server-RCT-capstone/<session-id>.jsonl` (33 MB, 3 compact boundaries) plus `<id>/{subagents,tool-results,custom-title.json}` | session id | new file | Y (same file) | Y | new file | `ls`; records: `last-prompt`, `custom-title`, `agent-name`, `mode`, `permission-mode`, `bridge-session`, `pr-link` (#223), `queue-operation`. **No record of the current task or intention**; only `last-prompt` and the content itself |
| Session scratchpad | `/private/tmp/claude-501/<slug>/<session-id>/scratchpad` | session id | N (new id) | Y | Y (same id; a reboot may clear it) | N | environment block |
| Statusline rate-limit cache | `~/.claude/state/rate_limits.json` via `~/.claude/statusline.py` | user | Y | Y | Y | Y | statusline.py:21 |
| Update channel | `~/.claude.json` `autoUpdates: false`, `autoUpdatesProtectedForNative: true`, `installMethod: native`; versions under `~/.local/share/claude/versions/` | user | n/a | n/a | n/a | the new binary is picked up only by a new process | ~/.claude.json; `ls versions` |

## Gaps: what a clear or restart loses today

1. **Launch flags (restart and new session).** `--model claude-opus-5-5` (it falls back to `sonnet`),
   `--dangerously-load-development-channels server:wormhole`, the RC name and the starter prompt are stored only
   in the argv of pid 11817. Nothing persists them for reuse, and `--resume` does not reapply them (changelog.md:864).
   The zsh `-sf` wrapper drops the channels flag and the model. Mitigation: read `ps -o command= -p <pid>` before
   exiting.
2. **Wormhole identity.** On `/clear` the hooks move to the new id, while the MCP channel and its tools stay on the
   old id until restart. On `/clear` or exit, SessionEnd sends Bye, which deletes **all leases** and drops the
   **task**. Neither is persisted, so neither comes back on `--resume`. The skill must re-run `wormhole_set_task`
   and re-lease after the change, and for `/clear` it needs a process restart to fix the MCP id.
3. **Away mode** is tied to the Claude pid. Any restart, including update-then-resume, ends caffeinate. It must
   re-run `away-mode/scripts/start.sh` in the new process.
4. **Ponytail level** resets to the default (`full`) on `/clear`, resume and new sessions; only compaction keeps
   it. A non-default level (lite, ultra, off) or a "stop ponytail" is lost.
5. **Task in flight and intention.** Nothing mechanical records them. `.claude/state.md` and the handoff doc exist
   only if the agent writes them, and the transcript stores only `last-prompt`. `/clear` also drops the starter
   prompt's standing rules from context, and the running loop (/sf, /asf, /lsf, overnight rules) must be
   re-invoked.
6. **Running background work** (Bash, subagents, Monitors, self-paced `/loop` wakeups) dies with the process on
   restart. It survives `/clear`. Saved interval `/loop` tasks come back on resume.
7. **Remote Control continuity.** A new session connects automatically (`remoteControlAtStartup`) but as a new RC
   session, so the phone must switch. Whether `--resume` reattaches to the same bridge session from the phone's
   point of view is unverified. Whether `/clear` keeps the same bridge is unverified.
8. **No supervisor on the Mac.** There is no tmux and no launchd job for Claude, and `claude respawn` only handles
   **background** (`--bg`) sessions. An interactive session cannot restart itself in place; a replacement must be
   started outside it (for example `claude --bg --resume <id>` or a new terminal), and then the old one exits.
   `claude --bg --resume` behaviour is from `--help` only, unverified.
9. **Unverified items:** effort on Opus in a new or resumed session; fast mode; plan mode across `/clear`; Monitors
   across resume; SessionEnd reason `clear` on 2.1.326.

Not reproduced here on purpose: the wormhole hook bearer token (RCT `.claude/settings.local.json`), account and
org UUIDs, the bridge session id and the full starter prompt.
