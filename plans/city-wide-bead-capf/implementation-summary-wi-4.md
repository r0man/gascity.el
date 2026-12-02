---
schema: gc.build.implementation-summary.v1
workflow: {id: ga-nxfj9, formula: do-work}
methodology: {pack: gascity, name: build-basic}
producer: {formula: do-work, stage: implement, attempt: 1}
status: approved
trace:
  upstream:
    - path: beads/ga-fnzy2
      hash: bead:ga-fnzy2
      ids:
        - REQ-002
        - REQ-005
        - REQ-007
    - path: lisp/gascity-beads-completion.el
      hash: sha256:978552b1e2ed56a8433ebe84cf1f89ad3fbc1b73b8b80284e68d754f514c4caf
    - path: lisp/test/gascity-beads-completion-test.el
      hash: sha256:f02f28e897978a1ddfaa99fa000e1951bb59b959ca2e28ed107625c5a9eb248e
  coverage:
    - id: REQ-002
      status: covered
    - id: REQ-005
      status: covered
    - id: REQ-007
      status: covered
---

| ID | Status |
| --- | --- |
| REQ-002 | covered |
| REQ-005 | covered |
| REQ-007 | covered |

## Summary

WI-4 of the city-wide, rig-aware bead completion plan: the cache lifecycle
that WI-1's per-store cache and WI-3's buffer installation left open
(plan §6, §7, §11; REQ-002, REQ-005, REQ-007).  Commit `3b4db5d`
(`feat(beads-completion): invalidate, reconcile, and isolate completion
caches`) adds the live invalidation hooks, the clear-cache hook, the
refill-interval bound on event-driven refreshes, and ERT proofs for the
offline reconciliation and local/remote isolation that the existing code
already implemented.

No matcher, annotator, grouper, sorter, completion style, gc command, or
beads.el change was added.  The module only observes existing gascity
contracts: `gascity-live-invalidate-functions`,
`gascity-beads-eldoc-clear-cache-functions`, `gascity-store-get`,
`gascity-store-fetch`, and `gascity-remote-canonical-dir`.

## Intended Behavior

A `bd` live-invalidation batch (or a resumed `all` batch) arriving on
`gascity-live-invalidate-functions` marks the entries of that city stale,
never the entries of another city and never for a session, agent, mail, or
order batch.  Marking is cheap and event-driven; no timer or poll is
started.  The next completion request sees the stale flag and refreshes the
store through the existing asynchronous store path while continuing to
serve the last good issues (stale-while-revalidate).  A successful read is
not repeated within `gascity-beads-completion-refill-min-interval` unless
the entry is also past `gascity-beads-completion-ttl`, so a busy live stream
cannot turn completion into a poll; a failed read is still bounded by
`gascity-beads-completion-retry-delay`.

An explicit `gascity-beads-eldoc-clear-cache` drops the prefix-to-store map,
so the completion entries and origin entries that map named are dropped too;
a later request repopulates from the fresh map.  This closes the window in
which completion could answer from a map the clear discarded.

The offline path stays safe: when an entry still says `fetching` but the
store snapshot no longer reports `:pending` (the unreachable-host path whose
errback never fires), the next request clears `fetching`, records the
failure, and keeps the last good issues.  A later refresh may heal the entry.

Cache identity is `(city scope . canonical store directory)`, and origin
identity is `(city scope . issue id)`.  A local city and the same directory
spelled over TRAMP therefore have separate entries, and two remote cities on
one host have separate entries and separate origins.  Completion never reads
an ambient store or mixes the candidates of another city.

## Changed Files

- `lisp/gascity-beads-completion.el` — registered
  `gascity-beads-completion--invalidate` on
  `gascity-live-invalidate-functions` and
  `gascity-beads-completion-clear-cache` on
  `gascity-beads-eldoc-clear-cache-functions`; added the scoped
  `gascity-beads-completion--entries-of` lookup; extended
  `gascity-beads-completion--too-soon-p` with the
  `gascity-beads-completion-refill-min-interval` bound; documented the
  invalidation and offline-reconciliation contracts in the commentary.
- `lisp/test/gascity-beads-completion-test.el` — added ERT coverage for the
  hook registration, the `bd`/`all` versus ignored-kind branches, the
  refill-interval bound and single-flight refresh, the clear-cache hook, and
  local/remote entry and origin isolation through the shared TRAMP `mock`
  fixture.

## Verification

- First verification command: `scripts/gate.sh` (whole-package
  byte-compile with warnings as errors plus the whole ERT suite) — PASS:
  compile clean, `Ran 1146 tests, 1146 results as expected, 0 unexpected`.
  The new cases are
  `gascity-test-beads-completion-live-hooks-registered`,
  `-live-invalidation-marks-stale`, `-eldoc-clear-drops-entries`, and
  `-remote-isolation`, alongside the existing
  `-offline-reconcile`, `-adopts-newer-snapshot`, and
  `-cache-ttl-single-flight` cases.
- Final proof command: `scripts/lint.sh` (the CI lint job's exact
  `make lint`) — PASS: checkdoc clean; package-lint was not installed
  locally (CI installs it).
- Artifact validator: `GC_BEAD_ID=ga-t6286
  .gc/scripts/checks/build-artifact-valid.sh` from the launcher rig root
  `/home/roman/workspace/gascity.el` — PASS after recording
  `gc.implementation.summary_path` on the workflow root `ga-nxfj9`.

## Remaining Risks

- The worktree `worktrees/ga-fnzy2` was also being written by another
  attempt while this step ran: HEAD advanced from `7f02ca3` to the rebased
  WI-3 commit `1ce8183` mid-step, and that attempt added a parallel
  invalidation implementation and tests.  This step reconciled the two
  versions into one definition (mark-stale invalidation, a single scoped
  entry lookup, one hook registration), re-ran the full gate and lint, and
  committed `3b4db5d`; no duplicate function definitions remain in the
  module.
- The refill interval deliberately suppresses a refresh immediately after
  a successful read, so completion within the first
  `gascity-beads-completion-refill-min-interval` seconds of a batch may
  serve one batch-old candidates.  The default 30 s matches the eldoc map's
  bound; past the TTL (300 s) a read is forced regardless.
- The remote-isolation ERT test uses the local TRAMP `mock` method, not a
  live ssh host.  The plan's live acceptance pass (`bright-lights` over
  TRAMP) remains a later work item, as does the manual and QA report.
- `gascity-beads-completion--entries-of` canonicalizes scopes with
  `gascity-remote-canonical-dir`, which must dissect a remote name; a
  malformed scope falls back to local expansion rather than erroring.  The
  empty-scope case is guarded because expanding `""` would silently name
  `default-directory`.
