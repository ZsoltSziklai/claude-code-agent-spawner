# Changelog

**🇭🇺 [Magyar változat](#magyar-változat)**

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), the
version numbering follows [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.7.2] — 2026-12-23

### Fixed

- **An approval button lost to a Telegram timeout was never re-sent.** The summary
  attachment of `uh-fix-01` went out, the button message hit a curl timeout and was
  dropped silently: the request stayed `pending` with nothing to press, and the agent
  that asked for it waited an hour. Sending (`sendMessage`, `sendDocument`) now goes
  through `tg_call_retry` (3 attempts; retries transport errors, 429, 5xx and non-JSON
  replies, not 4xx). For longer outages the relay re-sends the button on every tick
  (20 s) while the request awaits approval and no message id was stored; the markup is
  kept next to the button text (`<id>.markup.json`). `getUpdates` is not retried.

## [1.7.1] — 2026-12-19

### Fixed

- **A continuation that contained a double quote was reported as `failed` and sent
  twice.** The delivery check (`fresh_transcript_has`) searched the transcript for the
  raw first and last 60 characters of the task, but the transcript is JSONL, so a `"`
  is stored as `\"` (likewise `\` and tab). The task arrived and the agent started on
  it, the check never matched, the bridge re-sent it (a duplicate queued behind the
  running turn) and set the request to `failed`. Seen live on 2026-12-19 (`uh-s-01`).
  The check now accepts both the raw and the JSON-escaped form; the escaping is done in
  zsh, not `jq -R`, so a pattern cut mid-character under the C locale still matches.

## [1.7.0] — 2026-11-10

### Added

- **Claude Fable 5.2 (`claude-fable-5-2`) and Claude Haiku 5.5 (`claude-haiku-5-5`)**
  are on the model whitelist, with or without the `[1m]` suffix. Both were probed
  with the CLI before being added. They need Claude Code **2.1.322 or later**:
  2.1.319 rejected `claude-fable-5-2` as `unrecognized_model` and still resolved
  `fable` to 5.1. On 2.1.322 the aliases resolve to the newest models — `opus` →
  Opus 5.5, `sonnet` → Sonnet 5.5, `fable` → Fable 5.2, `haiku` → Haiku 5.5 — so
  the defaults (all aliases) follow automatically.

### Changed

- **Haiku 5.5 may run in `auto` mode.** The "Haiku cannot run in auto" rule now
  covers Haiku 4.5 only, mirroring the CLI (`includes("haiku") && !== "claude-haiku-5-5"`).
  Measured with `--permission-mode auto` and the stream-json init event:
  `claude-haiku-5-5` and `haiku` start in `auto`, `claude-haiku-4-5` still falls back
  to `default` (the control). A `haiku` + `auto` request is no longer rejected.

### Notes

- In **plan** mode the CLI deliberately runs the bare `haiku` alias on Sonnet
  (`haiku[1m]` is not affected). Do not verify the alias with a plan-mode probe.

## [1.6.2] — 2026-10-16

### Fixed

- **Reports of a worktree child forked from a worktree parent were never published.**
  `fork-agent` has put every child worktree under the repository's *main* working
  tree since 2026-08-07 (`git_main_toplevel`), but `agent_runtime_cwd` still resolved it
  with `git rev-parse --show-toplevel`, which inside the parent's linked worktree
  returns the parent itself. The lookup found no `.claude/worktrees/<name>` there and
  silently fell back to the spec cwd — the parent's worktree. So
  `bridge_publish_results` searched the parent, the child's finished reports stayed
  in its own worktree, `answered` was never set, and the stall watcher sent a false
  "idle" alert. The same path feeds the stall check, the child watchdog, the close
  tree and transcript deletion, which now all see the child's real directory. The
  old nested layout (children created inside the parent's worktree) is still found
  as a fallback.

## [1.6.1] — 2026-10-06

### Documentation

- The Desktop skill (`agent-bridge`) now says what the executing agent needs for a
  snapshot authorisation (`--from-snapshot` in the hand-over list), that snapshots
  must be final **before** the request is filed (the hashes are taken on arrival),
  that a changed snapshot needs a new request, and that one authorisation covers one
  model (one request per model; the 1–20 limit is per request). Its description now
  names the experiment authorisation and snapshot forking, while keeping the
  when-to-use triggers.

## [1.6.0] — 2026-10-06

### Added

- **`--from-snapshot <sid>`: fork from a frozen parent instead of the live session.**
  An experiment comparing inheritance conditions needs every child to start from the
  same parent state; forking a live parent cannot give that, because each fork turn
  lands in the parent's conversation and later children inherit the earlier fork
  prompts. Under an experiment authorisation the parent can now be a session file
  (`~/.claude/projects/<cwd-slug>/<sid>.jsonl`), and every child forks from it with
  `--resume <sid> --fork-session`.
  - Only under an authorisation whose new `snapshots` list contains the sid; without
    `--grant` the switch is an error, and so is `--fresh` with it.
  - The bridge records each snapshot's **sha256** when the request arrives, the
    approval message shows it, and `fork-agent` recomputes it before every fork: a
    snapshot changed after approval is refused. The sid alone is only a file name.
  - The file is only read. It must be exactly one file, valid jsonl, with every
    `sessionId`/`session_id` rewritten to the sid.
  - The children's parent name is the authorisation's `snapshot_holder` (one of
    `parents`), not the caller's — the name reaches every child's orientation text,
    and the caller's name would bias the measurement. The caller must be a parent or
    the requester; `fork.log` records `snapshot=<sid> by=<caller>`.
  - Passes through `agent-exp-fork` unchanged. The default (fresh session), the live
    fork, the model whitelist and the depth limit are unchanged.

### Changed

- 468 assertions in the smoke test (was 431); every new guard is covered by a
  mutation that the suite catches.

## [1.5.3] — 2026-10-06

### Fixed

- **A false `PROMPT-LOST` for any working directory with an accent, an underscore or
  other punctuation.** Delivery is verified by finding the agent's transcript, and
  the transcript directory name was derived by replacing only `/` and `.` with `-`.
  Claude Code replaces **every** non-alphanumeric character
  (`e.replace(/[^a-zA-Z0-9]/g, "-")`, truncated with a hash above 200 characters), so
  for `~/ClaudeProjects/_KUTATÁS` we looked in `…-_KUTATÁS` while the real directory
  is `…--KUTAT-S`. The task had arrived, the log said it had not — and after a failed
  check the sender **sends the task a second time** (this time it did not get in, by
  luck). The derivation now mirrors the CLI exactly — per character, not per byte, even
  from a C-locale launchd job; two dashes for a character outside the BMP, as
  JavaScript does; the >200-character case found by its prefix — and the sender looks
  up the agent's own transcript by **session id**, independent of the directory name.
  Checked against every running agent: the old rule missed one, the new one finds all
  seven.

### Changed

- 431 assertions in the smoke test (was 422).

## [1.5.2] — 2026-10-04

### Fixed

- **Haiku silently fell out of `auto` mode — and an unattended Haiku agent would
  hang forever.** Claude Code does not support `auto` for Haiku: it switches to
  `manual` with the note "auto mode unavailable for this model" (measured on CLI
  2.1.289 with a throwaway session: Opus 5.5 → `auto mode on`, Haiku 4.5 →
  `manual mode on`; the CLI source gates it in `FK()`). `manual` asks before every
  tool use, and on a bridge-started or experiment fork nobody reads the question —
  so the agent stops at its first tool call. An experiment planned 290 Haiku forks;
  every one would have stalled. Reported by the experiment's executor.
  We do not switch modes silently ourselves — the CLI already does, and that is the
  problem. Instead the spawner, the bridge, `fork-agent` and the experiment
  authorisation **reject** Haiku with `auto`, and the message says what to choose:
  `dontAsk` for unattended work (it refuses what is not allowed instead of waiting),
  `manual` if someone answers. The rule lives in one place (`bin/_models.sh`,
  mirroring the CLI's `FK()`), the experiment request takes a `permission_mode` that
  every child runs in, and a fork under an authorisation must match it.
- **`agent-grant-export` counted other authorisations' forks.** It matched
  `grant=$id` as a *prefix*, so `opus5`'s export also counted `opus55`'s forks. The
  suggested `grep -E " grant=${id}( |$)"` would not have been enough either: an
  authorisation id may contain a dot, which a regex reads as *any character* — the
  `opus.5` pattern matched `opus55` and `opusX5` (measured, and caught by a mutation
  test). The export now compares the `grant=` field **exactly**, with no regex.

### Changed

- The Desktop skill, `bridge-README` and the `/new-agent` wizard describe the Haiku
  rule. **The Desktop skill changed — replace it again** (`agent-bridge.zip` is
  attached to this release).
- 422 assertions in the smoke test (was 400).

## [1.5.1] — 2026-10-03

### Fixed

- **The Desktop skill described the bridge wrongly in four places.** It still said
  that a fork *inherits the parent's conversation* and that `resume` defaults to
  `full` — but since 2026-08-31 the default is `none`: a fresh session that knows
  only its task (changed after a child continued its parent's role instead of doing
  its job). The Desktop acts on what the skill says, so it wrote short tasks that
  leaned on context the child never received. It also said a duplicate request id is
  *ignored*; since v1.0.1 it is `rejected`, and the user is told.

### Added

- **The skill now covers experiment authorisation** (v1.5.0): when to file one, the
  request format, why the numbers must be right before filing (the user approves the
  package as it is), and exactly what to hand the executing agent — including the
  full, spelled-out `agent-exp-fork` path the sandbox exclusion requires.
- **`agent-bridge.zip` is attached to the release**, ready to upload in Claude Desktop
  (Settings → Capabilities → Skills → Upload). Replace the old version when upgrading.

## [1.5.0] — 2026-10-03

### Added

- **Experiment authorisation — many forks under one approval.** A requester states
  the whole package in one bridge request (`action: "experiment"`): which parents
  (exact names), how many forks, for how many hours, how many in parallel, which
  model. The user approves or rejects it with **one** button; every parameter is on
  the button message. Afterwards `fork-agent --grant <id>` forks without a button
  press — but only within the approved frame, and **the system** enforces it:
  matching parent, model and `--no-ask`, remaining count, expiry, the parallel cap.
  It exists because the alternative was to leave `--requested-by` off for 290 forks —
  i.e. to bypass the gate — so the measurement would have run with nobody having
  approved anything. Telegram reports at 25/50/75/100 % and on expiry, each with a
  **Stop** button; a sanity ceiling in `bridge-allow.json` (`experiment.*`, default
  500 forks / 24 h / 10 parallel) keeps a mistyped request off the phone. Even with
  `gate: "audit"` an experiment request needs the button: in audit mode everything
  else runs at once, but one approval here multiplies into hundreds of forks.
- **`bin/agent-exp-fork`** — forks *only* under an authorisation and refuses a
  caller-supplied `--grant`/`--requested-by`. Without a valid approved id it does
  nothing, which makes it safe to take **this one command** out of the sandbox on a
  fixed installed path. Taking `fork-agent` out instead would let any agent fork
  unsandboxed and ungated by omitting a flag.
- **`bin/agent-grant-export`** — the authorisation's full record as JSON: who approved
  what and when, the limits, what was used, and every fork that started under it. For
  the replication package: "who authorised what for whom" answered by a data file.

### Fixed

- **`fork-agent --requested-by` had always failed.** It wrote its request to
  `$CLAUDE_AGENT_QUEUE/bridge/requests`, while the bridge reads from `$BRIDGE_DIR`
  (`$CLAUDE_AGENT_ROOT/bridge` by default) — and `~/.claude/agent-queue/bridge` does
  not exist. Every gated fork since v1.0.0 died with "no bridge queue"; `fork.log`
  holds not a single `GATED` line. The test had built **the same wrong layout**, so it
  confirmed the writer instead of checking that the reader finds the request. The
  writer now uses the reader's variable, and the test derives the path from the bridge
  library.
- **Three Telegram strings were still Hungarian-only** (`Elindítsam?`, the request
  caption, the audit "started" line). v1.1.0's check only looked at
  `tg_send_message`/`tg_edit_message`/`notify` calls and missed `tg_send_document` and
  assignments. They are in the catalogue now.
- `tg_edit_message` takes an optional `reply_markup`, so a rewritten message can carry
  a new button (the experiment's Stop) instead of always losing its buttons.
- **`kill-one` / `kill-tree` / `kill-all` left the child in the fork tree.** Only
  `close-tree` removed it, so after a quick kill a dead fork stayed recorded — and a
  later agent under the same name would inherit the old parent in the depth
  calculation. Found during the live test below.

### Verified live

With the user pressing the real Telegram buttons: two test parents through the gate,
one experiment request (2 forks, 1 hour, 1 parallel, haiku), approved. A fork under it
started without a button press (`used: 1`, `grant=` in the log, the child running the
approved model with `--disallowed-tools AskUserQuestion`); a second fork while the first
was running was refused with **75**; the 50 % report arrived with a Stop button; after
Stop, a new fork was refused even with the parallel slot free. The export shows the
approver's Telegram account and both timestamps.

The test also found three things the suite could not, all fixed in this release:

- pressing Approve **rewrote the message and erased the numbers** — afterwards the chat
  no longer showed what had been approved. The approved message now keeps every
  parameter, plus the expiry;
- the attachment's caption said **"Agent start request"** for an experiment, with no
  numbers. It now names the experiment and shows them;
- with 2 forks, one fork crossed two thresholds and **two reports arrived at once**, one
  of them reading "25 % — 1/2 forks". Now one report per round, with the actual ratio.
  And the two parents' approvals ("Approved, starting — name") did not say who had asked
  — the user could not place them. They now show `requested by`.

### Changed

- 400 assertions in the smoke test (was 329). The experiment tests use real throwaway
  tmux sessions for parents and children, and one test runs **six claims at once**
  against `parallel=2` to show the lock holds — exactly two succeed.

## [1.4.0] — 2026-10-03

### Fixed

- **`remain-on-exit` had never actually worked.** It is a *window* option, so
  `set-option -t "<session>" remain-on-exit on` answers `no such window` — and
  `2>/dev/null` swallowed that. The pane therefore never survived the command's
  exit, although v1.0.1's changelog claimed it did and a test "confirmed" it by
  matching the source line. The correct form is `set-option -w -t "=<name>:"`;
  measured, the pane now stays and shows `Pane is dead (status 42, …)`.
- **…and the order was a race.** `new-session` started the command and only then
  was the option set, so a child dying inside a second won: the session vanished
  with the screen. Exactly the fastest failures (bad flag, auth) were the ones we
  could not explain. Now three steps: empty session → window option →
  `respawn-pane -k`. The spawner got the same treatment; it had never set the
  option at all.
- **Eight tmux targets were still prefix-sensitive**, including
  `agent_tmux_session` — the *central* resolver. v1.2.0's sweep skipped them
  because it excluded whole lines containing a `print`, and on those lines the
  call and the message sit together. The audit now works per match, in its own
  script (`tests/audit-tmux-targets.sh`), and distinguishes session targets
  (`=name`) from pane targets (`=name:`).
- **A spec written while the spawner runs was dropped.** The plist had only
  `WatchPaths`, and launchd discards those events during a run — the same class as
  the relay's 2026-08-31 incident. The spawner now also has `StartInterval 20`
  plus a single-instance lock. Measured: two specs written in the same second both
  start.

### Added

- **Dated model identifiers**, by pattern: `<whitelisted id>-<YYYYMMDD>[-vN]`,
  with `[1m]` allowed. A measurement protocol cannot use an alias (it drifts) and
  often requires the exact dated id. The date part is deliberately **not**
  verified here — the whitelist exists to catch typos in the *family*, and the CLI
  is the authority on existence; an invented date passes here and fails at spawn,
  landing in `failed/`.
- `claude-sonnet-4-5` joins the list (measured), so its dated form works.

### Changed

- 329 assertions (was 314). Three tests that matched **source patterns** were
  replaced by functional ones, after a pattern test stayed green for a feature
  that never worked.

## [1.3.0] — 2026-10-03

### Added

- **The new models are accepted**: `claude-opus-5-5`, `claude-sonnet-5-5`,
  `claude-fable-5-1`. Each one was **probed against the CLI**
  (`claude --model <id> --print 'ok'`) rather than copied out of the binary's
  `strings` — that also lists ids the account cannot reach
  (`claude-fable-5-mythos-5` answered `unrecognized_model`).
- **The `[1m]` context suffix now works on every form, aliases included.** It used
  to be allowed only on the pinned Opus/Sonnet ids, so `--model 'opus[1m]'` or
  `claude-haiku-4-5[1m]` were rejected although the CLI accepts them — all 13
  combinations were measured.

### Changed

- **The model whitelist lives in one place.** It used to be three separate `case`
  blocks (spawner, bridge, `fork-agent`) with a comment saying they must move
  together. The comment did not prevent the drift: it happened three times, and
  on 2026-08-26 only the spawner got the Claude 5 family, so a bridge request or
  a `/fork` with the id actually in use was rejected. The list and the validator
  (`agent_model_valid`) now live in `bin/_models.sh`, and all three call it.
- Two test groups were rewritten. The old ones asserted that the **three** lists
  were identical — that is, they protected the three-copy structure that kept
  drifting. The new ones assert that no validator has a list of its own, that all
  three call the shared function, and that the function itself behaves correctly.
- 314 assertions in the smoke test (was 285).

### Verified live

A throwaway agent was spawned with `claude-opus-5-5[1m]` through the real queue;
it came up and reported *"Claude Opus 5.5 vagyok (1M kontextus,
claude-opus-5-5[1m])"*, with `Opus 5.5 (1M context)` in its status line. Then it
was killed and cleaned up.

## [1.2.1] — 2026-10-02

### Fixed

- **Delivery verification reported success when there was no evidence at all.**
  The check was `find … -newermt "@<epoch>" -print0 | xargs -0 grep -q …`, and it
  had two independent holes that lined up into a false green:

  - macOS's `/usr/bin/find` **cannot parse `@<epoch>`**
    (`find: Can't parse date/time: @1790930971`) and **exits 0** anyway, so not
    even a `|| return 1` would have caught it. On a developer's interactive shell
    `find` may be an alias for a replacement that does understand it — launchd
    jobs get `/usr/bin/find`.
  - BSD `xargs` **does not run the command at all** on empty input and **exits 0**,
    so the pipeline's status was success.

  Together: no fresh transcript → `find` silent → `xargs` exits 0 → "the task
  arrived". The less evidence there was, the more certain the success. This means
  the project's core guarantee — *`spawned` means the task provably arrived* — did
  not hold under launchd. The check is now a function of its own
  (`fresh_transcript_has`) with no `xargs` and no external date parsing (zsh glob
  + `stat -f %m`), and **an empty file list is false, not true**.

- **A failed `send-keys` went unnoticed.** Its exit status was discarded, so when
  tmux rejected the target the error only appeared on stderr while the function
  ran on to the verification above. After a failed send there is nothing to
  verify: the attempt now aborts and says so.

- **Pane targets need `=name:`, not `=name`.** v1.2.0 switched every tmux target
  to the exact-match `=` prefix, which is right for *session* targets
  (`has-session`, `kill-session`, `list-panes`) but **not for pane targets**:
  `capture-pane` and `send-keys` reject `=name` with `can't find pane`. This broke
  task delivery, modal auto-dismissal and fork diagnostics for one day — 22 call
  sites, now `=name:`.

  Measured consequence: request `hw-p1-01` was approved, the bridge wrote
  `spawned` within 6 seconds with the message `can't find pane: …`, and the agent
  sat idle. The task was re-delivered by hand and the round completed.

### Changed

- 285 assertions in the smoke test (was 266). The new ones are **functional**:
  the four tmux verbs are run against a real throwaway session, the empty-`xargs`
  trap is demonstrated before it is guarded, and `fresh_transcript_has` is
  exercised on the launchd-style minimal `PATH`. Two assertions that pinned the
  **old, broken** implementation (`xargs -0 grep -qlF`) were replaced — a test
  that asserts the presence of a bug protects the bug.

## [1.2.0] — 2026-10-01

### Fixed

- **A tmux session target matched by prefix, and the watchdog went blind.**
  `tmux has-session -t <name>` accepts a prefix, not just an exact name. With a
  running `mac-main-sziklaizsolthu-dsolar-web`, the check for
  `mac-main-sziklaizsolthu` therefore reported *healthy* — so the watchdog
  **never restored that agent from 2026-08-26 onwards**, and not one log line
  mentioned it. The user restarted it by hand several times and it simply stayed
  down.

  Worse, the same resolution wrote the registry: on the "healthy" branch the
  watchdog records `last_session_id` from the session it found, so **another
  agent's session id landed in this agent's `live/` entry**. A later restore
  would have continued a stranger's conversation — and once it did, two
  processes were writing one transcript. Every tmux session target now matches
  exactly (tmux's `=` prefix), guarded by a test that also demonstrates the
  prefix behaviour live.

### Added

- **`bin/agent-update-restart.sh`** — updates the CLI and restarts the agents
  running in tmux onto the new binary, each continuing **its own** conversation.
  It exists because the manual "exit and let it come back" round has three traps:

  - **the update has to come first.** Restart first and the freshly started
    instance installs the next version itself and asks for a restart again —
    measured: started 08:32:45 on 2.1.274, and by 08:33:01 2.1.286 was on disk.
  - **the argv's resume id is not the agent's own session.** In an inherited
    fork's argv the *parent's* session id sits there, so reusing the argv would
    hand the child the parent's conversation. The agent's own id is read from the
    running process, before it is killed.
  - **what cannot be restored must not be killed.** Forks have no `live/` entry
    (they are deliberately not resurrected), so the script restarts each agent
    itself and only kills one for which it has already built a complete restart
    command. An agent already on the current binary is skipped, so a second run
    is a no-op.

### Changed

- 266 assertions in the smoke test (was 251).

## [1.1.0] — 2026-09-13

### Added

- **The language of Telegram is now configurable.** The `lang` key of
  `bridge-allow.json` takes `"hu"` or `"en"`; the default stays `hu`, so an
  existing installation does not switch language silently on upgrade. It covers
  everything the user sees: button labels, the bubble replies to a button press,
  the approval and report messages, and the duration labels inside them.
- **Every document in the repository is bilingual** — English first, a
  `Magyar változat` section after it. Previously only `README.md` was.

### Changed

- **User-facing text lives in one catalogue.** Telegram strings used to sit at
  the call sites across three files; they now come from `BRIDGE_MSG` in
  `bin/_bridge-lib.sh` through `t <key>`. An unknown key renders **as the key**,
  not as an empty string — a missing translation is visible rather than silent.
- 251 assertions in the smoke test (was 243).

## [1.0.1] — 2026-09-13

### Fixed

- **The modal handler could kill its own agent.** The generic branch pressed
  Enter on any window labelled "Enter to confirm"; in Claude Code's trust dialog,
  however, the selected answer is **`No, exit`**, so Enter quit the freshly
  started fork. We no longer guess on an unknown dialog.
- **The agent answers the trust question by itself** — but only for a working
  directory **inside the allowed root**, and the decision rests on the path read
  out of the dialog, not on a variable passed in. The point of unattended mode is
  that after approval the agent gets the job done; the gate is the Telegram
  approval, not a second question about the same thing. For a path outside the
  root it still stops.
- **The error message lied.** When the session was gone, the readiness watcher
  wrote "did not come up in time" even though the process had died. The two are
  now separate branches, and the last frame of the screen shows the cause of death.
- **The cause of death used to be lost**: tmux destroyed the session when the
  command exited. The pane now survives it with `remain-on-exit`.
- **A duplicate request id is no longer swallowed silently.** A new request
  arriving on an already-used id was skipped without a word: no agent, no error,
  no message — the sender waited on a status that would never change. It now gets
  a `rejected` status and a Telegram message carrying the earlier state. An
  already-processed request is still skipped quietly (otherwise it would speak up
  every cycle); the age of the files tells the two apart.
- **A report is booked to its author.** Two agents can share a working directory
  (the project root is the common cwd of the root agent and every fork without a
  `cwd`), and the publisher picked up the other one's report during its own
  round. The filename carries the request id, so publishing was correct — but the
  close marker landed on the wrong agent, leaving **both unclosed**: the stall
  watcher could fire on them falsely. The author is now resolved from the request
  id, and the log says when a shared cwd made us find it elsewhere.
- **A failure gets the `failed` status**, not `spawned` — the Desktop reads
  `spawned` as success. The reason is the expressive error line, not the last
  fragment of the screen.

## [1.0.0] — 2026-09-04

The first public release. Starting, supervising and cleanly closing background
Claude Code agents on macOS, over launchd + tmux, with Telegram-based approval.

### Main capabilities

- **Starting agents from a queue** — a JSON spec written under `new/` starts a
  Remote Control session in about two seconds; it shows up immediately on the
  mobile Code tab.
- **Desktop bridge** — Claude Desktop asks for an agent start, continuation or
  close through an attached folder. Every request is gated on Telegram approval.
- **Time-boxed authorization** — an agent can be granted 1 hour / 8 hours / 1 day
  so continuations do not each need their own button; revocable at any time.
- **Tree-shaped agents** — children take the parent's name as a prefix, and
  closing cascades: from the deepest upwards, the work merging into the parent's
  branch.
- **Git worktree isolation** — an optional branch and working directory per agent.
- **Watchdog** — brings back dying agents, including the root session.

### Safety limits

- **Approval gate** — an agent-initiated start (`requested_by`) and a fork do not
  run without a Telegram button press.
- **Fork limits** — a self-replication guard, a depth limit and a rate limit
  against runaway forking; a truncated-name collision is an error, not a warning.
- **A fresh session is the default** — a child does not inherit the parent's
  conversation unless explicitly asked (`--summary` / `--inherit`).
- **Verified task delivery** — the `spawned` status means the task provably
  arrived: it is sent in chunks and confirmed back from the agent's transcript.
  If it does not land, the status is `failed`.
- **Elevated permission with a warning** — a `bypassPermissions` request gets its
  own block on the approval message.

### Response time

- A Telegram button press is processed **within seconds**: inside its 30-second
  cycle the poller listens for 25, so a long poll is practically always open.
  With the earlier, shorter wait about 15 seconds of dead time were left per
  cycle, during which the user rightly believed the button had not worked — and
  pressed again.
- A stale (no longer pending) button press does nothing, but **says so**, and
  removes the buttons so they cannot be pressed again.

### Testing

- 243 assertions in the smoke test (`tests/smoke.sh`), in CI on every push.
- A playable regression scenario (`tests/REGRESSION-RUN.md`) measuring the
  bridge, the approval, real work and the close live.

---

## Magyar változat

A formátum a [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) elveit
követi, a verziószámozás a [Semantic Versioning](https://semver.org/spec/v2.0.0.html)-t.

### [1.7.2] — 2026-12-23

#### Javítva

- **A Telegram-időtúllépésen elveszett jóváhagyó gombot senki nem küldte újra.** Az
  `uh-fix-01` csatolmánya kiment, a gombos üzenet curl-timeouton csendben elveszett: a
  kérés `pending` maradt, nem volt mit megnyomni, a kérő agent egy órát várt. A küldés
  (`sendMessage`, `sendDocument`) most a `tg_call_retry`-n megy (3 próba; szállítási hiba,
  429, 5xx és nem-JSON válasz esetén, 4xx-nél nem). Hosszabb kiesésnél a relay minden
  körben (20 mp) újraküldi a gombot, amíg a kérés jóváhagyásra vár és nincs eltett
  üzenet-azonosító; a gombsor a gomb szövege mellett van (`<id>.markup.json`). A
  `getUpdates`-et nem próbálja újra.

### [1.7.1] — 2026-12-19

#### Javítva

- **Az idézőjeles folytatás `failed` lett, és kétszer ment ki.** A kézbesítés-ellenőrzés
  (`fresh_transcript_has`) a feladat nyers első és utolsó 60 karakterét kereste az
  átiratban, ami viszont JSONL: a `"` ott `\"`-ként áll (ugyanígy a `\` és a tab). A
  feladat megérkezett, az agent dolgozott rajta, az ellenőrzés mégsem illeszkedett, a híd
  újraküldte (duplikátum a sorban) és `failed`-et írt. Élesben 2026-12-19-én (`uh-s-01`).
  Most a nyers és a JSON-escape-elt alakot is elfogadja; az escape zsh-ban készül, nem
  `jq -R`-rel, hogy C-locale-ben a karakter közepén elvágott minta is illeszkedjen.

### [1.7.0] — 2026-11-10

#### Hozzáadva

- **Claude Fable 5.2 (`claude-fable-5-2`) és Claude Haiku 5.5 (`claude-haiku-5-5`)**
  a modell-fehérlistán, `[1m]` utótaggal vagy anélkül. Mindkettőt a CLI-vel mértük,
  mielőtt felkerült. **Claude Code 2.1.322 vagy újabb kell hozzájuk**: a 2.1.319 a
  `claude-fable-5-2`-t `unrecognized_model`-lel elutasította, és a `fable` nála még
  a 5.1 volt. A 2.1.322-n az aliasok a legújabbra mutatnak — `opus` → Opus 5.5,
  `sonnet` → Sonnet 5.5, `fable` → Fable 5.2, `haiku` → Haiku 5.5 —, így az
  alapértékek (mind alias) maguktól követik.

#### Változott

- **A Haiku 5.5 futhat `auto` módban.** A „Haiku nem futhat auto-ban" szabály most
  csak a Haiku 4.5-re vonatkozik, a CLI-t tükrözve
  (`includes("haiku") && !== "claude-haiku-5-5"`). Mérve `--permission-mode auto`-val
  és a stream-json init eseménnyel: a `claude-haiku-5-5` és a `haiku` `auto`-ban
  indul, a `claude-haiku-4-5` továbbra is `default`-ra vált (ez volt a kontroll).
  A `haiku` + `auto` kérést már nem utasítjuk el.

#### Megjegyzés

- **Plan** módban a CLI a sima `haiku` aliast szándékosan Sonnettel futtatja (a
  `haiku[1m]`-re nem hat). Plan módú próbával ne ellenőrizd az aliast.

### [1.6.2] — 2026-10-16

#### Javítva

- **Worktree-s szülőből forkolt worktree-s gyerek jelentése sosem publikálódott.**
  A `fork-agent` a gyerek worktree-jét a repó *fő* munkakönyvtára alá teszi
  (`git_main_toplevel`), az `agent_runtime_cwd` viszont még a
  `git rev-parse --show-toplevel`-lel kereste, ami a szülő worktree-jében magát a
  szülőt adja. Ott nem volt `.claude/worktrees/<név>`, ezért a függvény csendben a
  spec cwd-jére — a szülő worktree-jére — esett vissza. A `bridge_publish_results`
  így a szülőnél keresett, a gyerek kész jelentései a saját worktree-jében ragadtak,
  az `answered` sosem állt be, és a beragadás-figyelő hamis „tétlenül áll"
  riasztást küldött. Ugyanez az út táplálja a beragadás-figyelőt, a gyerek-watchdogot,
  a fa-lezárást és az átirat-törlést — most mind a gyerek valódi könyvtárát látja.
  A régi, beágyazott elrendezést (a szülő worktree-jében létrehozott gyerek)
  tartalékként továbbra is megtalálja.

### [1.6.1] — 2026-10-06

#### Dokumentáció

- A Desktop-skill (`agent-bridge`) most kimondja, mi kell a végrehajtónak egy
  pillanatképes felhatalmazáshoz (`--from-snapshot` az átadandó listában), hogy a
  pillanatképeknek a kérvény **előtt** kell véglegesnek lenniük (a hash a beérkezéskor
  készül), hogy megváltozott pillanatképhez új kérvény kell, és hogy egy felhatalmazás
  egy modellre szól (modellenként egy kérvény; az 1–20-as korlát kérvényenként értendő).
  A leírása most megnevezi a kísérlet-felhatalmazást és a pillanatkép-forkot, a
  használati jelek megtartásával.

### [1.6.0] — 2026-10-06

#### Új

- **`--from-snapshot <sid>`: fork befagyasztott szülőből az élő session helyett.** Ha
  egy kísérlet öröklési feltételeket hasonlít össze, minden gyereknek ugyanabból a
  szülő-állapotból kell indulnia. Élő szülőből forkolva ez nem megy: minden fork-forduló
  bekerül a szülő beszélgetésébe, és a későbbi gyerekek a korábbi fork-promptokat is
  öröklik. Kísérleti felhatalmazás alatt a szülő most már lehet egy session-fájl
  (`~/.claude/projects/<cwd-slug>/<sid>.jsonl`), és minden gyerek ebből forkol
  (`--resume <sid> --fork-session`).
  - Csak olyan felhatalmazás alatt működik, amelynek új `snapshots` listájában szerepel
    a sid. `--grant` nélkül a kapcsoló hiba, és `--fresh`-sel együtt is.
  - A híd a kérvény beérkezésekor rögzíti minden pillanatkép **sha256**-ját, a jóváhagyó
    üzenet mutatja, a `fork-agent` pedig minden fork előtt újraszámolja: a jóváhagyás
    után megváltozott pillanatképből nem forkol. A sid önmagában csak fájlnév.
  - A fájlt csak olvassuk. Pontosan egy fájl legyen, érvényes jsonl, és minden
    `sessionId`/`session_id` mezője a sid-re legyen átírva.
  - A gyerekek szülő-neve a felhatalmazás `snapshot_holder`-e (a `parents` egyike), nem
    a hívóé: a név minden gyerek tájékoztató szövegébe bekerül, és a hívó neve
    torzítaná a mérést. A hívó csak szülő vagy a kérvényező lehet; a `fork.log`-ba
    `snapshot=<sid> by=<hívó>` kerül.
  - Az `agent-exp-fork` változatlanul továbbadja. Az alapértelmezés (friss session), az
    élő fork, a modell-fehérlista és a mélységkorlát nem változott.

#### Változott

- 468 állítás a füst-tesztben (eddig 431); minden új őrt lefed egy mutáció, amit a
  suite elkap.

### [1.5.3] — 2026-10-06

#### Javítva

- **Hamis `PROMPT-LOST` minden olyan munkakönyvtárnál, amiben ékezet, aláhúzás vagy
  más írásjel van.** A kézbesítést az agent átiratának megtalálásával igazoljuk, és az
  átirat-könyvtár nevét úgy képeztük, hogy csak a `/`-t és a `.`-t cseréltük `-`-re. A
  Claude Code viszont **minden** nem-alfanumerikus karaktert cserél
  (`e.replace(/[^a-zA-Z0-9]/g, "-")`, 200 karakter fölött hash-sel csonkolva), így a
  `~/ClaudeProjects/_KUTATÁS`-nál a `…-_KUTATÁS`-ban kerestük, a valódi könyvtár pedig
  `…--KUTAT-S`. A feladat megérkezett, a napló azt mondta, hogy nem — és sikertelen
  ellenőrzés után a küldő **másodszor is elküldi** a feladatot (ezúttal szerencsére nem
  jutott be). A névképzés most pontosan a CLI-t követi — karakterenként, nem
  bájtonként, C-locale-ű launchd-jobból is; a BMP-n kívüli karakter két kötőjel, ahogy
  a JavaScriptben; a 200 feletti eset az előtagjával megtalálva —, a küldő pedig az
  agent saját átiratát **munkamenet-azonosító** alapján keresi, a könyvtárnévtől
  függetlenül. Minden futó agenten ellenőrizve: a régi szabály egyet nem talált meg, az
  új mind a hetet.

#### Változott

- 431 állítás a füst-tesztben (eddig 422).

### [1.5.2] — 2026-10-04

#### Javítva

- **A Haiku csendben kiesett az `auto` módból — és egy felügyelet nélküli Haiku-agent
  örökre elakadt volna.** A Claude Code a Haikunál nem támogatja az `auto` módot:
  `manual`-ra vált, „auto mode unavailable for this model" megjegyzéssel (mérve a
  2.1.289-es CLI-n eldobható sessionnel: Opus 5.5 → `auto mode on`, Haiku 4.5 →
  `manual mode on`; a CLI forrásában az `FK()` függvény kapuzza). A `manual` minden
  eszközhasználat előtt kérdez, és egy hídon vagy kísérletben indított forknál ezt
  senki nem olvassa — vagyis az agent az első eszközhívásánál megáll. Egy kísérlet
  290 Haiku-forkot tervezett; mindegyik elakadt volna. A kísérlet végrehajtója jelezte.
  Mi magunk nem váltunk csendben módot — a CLI már megteszi, és pont az a baj. Ehelyett
  a spawner, a híd, a `fork-agent` és a kísérlet-felhatalmazás **elutasítja** a Haikut
  `auto` móddal, és az üzenet megmondja, mit válassz: felügyelet nélkül `dontAsk`
  (amit nem engedtél, azt elutasítja, ahelyett hogy várna), `manual`, ha valaki
  válaszol. A szabály egy helyen él (`bin/_models.sh`, a CLI `FK()`-ját tükrözve), a
  kísérlet-kérés `permission_mode`-ot is kap, amiben minden gyerek fut, és a
  felhatalmazás alatti forknak ezzel egyeznie kell.
- **Az `agent-grant-export` más felhatalmazások forkjait is beszámolta.** A
  `grant=$id`-t *prefixként* illesztette, így az `opus5` exportja az `opus55` forkjait
  is számolta. A javasolt `grep -E " grant=${id}( |$)"` sem lett volna elég: a
  felhatalmazás-azonosítóban lehet pont, amit a regex *bármilyen karakternek* olvas — az
  `opus.5` minta az `opus55`-re és az `opusX5`-re is illeszkedett (mérve, és egy
  mutációs teszt is megfogja). Az export mostantól a `grant=` mezőt **pontosan**
  hasonlítja, regex nélkül.

#### Változott

- A Desktop-skill, a `bridge-README` és a `/new-agent` varázsló leírja a Haiku-szabályt.
  **A Desktop-skill megváltozott — cseréld le újra** (az `agent-bridge.zip` a kiadáshoz
  csatolva).
- 422 állítás a füst-tesztben (eddig 400).

### [1.5.1] — 2026-10-03

#### Javítva

- **A Desktop-skill négy helyen rosszul írta le a hidat.** Még mindig azt állította,
  hogy a fork *örökli a szülő beszélgetését*, és hogy a `resume` alapértéke `full` —
  pedig 2026-08-31 óta `none`: friss session, ami csak a saját feladatát ismeri
  (miután egy gyerek a feladata helyett a szülője szerepét folytatta). A Desktop azt
  követi, amit a skill mond, ezért rövid, kontextusra támaszkodó feladatokat írt —
  olyan kontextusra, amit a gyerek sosem kapott meg. Azt is állította, hogy a
  duplikált kérés-azonosítót *figyelmen kívül hagyjuk*; a v1.0.1 óta `rejected`, és a
  felhasználó értesítést kap.

#### Hozzáadva

- **A skill mostantól leírja a kísérlet-felhatalmazást** (v1.5.0): mikor kell, a kérés
  formátuma, miért kell a számoknak a beadás előtt stimmelniük (a felhasználó a
  csomagot úgy hagyja jóvá, ahogy van), és pontosan mit kell átadni a végrehajtó
  agentnek — a homokozó-kivételhez szükséges, kiírt `agent-exp-fork` útvonallal együtt.
- **Az `agent-bridge.zip` a kiadáshoz csatolva**, feltöltésre készen a Claude
  Desktopba (Beállítások → Képességek → Skillek → Feltöltés). Frissítéskor a régit
  cseréld le.

### [1.5.0] — 2026-10-03

#### Hozzáadva

- **Kísérlet-felhatalmazás — sok fork egy jóváhagyással.** A kérvényező egyetlen
  híd-kérésben adja meg a teljes csomagot (`action: "experiment"`): mely szülőkből
  (pontos névvel), hány forkot, hány órán át, hányat párhuzamosan, milyen modellel. A
  felhasználó **egy** gombbal jóváhagyja vagy elutasítja; minden paraméter a gombos
  üzeneten van. Utána a `fork-agent --grant <id>` gombnyomás nélkül forkol — de csak a
  jóváhagyott kereten belül, és ezt **a rendszer** kényszeríti ki: egyező szülő,
  modell és `--no-ask`, maradék darabszám, lejárat, párhuzamos keret. Azért kell, mert
  a másik út a `--requested-by` elhagyása lett volna 290 forkra — vagyis a kapu
  megkerülése —, és a mérés úgy futott volna, hogy senki nem hagyott jóvá semmit.
  Telegram 25/50/75/100 %-nál és lejáratkor szól, mindegyiken **Leállítás** gombbal; a
  `bridge-allow.json` józansági plafonja (`experiment.*`, alapból 500 fork / 24 óra /
  10 párhuzamos) egy elgépelt kérést a telefontól is távol tart. A kísérlet-kérés
  `gate: "audit"` mellett is gombot kér: audit módban minden más azonnal fut, de egy
  itteni jóváhagyás akár több száz forkká sokszorozódik.
- **`bin/agent-exp-fork`** — *kizárólag* felhatalmazás alatt forkol, és elutasítja a
  hívó saját `--grant`/`--requested-by` kapcsolóját. Érvényes, jóváhagyott id nélkül
  nem tesz semmit, ezért biztonságos **ezt az egy parancsot** kivenni a homokozóból,
  állandó, telepített útvonalon. A `fork-agent`-et kivenni azt jelentené, hogy
  bármelyik agent homokozón kívül, kapu nélkül forkolhatna egy kapcsoló elhagyásával.
- **`bin/agent-grant-export`** — a felhatalmazás teljes rekordja JSON-ban: ki mit és
  mikor hagyott jóvá, a korlátok, mennyi fogyott el, és minden fork, ami alatta indult.
  A replikációs csomagnak: a „ki mit engedélyezett kinek" kérdésre adatfájl felel.

#### Javítva

- **A `fork-agent --requested-by` mindig elbukott.** A kérést a
  `$CLAUDE_AGENT_QUEUE/bridge/requests`-be írta, a híd viszont a `$BRIDGE_DIR`-ből olvas
  (alapból `$CLAUDE_AGENT_ROOT/bridge`) — és a `~/.claude/agent-queue/bridge` nem is
  létezik. v1.0.0 óta minden kapuzott fork „nincs híd-sor"-ral halt meg; a `fork.log`-ban
  egyetlen `GATED` sor sincs. A teszt **ugyanazt a rossz szerkezetet** építette fel,
  vagyis az írót igazolta, nem azt, hogy az olvasó megtalálja-e a kérést. Az író
  mostantól az olvasó változóját használja, a teszt pedig a híd-könyvtárból számolja az
  útvonalat.
- **Három Telegram-szöveg még csak magyarul volt** (`Elindítsam?`, a kérés felirata, az
  audit „elindult" sora). A v1.1.0-s ellenőrzés csak a
  `tg_send_message`/`tg_edit_message`/`notify` hívásokat nézte, a `tg_send_document`-et
  és az értékadásokat nem. Mostantól a katalógusban vannak.
- A `tg_edit_message` opcionális `reply_markup`-ot is átvesz, így egy átírt üzenet új
  gombot kaphat (a kísérlet Leállítás gombját), ahelyett hogy mindig elveszítené a
  gombjait.
- **A `kill-one` / `kill-tree` / `kill-all` bent hagyta a gyereket a fork-fában.** Csak
  a `close-tree` vette ki, így egy gyors kilövés után a halott fork rögzítve maradt —
  és egy későbbi, azonos nevű agent a régi szülőt örökölte volna a mélységszámításban.
  Az alábbi éles próba közben derült ki.

#### Élesben igazolva

A felhasználó valódi Telegram-gombnyomásaival: két teszt-szülő a kapun át, egy
kísérlet-kérés (2 fork, 1 óra, 1 párhuzamos, haiku), jóváhagyva. Alatta egy fork
gombnyomás nélkül indult (`used: 1`, `grant=` a naplóban, a gyerek a jóváhagyott
modellel és `--disallowed-tools AskUserQuestion`-nel fut); egy második fork az első
futása közben **75**-tel visszautasítva; az 50%-os jelentés Leállítás gombbal megjött;
leállítás után új fork akkor sem indult, amikor a párhuzamos hely felszabadult. Az
exportban ott a jóváhagyó Telegram-fiókja és mindkét időbélyeg.

A próba három olyan dolgot is talált, amit a teszt nem tudott — mind javítva ebben a
kiadásban:

- az Engedélyezem gomb **átírta az üzenetet, és eltüntette a számokat** — utána a
  chatben már nem látszott, mit hagytál jóvá. A jóváhagyott üzenet mostantól megtart
  minden paramétert, plusz a lejáratot;
- a csatolmány felirata kísérletnél is **„Agent-indítási kérés"** volt, számok nélkül.
  Mostantól a kísérletet nevezi meg, a számokkal;
- 2 forknál egyetlen fork két küszöböt lépett át, és **két jelentés jött egyszerre**,
  az egyik azt írta: „25% — 1/2 fork". Mostantól körönként egy jelentés, a tényleges
  aránnyal. És a két szülő jóváhagyása („Jóváhagyva, indul — név") nem mondta meg, ki
  kérte — a felhasználó nem tudta hova tenni. Mostantól kiírja: `kérte:`.

#### Változott

- 400 állítás a füst-tesztben (eddig 329). A kísérlet-tesztek valódi, eldobható
  tmux-sessionöket használnak a szülőkre és a gyerekekre, és egy teszt **hat
  foglalást indít egyszerre** `parallel=2` mellett, hogy megmutassa: a zár tart —
  pontosan kettő sikerül.

### [1.4.0] — 2026-10-03

#### Javítva

- **A `remain-on-exit` sosem működött.** *Ablak*-opció, tehát a
  `set-option -t "<session>" remain-on-exit on` válasza `no such window` — és ezt a
  `2>/dev/null` elnyelte. A pane tehát soha nem élte túl a parancs kilépését, pedig
  a v1.0.1 changelogja ezt állította, és egy teszt „igazolta" is, mert a forrásban
  megtalálta a sort. A helyes alak `set-option -w -t "=<név>:"`; mérve a pane
  megmarad, és kiírja: `Pane is dead (status 42, …)`.
- **…és a sorrend versenyhelyzet volt.** A `new-session` elindította a parancsot,
  és csak utána állt be az opció — egy másodpercen belül meghaló gyerek megnyerte,
  a session eltűnt a képernyővel. Pont a leggyorsabb bukásokról (rossz flag, auth)
  nem tudtuk megmondani, miért buktak. Mostantól három lépés: üres session →
  ablak-opció → `respawn-pane -k`. A spawner ugyanezt kapta; ott eddig egyáltalán
  nem volt beállítva.
- **Nyolc tmux-cél még prefix-érzékeny volt**, köztük az `agent_tmux_session` — a
  *központi* feloldó. A v1.2.0-as söprés azért hagyta ki, mert a `print`-et
  tartalmazó sorokat egészben kizárta, és ezeken a sorokon a hívás és a kiírás
  együtt áll. Az ellenőrzés mostantól **per-találat** működik, külön scriptben
  (`tests/audit-tmux-targets.sh`), és a session-célt (`=név`) a pane-céltól
  (`=név:`) is megkülönbözteti.
- **A spawner futása közben kiírt spec elveszett.** A plistjén csak `WatchPaths`
  volt, a launchd pedig a futás közben érkező ilyen eseményt eldobja — ugyanaz a
  hibaosztály, mint a relay 2026-08-31-i esete. A spawner mostantól
  `StartInterval 20`-at és egypéldányos zárat is kap. Mérve: két, ugyanabban a
  másodpercben kiírt spec mindkettő elindul.

#### Hozzáadva

- **Dátumozott modell-azonosítók**, mintával: `<fehérlistás id>-<YYYYMMDD>[-vN]`,
  `[1m]`-mel is. Egy mérési protokoll nem használhat aliast (az sodródik), és
  gyakran a napra pontos azonosítót írja elő. A dátum-részt szándékosan **nem**
  igazoljuk itt: a fehérlista dolga a *család* elírás-szűrése, a létezés kérdésében
  a CLI a hatóság — egy kitalált dátum átmegy, és a spawnnál bukik el, a
  `failed/`-be kerülve.
- `claude-sonnet-4-5` felvéve (mérve), hogy a dátumozott alakja működjön.

#### Változott

- 329 állítás (eddig 314). Három **forrásmintát** kereső teszt funkcionálisra
  cserélve — miután egy minta-teszt zöld volt egy olyan funkcióra, ami sosem
  működött.

### [1.3.0] — 2026-10-03

#### Hozzáadva

- **Az új modellek elfogadottak**: `claude-opus-5-5`, `claude-sonnet-5-5`,
  `claude-fable-5-1`. Mindegyiket **lemértük a CLI-vel**
  (`claude --model <id> --print 'ok'`), nem a bináris `strings`-jéből vettük — ott
  olyan azonosító is van, amihez a fiók nem fér hozzá (a
  `claude-fable-5-mythos-5` `unrecognized_model`-lel válaszolt).
- **A `[1m]` context-utótag mostantól minden megadáson működik, az aliasokon is.**
  Eddig csak a rögzített Opus/Sonnet azonosítókon volt engedve, tehát a
  `--model 'opus[1m]'` és a `claude-haiku-4-5[1m]` elutasításra került, pedig a
  CLI elfogadja — mind a 13 kombináció lemérve.

#### Változott

- **A modell-fehérlista egy helyen él.** Eddig három külön `case`-blokk volt
  (spawner, híd, `fork-agent`), egy kommenttel, hogy együtt kell mozogniuk. A
  komment nem akadályozta meg a szétcsúszást: háromszor megtörtént, és
  2026-08-26-án csak a spawner kapta meg a Claude 5 családot, ezért egy híd-kérés
  vagy `/fork` a tényleg használt azonosítóval elutasításra került. A lista és a
  validátor (`agent_model_valid`) mostantól a `bin/_models.sh`-ban van, és
  mindhárom azt hívja.
- Két teszt-csoport átíródott. A régiek azt állították, hogy a **három** lista
  azonos — vagyis azt a háromszoros szerkezetet védték, ami folyton szétcsúszott.
  Az újak azt mérik, hogy egyik validátornak sincs saját listája, hogy mindhárom a
  közös függvényt hívja, és hogy a függvény viselkedése helyes.
- 314 állítás a füst-tesztben (eddig 285).

#### Élesben igazolva

Egy eldobható agentet indítottunk `claude-opus-5-5[1m]`-mel a valódi sorból; felállt,
és azt jelentette magáról: *„Claude Opus 5.5 vagyok (1M kontextus,
claude-opus-5-5[1m])"*, a státuszsorában `Opus 5.5 (1M context)`. Utána kilőve és
eltakarítva.

### [1.2.1] — 2026-10-02

#### Javítva

- **A kézbesítés-ellenőrzés sikert jelentett, amikor semmi bizonyíték nem volt.**
  A próba `find … -newermt "@<epoch>" -print0 | xargs -0 grep -q …` volt, és két
  független lyuk állt össze benne hamis zölddé:

  - a macOS `/usr/bin/find` **nem érti az `@<epoch>` alakot**
    (`find: Can't parse date/time: @1790930971`), és **mégis 0-val lép ki** — tehát
    még egy `|| return 1` sem fogta volna meg. A fejlesztő interaktív shelljében a
    `find` lehet egy alias egy olyan programra, ami érti; a launchd-jobok a
    `/usr/bin/find`-ot kapják.
  - a BSD `xargs` üres bemenetre **el sem indítja** a parancsot, és **0-val lép
    ki**, tehát a pipeline kilépési értéke siker.

  A kettő együtt: nincs friss átirat → a `find` néma → az `xargs` 0-val kilép →
  „a feladat megérkezett". Minél kevesebb a bizonyíték, annál biztosabb a siker.
  Ez azt jelenti, hogy a projekt alapgaranciája — *a `spawned` azt jelenti, hogy a
  feladat bizonyítottan megérkezett* — a launchd alatt nem teljesült. A próba
  mostantól önálló függvény (`fresh_transcript_has`), `xargs` és külső
  dátum-értelmezés nélkül (zsh-glob + `stat -f %m`), és **az üres fájllista hamis,
  nem igaz**.

- **Az elbukott `send-keys` észrevétlen maradt.** A kilépési értékét eldobtuk, így
  amikor a tmux elutasította a célt, a hiba csak stderr-en látszott, a függvény
  pedig továbbfutott a fenti ellenőrzésig. Elbukott küldés után nincs mit
  ellenőrizni: a próbálkozás mostantól megáll, és meg is mondja, miért.

- **A pane-célokhoz `=név:` kell, nem `=név`.** Az 1.2.0 minden tmux-célt a pontos
  illesztésű `=` előtagra váltott, ami a **session**-céloknál helyes
  (`has-session`, `kill-session`, `list-panes`), a **pane**-céloknál viszont nem: a
  `capture-pane` és a `send-keys` `can't find pane`-nel elutasítja a `=név` alakot.
  Ez egy napra eltörte a feladat-kézbesítést, a modál-megválaszolást és a
  fork-diagnosztikát — 22 hívási hely, mostantól `=név:`.

  A mért következmény: a `hw-p1-01` kérést jóváhagyták, a híd 6 másodperc alatt
  `spawned`-et írt `can't find pane: …` üzenettel, az agent pedig tétlenül állt. A
  feladatot kézzel újraküldtük, és a kör lezárult.

#### Változott

- 285 állítás a füst-tesztben (eddig 266). Az újak **funkcionálisak**: a négy
  tmux-ige valódi, eldobható sessionön fut le, az üres-`xargs` csapdát megmutatjuk,
  mielőtt védünk ellene, és a `fresh_transcript_has` a launchd-szerű minimál
  `PATH`-on is mérve van. Két állítás a **régi, hibás** implementációt rögzítette
  (`xargs -0 grep -qlF`) — azokat lecseréltük: egy teszt, amelyik egy hiba
  jelenlétét állítja, magát a hibát védi.

### [1.2.0] — 2026-10-01

#### Javítva

- **A tmux session-cél prefixre illeszkedett, és a watchdog megvakult tőle.**
  A `tmux has-session -t <név>` nem csak pontos névre, **prefixre is**
  illeszkedik. A futó `mac-main-sziklaizsolthu-dsolar-web` miatt a
  `mac-main-sziklaizsolthu` vizsgálata *épnek* jelezte — a watchdog ezért
  **2026-08-26 óta egyszer sem állította vissza**, és egyetlen naplósor sem szólt
  róla. A felhasználó többször újraindította kézzel, és egyszerűen nem jött
  vissza.

  Rosszabb: ugyanez a feloldás írta a nyilvántartást is. Az „ép" ágon a watchdog
  a megtalált sessionből rögzíti a `last_session_id`-t, tehát **egy másik agent
  session-id-je került ennek az agentnek a `live/` bejegyzésébe**. Egy későbbi
  visszaállítás idegen beszélgetést folytatott volna — és amikor megtörtént, két
  folyamat írta ugyanazt az átiratot. Mostantól minden tmux session-cél pontosan
  illeszt (a tmux `=` előtagja), és ezt teszt őrzi, amelyik élesben meg is
  mutatja a prefix-viselkedést.

#### Hozzáadva

- **`bin/agent-update-restart.sh`** — frissíti a CLI-t, majd a tmuxban futó
  agenteket újraindítja az új binárisra, mindegyiket a **saját** beszélgetésével.
  Azért kell, mert a kézi „kilépek és majd visszajön" kör három csapdát rejt:

  - **a frissítésnek előbb kell futnia.** Ha előbb indítunk újra, az újonnan
    indult példány maga telepíti a következő verziót, és megint újraindítást kér
    — mérve: 08:32:45-kor indult 2.1.274-tel, és 08:33:01-kor már a 2.1.286 volt
    a lemezen.
  - **az argv resume-ja nem az agent saját sessionje.** Egy örökölt fork
    argv-jében a *szülő* session-idje áll, tehát az argv újrahasznosítása a szülő
    beszélgetésébe tenné a gyereket. A saját id-t a futó folyamatból olvassuk ki,
    a killelés előtt.
  - **amit nem lehet visszaállítani, azt nem szabad megölni.** A forkoknak nincs
    `live/` bejegyzése (szándékosan nem élesztjük újra őket), ezért a script maga
    indítja újra mindegyiket, és csak azt öli meg, amire már összeállított egy
    teljes újraindítási parancsot. A friss binárison futó agentet kihagyja, tehát
    a második futás nem tesz semmit.

#### Változott

- 266 állítás a füst-tesztben (eddig 251).

### [1.1.0] — 2026-09-13

#### Hozzáadva

- **A Telegram nyelve beállítható.** A `bridge-allow.json` `lang` kulcsa `"hu"`
  vagy `"en"`; az alapértelmezés marad a `hu`, tehát egy meglévő telepítés nem
  vált nyelvet magától a frissítéstől. Mindenre kiterjed, amit a felhasználó lát:
  a gombfeliratokra, a gombnyomásra jövő buborék-válaszokra, a jóváhagyó és
  jelentő üzenetekre, és a bennük szereplő időtartam-címkékre.
- **A repó minden dokumentuma kétnyelvű** — elöl az angol, alatta a
  `Magyar változat` szakasz. Eddig csak a `README.md` volt az.

#### Változott

- **A felhasználónak szóló szöveg egy katalógusban él.** A Telegram-szövegek
  eddig három fájlban, a hívás helyén álltak; mostantól a `bin/_bridge-lib.sh`
  `BRIDGE_MSG` táblájából jönnek a `t <kulcs>` hívással. Ismeretlen kulcsnál
  **maga a kulcs** jelenik meg, nem üres sztring — egy hiányzó fordítás így
  látható, nem néma.
- 251 állítás a füst-tesztben (eddig 243).

### [1.0.1] — 2026-09-13

#### Javítva

- **A modál-kezelő megölhette a saját agentjét.** A generikus ág bármilyen
  „Enter to confirm" feliratú ablakra Entert nyomott; a Claude Code bizalmi
  párbeszédében viszont a kijelölt válasz a **`No, exit`**, tehát az Enter
  kiléptette a frissen indult forkot. Ismeretlen párbeszédre már nem tippelünk.
- **A bizalmi kérdést az agent magától megválaszolja** — de csak az
  **engedélyezett gyökéren belüli** munkakönyvtárra, és a döntés a párbeszédből
  kiolvasott útvonalon múlik, nem egy átadott változón. A felügyelet nélküli
  üzemmód lényege, hogy a jóváhagyás után az agent végigcsinálja a munkát; a
  kapu a Telegram-jóváhagyás, nem egy második kérdés ugyanarra. Gyökéren kívüli
  útvonalra viszont megáll.
- **A hibaüzenet hazudott.** Ha a session megszűnt, a készenlét-figyelő
  „nem állt fel időben"-t írt, holott a folyamat meghalt. A kettő most külön
  ág, és a halál okát a képernyő utolsó képe mutatja.
- **A halál oka eddig elveszett**: a tmux a parancs kilépésekor megszüntette a
  sessiont. A pane mostantól `remain-on-exit`-tel túléli.
- **A duplikált kérés-azonosító már nem nyelődik el némán.** Egy már használt
  id-re érkező új kérést a híd szó nélkül átugrott: se agent, se hiba, se
  üzenet — a küldő egy sosem változó státuszra várt. Mostantól `rejected`
  státuszt és Telegram-üzenetet kap, benne a korábbi állapottal. A már
  feldolgozott kérést továbbra is csendben átugorja (különben minden körben
  üzenne); a kettőt a fájlok kora különbözteti meg.
- **A jelentés a szerzőjéhez kerül könyvelésre.** Két agent osztozhat egy
  munkakönyvtáron (a projektgyökér a gyökér-agent és minden `cwd` nélküli fork
  közös cwd-je), és a publikáló az egyik körében szedte fel a másik jelentését.
  A fájlnév hordozza a kérés-azonosítót, ezért a publikálás helyes volt — de a
  lezárás-jelölés a rossz agentre került, és így **mindkettő lezáratlan maradt**:
  a beragadás-figyelő hamisan tüzelhetett rájuk. A szerzőt mostantól a
  kérés-azonosítóból oldjuk fel, és a napló megmondja, ha közös cwd miatt máshol
  találtuk meg.
- **A bukás `failed` státuszt kap**, nem `spawned`-et — a Desktop a `spawned`-et
  sikernek olvassa. Az indok a beszédes hibasor, nem az utolsó képernyő-töredék.

### [1.0.0] — 2026-09-04

Az első nyilvános kiadás. Háttérben futó Claude Code agentek indítása,
felügyelete és rendezett lezárása macOS-en, launchd + tmux felett, Telegram-alapú
jóváhagyással.

#### Fő képességek

- **Agent-indítás sorból** — a `new/` alá írt JSON specből ~2 másodperc alatt
  indul Remote Control session; a mobil Code tabon azonnal látszik.
- **Desktop-híd** — a Claude Desktop egy csatolt mappán át kér agent-indítást,
  folytatást vagy lezárást. Minden kérés Telegram-jóváhagyáshoz kötött.
- **Időkorlátos felhatalmazás** — egy agentre 1 óra / 8 óra / 1 nap adható, hogy
  a folytatások ne kérjenek külön gombot; bármikor visszavonható.
- **Fa-szerkezetű agentek** — a gyerekek a szülő nevének prefixét kapják, a
  lezárás kaszkádol: a legmélyebbtől felfelé, a munka a szülő ágába olvad.
- **Git-worktree izoláció** — opcionális saját ág és munkakönyvtár agentenként.
- **Watchdog** — az elhaló agenteket visszahozza, a gyökér sessiont is.

#### Biztonsági korlátok

- **Jóváhagyási kapu** — agent-kezdeményezte indítás (`requested_by`) és fork
  Telegram-gombnyomás nélkül nem indul.
- **Fork-korlátok** — önmásolás-őr, mélységkorlát és sebességkorlát a
  fork-elszabadulás ellen; a csonkolt név ütközése hiba, nem figyelmeztetés.
- **Friss session az alapértelmezés** — a gyerek nem örökli a szülő
  beszélgetését, hacsak kifejezetten nem kérik (`--summary` / `--inherit`).
- **Ellenőrzött feladat-kézbesítés** — a `spawned` státusz azt jelenti, hogy a
  feladat bizonyítottan megérkezett: darabolva megy ki, és az agent átiratából
  igazoljuk vissza. Ha nem ér célba, a státusz `failed`.
- **Emelt jogosultság figyelmeztetéssel** — a `bypassPermissions` kérés a
  jóváhagyó üzeneten külön blokkot kap.

#### Válaszidő

- A Telegram-gombnyomás **másodperceken belül** feldolgozódik: a poller a 30
  másodperces cikluson belül 25 másodpercig figyel, így gyakorlatilag
  folyamatosan nyitva van egy hosszú lekérdezés. Korábbi, rövidebb várakozásnál
  körönként ~15 másodperc holtidő maradt, ami alatt a felhasználó joggal hitte,
  hogy a gomb nem hatott — és újra nyomott.
- Az elavult (már nem függőben lévő) gombnyomás nem csinál semmit, de **szól
  róla**, és leveszi a gombokat, hogy ne lehessen újra rájuk nyomni.

#### Tesztelés

- 243 állítás a füst-tesztben (`tests/smoke.sh`), CI-ben minden pusholásnál.
- Végigjátszható regressziós forgatókönyv (`tests/REGRESSION-RUN.md`), amely a
  hidat, a jóváhagyást, a valódi munkát és a lezárást élesben méri.

[1.0.0]: https://github.com/ZsoltSziklai/claude-code-agent-spawner/releases/tag/v1.0.0
[1.0.1]: https://github.com/ZsoltSziklai/claude-code-agent-spawner/releases/tag/v1.0.1
[1.1.0]: https://github.com/ZsoltSziklai/claude-code-agent-spawner/releases/tag/v1.1.0
[1.2.0]: https://github.com/ZsoltSziklai/claude-code-agent-spawner/releases/tag/v1.2.0
[1.2.1]: https://github.com/ZsoltSziklai/claude-code-agent-spawner/releases/tag/v1.2.1
[1.3.0]: https://github.com/ZsoltSziklai/claude-code-agent-spawner/releases/tag/v1.3.0
[1.4.0]: https://github.com/ZsoltSziklai/claude-code-agent-spawner/releases/tag/v1.4.0
[1.5.0]: https://github.com/ZsoltSziklai/claude-code-agent-spawner/releases/tag/v1.5.0
[1.5.1]: https://github.com/ZsoltSziklai/claude-code-agent-spawner/releases/tag/v1.5.1
[1.5.2]: https://github.com/ZsoltSziklai/claude-code-agent-spawner/releases/tag/v1.5.2
[1.5.3]: https://github.com/ZsoltSziklai/claude-code-agent-spawner/releases/tag/v1.5.3
[1.6.0]: https://github.com/ZsoltSziklai/claude-code-agent-spawner/releases/tag/v1.6.0
[1.7.0]: https://github.com/ZsoltSziklai/claude-code-agent-spawner/releases/tag/v1.7.0
[1.6.2]: https://github.com/ZsoltSziklai/claude-code-agent-spawner/releases/tag/v1.6.2
[1.6.1]: https://github.com/ZsoltSziklai/claude-code-agent-spawner/releases/tag/v1.6.1
