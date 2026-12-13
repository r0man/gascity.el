# Session/agent porcelain — live QA pass (WI-9)

Date: 2026-12-13
Item: `ga-8rirx` (WI-9, REQ-013/REQ-014/REQ-015)
Worktree: `/home/roman/workspace/gascity.el/worktrees/ga-8rirx`
Integration base: `934dafe` — WI-9 QA base with WI-1 (`16b1bec`), WI-2
(`662c07b`), WI-3 (`6af4d7d`), WI-4 (`4b4c25e`), WI-5 (`e78d54d`), WI-6
(`bd0981a`), WI-7 (`e86b95a`) and WI-8 (`0a46b7e`) merged.
Emacs 31.1, `gc` from the Guix home profile, tmux 3.8, vterm and ghostel
available. Local city `/home/roman/emacs-city`; remote city
`bright-lights` at `/home/roman/bright-lights`, reached as
`/ssh:localhost:~/bright-lights`.

## Result

**Pass — REQ-003/AC-4 is met after the review-fix pass.** Every QA step
passed, both locally and over TRAMP, and the quality gates are green.
The config-suspend verb changes durable config, echoes correctly, and
the Agents view row now labels the agent `suspended` even though
`gc status` does not observe it: `gascity-agents--rows` joins `gc agent
list`'s `suspended` flag (normalizing a numbered pool instance to its
configured template) into the shared `gascity-status--agent-state`
classifier, so config suspension and runtime suspend/wake remain
distinct verdicts. Detail under step 3 below.

## Quality gates (worktree root)

| Gate | Command | Result |
| --- | --- | --- |
| Compile + ERT | `env -u BEADS_DIR scripts/gate.sh` | PASS — clean byte-compile, `Ran 1216 tests, 1216 results as expected, 0 unexpected` (44.4 s; the fix pass adds the config-suspend row regression) |
| Doc regen | `make regen-doc-tables` | PASS — regenerated tables byte-identical to the committed includes (after removing stale `.elc`, per `AGENTS.md`) |
| Doc drift | `make check-doc-drift` | PASS — exit 0 |
| Manual | `make -C doc` | PASS — exit 0, `doc/gascity.info{,-1,-2}` rebuilt |
| Lint | `env -u BEADS_DIR scripts/lint.sh` | PASS — exit 0; `package-lint is not installed; skipping package metadata checks` (CI installs it) |

Note: `scripts/gate.sh` honours `BEADS_DIR`, which the gc runtime sets to
the bead store (`/home/roman/workspace/gascity.el/.beads`), so the gate
was run with `env -u BEADS_DIR`; otherwise `configure` fails looking for
`beads.el` inside the store. This is a pre-existing gate quirk, not a
regression from this feature.

## Live pass — local (`/home/roman/emacs-city`)

A fresh Emacs 31.1 in tmux (`gce-wi9`), `-Q` plus `lisp/` of the QA
worktree, `server-start`, `default-directory` = the city root. All calls
were bounded; helpers followed `scripts/e2e-harness.sh`.

1. **`session new` (no attach) — PASS.** `gascity-session-new "pi"
   "wi9-local" …` returned in 0.029 s (command loop responsive). The
   async echo was `New session ec-wisp-eeclnq (a A to attach, a l for
   logs)` for the second probe; the first created `ec-wisp-oqrf98`. Both
   sessions became `active`. No bead titled or described with the alias
   was created (checked the whole store). A duplicate alias produced the
   non-modal failure echo `gc session new … failed: session alias already
   exists …` and logged the full stderr to `*gascity-log: emacs-city*`.
2. **Attach + detach — PASS.** `gascity-session-attach
   "ec-wisp-oqrf98"` opened `*gc-agent-ec-wisp-oqrf98@/home/roman/emacs-city/*`
   in `ghostel-mode`, `default-directory` pinned to
   `/home/roman/emacs-city/`, buffer-local eldoc scope installed, and
   `beads-issue-id-prefixes` populated with `("ec" "be" "ga")`. Detaching
   with `tmux detach-client` left the session `asleep`, client process
   gone.
3. **Config suspend/resume — PASS (AC-4, fixed in the review-fix pass).**
   From the Agents view, `gascity-agent-config-suspend-at-point` on a row
   with `gascity-action--confirm` accepted:
   - `gc agent list --json` flipped `suspended` `false → true` for
     `mayor`, then back after the M-x `gascity-agent-config-resume`.
     Echoes were `Config-suspended mayor` / `Config-resumed mayor`.
   - The running `mayor` session stayed `active`/`attached`, and was
     never described as suspended (`gc session list --json` state): the
     config verdict and the runtime session state remain distinct.
   - The **Agents row label changed to `suspended`** while the CLI
     reported `suspended: true`, and returned to `active` after resume.
     `gc status` still does not list `mayor`; the row state now joins
     `gc agent list`'s flag with the model's configured-name/pool
     normalization instead of reading only the status row.
   - Pack-defined agents (`core.control-dispatcher`,
     `gascity.el/core.control-dispatcher`) still refuse `gc agent
     suspend` with `agent … is defined by a pack`; that is gc behavior
     and independent of the row-state fix.
4. **Attach resumes a dormant session — PASS.** `gc session suspend
   ec-wisp-hvfc0d`, then killed its tmux session; `a A` recreated
   `s-bl-wisp-hvfc0d` and started pi in `/home/roman/emacs-city`, not a
   local shell. gc logged `resume requested but no session key; starting
   fresh session` (the pi provider had no key for this session); the
   attach buffer was city-pinned and displayed the attach/resume notice.
5. **Logs view — PASS.** `gascity-session-logs` on a session with a
   `session_key` rendered the snapshot (`*gascity-log: TARGET@city*`).
   `f` started the follower (`gc --city … session logs TARGET -f`, process
   live). A nudge plus `gc session wake` produced a new transcript entry;
   the follower appended it (`WI-9 log follow QA` present, buffer grew
   from 7 448 to 15 748 chars). `q` killed the buffer and the follower;
   `pgrep` found no remaining `session logs … -f` process. A session
   without a `session_key` shows the failure path instead: the first
   stderr line (`… has no session_key and workdir fallback is
   ambiguous …`) is rendered with `g retry`.
6. **Submit intents — PASS.** The command line is
   `session submit TARGET MESSAGE --intent {default|follow_up|interrupt_now}`
   for all three, while `session nudge` stays `session nudge TARGET
   MESSAGE` (no `--intent`). Live deliveries to the disposable session
   were accepted and the success echo `Submitted to ec-wisp-hvfc0d`
   appeared; earlier attempts against a session with no runtime returned
   the gc stderr line about the missing session key, again non-modally.
7. **`agent add` — PASS.** `gascity-agent-add "wi9qaagent"
   "agents/wi9-qa-prompt.md" t` created
   `agents/wi9qaagent/{prompt.template.md,agent.toml}` with
   `suspended = true`, echoed `Added agent wi9qaagent, suspended`, and
   the refreshed `gc agent list` showed `suspended: true`. Invalid
   input fails locally before gc: a name with `/` signals `Agent name
   must be a path-free word`; a template outside the city root signals
   `Prompt template … is outside the city`.

## Live pass — remote (`/ssh:localhost:~/bright-lights`)

Same fresh Emacs, `default-directory` switched to the TRAMP city.

1. **`session new` — PASS.** Returned in 0.002 s; echo `New session
   bl-wisp-tljwgy (a A to attach, a l for logs)`. The session became
   `start-pending → creating → asleep` (no key yet); no bead with the
   alias was created.
2. **Attach + detach — PASS.** `gascity-session-attach
   bl-wisp-tljwgy` built `*gc-agent-bl-wisp-tljwgy@/ssh:localhost:/home/roman/bright-lights/*`,
   pinned `default-directory` to the remote city, installed eldoc with
   prefixes `("bl" "hw")`, and recreated tmux
   `s-bl-wisp-tljwgy` on the `bright-lights` socket, running pi in
   `~/bright-lights/.gc/worktrees/wi9-remote` — not a local shell.
3. **Config suspend/resume — PASS (same fix, verified over TRAMP).**
   M-x `gascity-agent-config-suspend "mayor"` flipped
   `gc --city … agent list` `suspended` to `true` and the Agents row
   labelled `mayor` `suspended` while its session was still observed
   (not described as suspended by `gc session list`).
   `gascity-agent-config-resume` restored `suspended: false`, the row
   returned to `active`, and the mayor session restarted (`creating`,
   then `active`); it is back.
4. **Resume-aware attach — PASS.** The dormant remote session attached
   through the local `ssh -t` transport and was running again in tmux.
5. **Logs view — PASS.** The snapshot rendered through the ssh pipe;
   `f` started the local `ssh … gc --city … session logs … -f` follower;
   a queued nudge (pi has no live delivery) produced a new entry and the
   follower appended `WI-9 remote follow QA`; `q` killed the buffer and
   the local ssh follower, and no follower process remained.
6. **Submit intents — PASS.** The same `--intent` command-line check
   holds; a remote submit completed with the action callback result
   `Submitted to bl-wisp-tljwgy`, and the CLI reported
   `{"ok":true,"outcome":"submitted"}`. The echo-area message itself was
   not retained by the server probe, so success was verified through the
   action callback and gc's payload.
7. **`agent add` — PASS.** Remote scaffold created
   `agents/wi9qaagent/{prompt.template.md,agent.toml}` with
   `suspended = true`; `gc --city … agent list` showed it. A bad name
   and a template outside the remote city failed locally before gc
   (`Agent name must be a path-free word`; `Prompt template
   /ssh:localhost:/tmp/outside.md is outside the city`).

## Cleanup

- Local: closed `ec-wisp-oqrf98`, `ec-wisp-eeclnq` and
  `ec-wisp-hvfc0d`; removed `agents/wi9qaagent/` and
  `agents/wi9-qa-prompt.md`; `gc session list` is back to the pre-pass
  sessions (`mayor`, `core.control-dispatcher`, the review workers and
  this worker) and `gc agent list` has no `wi9qaagent`.
- Remote: closed `bl-wisp-tljwgy`; removed the remote
  `agents/wi9qaagent/` and template; `bright-lights` is back to its three
  sessions (`mayor`, two control dispatchers) with `mayor` active and
  config-resumed.
- Killed the e2e tmux/Emacs session `gce-wi9`; no `session attach` or
  `session logs -f` process remains.
- Removed the per-session gc runtime work dirs the QA sessions created
  (`~/emacs-city/.gc/worktrees/wi9-local`, `wi9-local2`, `wi9-qa-agent`
  and `~/bright-lights/.gc/worktrees/wi9-remote`). These are gc agent
  work dirs, not gascity-created paths.

## Risks / observations

- **AC-4 is the blocker.** A follow-up fix should join `gc agent list`'s
  `suspended` flag into the Agents row state (or synthesize a configured
  suspended row) so a config-suspended agent with a live session is
  labelled `suspended` while its session keeps its runtime state.
- The `pi` template is not a plain REPL: the created sessions ran the GC
  role prompt and called `gc hook --claim` (they observed `action=drain`
  and drain-acked). Disposable aliases kept them away from the drain's
  work; QA sessions should still use a deliberately inert template when
  one exists. No bead was claimed by these sessions.
- A pi session's first `gc session logs` can fail until gc records a
  `session_key`; the log view correctly renders the first stderr line and
  `g` retries.
- `gc agent suspend` refuses pack-defined agents; the QA row-state
  failure is independent of that limitation because it reproduces with a
  suspendable scaffolded agent.
