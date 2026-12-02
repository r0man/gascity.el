---
schema: gc.build.implementation-summary.v1
workflow: {id: ga-xole4, formula: do-work}
methodology: {pack: gascity, name: build-basic}
producer: {formula: do-work, stage: implement, attempt: 1}
status: approved
trace:
  upstream:
    - path: beads/ga-s66q5
      hash: bead:ga-s66q5
    - path: lisp/gascity-beads-completion.el
      hash: sha256:29ac5ab89942f9be717e79ce9eedbd5e4f568baeac256fd6b50f9e99b2a7f1cd
    - path: lisp/gascity.el
      hash: sha256:f5aded191598d1f7eca2ad4cd996dceb2766e997e76bfc0122e204dbfe645e89
    - path: lisp/test/gascity-beads-completion-test.el
      hash: sha256:cb75242a69a967e3ada88c9fa9901c4fb423446d3d097bbdc11e35de22f0d5e7
    - path: doc/gascity.texi
      hash: sha256:52e43e4d08cb73d4c36f940c42366213e2c0f9816597011ca602fbcd856e0fb8
    - path: doc/generated/options.texi
      hash: sha256:e5bdad988e96e6b2fc921ae1b2355183885412990be3fc18479e0fd32f50c32a
  coverage:
    - id: REQ-001
      status: covered
    - id: REQ-002
      status: covered
    - id: REQ-005
      status: covered
    - id: REQ-007
      status: covered
    - id: REQ-010
      status: covered
---

## Summary

WI-1 of the city-wide, rig-aware bead completion plan: the foundation that
enumerates a city's stores, caches each store's decoded issues, refreshes
them through the asynchronous payload store, and merges them deterministically.
The implementation is the source anchor's landed commit `cf0bb16`
(`feat(beads-completion): add city-wide cache and merge foundation`), which
was already on `origin/main` when this attempt verified it; this attempt did
not create a competing implementation.

The module adds `lisp/gascity-beads-completion.el`, loads it after
`gascity-beads-eldoc` in `lisp/gascity.el`, and covers the WI-1 boundary:
the five user options, the `be-4jmyf` prerequisite predicate, the
`(scope . canonical-store)` cache, the city-first store enumeration, the
asynchronous `bd list --all -n 0 --brief` refresh with retry and
stale-while-revalidate behavior, and the first-issue-wins merge with a
scope-keyed origin table. The prefix gate, completion table, buffer wiring,
invalidation hooks, and live acceptance remain the later work items.

## Intended Behavior

Completing a bead id in a gascity-owned buffer will draw candidates from the
city store and every rig store the city's prefix map knows (REQ-001), with
the city store first and duplicate store directories removed. Each store is
read at most once through `gascity-store-fetch`, on the city's host, with
`bd list --all -n 0 --brief`; a fresh cache answers without a process, a
stale entry keeps serving while one refresh runs, and a failed read keeps
the last good issues and backs off for the configured retry delay (REQ-005).
When the same id appears in more than one store, the first store in city-first
map order wins and the winning store is recorded under `(scope . id)`, so
annotations remain consistent and no duplicate candidate is exposed
(REQ-002). Cache and origin keys include the city scope and the canonical
store directory, so a local city and a remote city — or two cities on one
host — never share candidates (REQ-007). The soft `beads-completion` require
plus `gascity-beads-completion-prerequisite-ok-p` make a missing
`beads-completion-issue-table-from` / `beads-completion-table-function` API
visible at runtime instead of reimplementing beads.el's completion layer
(REQ-010). A cold prefix map returns no stores and starts no read; the
ambient `default-directory` store is never consulted (REQ-006, exercised by
the WI-2 gate on top of this cache).

## Changed Files

- `lisp/gascity-beads-completion.el` — new module: options, prerequisite
  predicate, per-`(scope, store)` cache struct and tables, city-first store
  enumeration, asynchronous refresh, snapshot adoption/reconciliation,
  merge, origin recording, and cache clearing.
- `lisp/gascity.el` — require the new module after `gascity-beads-eldoc`
  and before the view modules.
- `lisp/test/gascity-beads-completion-test.el` — 13 ERT tests covering the
  prerequisite, store ordering/deduplication, cold map, cache TTL and
  single-flight refresh, decode/stamp, failure retention and retry delay,
  snapshot adoption, offline reconciliation, city-first merge, scoped
  origins, cache clearing, and the no-synchronous-spawn invariant.
- `doc/gascity.texi` — a bead-id completion options subsection.
- `doc/generated/options.texi` — regenerated option table.

## Verification

- First verification command: `emacs --batch -Q -L ./lisp -L ./lisp/test
  -l ert -l ./lisp/test/gascity-beads-completion-test.el --eval
  '(ert-run-tests-batch-and-exit "gascity-test-beads-completion")'` —
  PASS: 13/13 tests passed, 0 unexpected.
- Final proof command: `scripts/gate.sh` (whole-package byte-compile with
  warnings as errors + whole ERT suite) — PASS: compile clean, 1130/1130
  tests passed, 0 unexpected. `scripts/lint.sh` (the CI lint job's exact
  `make lint`) — PASS: checkdoc clean; package-lint was not installed
  locally (CI installs it).

| ID | Status |
| --- | --- |
| REQ-001 | covered |
| REQ-002 | covered |
| REQ-005 | covered |
| REQ-007 | covered |
| REQ-010 | covered |

## Remaining Risks

- The WI-1 commit landed concurrently with this attempt (`cf0bb16` on
  `origin/main`) while this attempt's worktree was based on `8c9cbe3`; the
  worktree was reset to the landed commit and verified, so no duplicate
  implementation was pushed. The launcher checkout had uncommitted WI-2
  table work at verification time; that is outside this step's boundary.
- The completion table, prefix gate, buffer wiring, invalidation hooks,
  manual expansion, and live acceptance are deliberately deferred to the
  later work items; until they land, the cache is not reachable from
  completion-at-point.
- The first city-wide fill reads every store with `--all`; a large store or
  a slow TRAMP host can leave the first invocation with no candidates until
  the asynchronous reads land, which the later table work item must surface
  without blocking.
- `gascity-beads-completion--stores` canonicalizes store directories, so the
  cache's `:dir` is the canonical spelling rather than the map's original
  spelling; the store and remote layers already canonicalize, so this is
  behaviorally neutral but worth keeping in mind when adding origin
  assertions.
