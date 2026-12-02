---
schema: gc.build.implementation-summary.v1
workflow: {id: ga-720xj, formula: do-work}
methodology: {pack: gascity, name: build-basic}
producer: {formula: do-work, stage: implement, attempt: 1}
status: approved
trace:
  upstream:
    - path: beads/ga-mpkof
      hash: bead:ga-mpkof
      ids:
        - REQ-008
        - REQ-009
    - path: docs/qa/2026-12-02-city-wide-bead-capf.md
      hash: sha256:2f2300aec3f07c465bd00eee71da0b34d21580ddd6875b46a4f88ffd945514b5
    - path: doc/gascity.texi
      hash: sha256:010493f1325c2c13309a16552b1d056ae0f7236cd532e616a54b640cbab42dac
    - path: lisp/gascity-beads-completion.el
      hash: sha256:0c3fee4b4d48b24ffddbc752d3d08dc8939142b8810efbb7b9187f574ea3175e
  coverage:
    - id: REQ-008
      status: covered
    - id: REQ-009
      status: covered
---

| ID | Status |
| --- | --- |
| REQ-008 | covered |
| REQ-009 | covered |

## Summary

WI-6 of the city-wide, rig-aware bead completion decomposition: the full
quality gate, the interactive acceptance pass, and the QA report (plan
"Gate", "Live acceptance", "Acceptance mapping"; REQ-008, REQ-009;
AC-8, AC-10).  Commit `6ba0e1a` adds
`docs/qa/2026-12-02-city-wide-bead-capf.md` and records the pass.

The gate is clean: `scripts/gate.sh` byte-compiles the whole package with
warnings as errors and runs `1146/1146` ERT tests; all 29
`gascity-test-beads-completion-*` cases are in the wildcard run and the
suite's per-test leak check is active, so no stream, process or repeating
timer survives a test.  `scripts/lint.sh` and `make -C doc` (info and HTML)
also pass.

The live pass ran in a fresh tmux Emacs against the local `emacs-city` and
against `bright-lights` over `/ssh:localhost`.  It covered aggregation
across the city store and the rig stores with beads.el annotations and
status grouping, cross-rig completion from a rig-pinned view, parity in
mail compose and agent detail, cold-map deferral with no synchronous
spawn, one-store failure isolation and heal, terminal key and tmux-shortcut
passthrough with `term-line-mode` `M-TAB` completion, and remote reads with
separate local and remote caches.

The pass exposed one documentation defect and one performance fact, not a
functional defect: the reader appends `--json`, so `bd`'s `--brief` does
not shrink the transferred payload (about 16.4 MB for the local city's
three stores, 2.9 MB for `bright-lights`).  The module comment and the
manual now state this and point at the existing
`gascity-beads-completion-enabled` opt-out; per the plan's risk decision no
server-side filter was added.

## Intended Behavior

- `scripts/gate.sh` remains the whole-package gate: compile with warnings
  as errors, then the whole ERT suite.  A new test file is picked up by the
  wildcard loader; a leaking test fails through `gascity-test-leak-check`.
- `scripts/lint.sh` is the CI lint command and stays clean.
- The user manual builds (info and HTML) from `doc/gascity.texi`.
- In a real city, `M-TAB` on a partial bead id in any gascity buffer
  offers candidates from the city store and every rig store the prefix map
  knows, with beads.el's annotations, status groups and sorting.  A token
  with an unknown prefix starts no read.  The first request after a cold
  start may answer empty while the asynchronous map and store reads land;
  a later request answers.
- One unavailable store never hides the other stores' candidates; the
  failed entry keeps any last good issues, backs off, and heals on a later
  refresh.
- A terminal attach buffer binds no live-terminal key: ordinary keys and
  tmux shortcuts reach the pty unchanged, and completion is reachable from
  the backend's copy/edit mode.
- A remote city's stores are read on the remote host and its candidates
  never mix with a local city's.

## Changed Files

- `docs/qa/2026-12-02-city-wide-bead-capf.md` (new) — the gate and live
  acceptance report, with the environment, each pass and its observed
  result, the payload/latency measurements, and the limitations.
- `doc/gascity.texi` — the completion refresh section now states that the
  reader's appended `--json` makes `--brief` ineffective for the payload
  size and names `gascity-beads-completion-enabled` as the opt-out.
- `lisp/gascity-beads-completion.el` — the `--args` docstring corrected to
  the same effect; no behavior change.

No feature code, gc command, or beads.el change was made.

## Verification

- First verification command: `scripts/gate.sh` — PASS: byte-compile clean
  with warnings as errors; `Ran 1146 tests, 1146 results as expected, 0
  unexpected` (43.3 s).  The 29 `gascity-test-beads-completion-*` cases ran
  as tests 90–118.
- Final proof command: `scripts/lint.sh` — PASS: checkdoc clean;
  `package-lint` is not installed locally (CI installs it).  `make -C doc`
  and `make -C doc html` — PASS.  The interactive pass and its recorded
  results are in `docs/qa/2026-12-02-city-wide-bead-capf.md`.
- Artifact validator: `GC_BEAD_ID=ga-85k7t
  .gc/scripts/checks/build-artifact-valid.sh` from the launcher rig root
  `/home/roman/workspace/gascity.el` — run after recording
  `gc.implementation.summary_path` on the workflow root `ga-720xj`.

## Remaining Risks

- `bd list --all --json --brief` transfers full bead records: about
  16.4 MB and 1.24 s for the local city's three stores, 2.9 MB and 0.45 s
  for `bright-lights` over localhost ssh.  The read is asynchronous,
  deduplicated and cached for `gascity-beads-completion-ttl`, and the
  feature has a documented opt-out; a slow remote city may prefer it.  No
  server-side filter was added, per the plan's risk decision.
- The QA Emacs had neither vterm nor eat, so terminal completion was
  exercised in `term-line-mode` only.  The table and CAPF are installed by
  the same attach integration for every backend, and the ERT suite covers
  the no-key-binding invariant.
- The remote pass used `localhost` over ssh rather than a separate machine;
  it still exercises TRAMP naming, the local `ssh -T` transport, host-side
  reads and separate caches.
- The partial-failure pass injected the failure at the
  `gascity-store-fetch` boundary (the same errback a real failed read uses)
  rather than physically taking a store offline; the heal path ran for
  real.
