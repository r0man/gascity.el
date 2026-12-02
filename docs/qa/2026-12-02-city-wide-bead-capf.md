# City-wide bead completion — gate and live acceptance (ga-mpkof, WI-6)

Date: 2026-12-02
Work item: WI-6 of the `city-wide-bead-capf` decomposition (`ga-j0wfd`),
"Full gate, live acceptance pass, and QA report" (`ga-mpkof`).
Requirements: REQ-008, REQ-009; acceptance AC-8, AC-10.

## Environment

| Item | Value |
| --- | --- |
| Emacs | GNU Emacs 31.1 (`emacs -nw -Q`, server `gce-w6`, `load-prefer-newer t`) |
| gascity.el | this worktree (`worktrees/ga-mpkof`), byte-compiled by `scripts/gate.sh` |
| beads.el | source checkout `/home/roman/workspace/beads.el`, commit `95f877f22e37a7d4e7c9a4195fd2e4652986b83c` |
| `be-4jmyf` | closed 2026-12-02T09:27:30Z (store-agnostic issue table + CAPF table indirection) |
| `gc` | 1.5.1 (`gc version`) |
| Local city | `emacs-city` (`/home/roman/emacs-city`), prefixes `ec`, `be`, `ga`; three stores |
| Remote city | `bright-lights` (`/ssh:localhost:~/bright-lights`), prefixes `bl`, `hw`; two stores |
| Terminal backend | `term` (neither vterm nor eat is installed in this Emacs) |

The live Emacs was started with a minimal environment (`env -i` plus `HOME`,
`PATH`, `TERM`, `EMACSLOADPATH`) so the worker's `BEADS_DIR`, `GC_CITY` and
`GC_*` session variables could not pin it to the worker's store or city.  All
emacsclient calls were wrapped in `timeout`; the pass used the helpers from
`scripts/e2e-harness.sh`.

## Gate (REQ-008, AC-8)

| Command | Result |
| --- | --- |
| `scripts/gate.sh` | PASS — whole-package byte-compile with warnings as errors, then `Ran 1146 tests, 1146 results as expected, 0 unexpected` (43.4 s) |
| `scripts/lint.sh` | PASS — checkdoc clean; `package-lint` is not installed locally (CI installs it) |
| `make -C doc` (info) + `make -C doc html` | PASS — rebuilt `doc/gascity.info` and `doc/gascity.html/` from `doc/gascity.texi` |

The new ERT file is in the wildcard run: `scripts/run-tests.el` loads every
`lisp/test/*.el`, and all 29 `gascity-test-beads-completion-*` cases ran as
tests 90–118 of 1146.  The suite's per-test leak check
(`gascity-test-leak-check`, default `fail`) is active, so every passing test —
including the completion tests — left no live stream, process or repeating
timer behind.

## Local city: aggregation, annotations and grouping

Driver: `gascity-dashboard` and the `gascity.el` rig dashboard
(`*gascity-rig: gascity.el@/home/roman/emacs-city/*`), both pinned to
`emacs-city`.  Completion was invoked through the real
`beads-completion-at-point` CAPF and the installed
`gascity-beads-completion-table`.

| Token | Candidates | Annotation | Groups |
| --- | --- | --- | --- |
| `ec-3c` (city store) | 3: `ec-3cquz`, `ec-3ch5`, `ec-3ce` | ` [P1] [bug] OPEN - Harden work discovery against a hung bead store…` | Open, Closed |
| `be-00` (beads.el rig) | 3: `be-00z`, `be-003md`, `be-00ns` | ` [P1] [task] CLOSED - Starter review: acceptance and correctness` | Closed |
| `ga-04f` (gascity.el rig) | 1: `ga-04fau` | ` [P2] [feature] OPEN - City-wide, rig-aware bead CAPF built on beads.e…` | Open |
| `zz-` (unknown prefix) | 0 | — | — |

`zz-` returning 0 with no read confirms the allowed-prefix gate.

First fill of the three local stores took **1.24 s** (asynchronous; the first
request answers empty and the second request, after the cache landed, answers
with candidates).  The three entries held 3407 (`gascity.el`), 1913
(`beads.el`) and 1585 (`emacs-city`) decoded issues.

## Cross-rig (AC-2)

From the rig dashboard pinned to `gascity.el`, completing `ec-3c` and `be-00`
returned the same city-store and beads.el candidates shown above.  The view is
scoped to the `gascity.el` rig, but the table answers for every store in the
city map.

## Mail compose and agent detail (AC-3)

| Buffer | Scope | `ec-3c` | `be-00` | `ga-04f` |
| --- | --- | --- | --- | --- |
| `gascity-compose` (`*w6-compose@…*`) | `/home/roman/emacs-city/` | 3 ids | 3 ids | `ga-04fau` |
| Agent detail (`*gascity-agent: mayor@…*`) | `/home/roman/emacs-city/` | 3 ids | 3 ids | `ga-04fau` |

Both buffers carry `gascity-beads-completion-table` and the beads.el CAPF, and
return the same candidate sets with beads.el annotations and status groups.

## Cold map (AC-4)

The store and the bead-id prefix map were cleared, then a compose buffer was
opened and completion was invoked before the map landed:

| Observation | Result |
| --- | --- |
| Candidates on the cold invocation | 0 (no ambient-store candidates) |
| Completion cache entries created | 0 |
| Synchronous spawns (`call-process` / `process-file`) | 0 |
| Process count before/after the cold invocation | 6 / 6 |
| Map fill | 0.35 s |
| Repeat after the cache fill (1.27 s) | `ga-04fau` |

The cold path starts no read: the table's prefix gate returns nil while the
map is nil, and only `gascity-store-fetch` (asynchronous) is used once the map
lands.

## Partial store failure and heal (AC-5)

With the store and completion cache cleared, `gascity-store-fetch` was
temporarily stubbed to fail only for the `gascity.el` store (the errback the
store itself uses for a failed read).  `ec-3c` and `be-00` still answered with
3 candidates each, while `ga-04f` returned 0 and the `gascity.el` entry
recorded a failure with no issues.  Removing the stub and clearing the retry
backoff let the next request heal the entry: `ga-04f` then returned
`ga-04fau`.

## Terminal attach (REQ-004)

A disposable tmux session (`w6-term`) was attached through
`gascity-terminal-attach-tmux`, producing the real attach buffer
`*gc-agent-w6-term@/home/roman/emacs-city/*` in `term-mode` with the completion
table and CAPF installed.

| Check | Result |
| --- | --- |
| Ordinary keys reach the pty | `echo w6-ordinary` typed through the buffer produced `w6-ordinary` in the tmux pane |
| tmux shortcut reaches the pty | `C-b c` through the buffer created a second tmux window (1 → 2) |
| Copy/edit mode completion | `term-line-mode` (the backend's edit mode) + `M-TAB` → `complete-symbol` → `completion-at-point-functions`; `ga-04f` completed to `ga-04fau` with annotation and group |

The real `mayor` agent was also attached over the city's `emacs-city` tmux
socket (`*gc-agent-mayor@…*`).  Its buffer had the same table/CAPF, and
`term-line-mode` + `M-TAB` completed `ga-04f` to `ga-04fau`.  No keystrokes were
sent into the live agent; key delivery and tmux shortcuts were exercised on the
disposable session through the same attach path.

## Remote city over TRAMP (REQ-007)

`/ssh:localhost:~/bright-lights` was opened as a dashboard
(`*gascity: bright-lights@/ssh:localhost:/home/roman/bright-lights/*`).  The
remote map filled with prefixes `bl` and `hw` and remote store names.

| Observation | Result |
| --- | --- |
| First fill (two stores) | 0.45 s; 690 (`bright-lights`) + 748 (`hello-world`) issues |
| `bl-b` | 22 candidates, first `bl-bdj`, `bl-b9u`, `bl-b5id`, `bl-bnvu` |
| Local `ga-04f` from the remote view | 0 candidates |
| Local `ec-3c` from the remote view | 0 candidates |
| Cache keys | remote entries under `/ssh:localhost:/home/roman/bright-lights/`; local entries under `/home/roman/emacs-city/` |

Reads ran on the remote host through the local `ssh -T` transport; no local
candidate crossed into the remote view and the local and remote caches stayed
separate.

## Payload size and first-fill latency

The module reads `bd list --all -n 0 --brief` through the reader, which appends
`--json`.  `bd`'s `--brief` trims only the human-readable table; under
`--json` the payload is the full bead record list.

| Store | Issues | JSON payload | CLI wall time |
| --- | --- | --- | --- |
| `/home/roman/emacs-city` | 1585 | 5.29 MB | 251 ms |
| `/home/roman/workspace/gascity.el` | 3407 | 6.91 MB | 546 ms |
| `/home/roman/workspace/beads.el` | 1913 | 4.17 MB | 354 ms |
| **local first fill (3 stores)** | **6905** | **≈16.4 MB** | **1.24 s** |
| `/home/roman/bright-lights` | 690 | 1.52 MB | 153 ms |
| `/home/roman/hello-world` | 748 | 1.39 MB | 161 ms |
| **remote first fill (2 stores, localhost ssh)** | **1438** | **≈2.9 MB** | **0.45 s** |

The cost is acceptable for the local city (asynchronous, cached for
`gascity-beads-completion-ttl`, and only on the first request).  Per the plan's
risk decision, no server-side filter was added; the documented fallback is the
existing opt-out `gascity-beads-completion-enabled`.  The module comment and
the manual now state that `--brief` does not shrink the JSON payload and call
out the opt-out for a slow remote city.

## Limitations

- Neither vterm nor eat is installed in the QA Emacs, so the terminal
  copy/edit mode exercised was `term-line-mode`.  The buffer-local table and
  CAPF are installed by the same attach integration regardless of backend, and
  the ERT suite covers the no-key-binding invariant.
- The remote pass used `localhost` over ssh, not a separate machine.  It still
  exercises TRAMP naming, the local `ssh -T` transport, host-side reads and
  separate local/remote caches.
- The partial-failure test injected the failure at the `gascity-store-fetch`
  boundary (the same errback a real failed read uses) rather than taking a
  store physically offline; the heal path was then exercised for real.
- `bd list --all --json --brief` transfers the full bead records (about
  16.4 MB for the local city).  This is a performance property of `bd`, not of
  the completion module; the opt-out is documented.

## Verdict

Gate, lint, docs and the live acceptance pass all pass.  AC-8 and AC-10 are
satisfied for the local city and for `bright-lights` over TRAMP.
