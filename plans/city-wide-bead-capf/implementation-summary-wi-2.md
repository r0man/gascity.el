---
schema: gc.build.implementation-summary.v1
workflow: {id: ga-5t8rt, formula: do-work}
methodology: {pack: gascity, name: build-basic}
producer: {formula: do-work, stage: implement, attempt: 1}
status: approved
trace:
  upstream:
    - path: beads/ga-yd8q4
      hash: bead:ga-yd8q4
    - path: lisp/gascity-beads-completion.el
      hash: sha256:e8fa917f8730483b5a0138c5dca64233ad0bf4c62d4c46cf3d25b56295a1e854
    - path: lisp/test/gascity-beads-completion-test.el
      hash: sha256:c4e488213d47bcdabca1b24dca312ff8b20bd818c90733216a21161f193ba2e5
  coverage:
    - id: REQ-001
      status: covered
    - id: REQ-003
      status: covered
    - id: REQ-006
      status: covered
    - id: REQ-011
      status: covered
---

| ID | Status |
| --- | --- |
| REQ-001 | covered |
| REQ-003 | covered |
| REQ-006 | covered |
| REQ-011 | covered |

## Summary

WI-2 of the city-wide, rig-aware bead completion plan: the allowed-prefix
gate and the city-wide completion table on top of WI-1's cache/merge layer
(`cf0bb16`). The implementation is the source anchor's landed commit
`5f44ea2` (`feat(beads-completion): add prefix gate and city-wide completion
table`), which was already on `origin/main` when this attempt verified it;
this attempt found the identical work item already implemented and pushed by
a concurrent attempt, reset its worktree to that commit, re-ran the full gate
and lint against it, and did not push a competing implementation.

The module adds `gascity-beads-completion--allowed-string-p`, which scopes a
CAPF token to the city's real prefixes before any store is consulted, and
`gascity-beads-completion-table`, which rebuilds per invocation over
`gascity-beads-eldoc--buffer-map`, merges the city-wide issues on the first
accepted candidate action, and wraps beads.el's
`beads-completion-issue-table-from`. No matcher, annotator, grouper, sorter,
or completion style is added. Buffer wiring, invalidation hooks, docs, and
live acceptance remain the later work items.

## Intended Behavior

When beads.el's `beads-completion-at-point` fires in a gascity-owned buffer,
the buffer-local `beads-completion-table-function` answers through
`gascity-beads-completion-table`, so candidates come from the city store and
every rig store the city's prefix map knows (REQ-001), merged city-store-first
and deduplicated by id.

The gate in front of that table keeps the lookup city-scoped (plan §5). A nil
map answers nil before any prefix or store is consulted, so the cold-map path
only has the one asynchronous map fill it already started. A token containing
`-` is an id attempt: the text before the first `-` must be one of the map's
prefixes, so `zz-` and any other unknown prefix returns the empty table and
starts no store read. A bare token passes while a map prefix still starts with
it (a known prefix being typed); otherwise it is a title-match attempt and
passes only when `gascity-beads-completion-title-match` is non-nil, which keeps
a bare title word delegated to beads.el's own `beads-issue-title` style. The
gate reads only the map, never a store, and never the ambient
`default-directory` store (REQ-006).

The table (plan §9) delegates `metadata` to beads.el even while cold, applies
the gate only to candidate actions, and answers the empty table through
`complete-with-action` over nil when the gate rejects or the be-4jmyf
prerequisite is missing. Issues are resolved after the gate on the first
accepted candidate action, so a rejected token starts no store read. Every
candidate property, annotation, grouping, style, and sort decision stays in
beads.el's `beads-completion-issue-table-from` (REQ-003). Nothing waits, falls
back synchronously, or sets a timer, and the table is installed only by the
gascity wiring — never through the global `beads-completion-mode` (REQ-011).

## Changed Files

- `lisp/gascity-beads-completion.el` — added
  `gascity-beads-completion--allowed-string-p`, the private
  `gascity-beads-completion--table` wrapper, and
  `gascity-beads-completion-table`; updated the commentary and the soft
  `declare-function` for the be-4jmyf API.
- `lisp/test/gascity-beads-completion-test.el` — added ERT coverage for the
  gate's hyphen/bare/nil-map/title branches, a rejected token starting no
  store read, metadata delegation while cold, title matching through
  beads.el's `beads-issue-title` style, and the no-synchronous-spawn
  invariant for the table entry point.

## Verification

- First verification command: `GASCITY_TEST_DIR="$PWD/lisp/test"
  EMACSLOADPATH="$HOME/workspace/beads.el/lisp:$HOME/workspace/beads.el/.eldev/31.1/packages/vui-1.4.0:$EMACSLOADPATH:"
  emacs --batch -Q -L "$PWD/lisp" -L "$PWD/lisp/test"
  -l "$PWD/scripts/run-tests.el"` — PASS: 1135/1135 tests passed, 0
  unexpected, including the 5 WI-2 tests
  (`gascity-test-beads-completion-prefix-gate`,
  `-table-gates-before-reading`, `-table-metadata-cold`,
  `-table-title-match`, `-table-no-synchronous-spawn`).
- Final proof command: `scripts/gate.sh` (whole-package byte-compile with
  warnings as errors + whole ERT suite) — PASS: compile clean, 1135/1135
  tests passed, 0 unexpected. `scripts/lint.sh` (the CI lint job's exact
  `make lint`) — PASS: checkdoc clean; package-lint was not installed
  locally (CI installs it).

## Remaining Risks

- The WI-2 implementation landed concurrently with this attempt (`5f44ea2`
  on `origin/main`) while this attempt's worktree was based on `cf0bb16`.
  The worktree was reset to the landed commit and the gate and lint were
  re-run against it, so no duplicate implementation was pushed.
- Buffer wiring (the CAPF installation, major-mode re-apply, and clear path)
  is a later work item; until it lands, `gascity-beads-completion-table` is
  not reachable from `completion-at-point`.
- The title-match option only gates the table's own candidate actions.
  beads.el's `beads-issue-title` style internally re-queries the table with an
  empty string, which the gate admits as a prefix in progress; candidates
  still come only from the city map's stores, so an ambient store is never
  opened, but disabling title matching at the style layer is not something
  this gate can enforce unilaterally.
- The table is rebuilt per invocation and resolves issues only on the first
  accepted candidate action, so the first invocation may return no candidates
  while the asynchronous per-store reads are in flight; the plan deliberately
  forbids a blocking wait or timer to paper over that.
