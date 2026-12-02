---
schema: gc.build.requirements.v1
workflow:
  id: ga-j0wfd
  formula: build-basic
methodology:
  pack: gascity
  name: build-basic
producer:
  formula: build-basic
  stage: requirements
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

# City-Wide, Rig-Aware Bead Completion-at-Point

**Target:** `ga-04fau` — City-wide, rig-aware bead CAPF built on beads.el completion.
**Prerequisite:** `be-4jmyf` — store-agnostic issue table plus CAPF table indirection in beads.el.
**Artifact root:** `/home/roman/workspace/gascity.el/plans/city-wide-bead-capf`
**Normalized requirements path:** `/home/roman/workspace/gascity.el/plans/city-wide-bead-capf/requirements.md`

## Problem Statement

gascity.el already knows the city's bead-id prefix → store map and uses it to
resolve `C-c b` and eldoc across every rig store and the city store. Completion
at point does not yet use that city-wide knowledge: `beads-completion-at-point`
is backed by beads.el's single-store completion cache, which is keyed by the
buffer's local store. In a gascity buffer, completing a `ga-`, `be-`, or `ec-`
id therefore offers only the ambient store's beads, and only when point happens
to sit in a buffer whose `default-directory` names that store.

Users need one completion table that spans the whole city: every rig's bead
store plus the city-level store, with beads.el's existing ID/title matching,
annotations, grouping, and status/priority ordering. The feature must be fast
and non-blocking, tolerate a slow or failing store, honour the city's real
prefix allowlist, and behave correctly for remote/TRAMP cities. It must reuse
beads.el's completion layer rather than fork its matcher, annotator, grouper,
or completion style.

## Requirements Coverage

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

## W6H

- **Who:** Emacs users working in a Gas City through gascity views, mail
  compose, agent/session detail, and agent tmux attach buffers.
- **What:** A city-wide, rig-aware `completion-at-point` for bead IDs that
  aggregates candidates from every store in the city and delegates detection,
  matching, annotation, grouping, and styling to beads.el.
- **When:** When the user invokes completion at point on a partial bead ID in a
  gascity-owned buffer, and when the city's stores need an asynchronous refresh
  after their cache TTL expires.
- **Where:** In gascity view buffers (vui dashboards, tabulated lists, agent and
  session detail), mail compose drafts, and gascity tmux attach buffers —
  local and remote cities alike.
- **Why:** To make bead references completable without remembering which rig
  owns a prefix, without opening the wrong store, and without leaving Emacs or
  blocking the command loop.
- **How:** Add a gascity completion module that reuses the city prefix → store
  map and gascity's async payload store to read each store's bead list, caches
  the merged issue objects per city/store with a TTL, and installs a
  buffer-local `beads-completion-table-function` that calls
  `beads-completion-issue-table-from` over the merged list.

## User Stories

- **US-1:** As a gascity user, I can type a partial bead ID in a city view and
  complete it against every bead store in the city, not only the store that
  owns the buffer's directory.
- **US-2:** As a user completing an ID, I see beads.el's familiar title-aware
  matching, status grouping, and annotations, so city-wide completion feels
  identical to single-store beads completion.
- **US-3:** As a user composing mail or viewing an agent, I can complete a bead
  ID from another rig without leaving the buffer or manually changing
  `default-directory`.
- **US-4:** As a user on a slow remote city, completion returns promptly from
  cached data and refreshes in the background; one unavailable store does not
  blank the whole candidate list.
- **US-5:** As a user working in an agent's live tmux attach buffer, normal
  terminal input is never broken, and bead completion works where terminal
  copy/edit semantics allow it.

## Technical Stories

- **TS-1 — City aggregation.** Reuse the city's canonical prefix → store map
  (`gascity-beads-eldoc--map`, `gascity-beads-eldoc-store-for-id`,
  `gascity-beads--city-store`, `gascity-beads--rig-path`) to enumerate every
  rig store plus the city store for the captured city. Do not invent a second
  prefix-to-store resolver.
- **TS-2 — Async per-store reads.** For each store, start one asynchronous
  bead-list read through gascity's payload store, requesting all issues
  (including closed ones) from that store. Reads must run on the city's host,
  never synchronously on render, redisplay, timers, or completion setup.
- **TS-3 — Cache and refresh.** Cache decoded `beads-issue` objects per city and
  store directory with a configurable TTL. Serve cached candidates immediately.
  Refresh stale entries asynchronously; deduplicate in-flight refreshes and
  bound retry frequency after failures.
- **TS-4 — Table composition.** Convert successfully read store payloads into
  `beads-issue` objects and merge them into one list. Build the completion
  table with `beads-completion-issue-table-from`, so beads.el owns candidate
  properties, sorting, matching, annotation, grouping, and the
  `beads-issue-title` completion style.
- **TS-5 — Buffer wiring.** Install the aggregator as the buffer-local
  `beads-completion-table-function` and ensure `beads-completion-at-point` is
  present in `completion-at-point-functions` in the supported gascity buffers.
  Install it from the existing view-created / attach install path so every
  view and terminal buffer gets the same contract and survives major-mode
  changes.
- **TS-6 — Prerequisite contract.** Build against `be-4jmyf`:
  `beads-completion-issue-table-from (issues)` and the buffer-local
  `beads-completion-table-function` indirection. If that contract is not on
  the implementation baseline, stop and report the cross-repo blocker; do not
  copy or reimplement beads.el's completion machinery in gascity.el.

## Behavior Requirements

- **REQ-001 — City-wide candidates.** Completing a partial ID in a gascity
  buffer must offer beads from the city store and from every usable rig store
  in the city, combined into one completion table. A store that fails or is
  slow must not prevent candidates from other stores appearing.
- **REQ-002 — Rig-aware identity and deduplication.** Candidate IDs must remain
  associated with the store that produced them. If the same ID appears in more
  than one store's payload, the table must expose it once without losing the
  owning store or corrupting annotations.
- **REQ-003 — Reuse beads.el exclusively.** Detection comes from
  `beads-completion-at-point`; candidates come from
  `beads-completion-issue-table-from`; matching, annotations, grouping, style,
  and status/priority sorting remain beads.el's. gascity.el must add no
  competing matcher, annotator, group function, or sorter.
- **REQ-004 — Supported buffer surfaces.** Bead completion must be available in
  gascity vui views, tabulated views, agent/session detail, mail compose, and
  gascity tmux attach buffers. In terminal buffers, the implementation must not
  intercept or break normal terminal input; the copy/edit-mode limitation and
  the way to invoke completion there must be documented.
- **REQ-005 — Non-blocking cache and refresh.** Completion must answer from
  cached data when available and start at most one asynchronous refresh per
  store. No `gc` or `bd` subprocess may be started synchronously from
  completion setup, a render path, redisplay, a timer, or an eldoc hook. Cache
  entries must expire after a configurable TTL and must retain the last good
  data when a refresh fails.
- **REQ-006 — Prefix allowlist and cold-map honesty.** Only the city's real
  bead-id prefixes may trigger completion. While the city's prefix map is
  cold, completion must not fall back to the ambient `default-directory` store;
  it should return no candidates (or an explicit pending state through the
  existing completion UI) and let the asynchronous map fill complete. This
  mirrors `gascity-bead-show-at-point`'s cold-map behavior.
- **REQ-007 — Remote cities.** For a TRAMP/remote city, per-store reads must be
  issued on the city's host, store paths must be localized exactly as eldoc
  and gascity bead actions already do, and caches must be keyed so two cities
  on one host (and a local versus remote city) never share candidates.
- **REQ-008 — Test and gate coverage.** The implementation must include unit
  tests for multi-store aggregation, per-store cache/TTL behavior, cold-map
  deferral, partial store failure, prefix filtering, deduplication, CAPF/table
  wiring, and terminal-buffer safety. `make check` and `make lint` must pass,
  and the CI matrix must be green.
- **REQ-009 — Documentation and live acceptance.** User-facing documentation
  must explain where city-wide bead completion works, how to trigger it, the
  terminal limitation, and any customization (TTL and enablement). The feature
  must be exercised interactively from a gascity view and from the mayor/agent
  tmux attach buffer, not merely through mocked ERT.
- **REQ-010 — Prerequisite gating.** The feature depends on `be-4jmyf`. If the
  prerequisite API is absent from the implementation baseline, the work must
  block and report the cross-repo dependency rather than reimplementing the
  completion layer locally.
- **REQ-011 — Preserve existing behavior.** Outside gascity-owned buffers, and
  in gascity buffers before a city map or store cache is warm, beads.el's
  existing single-store completion behavior must remain unchanged. Enabling
  city-wide completion must not force a global completion mode onto unrelated
  buffers.

## Example Mapping

### Rule: A partial city prefix completes across stores

- **Example:** Point is in the gascity session list and the user types `ga-`.
- **Given:** The city map knows `ga` → the gascity.el rig store and the city
  store has a bead `city-1`.
- **When:** The user invokes `completion-at-point`.
- **Then:** The candidate list includes the rig store's `ga-*` beads and the
  city store's beads, annotated and grouped by beads.el.

### Rule: Title matching remains beads.el's

- **Example:** The user types a word from a bead title rather than its ID.
- **Given:** The city-wide table is warm and contains that bead.
- **When:** The user completes with the `beads-issue-title` style active.
- **Then:** The bead is offered through beads.el's existing ID-or-title matcher
  and the gascity code has not reimplemented the match.

### Rule: One failing store does not blank the list

- **Example:** A remote rig store is offline while the city store answers.
- **Given:** A warm cache with the city store's issues and a failed refresh for
  the remote rig.
- **When:** The user invokes completion.
- **Then:** City-store candidates are offered, the failure is logged or
  reported non-fatally, and the remote store's last good candidates remain if
  one existed.

### Rule: Cold map never opens the ambient store

- **Example:** The first command in a freshly opened view is completion on a
  partial `ga-` ID.
- **Given:** The city's prefix map has not landed yet.
- **When:** Completion is invoked.
- **Then:** No ambient-directory store is queried or offered; the asynchronous
  map/store fill starts and completion stays empty until the map is ready.

### Rule: Terminal input stays intact

- **Example:** Point is in an agent tmux attach buffer in live terminal mode.
- **Given:** The attach buffer has city-wide bead wiring installed.
- **When:** The user types ordinary terminal keystrokes and tmux shortcuts.
- **Then:** Those keys reach the terminal unchanged; completion is available
  only through the documented copy/edit-mode workflow.

## Acceptance Criteria

- **AC-1:** From a gascity view whose `default-directory` is the city root,
  completing a valid city prefix lists matching beads from the owning rig store
  or stores together with the city store in one table, using beads.el's
  annotations and status grouping.
- **AC-2:** From a gascity view whose `default-directory` is one rig, completing
  a prefix owned by a different rig still offers that other rig's beads.
- **AC-3:** Completing the same partial ID in a mail compose draft and in an
  agent/session detail buffer produces the same city-wide candidate set as the
  view does.
- **AC-4:** A cold city map produces no ambient-store candidates, starts no
  synchronous subprocess, and starts the asynchronous map/store fill.
- **AC-5:** A failing or delayed store does not block or corrupt the other
  stores' candidates; a subsequent refresh can heal the failed store.
- **AC-6:** Prefixes absent from the city map do not trigger city-wide
  candidate lookup, and candidates are deduplicated when stores overlap.
- **AC-7:** Candidate sorting, title-aware matching, annotation text, group
  labels, and completion style are demonstrably beads.el's implementation;
  review finds no forked copies in gascity.el.
- **AC-8:** Unit tests cover aggregation, cache/TTL, cold map, partial failure,
  prefix filtering, deduplication, and buffer wiring; `make check`,
  `make lint`, and the CI matrix pass.
- **AC-9:** Documentation identifies the supported buffers, the trigger key,
  the terminal copy/edit-mode limitation, the TTL option, and the prerequisite
  beads.el version/commit.
- **AC-10:** A recorded live pass exercises completion from a real gascity view
  and from the mayor/agent tmux attach buffer against a real city, including a
  remote/TRAMP city when the change touches remote invocation paths.

## Out Of Scope

- Changes to the Go `gc` CLI or to beads.el itself; `be-4jmyf` is a separate
  cross-repo dependency.
- A new completion UI, minibuffer framework, matcher, annotator, grouper, or
  sorting policy inside gascity.el.
- Aggregating beads across multiple *cities* on one host; only the current
  city's stores are in scope.
- Completion for non-bead tokens (rig names, session IDs, agents, formulas) in
  gascity buffers.
- A global change to `beads-completion-mode` behavior or to unrelated Emacs
  buffers.
- Making completion itself perform a synchronous `gc`/`bd` read or a TRAMP
  round trip on the command loop.
- Editing or closing beads in the completion UI; completion only returns IDs.

## Open Questions

- **OQ-1:** Should city-wide bead completion be always-on in gascity-owned
  buffers, or opt-in through a minor mode or customization? The recommended
  default is always-on where IDs are useful, with a user option to disable it.
- **OQ-2:** Should the default TTL match `gascity-beads-eldoc-map-ttl` (600 s),
  use a shorter completion-specific value, or share one city cache TTL? The
  plan should pick one and document the trade-off.
- **OQ-3:** In a live terminal buffer, is the correct ergonomics to enable
  completion only in the backend's copy/edit mode, or also while the terminal
  is live? The plan must document the chosen behavior and verify no keystroke
  capture regression.
- **OQ-4:** When the same bead ID appears in more than one store, should the
  table keep the first store in city-map order or prefer the city store? The
  plan should choose a deterministic rule and test it.
- **OQ-5:** Should closed beads be included by default in city-wide completion,
  as beads.el's single-store completion does, or filtered to open work? The
  feature description says to read `--all`; the plan should confirm that
  consistency with beads.el is intended.
