---
schema: gc.build.decomposition.v1
workflow:
  id: ga-j0wfd
  formula: build-basic
methodology:
  pack: gascity
  name: build-basic
producer:
  formula: build-basic
  stage: decompose
  attempt: 1
status: approved
trace:
  upstream:
    - path: /home/roman/workspace/gascity.el/plans/city-wide-bead-capf/requirements.md
      hash: sha256:0c1d076e883b9d96f2a4305c757c7eb390434e4af3e81bd13a77f09a77e9fded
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
    - path: /home/roman/workspace/gascity.el/plans/city-wide-bead-capf/implementation-plan.md
      hash: sha256:4dd01ad3a2177fb610862efef331b8a18ae12e5f1a810ceb5a74d9c480bbc313
    - path: /home/roman/workspace/gascity.el/plans/city-wide-bead-capf/plan-review.md
      hash: sha256:d7cb49a1be34e059b03a1a5deca1ec252a8af282cd273a1ae47eb9b39eaa544a
    - path: beads/ga-04fau
      hash: bead:ga-04fau
    - path: beads/be-4jmyf
      hash: bead:be-4jmyf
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
    - id: AC-1
      status: covered
    - id: AC-2
      status: covered
    - id: AC-3
      status: covered
    - id: AC-4
      status: covered
    - id: AC-5
      status: covered
    - id: AC-6
      status: covered
    - id: AC-7
      status: covered
    - id: AC-8
      status: covered
    - id: AC-9
      status: covered
    - id: AC-10
      status: covered
---

# Decomposition: City-Wide, Rig-Aware Bead Completion-at-Point

## Summary

This decomposition translates the approved plan
(`/home/roman/workspace/gascity.el/plans/city-wide-bead-capf/implementation-plan.md`)
into six dependency-ordered implementation work items collected in the
implementation convoy `ga-7jam5`. Each work-item bead carries its own scope,
expected files, requirement/acceptance traceability, and verification
expectations, so the downstream `do-work` drain can run each unit without
re-reading the plan.

The plan-review verdict (`plan-review.md`) is **approved for decomposition
after in-place revisions**: the five plan defects (title matching, the
prepare/merge split, scoped origins, attach-map capture, offline
reconciliation) were already folded into the approved plan. Those revisions
are binding inputs here and are reflected in WI-1 (prepare/merge split, scoped
origins, offline reconciliation), WI-2 (title-match gate), and WI-3
(attach-map capture).

**Decomposition methodology.** The workflow's
`gc.var.decomposition_formula=decomposition-base`; the plan's implementation
order (plan §13) becomes six beads. Plan §13 explicitly allows splitting
steps 2-4 by proof unit, and requires steps 5-6 to stay separate from the
pure table work because they change global hooks and buffer state. The result
is one item per independently testable proof:

- WI-1 — prerequisite preflight, module skeleton, options, cache, merge;
- WI-2 — prefix gate and completion table;
- WI-3 — buffer wiring, terminal install, clear/disable;
- WI-4 — invalidation hooks, offline reconciliation, remote isolation;
- WI-5 — user manual and NEWS;
- WI-6 — full gate, live acceptance pass, QA report.

The plan's hard gate is preserved: WI-1 verifies `be-4jmyf` on the committed
beads.el baseline before writing code, and fails with a cross-repo blocker if
the API is absent (REQ-010). No work item may edit beads.el or reimplement
its completion layer.

## Selected Downstream Formulas

- **Drain**: the workflow's `implement` step drains this convoy with the
  `do-work` formula under the separate drain policy
  (`gc.var.drain_policy=separate`, `gc.drain_formula=do-work`,
  `gc.var.implementation_formula=implement`,
  `gc.var.implementation_item_formula=do-work-item`). Each member runs one
  full lifecycle in its own worktree.
- **Implementation target**: `gc.implementation-worker`
  (`gc.var.implementation_target=gc.implementation-worker`) claims ready work
  items and implements only the item's owned boundary.
- **Review**: the inherited build-basic review stage owns code review after
  the drain (`gc.var.code_review_formula=review`,
  `gc.var.review_mode=agent`, `gc.var.review_fix_formula=fix-loop-base`).
  The convoy deliberately contains only runnable implementation beads; no
  review, scope, or workflow-control beads are added.
- **Publish**: the workflow's `publish` step runs after finalize with
  `gc.var.push=true` and `gc.var.open_pr=true`; no work item publishes.

## Implementation Convoy

- **Convoy ID: `ga-7jam5`** — "city-wide-bead-capf implementation",
  containing exactly the six work items below, with a linear `blocks` chain
  WI-1 → WI-2 → WI-3 → WI-4 → WI-5 → WI-6.
- Verified **not** the source/launch convoy (`ga-nd61y`, "input convoy for
  ga-04fau") and not a workflow-control convoy: `ga-7jam5` was created fresh
  with `gc convoy create` in this decomposition step and tracks only
  implementation beads.
- Recorded on workflow root `ga-j0wfd` as
  `gc.input_convoy_id=ga-7jam5` (drain contract) and
  `gc.build.implementation_convoy_id=ga-7jam5` (continuation reporting).

## Work Items

| ID | Title | Depends on | Requirements | Expected files |
| --- | --- | --- | --- | --- |
| ga-s66q5 | Bead completion foundation: prerequisite preflight, options, cache, merge | — | REQ-001, REQ-002, REQ-005, REQ-007, REQ-010 | `lisp/gascity-beads-completion.el` (new), `lisp/gascity.el`, `lisp/test/gascity-beads-completion-test.el` (new) |
| ga-yd8q4 | Prefix gate and city-wide bead completion table | ga-s66q5 | REQ-001, REQ-003, REQ-006, REQ-011 | `lisp/gascity-beads-completion.el`, `lisp/test/gascity-beads-completion-test.el` |
| ga-purg0 | Buffer wiring, terminal install, and clear/disable path | ga-yd8q4 | REQ-004, REQ-009, REQ-011 | `lisp/gascity-beads-completion.el`, `lisp/gascity-terminal.el`, `lisp/test/gascity-beads-completion-test.el` |
| ga-fnzy2 | Cache invalidation, offline reconciliation, and remote isolation | ga-purg0 | REQ-002, REQ-005, REQ-007 | `lisp/gascity-beads-completion.el`, `lisp/test/gascity-beads-completion-test.el` |
| ga-64qi9 | Document city-wide bead completion and NEWS entry | ga-fnzy2 | REQ-004, REQ-009, REQ-010 | `doc/gascity.texi`, `NEWS.md` |
| ga-mpkof | Full gate, live acceptance pass, and QA report | ga-64qi9 | REQ-008, REQ-009 | `docs/qa/2026-12-02-city-wide-bead-capf.md` (new) |

### Work item details

- **ga-s66q5 (WI-1, plan §1-4, §6, §8).** First verify the `be-4jmyf` API on
  the committed beads.el baseline (`beads-completion-issue-table-from`,
  `beads-completion-table-function`) and fail with a cross-repo blocker if it
  is absent. Then add the new module skeleton, soft require plus
  `gascity-beads-completion-prerequisite-ok-p`, the five custom options, the
  per-`(scope, store)` cache struct and origin table, city-store-first store
  enumeration, the single-flight async `bd list --all -n 0 --brief` refresh
  through `gascity-store`, and the `--prepare` / `--issues` / `--merge`
  split with deterministic city-store-first deduplication. Verification: ERT
  for prerequisite, merge, cache/TTL, single-flight, partial failure, origin
  scope, cold map, and no synchronous spawn.
- **ga-yd8q4 (WI-2, plan §5, §9).** Add the prefix allowlist gate
  (hyphenated tokens strictly gated by the map prefixes; bare tokens are a
  prefix in progress or a documented title-match path; nil map answers nil)
  and `gascity-beads-completion-table`, which delegates metadata and every
  candidate property to `beads-completion-issue-table-from` and returns an
  empty table when the gate rejects or no table exists. Verification: ERT for
  known/unknown/partial prefixes, title-match on and off, metadata
  delegation, cold map, and non-blocking table construction.
- **ga-purg0 (WI-3, plan §10, §11).** Add the install/apply/reinstall/clear
  path with permanent-local scope and map capture, the weak buffer registry,
  the `gascity-view-created-functions` and `after-change-major-mode-hook`
  install sites, and the `gascity-terminal--beads-integrate` call for attach
  buffers. Bind no terminal key and never enable `beads-completion-mode`.
  Verification: ERT for buffer-local table/CAPF, major-mode reinstall,
  direct install map resolution, no install outside a city, terminal keymap
  safety, and clear/disable.
- **ga-fnzy2 (WI-4, plan §6, §7, §11).** Register the live `bd` invalidation
  and eldoc clear-cache hooks, adopt newer store snapshots without duplicate
  reads, reconcile an offline-re-queued `fetching` entry, and prove that
  local, remote, and two-remote scopes keep separate entries and origins
  using the shared TRAMP `mock` fixture. Verification: ERT for invalidation,
  clear, snapshot adoption, offline reconciliation, and remote isolation.
- **ga-64qi9 (WI-5, plan §12 and Documentation check).** Document supported
  buffers, trigger key, terminal copy/edit-mode limitation, the enablement
  and TTL/title-match/retry/refill options, title matching, the `be-4jmyf`
  prerequisite, and cold-map behavior in `doc/gascity.texi`; add one
  `NEWS.md` `Unreleased` entry. Verification: `make -C doc` and
  `scripts/lint.sh`.
- **ga-mpkof (WI-6, plan Gate/Live acceptance).** Run `scripts/gate.sh`,
  `scripts/lint.sh`, and `make -C doc`; run the interactive
  `scripts/e2e-harness.sh` pass in a fresh tmux Emacs for the local city and
  `/ssh:localhost:~/bright-lights` (cross-rig, compose/detail, cold map,
  partial failure, terminal copy mode, remote cache isolation), record
  payload size and first-fill latency, and write
  `docs/qa/2026-12-02-city-wide-bead-capf.md`.

### Verification expectations (all items)

- Every item runs `scripts/gate.sh` (whole-package byte-compile with warnings
  as errors plus the whole ERT suite) and `scripts/lint.sh`; gc-boundary
  stubs use `cl-letf` on `gascity-store-fetch` / `gascity-store-get` or the
  reader, per the house convention.
- No item may add a synchronous `gc`/`bd` call on a render path, redisplay,
  timer, eldoc hook, or completion setup, and no item may edit beads.el.
- Commits cite the implemented plan section and requirement ids.

### Skipped work

None. Every plan implementation step (§13.1-§13.8) maps to a work item; no
plan element was dropped.

### Blocked work

None at decomposition time. The plan's hard prerequisite gate is exercised by
WI-1: if `be-4jmyf` is absent from the committed baseline, WI-1 fails with a
cross-repo blocker and the remaining items stay blocked. No work item waits
on anything outside this convoy.

## Coverage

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
| AC-1 | covered |
| AC-2 | covered |
| AC-3 | covered |
| AC-4 | covered |
| AC-5 | covered |
| AC-6 | covered |
| AC-7 | covered |
| AC-8 | covered |
| AC-9 | covered |
| AC-10 | covered |
