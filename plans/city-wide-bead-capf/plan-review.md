---
schema: gc.build.review.v1
workflow:
  id: ga-j0wfd
  formula: build-basic
methodology:
  pack: gascity
  name: build-basic
producer:
  formula: build-basic
  stage: plan-review
  attempt: 1
status: approved
trace:
  upstream:
    - path: /home/roman/workspace/gascity.el/plans/city-wide-bead-capf/implementation-plan.md
      hash: sha256:4dd01ad3a2177fb610862efef331b8a18ae12e5f1a810ceb5a74d9c480bbc313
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

# Plan Review: City-Wide, Rig-Aware Bead Completion-at-Point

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

## Verdict

**Approved for decomposition after in-place revisions.** Five plan defects
would have produced contradictory or unsafe implementation guidance; they
were fixed in the plan before this note was written. One cross-repo
prerequisite was re-verified and is now committed in the sibling beads.el.
Two residual risks (payload cost and global-hook scope) are recorded in the
plan and must be exercised in the live acceptance pass.

This review followed the built-in Gas City `design-review` flow: the plan
was checked against the actual gascity source, the beads.el source, the
store/event routing tables, and the repository conventions before any
finding was accepted.

## What was verified (not taken on faith)

- **Plan API names exist and have the stated shapes.** `gascity-beads-eldoc`
  defines the map struct (`scope`, `city`, `stores`, `prefixes`,
  `fetched-at`, `stale`, `fetching`, `failed-at`), the pure resolver
  `gascity-beads-eldoc--store-for`, the buffer snapshot rule
  `gascity-beads-eldoc--buffer-map`, the install path
  `gascity-beads-eldoc-install`, the invalidation hooks, and
  `gascity-beads-eldoc-clear-cache-functions`.
- **The store contract matches the plan.** `gascity-store-fetch` takes
  `(args callback &optional errback &key dir lines loader force max-age
  buffer)`; `gascity-store-get` returns the snapshot with `:data`,
  `:stale`, `:pending`, `:timed-out`, `:offline`, `:fetched-at`, and
  `:updated-at`; `gascity-store` is the only async read path. The `bd` TTL
  is 15 s; `gascity-store-event-routes` maps `bead.` and `convoy.` events
  to the `bd` kind.
- **The payload decoder is usable as written.** `gascity-section-beads`
  accepts either a bare vector or an `issues` object, and
  `gascity-domain-decode-list 'beads-issue` is the same reflective decode
  path used elsewhere. `gascity-runs.el` already proves
  `bd list --all -n 0 --brief` is a valid store read.
- **Buffer routing is real.** `gascity-compose` creates its buffer through
  `gascity-view-get-buffer-create`, so the view-created hook covers mail
  compose, views, tabulated lists, and detail buffers.
  `gascity-terminal--beads-integrate` is the attach install site and
  currently calls `gascity-beads-eldoc-install`.
- **The beads.el contract is real and now committed.** The sibling
  `~/workspace/beads.el` is at `95f877f2` (`feat(completion):
  store-agnostic issue table and CAPF table indirection (be-4jmyf)`), with
  `beads-completion-issue-table-from` and the buffer-local
  `beads-completion-table-function` present in that revision.
  `beads-completion-at-point` requires a 2+ character token, calls the table
  function with zero arguments, and returns the CAPF list. The table builder
  owns metadata, annotation, grouping, title matching, and status/priority
  sorting, exactly as the plan delegates them.
- **Remote keying and localization claims hold.** `gascity-remote-canonical-dir`
  is the package's one canonicalizer; map stores are localized at fill
  time; `gascity-store-fetch` with a TRAMP-qualified `:dir` uses the
  existing host scheduler.

## Findings and dispositions

### F-1 (required, fixed) — Title matching was impossible under the strict prefix gate

Requirements US-2, the title-matching example rule, and AC-7 require a bare
word from a title to complete through `beads-issue-title`. The draft §5
accepted only tokens whose first segment was a known prefix, or a bare token
that was a prefix in progress; a word like `cursor` was rejected, so the
required title behavior could never run.

**Fix applied.** §5 now distinguishes ID-shaped tokens (containing `-`) from
bare tokens. Hyphenated tokens are strictly prefix-gated, so `zz-` starts no
lookup. Bare tokens pass as a prefix in progress or, failing that, as a
documented title-match path, controlled by the new
`gascity-beads-completion-title-match` option (default t). The plan records
the REQ-006 interpretation explicitly and adds test 14 plus a strict-mode
assertion in test 6. No path reads an ambient store.

### F-2 (required, fixed) — §8 called the helpers pure while §7 required side effects

The draft described snapshot adoption, stale marking, and refresh starts as
part of "every table request" (§7), then called `--issues` and `--merge`
pure helpers (§8). An implementer could not satisfy both.

**Fix applied.** §8 now defines `gascity-beads-completion--prepare` as the
one effectful reconciliation helper, `--issues` as its effectful table-path
wrapper, and `--merge` as the pure `(ISSUE . STORE)` merge. §7's side
effects are attributed to `--prepare`.

### F-3 (required, fixed) — The origin side table was keyed only by id

`gascity-beads-completion--origins (id -> store)` would let two cities on
one host, or a local and a remote city, overwrite each other's origin for
the same bead id — exactly the isolation REQ-007 requires.

**Fix applied.** The table is now keyed by `(scope . id)`, is cleared with
the entry cache, and test 11 asserts independent origin entries across
remote scopes.

### F-4 (required, fixed) — Attach/standalone installs relied on eldoc's snapshot

The draft's `--apply` read `gascity-beads-eldoc--buffer-map` without
capturing a completion-local map. In a terminal attach buffer whose
`default-directory` is a polecat worktree outside the city, a direct
completion install (or a test that does not run the eldoc installer) would
fall back to the ambient directory rather than the captured city.

**Fix applied.** The installer now captures a permanent-local
`gascity-beads-completion--map` alongside `--scope`, and `--apply` prefers
the captured completion map when its scope matches, falling back to the
eldoc snapshot only when no completion snapshot exists. This makes the
installer standalone-safe and preserves the eldoc contract when both run.

### F-5 (required, fixed) — An offline re-queue could leave `fetching` stuck forever

`gascity-store` deliberately does not report an unreachable host to the
errback; the read stays queued. A completion entry that set `fetching` t
would then never clear it, permanently disabling retries for that store.

**Fix applied.** §6 now reconciles on the next table request: if the entry
says `fetching` but `gascity-store-get` no longer reports `:pending`, clear
`fetching`, keep the last good issues, and treat the store as failed. Test
12 covers the reconciliation.

### F-6 (verified, resolved) — `be-4jmyf` prerequisite is committed

The draft correctly treated a missing prerequisite as a hard block, but it
said the API was uncommitted in the sibling worktree. Re-checked at review
time: the be-4jmyf change is committed at `95f877f2`, and both required
symbols are present in that revision. The plan now records the commit and
keeps the implementation preflight (verify the committed CI baseline, not a
worktree-only state) as a hard gate.

### F-7 (recorded risk) — `--brief` does not make an unfiltered `--all` read small

The draft said `--brief` "keeps the payload small." `gascity-runs.el`
records an unfiltered `--all` read of emacs-city as 3.4 MB of mostly wisps,
versus 15 kB for its two filtered reads. Completion needs every candidate,
so the first fill can be large and slow over TRAMP. The plan now records
this as a measured risk, requires payload-size and first-fill-latency data
in the live acceptance report, and names the documented fallback
(opt-in-by-default) rather than silently filtering candidates server-side.

### F-8 (note) — Decomposition boundaries

The plan's implementation order now separates the pure table/merge work
(steps 2-4) from the global-hook and buffer-state work (steps 5-6), and
explicitly permits decomposition to split steps 2-4 into independently
testable items (cache/scheduler, merge/origin, table/prefix gate). This is
sufficient for the task-decomposer to create coherent implementation beads;
no additional plan section is required.

## Implementation readiness pass

- **Requirements traceability.** The plan's coverage table and front matter
  carry REQ-001..REQ-011; the acceptance-mapping table maps every requirement
  to an automated test and/or a live pass. REQ-003 now includes the title
  test (14); REQ-010 includes the committed-baseline preflight; REQ-009
  includes the manual, `NEWS.md`, and QA report.
- **Task boundaries.** Steps 2-4 produce one new module with focused ERT
  proof; steps 5-6 add global hooks and cache clearing; step 7 is
  documentation; step 8 is the gate. Each can become a clear implementation
  bead. The decomposition note prevents an oversized "module skeleton" item.
- **Test commands.** The plan names the focused ERT suite and the full
  quality gate: `scripts/gate.sh`, `scripts/lint.sh`, `make -C doc`, and the
  interactive `scripts/e2e-harness.sh` pass against both the local city and
  `/ssh:localhost:~/bright-lights`.
- **Risk.** The prerequisite baseline, payload/latency cost, global hook
  reach, title-match cost, and rollback path are explicit. No data migration
  or public file format is involved.

## Residual gates for implementation

1. Verify the CI/build beads.el baseline contains `95f877f2` (or a
   descendant) before adding the module. If it does not, close the step
   blocked with the cross-repo reason; the soft load guard is not a
   substitute.
2. Record measured per-store payload size and first-fill latency in
   `docs/qa/2026-12-02-city-wide-bead-capf.md`. If the cost is unacceptable,
   make the feature opt-in by default in the manual rather than adding a
   candidate-dropping filter.
3. Confirm the live terminal pass: ordinary tmux keys reach the pty
   unchanged, and completion is reached only from the backend's copy/edit
   mode.

No open questions remain for decomposition; F-1 through F-5 are resolved in
the revised plan, F-6 is a verified prerequisite, and F-7 is a recorded
acceptance measurement.
