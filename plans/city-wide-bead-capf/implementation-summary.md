---
schema: gc.build.implementation-summary.v1
workflow:
  id: ga-j0wfd
  formula: build-basic
methodology:
  pack: gascity
  name: build-basic
producer:
  formula: build-basic
  stage: summarize-implementation
  attempt: 1
status: approved
trace:
  upstream:
    - path: beads/ga-04fau
      hash: bead:ga-04fau
      ids:
        - REQ-001
        - REQ-002
        - REQ-003
        - REQ-004
        - REQ-005
        - REQ-006
        - REQ-007
        - REQ-008
        - REQ-009
        - REQ-010
        - REQ-011
    - path: beads/be-4jmyf
      hash: bead:be-4jmyf
    - path: plans/city-wide-bead-capf/requirements.md
      hash: sha256:0c1d076e883b9d96f2a4305c757c7eb390434e4af3e81bd13a77f09a77e9fded
    - path: plans/city-wide-bead-capf/decomposition.md
      hash: sha256:5ce46a35a37d8b781ac755fbe7df6c68106827e38b6d4d7bcf63cea9ac834180
    - path: plans/city-wide-bead-capf/implementation-plan.md
      hash: sha256:4dd01ad3a2177fb610862efef331b8a18ae12e5f1a810ceb5a74d9c480bbc313
    - path: plans/city-wide-bead-capf/plan-review.md
      hash: sha256:d7cb49a1be34e059b03a1a5deca1ec252a8af282cd273a1ae47eb9b39eaa544a
    - path: plans/city-wide-bead-capf/implementation-summary-wi-1.md
      hash: sha256:b0a9a82eacd0e9c660fd788fd264564af4f1c16e7285abf3331fb0ca10a5fc67
    - path: plans/city-wide-bead-capf/implementation-summary-wi-2.md
      hash: sha256:fa3481bde8b761da4a077d8b69fbacb2601319cbb5671ce74e35f20823103fdb
    - path: plans/city-wide-bead-capf/implementation-summary-wi-3.md
      hash: sha256:5890a6058c7d6a2271160d63d4d69e71a3bb19b89a9f2ad10590d7e0e4a5ee93
    - path: plans/city-wide-bead-capf/implementation-summary-wi-4.md
      hash: sha256:9ca982b268307dc1fa6649df5ee22f1067ca80a5dd9335402492da8040a6647c
    - path: plans/city-wide-bead-capf/implementation-summary-wi-5.md
      hash: sha256:d564c7a50c5b31dbbb4b8c620ff7df1efa20d00284ce5be8b162b5b7ca779956
    - path: plans/city-wide-bead-capf/implementation-summary-wi-6.md
      hash: sha256:e0f8ccddc48e7b1d3ca52dfee9c054b9cc470d533e797ad4cd0d45c630a5f0c6
    - path: lisp/gascity-beads-completion.el
      hash: sha256:0c3fee4b4d48b24ffddbc752d3d08dc8939142b8810efbb7b9187f574ea3175e
    - path: lisp/test/gascity-beads-completion-test.el
      hash: sha256:f02f28e897978a1ddfaa99fa000e1951bb59b959ca2e28ed107625c5a9eb248e
    - path: docs/qa/2026-12-02-city-wide-bead-capf.md
      hash: sha256:2f2300aec3f07c465bd00eee71da0b34d21580ddd6875b46a4f88ffd945514b5
  coverage:
    - id: REQ-001
      status: covered
    - id: REQ-002
      status: covered
    - id: REQ-003
      status: covered
    - id: REQ-004
      status: covered
    - id: REQ-005
      status: covered
    - id: REQ-006
      status: covered
    - id: REQ-007
      status: covered
    - id: REQ-008
      status: covered
    - id: REQ-009
      status: covered
    - id: REQ-010
      status: covered
    - id: REQ-011
      status: covered
---

| ID | Status |
| --- | --- |
| REQ-001 | covered |
| REQ-002 | covered |
| REQ-003 | covered |
| REQ-004 | covered |
| REQ-005 | covered |
| REQ-006 | covered |
| REQ-007 | covered |
| REQ-008 | covered |
| REQ-009 | covered |
| REQ-010 | covered |
| REQ-011 | covered |

## Summary

This is the canonical implementation summary for workflow root `ga-j0wfd`
(`build-basic`) and its implementation convoy `ga-7jam5`. The build
implements city-wide, rig-aware bead completion-at-point for gascity.el on
the `be-4jmyf` beads.el prerequisite (store-agnostic issue table plus the
buffer-local `beads-completion-table-function` indirection).

The six closed source anchors and their outcome beads are:

| Item | Source anchor | Outcome bead | Summary path |
| --- | --- | --- | --- |
| WI-1 | ga-s66q5 | ga-xole4 | plans/city-wide-bead-capf/implementation-summary-wi-1.md |
| WI-2 | ga-yd8q4 | ga-5t8rt | plans/city-wide-bead-capf/implementation-summary-wi-2.md |
| WI-3 | ga-purg0 | ga-lg466 | plans/city-wide-bead-capf/implementation-summary-wi-3.md |
| WI-4 | ga-fnzy2 | ga-nxfj9 | plans/city-wide-bead-capf/implementation-summary-wi-4.md |
| WI-5 | ga-64qi9 | ga-g21bz | plans/city-wide-bead-capf/implementation-summary-wi-5.md |
| WI-6 | ga-mpkof | ga-720xj | plans/city-wide-bead-capf/implementation-summary-wi-6.md |

Every item closed with `gc.outcome=pass`. The applied implementation is the
commit chain `cf0bb16` (WI-1 cache/merge) -> `5f44ea2` (WI-2 prefix gate and
table) -> `1ce8183` (WI-3 buffer/terminal wiring) -> `3b4db5d` (WI-4
invalidation and isolation) -> `1b3e91f` (WI-5 manual/NEWS) -> `6ba0e1a`
(WI-6 QA report), with per-item summary commits interleaved. The final
integration tip used for this summary is `9a4cc22`, which contains all six
items and their summaries; `origin/main` currently carries WI-1 through WI-4
(`fbb8c91`).

The working code is one new module, `lisp/gascity-beads-completion.el`, plus
its install hook in `lisp/gascity.el`, the attach-buffer hook in
`lisp/gascity-terminal.el`, a 29-test ERT suite, the manual node, a NEWS
entry, and the QA report. No gc CLI, beads.el, or competing completion
machinery was added. The full gate, lint, docs build, artifact validator,
and the interactive local/TRAMP acceptance pass all pass.

## Intended Behavior

- **REQ-001 — city-wide candidates.** `gascity-beads-completion--stores`
  enumerates the city store plus every rig store in the city's canonical
  prefix->store map, city store first, and reads each store asynchronously
  through `gascity-store-fetch` with `bd list --all -n 0 --brief`. A slow or
  failing store never blocks the other stores' candidates.
- **REQ-002 — rig-aware identity and deduplication.** The merged candidate
  list keeps the first store in city-first map order when an id repeats and
  records the owning store in a `(scope . id)` origin table, so each id is
  exposed once without corrupting beads.el's annotation.
- **REQ-003 — reuse beads.el exclusively.** Detection stays in
  `beads-completion-at-point`; candidates come from
  `beads-completion-issue-table-from`; matching, annotations, grouping,
  style, and status/priority sorting remain beads.el's. The module adds no
  matcher, annotator, group function, or sorter.
- **REQ-004 — supported surfaces.** `gascity-beads-completion-install`
  wires the table function and CAPF from `gascity-view-created-functions`,
  re-applies after a major-mode switch, and installs in the tmux attach
  buffer from `gascity-terminal--beads-integrate`. The terminal path binds
  no live key and does not touch a terminal keymap; completion is reached
  from `vterm-copy-mode`, `eat-copy-mode`, or `term-line-mode`, as
  documented.
- **REQ-005 — non-blocking cache and refresh.** Each `(scope, store)` cache
  entry has a configurable TTL, a single in-flight refresh, stale-while-
  revalidate serving, a failure retry delay, and a refill-min-interval bound
  on event-driven refreshes. No gc/bd subprocess starts synchronously from
  completion setup, render, redisplay, a timer, or eldoc; the last good data
  survives a failed refresh.
- **REQ-006 — prefix allowlist and cold-map honesty.** The table gates
  candidate actions through `gascity-beads-completion--allowed-string-p`
  against the city map's real prefixes before any store is consulted. A nil
  or cold map returns the empty table and starts no ambient
  `default-directory` read; only the asynchronous map fill proceeds.
- **REQ-007 — remote cities.** Reads go through the gascity payload store on
  the city's host, paths are canonicalized for cache and origin keys, and
  cache identity is `(city scope . canonical store directory)` with origin
  identity `(city scope . issue id)`. A local and remote spelling of one
  directory, and two cities on one host, never share candidates.
- **REQ-008 — tests and gate.** The ERT suite covers multi-store
  aggregation, deduplication, prefix filtering, cold deferral, partial
  failure and heal, offline reconciliation, cache TTL/single-flight,
  live-invalidation hooks, per-city and remote isolation, CAPF/table wiring,
  terminal keymap preservation, and the no-synchronous-spawn invariant.
  `scripts/gate.sh` and `scripts/lint.sh` pass, and the CI matrix is the
  review/publish gate.
- **REQ-009 — documentation and live acceptance.** The manual gains a
  `Bead-id completion` node (where it works, how to trigger it, terminal
  copy/edit mode, options/delays, prerequisite, cold-map behavior), NEWS
  gains one `Unreleased` entry, and
  `docs/qa/2026-12-02-city-wide-bead-capf.md` records the interactive pass.
- **REQ-010 — prerequisite gating.** The module soft-requires beads.el's
  completion API and checks
  `gascity-beads-completion-prerequisite-ok-p`; when `be-4jmyf`'s API is
  absent it answers empty rather than reimplementing the completion layer.
- **REQ-011 — preserve existing behavior.** Outside a city tree, with the
  enable option nil, or before a map/cache is warm, the installer is a no-op
  and beads.el's own single-store behavior is unchanged. No global
  `beads-completion-mode` is forced; `gascity-beads-completion-clear` is the
  running-session escape hatch that restores beads.el's default table
  function.

## Changed Files

- `lisp/gascity-beads-completion.el` (new, 674 lines) — options,
  prerequisite predicate, city-first store enumeration, per-scope/per-store
  cache and origin tables, asynchronous refresh with TTL/single-flight/retry,
  snapshot adoption and offline reconciliation, live-invalidation and
  clear-cache hooks, first-store-wins merge, prefix gate, completion table,
  buffer-local install/reinstall/clear, and the terminal install path.
- `lisp/gascity.el` — load `gascity-beads-completion` after
  `gascity-beads-eldoc`.
- `lisp/gascity-terminal.el` — install the completion wiring for the attach
  buffer after the eldoc install, behind an `fboundp` guard.
- `lisp/test/gascity-beads-completion-test.el` (new, 873 lines) — 29 ERT
  tests named `gascity-test-beads-completion-*`, including the non-blocking
  guard.
- `doc/gascity.texi` — `Bead-id completion` node, feature-map bullet, and
  terminal cross-reference; refresh text corrected for the reader's
  appended `--json`.
- `doc/generated/options.texi` — regenerated option table.
- `NEWS.md` — one `Unreleased` entry for city-wide bead-id completion.
- `docs/qa/2026-12-02-city-wide-bead-capf.md` (new) — gate and live
  acceptance report.
- `plans/city-wide-bead-capf/` — requirements, decomposition,
  implementation plan, plan review, six per-item summaries, and this root
  summary.

## Verification

Per-item first verification commands and observed results:

- WI-1: batch ERT subset — PASS 13/13 completion tests; `scripts/gate.sh` —
  PASS compile clean, 1130/1130 tests; `scripts/lint.sh` — PASS checkdoc.
- WI-2: `scripts/run-tests.el` full suite — PASS 1135/1135; gate — PASS
  1135/1135; lint — PASS.
- WI-3: batch ERT subset — PASS all completion tests including 6 new WI-3
  cases; gate — PASS 1142/1142; lint — PASS.
- WI-4: gate — PASS 1146/1146; lint — PASS; artifact validator — PASS.
- WI-5: `make -C doc` info and HTML — PASS with no makeinfo warnings; gate —
  PASS 1146/1146; lint — PASS; artifact validator — PASS.
- WI-6: gate — PASS 1146/1146; lint — PASS; `make -C doc` and
  `make -C doc html` — PASS; live acceptance pass — PASS with one
  documentation correction (payload size) and no functional defect.

Aggregate final proof at the integration tip `9a4cc22`:

- `scripts/gate.sh` — PASS: byte-compile clean with warnings as errors;
  `Ran 1146 tests, 1146 results as expected, 0 unexpected` (43.4 s),
  including all 29 `gascity-test-beads-completion-*` cases.
- `scripts/lint.sh` — PASS: checkdoc clean (package-lint is not installed
  locally; CI installs it).
- `make -C doc` — PASS for info and HTML.
- `GC_BEAD_ID=ga-6ot08 .gc/scripts/checks/build-artifact-valid.sh` from the
  launcher rig root `/home/roman/workspace/gascity.el` — PASS for this
  artifact against `gc.build.implementation-summary.v1`.

Live acceptance (WI-6, recorded in the QA report): a fresh tmux Emacs
against the local `emacs-city` and against `bright-lights` over
`/ssh:localhost` exercised aggregation across the city and rig stores,
cross-rig completion from a rig-pinned view, parity in mail compose and
agent detail, cold-map deferral with no synchronous spawn, one-store
failure isolation and heal, terminal key/tmux-shortcut passthrough with
`term-line-mode` completion, and separate local/remote caches.

## Remaining Risks

- **Integration state.** `origin/main` currently stops at `fbb8c91` (WI-1
  through WI-4); the WI-5 documentation commit `1b3e91f` and the WI-6
  QA/summary commits `6ba0e1a`, `da1d860`, `9a4cc22` exist only in the
  implementation worktrees, and the launcher checkout's local `main` is four
  commits behind `origin/main`. The review/publish stages must carry those
  commits onto the published branch before the build is considered shipped.
- **Payload size.** The reader appends `--json`, so `bd list --all --json
  --brief` still transfers full records: about 16.4 MB / 1.24 s for the
  local city's three stores and 2.9 MB / 0.45 s for `bright-lights` over
  localhost ssh. The read is asynchronous, deduplicated, and cached for the
  TTL, and `gascity-beads-completion-enabled` is the documented opt-out; no
  server-side filter was added, per the plan's risk decision.
- **Terminal coverage.** The QA Emacs had neither vterm nor eat, so live
  terminal completion was exercised in `term-line-mode` only. The same
  attach integration installs the table and CAPF for every backend, and ERT
  asserts the no-key-binding invariant, but a vterm/eat live pass is still
  unrecorded.
- **Remote realism.** The remote pass used `localhost` over ssh rather than
  a separate machine; it exercises TRAMP naming, the local `ssh -T`
  transport, host-side reads, and separate caches, but not real network
  latency or a remote host outage.
- **Injected failure.** The partial-failure pass injected the error at the
  `gascity-store-fetch` boundary (the same errback a real failed read uses)
  rather than physically taking a store offline; the heal path ran for real.
- **Cold first invocation.** The first completion request after a cold start
  can answer empty while the asynchronous map and per-store reads land; this
  is deliberate (no blocking wait or timer), but it is a user-visible
  first-use delay on large or remote cities.
- **Title matching.** The prefix gate applies to the table's own candidate
  actions; beads.el's `beads-issue-title` style re-queries the table with an
  empty string, which the gate admits as a prefix in progress. Candidates
  still come only from the city map's stores, so an ambient store is never
  opened, but the style layer is not disabled unilaterally.
- **Clear semantics.** `gascity-beads-completion-clear` leaves the captured
  permanent-local scope in place, so without also disabling the option the
  wiring returns on the next major-mode switch; this is documented as the
  escape hatch's intended behavior.
- **Worktree reconciliation.** WI-4's worktree was concurrently written by
  another attempt and reconciled into a single definition before commit
  `3b4db5d`; the concurrent WI-1/WI-2 attempts also landed before their own
  attempts finished. The integrated tip was re-verified, so no duplicate
  definitions or competing implementations remain.
