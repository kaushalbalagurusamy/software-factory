# Wormhole auto-update: as built, gaps, prior art, recommendations

Date: 2026-11-17 · Scope: research only. Nothing was built, restarted, updated or killed. · Source: `~/wormhole-src` at
`7c5707c` (main) · Companion: [`2026-11-17-auto-update-handoff-vs-restart-brief.md`](2026-11-17-auto-update-handoff-vs-restart-brief.md)
(the Claude Code session-restart design).

## Source grades

- **[CODE]** read in `~/wormhole-src` at 7c5707c. Citations are `file:line`.
- **[LOCAL]** observed on the mini with read-only commands (`ps`, `lsof`, `ls -i`, `plutil -p`, `launchctl list`, `wormhole version`, `wormhole_who`).
- **[DOC]** an official primary document, fetched 2026-11-17. Grade A: the vendor's own spec or man page.
- **[PRAC]** a practitioner or vendor write-up (Google SRE workbook, Tailscale KB). Grade B: describes their system, not a standard.
- **[INF]** my inference from the evidence above. Not tested.
- **[CNV]** could not verify.

Machines are named by their wormhole machine name, not by person.

---

## 0. Headline findings

1. **The daemon path is sound and well tested (`tests/auto_update*.rs`: refusals, failing build, idle wait, revert, hub announce), but no test covers a relaunch that fails; everything around the daemon is not covered.** Hub announce → verify on
   `origin/main` → floors → build → version check → idle wait → atomic swap → exit 75 works. Today 3 of 4 daemons
   report `current` at 7c5707c. [LOCAL `wormhole_who`]
2. **There is no health check after the relaunch and no automatic rollback.** If the new binary fails at startup,
   for example because it rejects the existing delegation policy (`daemon/mod.rs:275` returns an error before the
   hub connection), launchd restarts it every 10–15 s for ever. The daemon never reaches the hub, so it cannot
   report anything and no rollback target can reach it. Only a human running `wormhole update --revert` on that
   machine gets out of this. [CODE] [INF]
3. **The MCP server on this Mac runs a deleted, older build.** `mcp-channel` pid 12080 (started Nov 16 11:01) maps
   inode 10214968. No file in `~/.wormhole/bin` has that inode any more. Its size, 8,223,552 bytes, matches
   `wormhole.prev` (694012a), so it is most likely 694012a, one swap (22:22) behind. That is [INF] from the size: `.prev`
   is a copy and has a new inode. [LOCAL]
4. **The hub is not auto-updated, but it shares the daemon's binary path.** Any swap therefore stages a new hub
   binary silently, and the hub runs it at its next restart, wanted or not. [LOCAL] [CODE]
5. **Failures are sticky and quiet.** A `failed:` or `refused:` status is never retried for the same SHA, even after
   a transient `git fetch` failure. No event is emitted, only a row in `wormhole_who` or the page. Build output is
   discarded. [CODE]
6. **The machine on `disabled` cannot be brought forward remotely.** A daemon without `--auto-update` ignores
   targets entirely. [CODE]

---

## 1. As built

### 1.1 Trigger

| Step | Where |
|---|---|
| Operator writes a 40-hex SHA into `~/.wormhole/hub-target`. Today it holds `7c5707ca…`. | ADR 0003 §1; [LOCAL] |
| Hub reads it at start and on each sweep (`hub/mod.rs:253`, `:697`). `read_target` takes at most 256 bytes, trims them, and requires `valid_commit` (`hub/mod.rs:93-103`). `refresh_target` broadcasts only on a change (`:638-646`). | [CODE] |
| Hub puts the target in `Welcome.target` and sends `Down::Target` only to connections whose `Resume.caps` include `update` (`hub/mod.rs:398-421`; `proto.rs:28`). | [CODE] |
| Daemon always advertises `team-log` and `update` (`daemon/mod.rs:372`). On `Welcome` it calls `set_target` (`:392`); on `Target`, `:455`. | [CODE] |
| `updater::run` ticks every 250 ms (`daemon/updater.rs:150-206`). Without `auto_update` → `disabled`. Target empty or equal to `COMMIT` → `current`. Hold file → `held`. Otherwise it attempts if 300 s have passed since the last attempt (the first attempt is immediate), and only if this SHA has not already ended `refused:`, `failed:` or `installed` (`:173-204`). | [CODE] |

### 1.2 Verification (`attempt`, `daemon/updater.rs:226-332`)

1. `valid_commit(target)` (`:229`).
2. `git status --porcelain` must be empty, else `refused: dirty clone` (`:232-240`).
3. `git fetch --quiet origin`, with a 120 s timeout and `GIT_TERMINAL_PROMPT=0` (`:241`; `update.rs:176`).
4. The target must exist and `merge-base --is-ancestor target refs/remotes/origin/main` must hold (`:244-259`).
5. The floors: the target must descend from `MIN_SAFE_COMMIT` (`update.rs:11`, `5421c50…`), from every SHA in
   `<bin>.floors` (the ratchet, `update.rs:75-113`) and from `--update-floor`. Each check fails closed (`:260-272`).
6. A target that does not descend from the running commit is marked a downgrade (`:274-276`). The hub emits
   `daemon.downgrade` for it (`hub/mod.rs:1357-1374`).
7. `git checkout --detach target` → `cargo build --release --locked`, with a 30 min timeout and the cargo dir first
   on `PATH` (`:277-318`). Output is captured and dropped.
8. `<src>/target/release/wormhole version` must contain the target SHA (`:319-332`). The SHA comes from `build.rs`
   via `git rev-parse HEAD`.

**What is not verified:** any signature (commits here are unsigned: `git log --format=%G? -50` gives 50 × `N`
[LOCAL]); the toolchain (there is no `rust-toolchain` file [LOCAL], so each machine builds with whatever rustc it
has); any runtime behaviour of the new binary beyond `version`.

### 1.3 Swap (`update.rs:151-161`, `updater.rs:333-356`)

- Waits until idle: no open delegation contract, no `PreToolUse` without its `PostToolUse` younger than 10 min,
  and no hook in the last 3 s (`updater.rs:15-59`, `:341-345`). The target is re-checked and the hold file
  honoured on every loop.
- Copies `bin` to `bin.prev.tmp`, renames that to `bin.prev`, copies the artifact to `bin.new` (mode 0755), then
  renames `bin.new` over `bin`. The final rename is atomic on the same filesystem.

### 1.4 Restart

- Status `installed`, then `restarting`, a 500 ms sleep so the frame leaves, then `exit(75)` (`updater.rs:355-361`).
- launchd `KeepAlive=true` restarts the job "unconditionally" [DOC launchd.plist(5)]. On the mini,
  `ThrottleInterval` is 15 [LOCAL]; join.sh's plist sets none, so the default of "not … more than once every 10
  seconds" applies [DOC]. systemd `Restart=always` restarts "regardless of whether it exited cleanly", with
  `RestartSec` defaulting to 100 ms [DOC systemd.service(5)].
- Exit 75 is not special to either manager; any exit restarts the job.
- Evidence it works here: `launchctl list` shows the daemon's last exit as `75`. The daemon process started Nov 16
  22:22:45 and maps the current `bin` inode 13264926, which `wormhole version` reports as 7c5707c. [LOCAL]

### 1.5 Rollback

- Remote: the operator writes an older SHA. It must still be above the floors, and the status is marked
  `DOWNGRADE`.
- Local: `wormhole update --revert` swaps `bin` and `.prev` and writes `<bin>.hold` (`update.rs:122-137`). It does
  **not** restart anything. It prints a restart command that hard-codes the label `dev.wormhole.daemon`
  (`main.rs:277`), which is wrong on the mini, whose label is `dev.versus.wormhole-daemon`. [CODE] [LOCAL]

### 1.6 Status today (`wormhole_who`, 16:27 UTC)

| Machine | Commit | Target | Status |
|---|---|---|---|
| versus-mini (hub host) | 7c5707ca5858 | 7c5707ca5858 | current |
| shared-100-84-80-104 | 7c5707ca5858 | 7c5707ca5858 | current |
| shared-100-111-82-115 | 7c5707ca5858 | 7c5707ca5858 | current |
| shared-100-113-6-5 | **694012ad2601** | 7c5707ca5858 | **disabled** |

694012a is 3 commits behind 7c5707c, and it is at or above `MIN_SAFE_COMMIT`. [LOCAL git]

---

## 2. What is not covered

### (a) The MCP server and the hooks

The premise needs one correction: **only one of the five hooks execs the binary.** [CODE `install.rs:7-21`]
[LOCAL `.claude/settings.local.json`; the token was not printed]

| Piece | How it runs | Picks up a new build |
|---|---|---|
| `UserPromptSubmit`, `PreToolUse` (Edit/Write/…), `PostToolUse` (`*`), `SessionEnd` | **HTTP** to `127.0.0.1:7421/hook`, answered by the daemon process | As soon as the daemon restarts. The token persists in `~/.wormhole/hook-token` (`daemon/sock.rs:88-95`), so old settings keep working. |
| `SessionStart` | **command**: `~/.wormhole/bin/wormhole hook --socket …`, exec'd per call | At the next session start, since the path is re-resolved on every exec. |
| MCP `wormhole mcp-channel --socket …` | Long-lived stdio child of each Claude process. Registered at local scope in `~/.claude.json` for this project; there is no `.mcp.json`. | **Never, until that Claude session restarts.** |

Details of the MCP gap:

- **The old process keeps its old inode.** pid 12080 maps unlinked inode 10214968, most likely 694012a, while the
  daemon runs 7c5707c. [LOCAL] [INF on the exact commit]
- **Tool list and names are frozen in the old process.** `tools()` and the `daemon_tool` name→op map are compiled
  in (`mcp.rs:42`, `:200-215`). A new tool or a changed schema in a new build is invisible to running sessions. A
  renamed or removed daemon op returns `unknown op` / `unknown tool` (`daemon/sock.rs:221`, `:539`).
- **Most of it survives a daemon restart, by accident of design.** `mcp-channel` opens a new socket connection per
  tool call (`mcp.rs:229`), and `push_loop` re-attaches after 5 s (`mcp.rs:249-272`).
- **The daemon forgets sessions on restart.** Its session table is in memory (no persistence in
  `daemon/state.rs`; found by grep, [INF]). A `tool` call before the session's next hook gets "unknown session: no
  hook has run for it on this machine" (`daemon/sock.rs:213-217`). Re-attach for pushes may fail the same way until
  a hook arrives. [INF, untested]
- **Claude Code will not restart a stdio server that exits.** "Interactive session: Claude Code marks the server
  as failed. To start it again, select **Reconnect** from the server's menu in `/mcp`" (or `/mcp reconnect all`,
  v2.1.284+). Interactive sessions do refetch tools on a `list_changed` notification. [DOC code.claude.com/docs/en/mcp]
  So "make the MCP server exit when the binary changes" would leave sessions *without* wormhole until a human acts.

### (b) Protocol compatibility

- **Hub ↔ daemon:** feature gating by capability strings only (`delegation`, `team-log`, `update`;
  `proto.rs:22-28`). There is no protocol version and no hub commit in `Welcome`.
  - The **daemon tolerates** unknown hub frames: a parse error falls into `_ => {}` (`daemon/mod.rs:441-461`).
  - The **hub does not tolerate** unknown daemon frames: an unparseable `Up` drops the connection,
    `Ok(Up::Resume{..}) | Err(_) => break` (`hub/mod.rs:465`). A daemon newer than the hub that sends a new
    `Request` variant not gated behind a new cap gets disconnected, reconnects and repeats.
  - This matters because the hub is updated by hand (d), so new daemons routinely meet older hubs.
- **MCP / hook ↔ daemon (Unix socket):** newline JSON with `op` names (`local.rs`). There is no version or
  capability exchange. Compatibility rests on never renaming or removing an op or an argument. The MCP
  `serverInfo.version` is `CARGO_PKG_VERSION`, not the commit (`mcp.rs:165`), so a session cannot tell which build
  serves it.
- **Wire compat is tested for hub ↔ daemon only.** `tests/team_compat.rs` and `tests/delegation_compat.rs` pin
  old↔new frame parsing both ways, including `new_request_variants_do_not_parse_as_old_requests` and "never sends
  … unless the hub advertised the capability". So the hub-break hazard above is known and handled by cap gating,
  as long as every new `Request` gets a cap. No test covers an old `mcp-channel` against a new daemon.
- **Live evidence that old MCP ↔ new daemon works today:** pid 12080 is the only `mcp-channel` on the mini, so this
  brief's `wormhole_who` call went through the stale proxy to the 7c5707c daemon and succeeded. [LOCAL]
- There is no `wormhole who` CLI subcommand (`main.rs:18-130`); status was read with the MCP tool. [CODE]

### (c) Machines without `--auto-update`

- `updater::run` returns `disabled` and does nothing else when `auto_update` is `None` (`updater.rs:160-163`).
- shared-100-113-6-5 runs 694012a, which already contains the updater (it reports status). 694012a's join.sh
  defaults to auto-update on [LOCAL `git show 694012a:scripts/join.sh`], so that machine was joined with
  `--no-auto-update`, from a non-git copy, or by hand. Which one: [CNV].
- **No remote path exists, by design:** opt-in is the per-machine consent in ADR 0003 §2. The only lever is social:
  the hub could flag "behind and disabled", and a `wormhole_send` could ask that person to re-run join.sh.
- **Caution for the mini:** its daemon label is `dev.versus.wormhole-daemon`, but join.sh writes
  `dev.wormhole.daemon` (`join.sh:71-83`). Re-running join.sh on the mini would start a **second** daemon competing
  for `daemon.sock` and port 7421. [LOCAL] [INF]

### (d) The hub

- The hub LaunchAgent `dev.versus.wormhole-hub` runs `~/.wormhole/bin/wormhole hub … --target-file
  ~/.wormhole/hub-target` with `KeepAlive=true` and `ThrottleInterval=15`, using **the same binary path as the
  daemon**. [LOCAL]
- Nothing in `src/` or `scripts/` restarts the hub (grep for `kickstart`/`wormhole-hub`). [CODE]
- Today the hub process started at 22:22:52, 7 s after the daemon's exit-75 relaunch. Its last exit status is
  `-15` (SIGTERM), and it maps the current inode, so someone or something restarted it by hand after the swap. The
  actor is [CNV].
- **Consequences** [INF]:
  - Every daemon swap on the mini stages a new hub binary. The hub runs it at its next crash or reboot, whether or
    not the operator intended a hub upgrade.
  - `wormhole update --revert` on the mini reverts the hub binary too.
  - The hub has no health check either.
  - The monthly cert job (`~/.wormhole/renew-cert.sh`) sends `HUP` to reload the cert, not a restart, so it is
    not a scheduled path to the staged binary. [LOCAL]
  - Schema: the store uses only `CREATE TABLE IF NOT EXISTS` and has no `ALTER` or migration code
    (`hub/store.rs:45-77`), so a hub rollback is safe today. That stops being true the first time a column is added.

### (e) Failure reporting

- Failures live only in the hub's in-memory `daemons` map (`hub/mod.rs:1337-1375`), as seen by `wormhole_who` and
  the page's Daemons table. Only `daemon.downgrade` emits an event; `failed:` and `refused:` do not.
- The updater writes nothing to the daemon log (no `eprintln!` in `updater.rs`). The build's stdout and stderr are
  captured by `Command::output()` and dropped (`update.rs:187`, `updater.rs:308-318`). `failed: build` has no
  diagnostics anywhere.
- **Sticky:** per the spec clarification of 2026-11-16 and `updater.rs:184-186`, `:198-203`, a `failed:` status
  (including `failed: fetch` from a Wi-Fi blip) is not retried until the hub names a different SHA or the daemon
  restarts. The ADR's "at most one per 5 minutes" is the rate limit between *different* targets.
- **A startup crash after the swap is invisible.** The new process exits before it connects, so the hub keeps the
  last status (`restarting`) or drops the peer. Whether the page marks a stale `ts` is [CNV].
- The local daemon log shows four startup errors from delegation-policy validation (`a scoped level needs paths`
  / `kinds`) between healthy starts. The log has no timestamps and lines are duplicated, so this does **not** show
  that an update caused them. It does show the mechanism is real: a stricter build can refuse an existing config
  and loop. [LOCAL] [INF]

### (f) Security and trust model

- **The trust base is "whoever can push to GitHub `main`, or write `hub-target`, can run code as each user within
  about 5 min".** ADR 0003 states this honestly ("Trust concentration"). [CODE]
- **What `--locked` buys:** it errors if `Cargo.lock` is missing or would change [DOC cargo-build]. It pins
  versions, so a compromised *new* crate version is not pulled in. It does **not** stop an attacker who controls
  `main` from editing `Cargo.lock` itself.
  - Registry checksums in `Cargo.lock` are verified on download: general knowledge, [CNV] from a fetched source.
  - `Cargo.lock` has 0 `git` sources. [LOCAL]
  - Build scripts and proc macros of every dependency run at build time as the user. Every update is therefore
    also code execution *during the build*, before the version check. [INF; standard Cargo behaviour, not fetched]
- **No signatures.** All of the last 50 commits are unsigned. The ADR lists signed tags or commits as "future
  hardening, not built". With signatures, a GitHub-account or token compromise alone would no longer be enough.
- **Rollback attacks are bounded** by `MIN_SAFE_COMMIT` plus the ratchet. That mirrors TUF's rollback protection,
  "Clients cannot be made to install software older than what they previously knew was available" [DOC TUF spec].
- **Not covered:** TUF's *indefinite freeze*, where a hub that stops announcing leaves daemons on old builds
  silently. There is no expiry on "current".
- **No staged rollout.** One file write moves every opted-in machine within about 5 min. That suits this team's
  size but turns a bad commit into a team-wide outage.
- **The hub-target file is mode 0600 under `~/.wormhole` (0700)** [LOCAL]: good.

---

## 3. Prior art (graded)

| System | Verify | Staging | Rollback / health | Grade |
|---|---|---|---|---|
| **TUF** | Roles root/targets/snapshot/timestamp, threshold signatures, metadata expiry. Defends against arbitrary installation, rollback, fast-forward, indefinite freeze, mix-and-match and key compromise below threshold. | n/a (framework) | Anti-rollback by version; expiry detects freeze | A [DOC theupdateframework.github.io/specification] |
| **Sparkle** (macOS) | EdDSA-signed archives (`SUPublicEDKey`), optional signed feed, code signing | Phased rollout in **7 hardcoded groups** spread over an interval; critical updates skip phasing | `minimumAutoupdateVersion`: versions below it get a prompt, not an auto-install | A [DOC sparkle-project.org/documentation, /publishing] |
| **Tailscale** | Uses the original install's package manager | Waits "several days" monitoring stability; "around a week" before machines update; updates scheduled "around each node's activity" | Console shows a per-device version with a red arrow for security updates; no health check or rollback described | B [PRAC tailscale.com/kb/1067/update] |
| **Chrome / Omaha 3.1** | [CNV] (not in the section read) | `cohort`, `targetversionprefix`, `rollback_allowed` | **Ping-backs** for every install or update attempt, with `eventresult` and `errorcode`/`errorcat` | A [DOC chromium protocol_3_1.md] |
| **rustup** | not described on the page read | none | `auto-self-update = enable \| disable \| check-only` | A for the setting only [DOC rust-lang.github.io/rustup/basics] |
| **cargo-binstall** | Opt-in minisign signatures, pubkey in `Cargo.toml` metadata; "if the section is missing … signatures won't be checked" | none | none | A [DOC cargo-bins/cargo-binstall SIGNING.md] |
| **systemd boot assessment** | n/a | n/a | A tries-left counter; marked good only after `boot-complete.target`; falls back to the previous entry when tries run out. This is the A/B pattern for "health check, then bless or revert". | A [DOC systemd.io/AUTOMATIC_BOOT_ASSESSMENT] |
| **Google SRE canarying** | n/a | "a partial and time-limited deployment of a change … and its evaluation"; the population must be "representative" | On divergence, "pause and roll back the deployment, or perhaps contact a human" | B [PRAC sre.google/workbook/canarying-releases] |
| **launchd / systemd restart** | n/a | n/a | launchd: `KeepAlive` dict with `SuccessfulExit`/`Crashed`, ThrottleInterval default 10 s. systemd: `Restart=always`, `RestartPreventExitStatus`, and start-limit (`StartLimitBurst`/`IntervalSec`) after which units "are not permitted to start any more" until reset. The default values are [CNV] from the page read. | A [DOC launchd.plist(5), systemd.service(5), systemd.unit(5)] |
| **git commit signing** | `git verify-commit` "Validates the GPG signature". SSH signing with `gpg.format=ssh` and `gpg.ssh.allowedSignersFile` is [CNV] from the fetched pages (general knowledge: Git ≥ 2.34). | | | A for GPG; CNV for SSH |

**What the field converges on, and wormhole lacks:**

1. Signed artifacts or metadata independent of the transport (TUF, Sparkle, binstall).
2. Staged or phased exposure (Sparkle, Tailscale, SRE canary).
3. Attempt and result reporting as events (Omaha ping-backs).
4. Health-gated commit with automatic fallback (boot assessment).

Wormhole already has anti-rollback (floors) and a version check, which many of these lack.

---

## 4. Recommendations (ranked: smallest change first)

| # | Change | Size | Closes |
|---|---|---|---|
| 1 | **Fix the revert hint label.** `main.rs:277` should print the label actually in use: the daemon records its label at start (e.g. `XPC_SERVICE_NAME` read *by the daemon* into `~/.wormhole/service-label`), or the hint prints both labels. `--revert` runs from a shell, so it cannot read the variable itself. Document in join.sh/README that the mini uses `dev.versus.*` and must not re-run join.sh as is. | ~5 lines | (c), (d) foot-gun |
| 2 | **Log updater outcomes locally.** `eprintln!` each status change, plus the last ~40 lines of build stderr on `failed: build`. | ~15 lines | (e) |
| 3 | **Emit `daemon.update_failed` / `daemon.installed` events** next to `daemon.downgrade` (`hub/mod.rs:1357`), so failures show on the activity page and in `wormhole_log` (the Omaha ping-back idea). | ~20 lines + test | (e) |
| 4 | **Retry `failed:` (never `refused:`) with backoff** (5 min → 1 h) instead of sticky. Transient fetch or build failures then self-heal. | ~15 lines + test | (e) |
| 5 | **Health check after the relaunch, with auto-revert** (the boot-assessment pattern). Before `exit(75)`, write `<bin>.pending` = {target, tries: 3}. On start, a binary that finds `.pending` decrements tries; once the hub `Welcome` arrives and the local socket and HTTP listeners are up, it deletes `.pending` (blessed). If tries reach 0, or startup fails before the bless, the next start runs `revert()` and sets the hold. Startup errors (`daemon/mod.rs:275`) must go through this path, not exit straight away. **Caveat:** a binary that cannot start cannot revert itself. The decrement has to run before any config parsing, or join.sh should run a tiny wrapper (`sh -c`) that checks tries and swaps `.prev` back. | ~60 lines + tests | headline 2 |
| 6 | **Split the hub binary path.** Install the hub as `~/.wormhole/bin/wormhole-hub`, copied only when the operator upgrades the hub, so daemon swaps and reverts on the mini never touch it. Optionally add a `wormhole hub-upgrade` script: copy, `launchctl kickstart -k`, check `/api/state`. | plist + script | (d) |
| 7 | **Protocol gate.** (i) The hub ignores unknown `Up` frames instead of `break` (`hub/mod.rs:465`), answering `Resp{ok:false}` when an `id` is parseable. (ii) The hub sends its commit in `Welcome`. (iii) The daemon refuses a target whose build needs a newer hub (a `min_hub` const), reporting `waiting: hub too old`. (iv) The socket gets a `hello {commit}` op; the daemon answers with its commit, and `wormhole_who` shows "MCP stale" when the MCP build ≠ the daemon build. | ~50 lines | (b) |
| 8 | **MCP pickup without a human, in two steps.** (i) Serve the tool list from the daemon: `mcp-channel` asks `tools` over the socket and sends `notifications/tools/list_changed` when the daemon's commit changes. Interactive Claude Code refetches on `list_changed` [DOC], so new tools appear without a restart. This helps only proxies built after the change (sessions running today still need one restart), and the server must declare `tools.listChanged` at initialize. (ii) For the proxy's own code: in-place `execv` of the new binary on the same stdin/stdout, passing `--resumed` so it skips the `initialize` handshake. The PID and pipes stay the same, so Claude Code never sees an exit (which would mark it failed [DOC]). [INF: execv-in-place keeping MCP state is untested.] Otherwise leave it to the session-restart skill of the companion brief: its relaunch re-spawns MCP, and the SessionStart heartbeat could report the MCP build. Do **not** make `mcp-channel` exit by itself. | (i) ~40 lines; (ii) experiment first | (a) |
| 9 | **Staged rollout.** Let `hub-target` hold `SHA [canary=machine,…]`: the hub announces to canaries first and to everyone after N minutes once the canaries report `current` (requires 3). The mini is the natural canary since its operator is there. | ~40 lines | (f) blast radius |
| 10 | **Signed commits.** Require `git verify-commit target` against a local `gpg.ssh.allowedSignersFile` before checkout (keys set at join time, never from the hub). This cuts "GitHub account compromise ⇒ code on every machine". Add a `rust-toolchain.toml` so builds are reproducible across machines. | ~20 lines + key ceremony | (f) |
| 11 | **The `disabled` machine.** Show `behind (disabled)` prominently in `wormhole_who` and the page, and send its owner a one-off `wormhole_send` asking to re-run `join.sh` (without `--no-auto-update`, if they accept the ADR trust model). It stays a person's choice. | social / ~5 lines | (c) |

Ordering rationale: 1–4 are cheap observability with no new risk. 5 removes the only unrecoverable failure mode.
6–7 stop hub and protocol drift from biting as the team changes code faster. 8 depends on the companion brief's
restart design. 9–10 are trust-model changes the owner should decide (10 needs every pusher to set up signing).

## 5. Open questions / not verified

- Which build the stale MCP pid 12080 runs (inferred 694012a from file size only).
- Who SIGTERM'd the hub at 22:22:52 (not the cert job: `renew-cert.sh` sends `HUP` to reload, not restart).
- Why shared-100-113-6-5 has auto-update disabled.
- Whether the hub page marks a daemon whose status is stale.
- The systemd start-limit default values; git SSH-signature verification details; Cargo checksum verification
  (all general knowledge, not fetched).
- Whether in-place `execv` of an MCP stdio server is safe with Claude Code.
