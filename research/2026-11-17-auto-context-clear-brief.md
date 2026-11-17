# Auto context clear inside a running Claude Code session: what is possible (research brief)

> **Scope:** Can a skill clear (or compact) context on its own during a long autonomous run, and keep the session's flags and the task in flight? Covers triggers, auto-compact, hooks, measuring context use, prior art, what survives `/clear`, and 3 candidate designs. Nothing was built. One throwaway probe ran in the scratchpad.
> **As of:** 2026-11-17, Claude Code 2.1.326 (native install, macOS). The mods API is new and changes almost every release. Re-check before building.
> **Source grades:** **[doc]** official Claude Code docs (code.claude.com, fetched today as `.md`) · **[CL]** `CHANGELOG.md` in anthropics/claude-code, cited by version · **[bin]** strings in the installed 2.1.326 binary · **[exp]** local experiment on 2.1.326 · **[issue]** anthropics/claude-code GitHub issue · **[community]** third-party code or posts · **[local]** files on this Mac.

## Headline

1. **A mod can clear and restart a session with no person involved.** A mod is a plugin with a JavaScript hooks module. Mods are on by default from v2.1.287 [doc mods/overview]. The mods API is documented, but its docs never say it may run a built-in command. That `/clear` works through it is observed, not documented: in my probe, in ctx-guard (which says it needs 2.1.293+; that is its own floor, not an official one) and in a binary string. A mod can:
   - read context use with `$.session.usage()`, which returns `{context:{tokens,window,percent}}`;
   - run `/clear` with `$.command.run({command:'clear'})`;
   - start the next turn with `$.prompt.submit({text, asUser:true})`;
   - run `/compact` with `$.session.compact({instructions})`.

   **[exp]** I ran this whole cycle on 2.1.326 in `-p` stream-json mode:

   | Step | What happened |
   |---|---|
   | 1 | `SessionEnd reason=clear` fired |
   | 2 | `SessionStart source=clear` fired, with a new session_id |
   | 3 | Permission mode and model were unchanged (`acceptEdits`, haiku) |
   | 4 | Context fell from 18,978 to 14,915 tokens |
   | 5 | The submitted prompt ran a fresh turn |

   **Not verified:** the same cycle in an interactive terminal session driven over Remote Control. Permission mode and model were set by launch flags. A mode, model or effort changed mid-session (Shift+Tab, or the phone's controls) is untested.
2. **Nothing the model or a settings hook does can run `/clear` or `/compact`:**
   - The Skill tool can't run them [doc skills].
   - No hook output field runs them, and the request for one was closed as not planned [doc hooks; issue #9118].
   - Messages from another session arrive as plain text [doc cross-session-messaging].
   - A fired `/loop` passes `/clear` to Claude as plain text [doc scheduled-tasks].

   The model can still trigger a clear indirectly, by calling a tool the mod registers.
3. **`/clear` starts a new session ID inside the same process.** Anything keyed by the process survives:
   - caffeinate (away mode keys it by Claude's PID);
   - MCP connections;
   - the Remote Control link;
   - background tasks;
   - permission mode and model.

   Anything keyed by the session ID or held in the conversation is lost:
   - wormhole task and leases;
   - `/goal`;
   - the cost counter;
   - any plugin mode remembered only in the conversation.
4. **Wormhole hazard.** On `/clear`, wormhole's `SessionEnd` hook sends `Bye`, and the hub releases every lease of the old session ID [local wormhole `src/daemon/hooks.rs`, `src/hub/mod.rs`]. The wormhole MCP server keeps the ID it was started with [doc env-vars `CLAUDE_CODE_SESSION_ID`; local `src/mcp.rs`]. So after a clear, wormhole hooks speak for the new session ID while the MCP tools still speak for the dead one. Fix this (or skip `Bye` when `reason=clear`) before any auto-clear runs in this repo.

## 1. What can trigger `/clear` or `/compact` in an interactive session

| Mechanism | Clear | Compact | Status | Source |
|---|---|---|---|---|
| Person types it in the terminal | yes | yes | supported | [doc commands] |
| Person sends it from phone or web over Remote Control | yes | yes | supported. `/clear` and `/compact` are in the list of commands that work from mobile and web | [doc remote-control "Some commands are local-only"]; [CL 2.1.265] fixed `/clear` from Remote Control waiting on hooks |
| **Mod: `$.command.run({command:'clear'})`** | **yes** | yes (`{command:'compact', args}`) | documented API, but running built-in `/clear` through it is observed, not documented. Refused while the user has interrupted and sent nothing since | [doc mods/api, mods/reference]; **[exp] verified for clear**; [community] ctx-guard calls both |
| **Mod: `$.session.compact({instructions})`** | n/a | **yes** | only between turns. The binary's error text: "a turn is running … call it from turn.complete or later" | [bin]; `session` row in [doc mods/reference] |
| Mod: `$.prompt.submit({text, asUser:true})` (start the next turn) | n/a | n/a | waits for idle, then starts a turn. Text beginning with `/` "would run a command as the user" | [doc mods/api]; [bin]; **[exp] verified after clear** |
| Model calls the Skill tool with `/compact` or `/clear` | no | no | "A few built-in commands are also available through the Skill tool, including `/init`… Other built-in commands such as `/compact` are not." | [doc skills "Restrict Claude's skill access"] |
| Settings hook output (any event) | no | no | no such field. #9118 ("Ability to /clear from hook scripts") closed not planned; #82658 and #68127 closed the same way | [doc hooks]; [issue] |
| `/loop` or cron firing `/clear` | no | no | "Built-in commands such as `/permissions`, `/model`, or `/clear`" reach Claude as plain text | [doc scheduled-tasks] |
| Cross-session message or `SendMessage` carrying `/compact` | no | no | "a command in the message's text, such as `/compact`, arrives as plain text" | [doc cross-session-messaging] |
| Plan accept, "Yes, clear context and …" | yes | no | supported, but a person must pick the option. Setting `showClearContextOnPlanAccept: true`. Clears and "starts implementing from the plan alone" | [doc settings-reference]; [CL 2.1.81] |
| Agent SDK or `-p` stream-json: send `/clear` or `/compact` as a prompt | yes | yes | supported, but only for an SDK or headless host. An interactive terminal session can't be driven this way | [doc agent-sdk/slash-commands] |
| `claude` CLI subcommand | no | no | `claude agents`, `attach`, `logs` and `respawn` don't inject input into a running session | [local `claude --help`, `claude agents --help`] |
| Keystrokes (tmux `send-keys`, or osascript into Terminal) | yes | yes | **hack**. tmux is not installed on this Mac. It is blind to dialogs and races user input. Community rotators use it and wait for a `SessionStart` signal file | [community] vincentvandeth blog, aigent-os |
| Auto-compact or idle compaction | n/a | yes | automatic. See §2 | [doc] |

## 2. Auto-compact: behaviour and settings

- **Threshold:** with no window set, sessions compact at the model's context limit. Native 1M models (Fable, Sonnet 5+, Opus 4.7+, Haiku 5.5) compact "at about 967K tokens by default" [doc model-config "Default auto-compact thresholds"].
- **Ways to change it:**
  - `/autocompact <tokens|auto>`, saved per model; it also works from mobile from v2.1.221;
  - `--autocompact` for one session;
  - the `autoCompactWindow` setting, 100k to 1M;
  - `CLAUDE_CODE_AUTO_COMPACT_WINDOW`;
  - `CLAUDE_AUTOCOMPACT_PCT_OVERRIDE`, which can only lower the threshold;
  - `autoCompactEnabled: false`, or `DISABLE_AUTO_COMPACT=1`, which also turns off idle compaction;
  - `DISABLE_COMPACT=1`, which turns off all compaction.

  Sources: [doc settings-reference, env-vars, cli-reference, commands].
- **Idle compaction** is on by default. It compacts a conversation of 200k+ tokens about an hour after the last request (`idleCompaction`, `CLAUDE_CODE_IDLE_COMPACT_MIN_TOKENS`) [doc settings-reference]. This matters for away runs.
- **Thrash guard:** auto-compact stops with an error if the context refills right after three compactions in a row [doc how-claude-code-works; CL 2.1.89].
- **Compaction is a large request.** It reads the whole conversation. `/clear` costs nothing [doc costs].
- **Focus instructions** can come from:
  - `/compact <instructions>`;
  - a "Compact Instructions" section in CLAUDE.md [doc how-claude-code-works];
  - **PreCompact hook stdout**, which becomes "instructions for the compaction summary", capped at 10,000 characters. The hook receives `trigger` (`manual` or `auto`) and `custom_instructions`, and it **can block** compaction [doc hooks "PreCompact"].
  - **PostCompact** receives `compact_summary` but has no decision control [doc hooks].
  - A mod's `session.compact` event can skip a compaction (`{skip}`) [doc mods/reference].
- **What survives compaction** [doc context-window "What survives compaction"]:
  - re-injected: system prompt, project-root CLAUDE.md, auto memory, skill descriptions, the plan-mode plan, and invoked skill bodies (5k tokens per skill, 25k total);
  - restored: a fresh git status, and up to 5 recently read or edited files;
  - running on: background commands and subagents, with Claude reminded which are running;
  - re-run: `SessionStart` hooks with the `compact` source, which add their output;
  - summarized away: context that hooks added earlier, and anything said only in conversation.

  The task list "persists across context compactions" [doc interactive-mode].
- **Compact versus clear for fidelity:**
  - Compact keeps one session ID, the crons, `/goal` (not verified) and a narrative summary. Anthropic's harness post says compaction "isn't sufficient" for a clean handoff [Anthropic blog, 2025-11-26].
  - Clear keeps only what you write down and re-inject. It is precise if the state capsule is good and lossy if it isn't.

## 3. Hooks relevant to clear and handoff

- **SessionStart sources** (also matcher values): `startup`, `resume`, `clear`, `compact`, `fork`.
- **SessionStart input:** `source`, plus an optional `model`, which "can be omitted, for example after `/clear`". The common fields are `session_id`, `transcript_path`, `cwd`, `permission_mode` and `effort` [doc hooks]. **[exp] mismatch:** the event my probe mod received (`classic.SessionStart`) carried `source` and `session_id`, but no `permission_mode`, `model` or `effort`, at startup or after the clear. A re-injection hook may not be able to read the mode, so keep a copy in the capsule.
- **SessionStart output:**
  - `additionalContext` is placed "at the start of the conversation, before the first prompt".
  - Plain stdout also works.
  - `initialUserMessage` applies **only in `-p`**.
  - `sessionTitle` doesn't apply when the source is `clear`.
  - `watchPaths` and `reloadSkills` are also available.
- **Output size cap:** hook output is capped at 10,000 characters. Anything longer is saved to a file and only a 2,000-character preview is injected [doc hooks; issue #70555 comment measured this].
- **After `/clear`, SessionStart hooks run in the background.** Claude's first response waits for them. If another `/clear` happens while they still run, their output is dropped [doc hooks].
- **The model does not start a turn after `/clear` by itself.** Something must submit a prompt:
  - a person;
  - a mod's `$.prompt.submit`, verified **[exp]**;
  - possibly a message a hook posts to the session's own `CLAUDE_CODE_MESSAGING_SOCKET`, which counts as an "own-child" message [doc cross-session-messaging], or an `asyncRewake` hook on `SessionStart:clear` that exits with code 2 [doc hooks]. Neither is verified to wake an idle session after a clear.
- **`terminalSequence` can't inject input.** It allows only OSC 0/1/2/9/99/777 and BEL [doc hooks].
- **SessionEnd** fires with `reason=clear`. Its default budget is 1.5 seconds (`CLAUDE_CODE_SESSIONEND_HOOKS_TIMEOUT_MS`) [doc hooks, env-vars].
- **Stop and SubagentStop:**
  - `decision:"block"` with a `reason` continues the turn; so does `hookSpecificOutput.additionalContext`.
  - The input carries `stop_hook_active`, `last_assistant_message`, `background_tasks[]` and `session_crons[]`.
  - The 8-continuation cap is set by `CLAUDE_CODE_STOP_HOOK_BLOCK_CAP`.
  - `asyncRewake` hooks can wake an idle Claude when they exit with code 2.

  Source: [doc hooks "Stop"].
- **No settings hook input reports live context use.** The only token fields are `context_tokens` on SessionStart `resume`/`fork` and on PreModelSwitch [doc hooks]. The statusline gets it (§4).

## 4. Measuring context use (so the skill knows when)

| Source | Fields | Notes |
|---|---|---|
| Statusline stdin JSON | `context_window.used_percentage`, `remaining_percentage`, `context_window_size`, `total_input_tokens`, `current_usage{…}`, `exceeds_200k_tokens`, `session_id`, `transcript_path` | Runs on events, debounced 300ms. Add `refreshInterval` while idle. `used_percentage` counts input tokens only, and it is `null` early in a session and right after `/compact` [doc statusline]. Bridge: have the statusline script also write `{session_id, pct}` to a file that hooks read |
| Mod `$.session.usage()` | `context.tokens`, `window`, `percent`, `rateLimits`, `cost` | **[exp]** returned `{tokens:18976, window:1000000, percent:2}` |
| Transcript JSONL | each assistant line's `message.usage`: `input_tokens`, `cache_creation_input_tokens`, `cache_read_input_tokens`, `output_tokens` | **[local]** key names checked. Context ≈ the sum of the three input fields of the last main-chain assistant line (`isSidechain:false`) |
| `/context`, `/usage` | Human-readable | `/context` also works from mobile [doc remote-control] |

## 5. Prior art

| Item | Grade | Mechanism | What it keeps |
|---|---|---|---|
| **ctx-guard** (svd/agent-skills, MIT, v0.8.0, needs CC 2.1.293+) | community, source read | Mod. Warns the model at 40/60/75% context. The model rewrites `.ctx-guard/<role>-handoff.md` (Goal, State, Next action) and ends with a ready token. An 11-check gate (no running subagents or background tasks, fresh handoff, user checks) then runs `$.command.run({command:'clear'})`, then a resume command with the handoff. Also uses `$.session.usage()` and can compact | Handoff file and git. The resumed session checks the handoff against the repo |
| cc-orchestrator-mod (victor-bajanov) | community, not read | Mod. Hands over a thread with live subagents and resumes control of them | not checked |
| aigent-os (wrg32786) | community, issue comments | Outside runner. At 80% the agent commits a handover and prints an exact ack line. Only then does the runner send `/clear`, wait for a `SessionStart` receipt, then prompt the resume | Git-committed handover |
| Context-rotation blog (vincentvandeth.nl) | community, search snippet only | tmux `send-keys /clear`, then waits up to 15s for a `SessionStart` signal file | Handover file |
| claude-code-context-handoff (who96), auto-handoff (obie), claude-handoff (392fyc), rinman24 handoff (spawns a new tmux pane) | community, search snippets only | PreCompact save plus `SessionStart` restore; idle-triggered handoff docs | Handoff docs |
| Issue #70555 "Working-state continuity" (open) | issue | The user's PreCompact snapshot, `SessionStart` re-inject (recent snapshots only) and a watchdog. A maintainer (bcherny) pointed to auto memory, `SessionStart` `compact`/`clear` re-injection and `/compact` focus text. Commenters found that **PostCompact output never reaches the model on auto-compact**; use `SessionStart:compact` | — |
| Issue #90089 "auto-clear with handover + auto-resume" (open) | issue | Feature request. Workarounds are listed above | — |
| ralph-loop plugin (installed) | local README | A Stop hook re-feeds the same prompt and **does not clear context**. State lives in files and git | Files only; the context keeps growing |
| Anthropic, "Effective harnesses for long-running agents" (2025-11-26) | official blog | A fresh context for each session, `claude-progress.txt`, a JSON feature list ("less likely to inappropriately change or overwrite JSON"), `init.sh` and git. Each new session first reads the git log and progress, then runs a basic end-to-end check | Progress file, feature list, git |
| Anthropic, "Effective context engineering" (2025-09-29) | official blog | Compaction, structured notes outside the context, subagents with clean windows, and tool-result clearing ("the safest lightest touch") | — |
| API context editing | official doc, API-level only | `clear_tool_uses_20250919` (defaults: trigger 100k, keep 3), `clear_thinking_20251015`, server-side compaction `compact_20260112`, and the memory tool with a pre-clear warning. No user setting found in Claude Code, though it sends `context_management` itself [CL] and its `/usage` mentions "tool-result clearing" rebuilds [doc costs] | — |

## 6. What survives `/clear` in the same process

| Item | After `/clear` | Source |
|---|---|---|
| Conversation | New empty conversation with a **new session ID**; the old one can be resumed | [doc commands, glossary]; **[exp]** |
| Permission mode | Kept when set at launch | **[exp]** `acceptEdits` (launch flag) before and after, headless. A mode changed mid-session, and interactive mode, not verified |
| Model | Kept when set at launch | **[exp]**, headless. A model picked from the phone "applies to the current session only" [doc remote-control], so whether it survives a clear is untested. The SessionStart `model` field may be missing after clear [doc hooks] |
| Effort | Probably kept (process-level) | could not verify |
| Background Bash, background subagents, workflows, Monitors | Keep running; only foreground tasks stop | [CL 2.1.72] "only foreground tasks are now cleared"; [CL 2.1.319]. Monitors not named specifically |
| Session crons (`CronCreate`, `ScheduleWakeup`, `/loop`) | Probably continue, with the run count restarting | [CL 2.1.290] agent view `/loop` "count now restarts with the new conversation"; [CL 2.1.292] fixed tasks created after `/clear` never firing. Not verified directly |
| `/goal` | **Removed** | [doc goal] "Running `/clear` … also removes any active goal" |
| Task list (todos) | could not verify; it survives compaction [doc]. `CLAUDE_CODE_TASK_LIST_ID` shares it across sessions | [doc interactive-mode] |
| Plan-mode plan file | A fresh plan file is used | [CL 2.1.3] |
| MCP connections | Kept. **The MCP subprocess keeps its old `CLAUDE_CODE_SESSION_ID`** | [doc env-vars]; [CL 2.1.136] fixed MCP servers vanishing after clear in IDE/SDK |
| Remote Control link | Kept. The phone shows the reset | [doc remote-control "Compaction and /clear"]; [CL 2.1.224] |
| Session name (`/rename`) | Kept | [CL 2.1.111] fixes for name loss |
| Cost counter, subagent spawn cap | Reset | [doc costs]; [CL 2.1.212] |
| `CLAUDE_ENV_FILE` env from hooks | Re-sourced | [CL 2.1.136] |
| Away mode caffeinate (owner's skill) | Kept: keyed by the Claude PID, which is unchanged | [local] `away-mode/scripts/common.sh` |
| Overnight run state (`good-night`) | Kept: `<repo>/.claude/overnight/` files. The rules are conversation-only: the model must re-read `overnight.sh status` | [local] good-night `SKILL.md` |
| Wormhole task and leases | **Lost.** `SessionEnd` sends `Bye` and the hub releases the session's leases. The new session ID registers fresh, and the MCP tools still use the old ID | [local] wormhole source |
| Plugin modes (ponytail) | Re-activated: ponytail's `SessionStart` matcher is `startup\|resume\|clear\|compact`, and its level is written to a flag file by `ponytail-mode-tracker.js` | [local] ponytail 5.3.3 `hooks/claude-codex-hooks.json` |
| Owner's `sf-reminder.py` and `state-snapshot.py` (user `SessionStart` and `PreCompact` hooks, no matcher) | Fire on clear too. sf-reminder re-injects the build-loop rules. state-snapshot writes and reads back its mechanical snapshot, a ready base for the capsule | [local] `~/.claude/settings.json`, `~/.claude/hooks/` |
| Mod `$.state` | Emptied by `/clear` (`$.store` persists) | [doc mods/test]; [community] ctx-guard comments |

## 7. Candidate designs (none built)

### A. Mod-driven rotation (fully automatic; recommended to prototype)
- **Parts:**
  - a skill (`/rotate`), which tells the model the capsule format;
  - a mod, which registers a `rotate_context` tool and watches `turn.complete` plus `$.session.usage()`;
  - a settings `SessionStart` hook with matcher `clear`, which re-injects the capsule.
- **Flow:**
  1. At a soft threshold (e.g. 40% of the real budget), the mod adds a note telling the model to finish the current item.
  2. The model writes the capsule `.claude/rotation/capsule.json`. It holds goal, current ledger row, next action, in-flight background task IDs, open decisions, branch and HEAD, and the flags to restore: away mode, overnight, wormhole task and leases, plugin modes.
  3. The model calls `rotate_context`.
  4. At `turn.complete`, the mod runs a gate: capsule written after the last tool call, HEAD matches, no foreground subagent running, user not interrupted.
  5. The mod runs `$.command.run({command:'clear'})`.
  6. The `SessionStart` hook re-injects the capsule (under 10k characters).
  7. The mod runs `$.prompt.submit({asUser:true, text:'Resume from capsule…'})`.
  8. The new session re-runs `/sf` resume steps: `overnight.sh status`, away-mode status, `wormhole_set_task` and re-lease.
- **Keeps:** everything at process level (permission mode, model, Remote Control, MCP, background tasks, caffeinate), repo files, and the capsule.
- **Loses:** `/goal`, the conversation's nuance, the cost counter, and the wormhole session (until restored).
- **Failure modes:**
  - Clearing before the capsule is complete. Prevent this with a strict ready token and a freshness check.
  - Interactive and Remote Control behaviour is not verified yet (only `-p`).
  - The mods API changes quickly.
  - After the user presses Esc, mod calls are refused until the next input.
  - The wormhole split-brain from Headline 4.
  - A crash between the clear and the submit leaves an idle session. A `SessionStart`-time "pending resume" marker can recover it.
  - A mod is code that runs with full permissions.

### B. Capsule plus the phone (or keystrokes) as the trigger (no mod)
- **Parts:** a skill, a Stop or statusline-bridge hook that detects the threshold and tells the model to write the capsule and print `READY-FOR-CLEAR`, and a `SessionStart:clear` hook that re-injects it.
- **Flow:** the owner sends `/clear` from the phone over Remote Control (supported), then one message ("go"). A hook posting to `CLAUDE_CODE_MESSAGING_SOCKET` might remove the second step; that is not verified.
- **Keeps and loses:** the same as A.
- **Failure modes:** needs a person, so it doesn't help overnight. A keystroke-injection variant is a hack: no tmux here, blind to dialogs, and it races Remote Control input.

### C. Lean on compaction with structured instructions (lowest risk)
- **Parts:**
  - set `autoCompactWindow` low (e.g. 300–400k) so compaction happens well before quality drops;
  - a **PreCompact hook** prints structured instructions (keep current focus, last action, next action, ledger row, in-flight IDs, flags) and snapshots the capsule;
  - a `SessionStart:compact` hook re-injects the capsule;
  - optionally, a mod triggers `$.session.compact({instructions})` at a task boundary instead of mid-task.
- **Keeps:** one session ID, so wormhole task and leases and crons (inferred: SessionEnd's reasons have no `compact` [doc hooks]), and probably `/goal` (not verified); the task list; re-injected CLAUDE.md, skills and plan; background tasks.
- **Loses:** some fidelity (narrative summary). Each compaction is itself a full-context request. Context hooks added earlier get summarized.
- **Failure modes:**
  - The thrash guard trips if one huge tool output dominates the context.
  - PostCompact output doesn't reach the model, so use `SessionStart:compact`.
  - Idle compaction can run while the owner is away.

**Suggested order:**
1. Run C now; it only needs settings and hooks.
2. Fix the wormhole `Bye`-on-clear and MCP session-ID issue.
3. Then prototype A, using ctx-guard as a reference rather than a dependency.

## Could not verify (experiments to run next)

1. Design A's cycle in an **interactive terminal session with Remote Control attached**: does the phone follow, and is the restarted turn visible there? (Probe used `-p` stream-json only.)
2. Whether effort level, the task list, Monitors and session crons survive `/clear` in an interactive session, and whether a mode or model changed mid-session (Shift+Tab, or the phone) survives it.
3. Whether a hook posting to `CLAUDE_CODE_MESSAGING_SOCKET` after `/clear` wakes an idle session.
4. Whether `/goal` survives compaction.
5. The wormhole behaviour after clear, measured live: the old ID's leases and a new MCP call's identity.
6. The prior-art entries marked "search snippets only" or "not read".

Probe: `/private/tmp/claude-501/-Users-kaushal-router-server-RCT-capstone/3195e83b-02b3-4fff-a5ef-36199ce12779/scratchpad/probe/` (mod `register.js` plus `log.jsonl`). It was run with `--setting-sources project` to keep user hooks out.

## Sources

- Docs (fetched 2026-11-17): code.claude.com/docs/en/ `hooks`, `statusline`, `commands`, `skills` (slash-commands), `context-window`, `model-config`, `settings-reference`, `env-vars`, `cli-reference`, `remote-control`, `scheduled-tasks`, `cross-session-messaging`, `goal`, `costs`, `how-claude-code-works`, `interactive-mode`, `permission-modes`, `channels`, `agent-sdk/slash-commands`, `agent-sdk/agent-loop`, `plugins/mods/{overview,api,reference,events,test,create}`
- Changelog: github.com/anthropics/claude-code/blob/main/CHANGELOG.md (versions cited inline)
- Issues: #9118, #68127, #82658, #88160 (all closed, not planned); #70555 and #90089 (open)
- Anthropic: anthropic.com/engineering/effective-harnesses-for-long-running-agents; anthropic.com/engineering/effective-context-engineering-for-ai-agents; platform.claude.com/docs/en/build-with-claude/context-editing
- Community: github.com/svd/agent-skills/tree/main/plugins/ctx-guard (source read: `hooks/register.tsx`); github.com/victor-bajanov/cc-orchestrator-mod; github.com/wrg32786/aigent-os; vincentvandeth.nl/blog/context-rot-claude-code-automatic-rotation
- Local: `claude --help`; the 2.1.326 binary; `~/.claude/skills/{away-mode,good-night,sf}`; `~/Projects/wormhole/src`; `~/.claude/plugins/cache/claude-plugins-official/ralph-loop/1.0.1/README.md`
