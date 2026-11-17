# Auto-update for long-running Claude Code sessions: hand off (A) vs restart the same session (B)

Date: 2026-11-17 · Scope: research only, nothing built · Machine: macOS, native install, sessions driven from a phone over Remote Control (RC).

## Source grades

- **[DOC]** official docs at code.claude.com, fetched 2026-11-17
- **[CL]** `anthropics/claude-code` CHANGELOG.md, fetched with `gh api` at 2.1.326
- **[ISSUE]** an anthropics/claude-code GitHub issue. These are user reports, not confirmed behaviour.
- **[LOCAL]** observed on this Mac with read-only commands (`--help`, `claude doctor`, `claude agents --json`, `ps`, `lsof`, `ls`)
- **[COMM]** a community repository README, read with `gh api`
- **[CNV]** could not verify

Nothing here involved running `claude update` or starting or killing a Claude process.

---

## 0. Headline findings

1. **An update never touches a running session.** The native installer writes each version to `~/.local/share/claude/versions/<ver>` and moves the `~/.local/bin/claude` symlink. The running process keeps its own file mapped. Right now the launcher points at **2.1.326**, but the parent session (pid 11817) is still running **2.1.325**: `lsof` shows its text segment is `versions/2.1.325`, and `CLAUDE_CODE_EXECPATH` reads the same. [LOCAL] Docs: "Updates download and install in the background, then take effect the next time you start Claude Code." [DOC setup] So the only way to "get the latest version" is a new process. Both A and B restart; they differ in **session identity** and in **who watches the gap**.
2. **Same-ID resume is the only path that keeps identity.** `--resume <id>` reuses the ID; `--fork-session` creates a new one. [DOC cli-reference] The session ID is what wormhole leases and the stdio MCP subprocess are keyed by. RC reattaches to "the Remote Control session recorded in that conversation". [DOC remote-control] Wormhole's MCP server takes its identity from `CLAUDE_CODE_SESSION_ID`, read once at startup (`wormhole-src/src/mcp.rs` `serve()`). [LOCAL source]
3. **Only one live process per session ID.** "If you resume the same session in two terminals … both write to one transcript … messages from one of them can be missing." [DOC sessions] RC also stays with the first process: "prints a `Remote Control not started here` notice in the second terminal". [DOC remote-control] So design A with a resume-by-ID overlap is unsafe. A only works as a fork (new ID).
4. **Bypass permissions is not restored on resume.** The docs table says a session that ended in `bypassPermissions` and is resumed from a terminal comes back in "the permission mode a new session would start in". [DOC sessions] Here it returns only because `~/.claude/settings.json` has `permissions.defaultMode: "bypassPermissions"` [LOCAL]. The relaunch should pass `--dangerously-skip-permissions` explicitly anyway.
5. **Unattended relaunch can stall on dialogs nobody can answer.** Three are known:
   - the `--dangerously-load-development-channels` full-screen warning. The live session uses `server:wormhole`. [DOC channels-reference] [LOCAL argv]
   - the "Resume this conversation?" usage dialog. It appears for a long conversation after a long break or on a different model. [DOC sessions]
   - RC's "Previous session is unavailable — run /remote-control". `/remote-control` must be typed locally. [DOC remote-control]

   Whether either the dev-channels warning or the resume-usage dialog is forwarded to the phone: [CNV]. Remote Control forwards *some* dialogs (`dialogExpiry`). The "Project trust and MCP server consent dialogs don't relay" line is about *channel* permission relay, not RC. [DOC remote-control, channels-reference] With the RC link not yet re-established at launch, assume nobody can answer. **This is the failure mode where the owner's hypothesis has real force.**
6. **There is a built-in supervisor, but it does not cover these sessions.** Background sessions (`claude --bg`, agent view) run under a supervisor. "After an auto-update: the supervisor restarts itself onto the new version and moves idle sessions over", and `claude respawn <id>|--all` restarts "with its conversation intact … to pick up an updated Claude Code binary". [DOC agent-view, cli-reference] Both live sessions here are `kind: interactive`, and `~/.claude/jobs` does not exist [LOCAL], so none of this applies today. Whether a `--bg` session can hold RC: [CNV]. The agent-view page never mentions Remote Control.

---

## 1. How updating works

| Question | Answer | Source |
|---|---|---|
| Install type here | native; launcher `~/.local/bin/claude` → `~/.local/share/claude/versions/2.1.326`. Versions .318, .319, .323, .325 and .326 are kept on disk. | [LOCAL] |
| Auto-update on? | `claude doctor`: "Auto-updates: enabled · Auto-update channel: latest · Last update attempt: success → 2.1.326 (2026-11-16)". `~/.claude.json` has `"autoUpdates": false`, yet doctor reports enabled and updates do land. What that key means now: [CNV]. Trust doctor. | [LOCAL] |
| Mechanism | "checks for updates on startup and periodically while running … take effect the next time you start Claude Code" | [DOC setup] |
| `claude update` | applies the update now. Prints `… to version <v>` or `Claude Code is up to date (<v>)`. `--help` shows no other options. | [DOC setup] [LOCAL] |
| Disable | `DISABLE_AUTOUPDATER=1` stops only the background check (manual update still works). `DISABLE_UPDATES=1` blocks everything. | [DOC env-vars, setup] |
| Channel / pin | `autoUpdatesChannel: latest\|stable`. Use `minimumVersion` to avoid a downgrade on stable. | [DOC setup] |
| Running process affected? | No. Old versions are kept while "any version a session on the same machine is running" plus the two newest. pid 11817 still maps 2.1.325. | [DOC setup] [LOCAL] |
| npm / Homebrew | npm upgrades in place and deletes the old binary, which matters on shared storage. Homebrew does not auto-update unless `CLAUDE_CODE_PACKAGE_MANAGER_AUTO_UPDATE=1`, which then shows a restart prompt. | [DOC setup] |
| Update hook? | No hook event for "update installed" in the part of the hooks page read (the first ~100k of 294k characters); the rest was not read. A footer notice "Update installed" exists (fix in 2.1.235). | [DOC hooks] [CL 2.1.235] |
| Rollback | The old binary stays in `versions/` and can be launched by path. Whether an older binary safely resumes a transcript a newer one wrote: [CNV]. | [LOCAL] |

**Implication.** A skill does not need to run `claude update` at all; the background updater already did. It needs to (a) notice that `readlink ~/.local/bin/claude` differs from `$CLAUDE_CODE_EXECPATH`, and (b) restart. Running `claude update` first only matters to force a check.

## 2. Resume semantics

| Question | Answer | Source |
|---|---|---|
| Same ID or new? | `--resume <id>` keeps the ID. `--fork-session`: "create a new session ID instead of reusing the original". `/branch` also gives a new ID. | [DOC cli-reference, sessions] |
| `--continue` vs `--resume <id>` | Use the explicit ID. For a stdio MCP server, "On `--continue` or `--resume` without an explicit ID it may receive the initial startup ID instead." That would break wormhole keying. | [DOC env-vars `CLAUDE_CODE_SESSION_ID`] |
| Restored automatically | Conversation (from the last compaction summary onward), model (with exceptions: retired model, alias env vars, `haiku`/`opusplan` settings), agent, active `/goal`, unexpired session-scoped scheduled tasks, and the RC binding | [DOC sessions, model-config, remote-control] |
| Permission mode | Restored for terminal `--resume <id>`, **except `bypassPermissions`**, which falls back to the new-session default (here `defaultMode` = bypass). | [DOC sessions] |
| Effort | Not stated for a terminal resume. Resolution order: `CLAUDE_CODE_EFFORT_LEVEL`, then in-session `/effort`, then `--effort`, then settings (`effortLevel: medium` here), then the model default. **Re-pass `--effort`.** | [DOC model-config] [CNV] |
| Must re-pass | `--mcp-config`, `--plugin-dir`, `--add-dir`, `--settings` and `--fallback-model` ("Claude Code doesn't restore them"). The same goes for `--dangerously-load-development-channels server:wormhole`, a launch flag that `-p` ignores. | [DOC sessions, channels-reference] |
| `--remote-control` | Not strictly needed. Resume reconnects to the recorded RC session, and `remoteControlAtStartup: true` is set in user settings [LOCAL]. Passing `--remote-control <name>` is harmless. Whether passing it creates a *new* RC session instead of reattaching: [CNV]. | [DOC remote-control] |
| RC reattach after restart | The docs say yes, to the same claude.ai session. Failure messages are "Couldn't reconnect…" (retry with `/remote-control`) and "Previous session is unavailable" (needs a local `/remote-control`). Counter-report #109236: `--resume` after a reboot created a *new* desktop entry (Windows, server-mode sessions). For an interactive session on macOS: [CNV] without a live test. | [DOC] [ISSUE #109236] |
| Background tasks | "Background Bash and monitor tasks aren't [restored]." Background subagents, Bash and workflows show up as "didn't finish" notes. Scheduled tasks (`/loop`, cron) are restored while unexpired. | [DOC sessions] |
| Interrupted turn | The resumed session starts idle and interrupted tool calls are not rerun. `CLAUDE_CODE_RESUME_INTERRUPTED_TURN=1` continues automatically with "Continue from where you left off." `CLAUDE_CODE_RESUME_INTERRUPTED_TURN_MAX_AGE_MS` bounds staleness ("Spawn scripts for long-running agents can set this"). | [DOC sessions, env-vars] |
| Context reloaded | The last compaction summary plus everything after it, not the pre-compaction history. Large resumes got faster (2.1.281, 2.1.282). Whether a resume over the threshold compacts on the first request: [CNV]. It is plausible, since auto-compact is checked per request. 2.1.208 fixed a false "100% context used" right after an auto-update. | [DOC sessions] [CL] |
| `claude agents --json` | Lists interactive sessions too, with `pid`, `sessionId`, `name`, `status` (busy/waiting/idle) and `waitingFor`. Documented as "the supported way to read session state from outside". | [DOC agent-view] [LOCAL] |

## 3. Launching a new interactive session from a running one

The current session runs in a login `zsh` under Terminal (`login → zsh 11810 → claude 11817`). **tmux is not installed**; `/usr/bin/screen` is. [LOCAL] Interactive `claude` needs a TTY.

| Option | Interactive TTY? | Notes |
|---|---|---|
| **Relaunch loop in the owning shell** (pid 11817 was launched as `zsh -lic '… command claude …; exec zsh -il'`, so today a plain interactive zsh takes over after exit and nothing relaunches; only pid 61649 came from the `-sf` function with `caffeinate -w $$`) [LOCAL ps]. Proposed: (wrap the `claude -sf` zsh function in `while …; do command claude --resume "$id" …; done` gated by a sentinel file) | yes, same Terminal tab | Simplest for B. The shell outlives Claude, so the function's `caffeinate -ims -w $$` (the shell's pid) **survives the restart** [LOCAL, zsh function]. It has to be set up *before* the long run starts; it cannot be retrofitted onto pid 11817. |
| `osascript -e 'tell app "Terminal" to do script "…"'` | yes, new window | Works from a running session. Needs Automation permission for Terminal, and a GUI login (no lid-closed or locked-screen guarantee) [CNV]. |
| `screen -dmS name claude …` / tmux (would need installing) | yes, detached PTY | A standard pattern in prior art. Answering dialogs needs `screen -X stuff` / `tmux send-keys`. |
| launchd LaunchAgent | via tmux/screen inside it | The supervisor survives the Claude process. This is the waterbear design [COMM]. |
| `claude --bg [--resume <id>]` | supervisor-hosted PTY | Official. `--resume <id> --bg` "continues that session in the background under the same ID, or starts a copy and says so". Needs workspace trust. RC support is [CNV]. |
| `claude -p` | **no** | Headless. It ignores the dev-channel flag, resumes in `-p` permission defaults and doesn't hold RC interactively. Not a successor. |

- **Initial prompt.** Use the positional argument: `claude --resume <id> "<prompt>"` (CLI table: `claude -r "<session>" "query"`). Do **not** replay the old argv verbatim: pid 11817's argv still carries its original long startup prompt.
- **Observing health from outside, best first:**
  1. `claude agents --json`: the new `pid` appears with the expected `sessionId` and `status`. [DOC]
  Caveat: nothing shows that a process stuck at a *launch-time* full-screen dialog is listed in `claude agents --json` at all. Treat **"no SessionStart heartbeat within N seconds"** as the primary stall signal, and `waitingFor` as a bonus. [CNV]
  2. `~/.claude/sessions/<pid>.json` holds `sessionId`, `version`, `status` and `bridgeSessionId` (the RC session). It is undocumented and internal. [LOCAL]
  3. A `SessionStart` hook (matcher `resume`/`startup`) writes a heartbeat with `session_id`, `$CLAUDE_PID`, `$CLAUDE_CODE_EXECPATH` and `$CLAUDE_CODE_BRIDGE_SESSION_ID`. That last variable is set only while RC is connected, so it is a direct RC-health probe. [DOC hooks, env-vars] [LOCAL env]
  4. The transcript `~/.claude/projects/<proj>/<id>.jsonl` growing. Its format is "internal … can break on any release". [DOC]
  5. Wormhole presence (`wormhole_who`) shows the session ID active again.

## 4. Failure modes

| Failure | A (hand off, new ID) | B (exit, resume same ID) | Source |
|---|---|---|---|
| Update failed / partial binary | Detectable before cutover: the old session can run `<new> --version` / `claude doctor` first. Same check is available to B. | Same pre-check. Fallback: launch `versions/<old>` by path ([CNV] for transcript compatibility). | [LOCAL] [CL 2.1.217, 2.1.288 updater fixes] |
| New version breaks hooks/MCP | Visible while the old session lives. The fork's SessionStart heartbeat or `/mcp` state gives the signal. | Only an external watcher sees it. | [CNV] |
| Launch-time dialog (dev-channels warning, resume-usage dialog, MCP consent) | The old session can still see the stall: no heartbeat within N seconds is the primary signal; `waitingFor: dialog open` is a possible bonus [CNV]. It can alert the phone. It cannot answer a full-screen TUI dialog without send-keys. | **Nobody sees it.** The phone loses the session and the Mac sits at a dialog. | [DOC channels-reference, sessions, agent-view] [COMM session-keeper answers "Resume session?" via tmux] |
| Huge transcript / immediate compaction | The fork copies the same transcript, so the same cost. | The same. A resume dialog may appear after a long break. | [DOC sessions] [CNV on immediate compaction] |
| RC lost, no human | The fork gets a **new** RC session, i.e. a new phone conversation. The old phone thread goes stale. The owner must find the new one. | Reattaches to the same thread if the reconnect succeeds. "Previous session is unavailable" needs a local `/remote-control`. | [DOC remote-control] [ISSUE #109236, #110598] |
| Keep-awake drops | away-mode's `caffeinate -ims -w <claude_pid>` dies with the old pid, so the successor must start its own *before* the old one exits. | The same, unless caffeinate is tied to a surviving parent (shell `$$` or supervisor). Note: a stale `caffeinate -dimsu` (pid 3663, since Nov 4) currently masks this on this Mac; don't count on it. Claude's own inhibitor has a known gap (#81832). | [LOCAL ps] [ISSUE #81832] |
| Wormhole leases | Held by the old ID. They expire after 10 min unless renewed, or move with `wormhole_request_transfer`. Until then the successor gets lease warnings on its own files. | Same ID. The stdio MCP gets the resumed ID on `--resume <id>`, so leases carry over if the restart is under 10 min. | [repo docs/ops/wormhole.md] [DOC env-vars] |
| Two sessions editing at once | A real race during supervision: both are live in the same worktree. It needs a hard rule: the old session goes read-only or idle once the fork starts. | None by construction, provided the old process has *exited* before the resume. Overlapping resumes lose messages. | [DOC sessions] |
| Supervisor dies before verifying | The old session *is* the supervisor. If it terminates early, the result is the same as B without a watcher. | A detached child of Claude surviving Claude's exit: [CNV]. Every ppid-1 `caffeinate` seen watches a pid that is still alive. A launchd job or the owning shell loop sidesteps this. | [LOCAL] |
| How the old process exits | The old session can stay up; it just stops editing. | No documented clean, self-initiated exit at a turn boundary. `/exit` works when typed, including from the phone [DOC remote-control]. A `kill $CLAUDE_PID` from the Bash tool is mid-turn by definition: the turn is interrupted and its tool call is not rerun. Whether SIGTERM shuts down cleanly (transcript flushed, RC detached): [CNV]. | [DOC sessions, env-vars] |
| Silent fresh-start | A wrong ID gives a fresh session that looks healthy. | Same: waterbear documents resume "quietly starts a FRESH session instead. Nothing errors." Verify that `sessionId` matches. | [COMM waterbear] |
| RC transcript overwrite | n/a | Report: an RC resume (server-mode worker) rewrote the local `.jsonl` from the last compaction, losing earlier history on disk. Back up the `.jsonl` before restarting. | [ISSUE #104123] |
| State that survives both | The overnight run state (`<repo>/.claude/overnight/`), git, `/goal` and scheduled tasks (resume only) are keyed by repo or transcript, not pid. | | [LOCAL good-night skill] [DOC sessions] |

## 5. Prior art

| Project | How it restarts | How it verifies health | Grade |
|---|---|---|---|
| waterbear (royashbrook) | launchd LaunchAgent + tmux, `claude --remote-control`, optional resume by ID ("pin"), wake prompt | Guard detects a resume that silently fell back to fresh, warns in the log and the wake prompt. Covers "crashes, patches, quits, and reboots". | [COMM] |
| claude-session-keeper (superbereza) | Registry TSV from `$CLAUDE_CODE_SESSION_ID`, `$CLAUDE_EFFORT` and the tmux name. Runs `claude --resume`, answers the "Resume session?" dialog with **full**, re-issues `/remote-control` via tmux. Idempotent on a timer. | "who's live" check per registered session | [COMM] |
| claude-code-api-watchdog (palios-taey) | tmux `capture-pane` polling. Types `Continue`. Restart is opt-in. | Two consecutive bad polls before acting; per-poll state log. Warns against using it on interactive sessions. | [COMM] |
| claude-auto-resume (terryso) | Shell wrapper that waits out usage limits, then continues (`-c`) | Detects the limit message | [COMM] |
| ralph-loop (official plugin, installed) | A Stop hook re-feeds the prompt **inside the same session**. No process restart, so no binary update. | n/a | [LOCAL plugin README] |
| Built-in agent view / `claude respawn` | The supervisor moves idle background sessions onto the new version; `respawn --all` | `claude agents --json` `state`/`status` | [DOC] |
| Agent SDK `resume` / `forkSession` | Resume keeps the ID; the fork gets a new ID, and the original is unchanged | `session_id` on the init/result message | [DOC agent-sdk/sessions] |
| Feature request #99648 "Auto restart on update" (open) | Asks for update + restart + resume. A comment cites long-lived RC sessions. | Not built | [ISSUE] |

## 6. A vs B

| Criterion | A: update, hand off to new session, supervise, terminate | B: exit, wrapper relaunches `--resume <same id>` |
|---|---|---|
| Session ID | new (a fork, or a fresh session seeded with a handoff doc) | **same** |
| Flags preserved | Everything re-passed on the CLI. Bypass needs its flag. RC is a **new** phone thread. Keep-awake must be restarted. Wormhole leases need a transfer or a 10-min expiry. | Model restored. Bypass via flag or `defaultMode`. Effort, dev-channel and MCP flags re-passed. **RC and wormhole keyed by the same ID.** Keep-awake survives if tied to the shell or supervisor. |
| Task / intention fidelity | A handoff doc is lossy. A fork keeps the full transcript but the old session's live state diverges after the fork point. | Full transcript (from the last compaction). An interrupted turn continues with `CLAUDE_CODE_RESUME_INTERRUPTED_TURN=1`. |
| Failure detection | **Better.** The old session is alive to see a crash, a stalled dialog (`waitingFor`) or a missing RC/MCP, and to push an alert to the phone. | Blind during the gap unless an external watcher exists. |
| Recovery path | The old session stays authoritative; kill the fork and carry on. **But** it is still on the old binary, so the update simply did not happen. | The watcher retries; falls back to the old binary by path; `/remote-control` needs a human. |
| Concurrency risk | Two live writers in one worktree during supervision, plus two RC threads | None if the old process has exited before the resume |
| Complexity | High: the handoff, a two-session lease and RC dance, termination ordering | Low-medium: a sentinel, an exit, a relaunch loop and one health probe |

## 7. Recommendation: B for identity, plus a canary and a watcher that outlives Claude

The owner's hypothesis is right about *detection* and wrong about *what to hand over*. A's advantage is an observer during the gap, not a new session. Keep B's same-ID resume and buy A's observability with two cheap pieces:

1. **Canary on the new binary, before cutover (A's strength, no handoff).** While still running, the old session:
   - checks `readlink ~/.local/bin/claude` ≠ `$CLAUDE_CODE_EXECPATH`;
   - runs `<new> --version` and `claude doctor`;
   - runs a throwaway **interactive fork** in a detached PTY (`screen -dmS canary claude --resume <id> --fork-session --dangerously-skip-permissions --dangerously-load-development-channels server:wormhole …`);
   - waits for its SessionStart heartbeat (version and MCP up) and watches `claude agents --json` for `waitingFor: dialog open`.

   If the canary stalls on a dialog, abort and notify the phone; the old session keeps working. A `-p` fork is not enough as a canary because it skips the dev-channel dialog and RC. The canary is itself a second live session: full transcript, bypass, wormhole channel and possibly restored scheduled tasks (2.1.290 implies forks restore them). Keep it inert: launch it in `--permission-mode plan` (not bypass), give it no prompt, keep it off RC with `--settings '{"remoteControlAtStartup":false}'` ([CNV] whether that overrides), and kill it as soon as the heartbeat lands. Its limits: it tests binary, hooks, MCP and the dev-channel dialog only. It does **not** test RC reattach or the resume-usage dialog, because it is a fork on a new ID started within seconds.
2. **Cutover with a watcher that is not a child of Claude.** Use the owning shell's loop (or a launchd job running `screen`/tmux).
   - Before it exits, the old session writes the restart sentinel (ID, flags, effort, a one-line intention, a `.jsonl` backup path) and releases nothing (same ID). How it then exits is open (see §4, "How the old process exits"): either it asks the owner to send `/exit` from the phone, or it signals `$CLAUDE_PID` from a detached helper after its final message and accepts an interrupted turn. Test SIGTERM first.
   - The watcher relaunches `claude --resume <id> --dangerously-skip-permissions --effort <e> --dangerously-load-development-channels server:wormhole "<resume prompt>"`. Leave out `--remote-control`: resume alone reconnects the recorded RC session, and its effect on resume is unverified. Use *either* the positional prompt *or* `CLAUDE_CODE_RESUME_INTERRUPTED_TURN=1` together with `CLAUDE_CODE_RESUME_INTERRUPTED_TURN_MAX_AGE_MS` (the max-age variable does nothing alone).
   - It verifies within N seconds: `claude agents --json` shows the same `sessionId` with a new `pid`, the heartbeat shows `$CLAUDE_CODE_EXECPATH` = the new version, and a non-empty `$CLAUDE_CODE_BRIDGE_SESSION_ID`.
   - On failure, it retries once on the old binary by path, then alerts out-of-band (wormhole message or a phone push via another channel). Keep-awake is held by the watcher (`caffeinate -ims -w <watcher pid>`), not by Claude's pid.
3. **Cheaper alternative worth one experiment.** Run long autonomous work as a `claude --bg` session and let the official supervisor plus `claude respawn` handle updates. Only viable if a background session can hold Remote Control, which no source here confirms.

Use A (fork + supervise + terminate) only if the experiments show that same-ID resume cannot reattach RC on this Mac. Even then, transfer the leases explicitly and tell the phone the new thread.

## 8. Could not verify (needs a live, owner-approved experiment)

- RC reattaches to the *same* phone thread after an interactive `--resume <id>` on macOS. The docs say yes; #109236 is a counter-case on another setup.
- Whether the dev-channels warning appears on *every* launch or can be remembered. The docs describe it as shown at launch and say nothing about persistence.
- Whether a `--bg` session can hold Remote Control.
- Whether the dev-channels warning or the resume-usage dialog reaches the phone over RC, and whether a process stuck at a launch dialog appears in `claude agents --json`.
- A clean, self-initiated exit at a turn boundary (SIGTERM behaviour).
- Whether a `nohup`/`setsid` child started from the Bash tool survives the Claude process exiting.
- Effort restoration on terminal resume, and whether passing `--remote-control` on resume creates a new RC session.
- Immediate auto-compaction on resuming a near-limit transcript.
- Whether an older binary safely resumes a transcript that a newer one wrote (rollback).
- Whether `--settings '{"remoteControlAtStartup":false}'` keeps a canary off RC.

## Sources

- Setup and updating: https://code.claude.com/docs/en/setup [DOC]
- CLI reference: https://code.claude.com/docs/en/cli-reference [DOC]
- Sessions (resume, permission mode on resume, flags to re-pass, what is restored): https://code.claude.com/docs/en/sessions [DOC]
- Remote Control: https://code.claude.com/docs/en/remote-control [DOC]
- Agent view, the supervisor and respawn: https://code.claude.com/docs/en/agent-view [DOC]
- Environment variables (`CLAUDE_PID`, `CLAUDE_CODE_SESSION_ID`, `CLAUDE_CODE_BRIDGE_SESSION_ID`, `CLAUDE_CODE_RESUME_INTERRUPTED_TURN*`, `DISABLE_*`): https://code.claude.com/docs/en/env-vars [DOC]
- Hooks (SessionStart sources, common fields): https://code.claude.com/docs/en/hooks [DOC]
- Model config ("Which model a resumed session uses"): https://code.claude.com/docs/en/model-config [DOC]
- Channels reference (dev-channel warning dialog, no relay for trust or consent dialogs): https://code.claude.com/docs/en/channels-reference [DOC]
- Agent SDK sessions: https://code.claude.com/docs/en/agent-sdk/sessions [DOC]
- CHANGELOG entries cited: 2.1.208, 2.1.217, 2.1.235, 2.1.257, 2.1.274, 2.1.281/282, 2.1.285, 2.1.288, 2.1.290, 2.1.318, 2.1.323, 2.1.325, 2.1.326 [CL]
- Issues: #99648 (auto restart on update), #109236 (resume makes a new RC entry), #110598 (RC lost on desktop auto-update relaunch), #104123 (RC resume truncates the local transcript), #81832 (macOS sleep-inhibitor gap) [ISSUE]
- Community: github.com/royashbrook/waterbear, github.com/superbereza/claude-session-keeper, github.com/palios-taey/claude-code-api-watchdog, github.com/terryso/claude-auto-resume [COMM]
- Local evidence: `claude --help`, `claude update --help`, `claude respawn --help`, `claude agents --help`, `claude doctor`, `claude agents --json`, `lsof -p 11817`, `ps`, `~/.claude/sessions/11817.json`, the Bash-tool environment, `~/.claude/skills/away-mode/scripts/start.sh`, `docs/ops/wormhole.md` [LOCAL]
