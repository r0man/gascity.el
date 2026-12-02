---
schema: gc.build.plan.v1
workflow:
  id: ga-j0wfd
  formula: build-basic
methodology:
  pack: gascity
  name: build-basic
producer:
  formula: build-basic
  stage: plan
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
---

# City-Wide, Rig-Aware Bead Completion-at-Point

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

Add a gascity-owned completion module that makes `completion-at-point` on a
partial bead id span the whole city: the city store plus every rig store the
city's prefix map knows. The module does not implement a matcher, annotator,
grouper, sorter, or completion style. It reuses beads.el's
`beads-completion-at-point` and `beads-completion-issue-table-from` (the
`be-4jmyf` contract) and composes the candidate list from the existing
per-city prefix -> store map in `gascity-beads-eldoc` and the existing
asynchronous payload store in `gascity-store`.

The result is a new optional module `lisp/gascity-beads-completion.el`,
installed only in gascity-owned buffers, with:

- one asynchronous `bd list --all -n 0 --brief` read per store, deduplicated
  and scheduled on the city's host by `gascity-store`;
- a per-`(city scope, store)` cache of decoded `beads-issue` objects with a
  configurable TTL, stale-while-revalidate, and a bounded retry delay;
- a completion table that delegates every candidate property, annotation,
  grouping, matching, and sorting decision to beads.el;
- a prefix allowlist derived from the city map, so an unknown prefix never
  opens the ambient `default-directory` store;
- deterministic, documented deduplication when two stores carry the same id;
- buffer wiring that survives major-mode changes and covers views, mail
  compose, agent/session detail, and tmux attach buffers without a global
  completion mode.

The plan is deliberately biased toward composition: gascity already solved
city scoping (`gascity-beads-eldoc`), asynchronous reads, remote scheduling,
and cache invalidation (`gascity-store`). The new code is the glue that
joins those existing pieces to beads.el's completion layer.

## Current System

### The city prefix -> store map

`lisp/gascity-beads-eldoc.el` owns the city's one prefix -> bead-store map.
It is keyed by `gascity-context-scope-key` (a TRAMP-qualified city root), is
filled asynchronously from one `gc rig list`, and exposes:

- `gascity-beads-eldoc-map` / `gascity-beads-eldoc--buffer-map` — the city's
  map, with cold-start fill and stale-while-revalidate;
- `gascity-beads-eldoc-store-for-id` — the pure per-id resolver;
- `gascity-beads-eldoc-map-ready-p` — whether a nil resolver answer is final;
- `gascity-beads-eldoc-install` — the one install path for view and attach
  buffers, including the permanent-local captured scope and the cold
  deny-all prefix sentinel;
- invalidation hooks on `gascity-live-invalidate-functions`,
  `gascity-beads-eldoc-clear-cache-functions`, and completed rig actions.

Its map struct already carries everything the completion module needs:
`scope`, `city`, `stores` (an ordered alist of prefix -> localized store
directory), `prefixes`, and refresh bookkeeping. Store directories are
localized for the city's host once, at fill time, so using them never
touches TRAMP.

### The payload store

`lisp/gascity-store.el` is the only async read path. `gascity-store-fetch`
answers from a fresh entry, joins an in-flight read, or schedules one on the
host's read lane. It handles local and remote cities, the per-process
deadline, offline backoff, in-flight deduplication, and last-good payload
retention. `gascity-store-get` returns an entry snapshot without spawning;
the snapshot carries `:data`, `:fetched-at`, `:updated-at`, `:stale`,
`:pending`, `:timed-out`, and `:offline`.

Existing reads confirm the `bd list` shape needed here:
`gascity-runs.el` uses `("bd" "list" "--all" "-n" "0" "--brief" ...)` for
run beads and documents that `--brief` omits only free-form fields
(description, design, acceptance criteria, notes, payload, waiters). The
completion candidate needs id, title, status, priority, and issue type, all
of which `--brief` retains.

### beads.el completion

`beads.el`'s `beads-completion.el` provides:

- `beads-completion-at-point` — detects a 2+ character id-shaped token and
  calls the buffer-local `beads-completion-table-function`;
- `beads-completion-table-function` — the `be-4jmyf` indirection, a
  `defvar-local` whose default is the single-store table;
- `beads-completion-issue-table-from` — builds a table over a caller-supplied
  list of `beads-issue` objects, with beads.el's ID/title candidate
  properties, `beads-issue-title` matching, annotation, grouping, and
  status/priority sorting;
- `beads-completion-mode` — a global minor mode that gascity must not use,
  because it would install beads completion in every buffer.

The `be-4jmyf` API is present in the sibling `~/workspace/beads.el`
checkout used by this build and is committed there (`95f877f2`, the
`be-4jmyf` commit of `lisp/beads-completion.el`, its test file, and
`NEWS.md`). The implementation stage must still verify that the committed
beads.el baseline used by CI contains both symbols before writing gascity
code. If the CI baseline pins an older revision, the correct outcome is a
blocked cross-repo report, not a local reimplementation of the completion
layer (REQ-010).

### What is missing

`gascity-beads-eldoc` wires bead eldoc and `C-c b`; it does not install a
completion table. `beads-completion-at-point` is not in gascity buffers
unless the user enables the global `beads-completion-mode`, and even then it
reads only the buffer's local store. There is no cache of per-store issue
lists, no city-wide merge, no prefix filter for completion, and no
terminal-buffer completion path.

## Proposed Implementation

### 1. New module and load order

Add `lisp/gascity-beads-completion.el` and load it from `lisp/gascity.el`
after `gascity-beads-eldoc` and before the view modules that create buffers:

```elisp
(require 'gascity-beads-eldoc)
(require 'gascity-beads-completion)
(require 'gascity-tabulated)
```

The module requires:

```elisp
(require 'cl-lib)
(require 'subr-x)
(require 'beads-completion nil t) ; be-4jmyf contract, soft so old beads still loads
(require 'gascity-context)
(require 'gascity-domain)
(require 'gascity-section)
(require 'gascity-store)
(require 'gascity-beads-eldoc)
```

The soft require plus an explicit
`gascity-beads-completion-prerequisite-ok-p` predicate keeps gascity
loadable against an older beads.el while making the missing prerequisite
visible. The install path no-ops and logs one line when the predicate is
nil. An ERT test asserts the predicate is true in the supported build, so
CI fails loudly instead of silently dropping the feature. This is the
runtime face of REQ-010; the implementation stage still stops and reports
if the baseline checkout lacks the API.

### 2. Options

```elisp
(defcustom gascity-beads-completion-enabled t
  "Enable city-wide bead-id completion in gascity-owned buffers.
Nil removes the completion wiring from gascity buffers; it never enables
or disables beads.el's global completion mode."
  :type 'boolean
  :group 'gascity)

(defcustom gascity-beads-completion-title-match t
  "Allow bare tokens to match bead titles, not only id prefixes.
When non-nil, a token without a hyphen that is not a known prefix in
progress is still offered to beads.el's `beads-issue-title' matcher, so
typing a word from a title works as it does in beads.el.  Nil makes the
table strictly prefix-gated: only an id-shaped token whose prefix is in
the city map, or a partial known prefix, triggers a lookup.  Candidates
always come only from the city map's stores either way; this option
never enables an ambient-store read."
  :type 'boolean
  :group 'gascity)

(defcustom gascity-beads-completion-ttl 300
  "Seconds a per-store completion issue cache stays fresh.
Past it candidates are still served while one asynchronous refresh runs.
Shorter than `gascity-beads-eldoc-map-ttl' because completion includes
closed beads and answers user keystrokes; longer than the store's `bd'
TTL so a completion invocation does not re-read a large store."
  :type 'integer
  :group 'gascity)

(defcustom gascity-beads-completion-refill-min-interval 30
  "Minimum seconds between two event-driven completion cache refreshes."
  :type 'integer
  :group 'gascity)

(defcustom gascity-beads-completion-retry-delay 60
  "Seconds after a failed store read before completion retries it.
The store's last good payload keeps serving meanwhile."
  :type 'integer
  :group 'gascity)
```

These answer OQ-1 and OQ-2: always-on in gascity buffers, disable with a
custom option (no global mode), and a 300 s completion TTL that is a
deliberate middle ground between freshness and the cost of an `--all`
read.

### 3. Per-`(scope, store)` cache

Define a struct and one global table:

```elisp
(cl-defstruct (gascity-beads-completion--entry
               (:constructor gascity-beads-completion--entry-create))
  scope        ; gascity-context-scope-key
  store        ; localized store directory
  issues       ; decoded beads-issue objects, or nil
  fetched-at   ; float-time of the last successful decode
  store-at     ; the store snapshot's :updated-at used for this decode
  (stale nil)  ; serve issues, refresh when a request arrives
  (fetching nil)
  (failed-at 0))

(defvar gascity-beads-completion--entries (make-hash-table :test 'equal)
  "Map from (SCOPE . CANONICAL-STORE) to a completion cache entry.")
```

The key uses the map's `gascity-context-scope-key` plus
`gascity-remote-canonical-dir` of the localized store directory. The scope
already embeds the city root and its TRAMP prefix, and the store directory
embeds the method and host, so a local and a remote city, and two cities on
one host, can never share candidates (REQ-007). The module also stamps each
decoded issue with its origin in a side table
`gascity-beads-completion--origins` keyed by `(scope . id)` -> store for
deterministic deduplication and test assertions; the scope in the key is
required so the same id in a local and a remote city (or two cities on one
host) can never overwrite one another's origin.  It does not mutate the
`beads-issue` objects.  `gascity-beads-completion-clear-cache` clears this
table together with the entry table.

### 4. Enumerating a city's stores

Add a pure helper:

```elisp
(defun gascity-beads-completion--stores (map)
  "Return MAP's city store first, then its rig stores, deduplicated.")
```

- Read the map's `stores` alist (already localized, already in `gc rig
  list` order).
- Resolve the city root store with `(gascity-beads--city-store
  (gascity-beads-eldoc--map-city map))`; put it first when it is not
  already present.
- Deduplicate by `gascity-remote-canonical-dir`, preserving the first
  occurrence. This is not a second prefix resolver; it only orders and
  deduplicates the map's own directories, plus the city root store the
  requirements name explicitly.
- A cold map (`nil` or no `fetched-at`) returns nil. The table path then
  returns no candidates; `gascity-beads-eldoc--buffer-map` has already
  started the one asynchronous map fill. No store is read and no ambient
  `default-directory` is consulted (REQ-006).

### 5. Allowed-prefix gate

Add:

```elisp
(defun gascity-beads-completion--allowed-string-p (map string)
  "Non-nil when STRING is a token this city's table may answer for.")
```

- `string` is the CAPF token from `beads-completion-at-point`.  A nil MAP
  first answers nil, before any prefix or store is consulted; the cold-map
  path has already started the one map fill.
- If `string` contains `-`, it is an ID attempt: the text before the first
  `-` must be a member of `(gascity-beads-eldoc--map-prefixes map)`;
  otherwise the answer is nil.  An unknown prefix therefore returns nil
  before any store read starts, so `zz-` never triggers a city-wide lookup
  (REQ-006, AC-6).
- If `string` has no `-`, at least one map prefix that starts with `string`
  means the user is still typing a known prefix, and the token passes.
- If no map prefix starts with the bare token, the token is a title-match
  attempt, not an ID attempt.  It passes when
  `gascity-beads-completion-title-match` is non-nil; that is the option that
  preserves beads.el's `beads-issue-title` matching (US-2, AC-7).  With the
  option nil, the token is rejected and only prefix-shaped input triggers a
  lookup.  A title-match token still reads only the city map's stores; it
  never opens the ambient store (REQ-006's actual prohibition).
- This is scoping, not matching: once the gate passes, the table delegates
  to beads.el and gascity adds no competing matcher.  The gate is also the
  reason a title word can be expensive on a cold-ish store: the first
  invocation starts the same per-store refreshes an ID token would, and the
  user may need one re-invocation after the callbacks land.
- `REQ-006`'s wording ("only the city's real bead-id prefixes may trigger
  completion") is read as a rule about ID-shaped tokens.  The requirements
  separately require title matching, and gascity cannot satisfy both a
  strict prefix gate and a title word that contains no prefix.  The plan
  resolves the conflict explicitly: hyphenated tokens are strictly gated;
  bare tokens are either a prefix in progress or a documented title-match
  path.  Never enabling an ambient-store read is preserved for both.

### 6. Asynchronous per-store reads

The read args are:

```elisp
(defconst gascity-beads-completion--args
  '("bd" "list" "--all" "-n" "0" "--brief"))
```

`--all` includes closed beads, matching beads.el's single-store completion
behavior (OQ-5 confirmed); `--brief` keeps the payload small because
completion needs only id, title, status, priority, and type. For each store
directory:

```elisp
(defun gascity-beads-completion--refresh (entry)
  "Start at most one asynchronous read for ENTRY.")
```

- Return at once if `fetching` is non-nil or the last failure is younger
  than `gascity-beads-completion-retry-delay`.
- Set `fetching` t, then call
  `gascity-store-fetch` with the args above and `:dir` the entry's store.
- On success, decode with `gascity-domain-decode-list 'beads-issue` over
  `(gascity-section-beads payload)`, set `issues`, `fetched-at` to
  `(float-time)`, `store-at` to the store entry's `:updated-at`, clear
  `fetching`, `stale`, and `failed-at`.
- On failure, clear `fetching`, set `failed-at`, keep the previous `issues`
  (stale-while-revalidate), and log one `gascity--log 'error` line.
  Failures do not reject the whole completion; other stores still answer
  (REQ-001, REQ-005, AC-5).
- An unreachable host is the one failure `gascity-store` deliberately does
  not report: the read is re-queued and the errback may never fire.  On the
  next table request, if an entry still says `fetching` but
  `gascity-store-get` no longer reports `:pending`, clear `fetching` and
  treat the entry as failed (keeping its last good `issues`).  This is the
  reconciliation that prevents an offline transition from wedging the cache
  forever; it is also why the entry's `store-at`/snapshot check, not only
  the callback, is authoritative.
- The read goes through the store's scheduler, so it runs on the city's
  host, joins an in-flight identical read, respects the per-process
  deadline, and never blocks the command loop.

No `gascity-reader-read`, `process-file`, or synchronous `bd`/`gc` call is
added anywhere in this module.

### 7. Cache synchronization and invalidation

On every table request, before using an entry, read the underlying store
snapshot with `gascity-store-get` (pure, no spawn):

- If the snapshot's `:updated-at` is newer than the entry's `store-at`, a
  read already happened for another reason (a view, an invalidation, a
  live event). Decode that snapshot into the entry instead of starting a
  second read.
- If the snapshot is `:stale` or the entry is past
  `gascity-beads-completion-ttl`, mark the entry stale and start one
  bounded refresh. The stale issues keep serving until the refresh lands.
- If no snapshot exists, the entry is cold; start a read when allowed.

Register invalidation:

- `gascity-beads-completion--invalidate` on
  `gascity-live-invalidate-functions`: when KINDS are `all` or contain
  `bd`, mark the city's entries stale (respecting
  `gascity-beads-completion-refill-min-interval`). This mirrors the existing
  eldoc map invalidation and makes bead events refresh completion on the
  next invocation without a timer or a poll.
- `gascity-beads-completion-clear-cache` on
  `gascity-beads-eldoc-clear-cache-functions`: drop every entry, because
  the map that named the stores is gone.
- Completed bead actions invalidate the store's `bd` entries; the
  snapshot-newer check above adopts their data on the next completion.

### 8. Merge and deduplicate

Add one effectful preparation helper and the merge helpers it feeds:

```elisp
(defun gascity-beads-completion--prepare (map)
  "Reconcile MAP's store entries with the store snapshots.
Adopt a newer snapshot, mark expired or stale entries, and start at most
one asynchronous refresh per store.  Returns nil for a cold MAP.")

(defun gascity-beads-completion--issues (map)
  "Prepare MAP's entries, then return the merged, de-duplicated issues.
This is the table path; it may start asynchronous reads and is therefore
not a pure helper.")

(defun gascity-beads-completion--merge (entries)
  "Merge ENTRIES' issues, returning one (ISSUE . STORE) pair per id.
Pure: no cache mutation, no origin recording, no refresh.")
```

- `gascity-beads-completion--prepare` owns all of section 7's side
  effects.  Section 7 previously described them as part of "every table
  request" while calling the helpers pure; this split removes that
  contradiction.  `--issues` calls `--prepare` and then `--merge`.
- Iterate stores in the order from section 4 (city store first, then map
  order), so the winner is deterministic (OQ-4).
- Keep the first issue for each id.  `--merge` returns the store that owned
  the winning issue; `--issues` records it in
  `gascity-beads-completion--origins` under `(scope . id)`.  A later
  duplicate is dropped, never shown twice and never allowed to replace the
  winning issue's title, status, or annotation source (REQ-002, AC-6).  The
  origin table's key includes the scope so two cities on one host cannot
  overwrite each other (REQ-007).
- Merge before constructing the table. beads.el sorts the merged list, so
  merge order does not affect the final display order; only duplicate
  resolution depends on it.
- Issues whose `id` is nil or empty are dropped defensively; they cannot be
  valid completion candidates.

### 9. The completion table

`gascity-beads-completion-table` is the function installed as
`beads-completion-table-function`. It takes no arguments and returns a
completion table function:

```elisp
(defun gascity-beads-completion-table ()
  "Return a city-wide completion table over the current buffer's city."
  (let* ((map (gascity-beads-eldoc--buffer-map))
         (issues (and map (gascity-beads-completion--issues map)))
         (table (and (gascity-beads-completion-prerequisite-ok-p)
                     (beads-completion-issue-table-from issues))))
    (lambda (string pred action)
      (cond
       ((not table) (complete-with-action action nil string pred))
       ((eq action 'metadata) (funcall table string pred action))
       ((not (gascity-beads-completion--allowed-string-p map string))
        (complete-with-action action nil string pred))
       (t (funcall table string pred action))))))
```

- `gascity-beads-eldoc--buffer-map` is the same snapshot rule the eldoc
  installer and `C-c b` use, so an attach buffer pinned to an out-of-city
  worktree still answers for its captured city. When the map is cold it
  starts the one asynchronous map fill and returns nil.
- `beads-completion-issue-table-from` owns the metadata
  (`category . beads-issue`, annotation, group), candidate text properties,
  the `beads-issue-title` style, and status/priority sorting. gascity never
  reimplements them (REQ-003, AC-7).
- The prefix gate runs only for candidate actions. Metadata is delegated
  even while cold, so completion UIs see the same category and functions.
- `complete-with-action` over nil is the existing Emacs mechanism for an
  empty table; it is not a new matcher.

Because the table is rebuilt per invocation, a first invocation may return
no candidates while the asynchronous reads are in flight. A second
invocation after the store callbacks land sees the merged set. The plan
does not add a blocking wait, a synchronous fallback, or a timer.

### 10. Buffer wiring

Add:

```elisp
(defun gascity-beads-completion-install (&optional buffer dir)
  "Install city-wide bead completion in BUFFER for DIR's city.")

(defun gascity-beads-completion--apply (buffer)
  "Apply BUFFER's installed completion contract.")

(defun gascity-beads-completion--reinstall ()
  "Re-apply after a major-mode switch.")

(defun gascity-beads-completion-clear ()
  "Remove the wiring from registered buffers and drop the caches.")
```

`gascity-beads-completion-install` mirrors the eldoc installer:

- Resolve `city` with `gascity-context-city-root`; nil city means no
  install, no fill, and beads.el's own behavior is untouched (REQ-011).
- Capture the scope in a permanent-local
  `gascity-beads-completion--scope` and capture that city's map snapshot in
  a permanent-local `gascity-beads-completion--map`, exactly as
  `gascity-beads-eldoc` does, so a later `kill-all-local-variables` or a
  worktree-pinned attach does not lose the city.  Capturing the completion
  module's own map snapshot is deliberate: the completion installer is
  also usable directly in tests and by a caller that did not run the eldoc
  installer, and in an attach buffer the ambient `default-directory` may be
  a polecat worktree outside the city.  The eldoc snapshot remains
  authoritative when it is present and in scope.
- Register the buffer in a weak registry, like the eldoc buffer registry,
  so `gascity-beads-completion-clear` can unapply from live buffers.
- In `gascity-beads-completion--apply`, under a live buffer:
  - `(setq-local beads-completion-table-function
  #'gascity-beads-completion-table)`;
  - `(add-hook 'completion-at-point-functions
  #'beads-completion-at-point nil t)`;
  - before the table is built, resolve the map from the captured
    completion scope: prefer this buffer's
    `gascity-beads-completion--map` when its scope matches, otherwise fall
    back to `gascity-beads-eldoc--buffer-map` (the installed eldoc
    snapshot, or the city map of `default-directory` when neither install
    ran).  Never re-derive the city from a worktree `default-directory`
    when a captured city exists.

This is the only buffer-local installation. It deliberately does not call
`beads-completion-mode` or any global mode (REQ-011).

Install sites:

- `(add-hook 'gascity-view-created-functions
  #'gascity-beads-completion-install)` covers vui views, tabulated lists,
  agent/session detail, and `gascity-compose` buffers. The factory runs
  before the major mode, and the hook below repairs the mode's locals.
- `(add-hook 'after-change-major-mode-hook
  #'gascity-beads-completion--reinstall)` re-applies after every major-mode
  switch, guarded by the permanent-local scope. `beads-completion-table-
  function` is a normal `defvar-local`, not permanent-local, so this hook
  is required.
- In `gascity-terminal--beads-integrate`, after the existing eldoc install,
  call `(gascity-beads-completion-install buffer city)` behind an
  `fboundp` guard. The attach buffer is created by the terminal backend,
  not by `gascity-view-get-buffer-create`, so this is its install site.
  Only the table function and CAPF are installed; no terminal key is
  bound, and no live-terminal keymap is changed. In a live terminal the
  normal keys still reach the pty; completion is reachable from the
  backend's Emacs copy/edit mode (`vterm-copy-mode`, `eat-copy-mode`,
  `term-line-mode`) with `M-TAB`/`C-M-i`. This answers OQ-3 and is the
  documented terminal limitation (REQ-004).

Disabling:

- `gascity-beads-completion-install` no-ops when the custom option is nil.
- `gascity-beads-completion-clear` sets `beads-completion-table-function`
  back to beads.el's default in registered live buffers, removes
  `beads-completion-at-point` from their local CAPF list, and clears the
  cache. It is the escape hatch for a user who changes the option in a
  running session.

### 11. Remote cities

No new remote machinery is added. The design relies on existing gascity
contracts:

- Store directories come from the map, already localized with
  `gascity-remote-localize-path` at map-fill time. Completion never
  localizes a path on the command loop.
- `gascity-store-fetch` with `:dir` a TRAMP-qualified store runs the read
  through the local `ssh -T` pipe or TRAMP, on the per-host read lane.
- Cache keys include the scope (city root with its remote prefix) and the
  canonical store directory, so a local city and the same directory over
  TRAMP are separate entries, and two remote cities on one host are
  separate entries (REQ-007).
- The prefix allowlist comes from the remote city's map, not from any
  local store.

### 12. Files changed

| File | Change |
| --- | --- |
| `lisp/gascity-beads-completion.el` | New module: options, cache, async refresh, merge, table, install/clear hooks. |
| `lisp/gascity.el` | Require the new module after `gascity-beads-eldoc`. |
| `lisp/gascity-terminal.el` | Call the completion installer from `gascity-terminal--beads-integrate`. |
| `lisp/test/gascity-beads-completion-test.el` | New ERT suite for the contract below. |
| `doc/gascity.texi` | Document supported buffers, trigger, terminal limitation, TTL/enablement/title-match, prerequisite. |
| `NEWS.md` | One `Unreleased` entry naming the feature and its prerequisite. |
| `docs/qa/2026-12-02-city-wide-bead-capf.md` | Live acceptance report (local city plus `bright-lights` over TRAMP). |

No changes are allowed in beads.el. If a beads.el change is needed, the
implementation stops and records the cross-repo blocker (REQ-010).

### 13. Implementation order

1. Confirm the `be-4jmyf` API on the implementation baseline.  Check the
   committed revision, not only the sibling worktree, for example
   `git -C ~/workspace/beads.el rev-parse HEAD` plus a `git grep` of that
   revision for `beads-completion-issue-table-from` and
   `beads-completion-table-function`.  If the symbols exist only in an
   uncommitted worktree, stop, record the cross-repo blocker, and close the
   step with the failure contract; do not add the module against a
   baseline that cannot satisfy its own prerequisite test.
2. Add the module skeleton, options, cache struct, and `--prepare` /
   `--issues` / `--merge` split. Do not wire buffers yet.
3. Add the prefix gate and the table.  Cover the ID-shaped and title-word
   branches of the gate while the module is still unwired.
4. Add the ERT unit tests and make them pass against stubbed store reads.
5. Wire `gascity-view-created-functions`,
   `after-change-major-mode-hook`, and the terminal install path.
6. Add invalidation hooks and the clear path (including the origin table).
7. Add the manual section and `NEWS.md` entry.
8. Run the full gate and lint, then the live acceptance pass and QA report.

Decomposition may split steps 2-4 into separate work items if it keeps each
item a coherent proof: cache/scheduler behavior, merge/origin behavior, and
table/prefix-gate behavior are independently testable.  Steps 5-6 must stay
separate from the pure table work because they change global hooks and buffer
state.

### 14. Risks and rollback

- **Prerequisite baseline (hard gate).** `be-4jmyf` is committed in the
  sibling `~/workspace/beads.el` checkout at `95f877f2`.  The plan is
  executable only when the committed beads.el revision used by the CI/build
  baseline is that revision or contains it.  If the baseline pins an older
  revision, the implementation stage stops with a blocked cross-repo report
  (REQ-010); the soft `require` and
  `gascity-beads-completion-prerequisite-ok-p` are runtime load guards for
  an older installed beads.el, not permission to ship the feature without
  the prerequisite.  The ERT prerequisite test is the canary for that
  contract.
- **Payload size and latency.** `--brief` removes free-form fields but does
  not make an unfiltered `bd list --all` cheap: `gascity-runs.el` records an
  unfiltered `--all` read of emacs-city as 3.4 MB of mostly wisps, versus
  15 kB for its two filtered reads.  Completion needs every candidate, so
  the first city-wide fill can be large, especially over TRAMP.  The TTL
  and per-store cache bound repeat cost, but the live acceptance pass must
  record payload size and first-fill latency for the local city and for
  `bright-lights`; if the cost is unacceptable, the documented fallback is
  to keep the feature opt-in by default (set
  `gascity-beads-completion-enabled` nil in the manual) rather than adding
  a server-side filter that would silently drop candidates.
- **Global hooks and buffer state.** Two global hooks
  (`gascity-view-created-functions`, `after-change-major-mode-hook`) now
  touch every gascity buffer.  The install path no-ops outside a city, the
  reinstall path is guarded by the permanent-local scope and the enable
  option, and `gascity-beads-completion-clear` removes the CAPF and table
  function from registered live buffers.  Tests must assert no install
  outside a city and no global `beads-completion-mode` activation.
- **Rollback.** No data migration, no new file format, no gc/beads.el
  change.  Disabling the option plus `gascity-beads-completion-clear`, or
  deleting the module's `require` and the terminal install call, restores
  the previous single-store behavior.  Existing bead data is untouched.
- **Title-match cost.** A bare title word can trigger the first per-store
  fill just as an ID token does.  `gascity-beads-completion-title-match`
  nil is the documented strict-prefix escape hatch; the default keeps
  beads.el's title behavior.

## Non-Goals

- No change to the Go `gc` CLI or to beads.el. `be-4jmyf` is a separate
  cross-repo dependency; gascity only consumes its API.
- No new completion UI, minibuffer framework, matcher, annotator, group
  function, completion style, or sorting policy. Every such decision stays
  in beads.el (REQ-003).
- No aggregation across multiple cities. Only the current city's stores.
- No completion for rig names, session ids, agent names, formula names, or
  any non-bead token.
- No global `beads-completion-mode` change and no wiring in unrelated Emacs
  buffers (REQ-011).
- No synchronous `gc`, `bd`, or TRAMP round trip from completion setup,
  table construction, redisplay, render, timers, or eldoc.
- No editing, closing, or acting on beads from the completion UI.
- No `--status open` filter and no "open work only" mode: closed beads are
  included because beads.el's single-store completion includes them
  (OQ-5).
- No caching of a whole-city merged list in a way that would prevent
  per-store failure isolation; the merge is recomputed from the per-store
  caches.

## Verification

### Automated tests

Add `lisp/test/gascity-beads-completion-test.el` with the shared
`gascity-test-helpers` fixtures. Stub the gc boundary at
`gascity-store-fetch` (or the reader, where the test is specifically about
store scheduling) and fire callbacks manually; no test talks to a live city.
The suite covers:

1. **Prerequisite** — `gascity-beads-completion-prerequisite-ok-p` is true,
   and `beads-completion-issue-table-from` /
   `beads-completion-table-function` exist.
2. **Multi-store aggregation** — a warm map with a city store and two rig
   stores produces candidates from all three in one table; metadata action
   is untouched.
3. **Per-store cache and TTL** — a fresh entry answers without a second
   read; an expired entry returns its old issues and starts exactly one
   asynchronous refresh; a second request while fetching starts no second
   read.
4. **Cold-map deferral** — with no map, the table returns no candidates,
   starts the one map fill, and never falls back to an ambient store.
5. **Partial store failure** — one store's read fails, the other store's
   candidates still appear, the failed store keeps its last good issues,
   and a retry is not started before
   `gascity-beads-completion-retry-delay`.
6. **Prefix filtering** — a known prefix passes; an unknown hyphenated
   prefix returns an empty table and starts no store read; a partial prefix
   without `-` passes while it is a prefix of a known prefix; with
   `gascity-beads-completion-title-match` nil, a bare title word is
   rejected.
7. **Deduplication and origin scope** — the same id in the city store and a
   rig store yields one candidate, the city store's issue wins, and the
   origin table names the city store; the same id in a local and a remote
   scope keeps two independently keyed origins.
8. **CAPF/table wiring** — installing in a buffer sets the buffer-local
   `beads-completion-table-function`, adds `beads-completion-at-point` to
   the local CAPF list, and does not enable the global
   `beads-completion-mode`; a simulated major-mode switch re-applies the
   wiring; a direct install without the eldoc installer still resolves the
   captured city map.
9. **Terminal safety** — installing in a terminal-like buffer leaves its
   keymaps unchanged, does not bind a terminal key, and still provides the
   table function and CAPF for copy/edit mode.
10. **Non-blocking** — a completion invocation with a cold map starts no
    `gascity-reader-read` and no `process-file`; only the asynchronous map
    fill and store reads are requested.
11. **Remote isolation** — the TRAMP `mock` method (shared fixture) keys a
    remote city separately from the same local directory; two remote scopes
    on one host do not share entries, and their origin entries stay
    separate.
12. **Invalidation** — a `bd` live-invalidation batch marks the city's
    entries stale; `gascity-beads-eldoc-clear-cache` drops them; a newer
    store snapshot is adopted without a duplicate read; an entry stuck in
    `fetching` after an offline re-queue is reconciled on the next request.
13. **Clear/disable** — `gascity-beads-completion-clear` restores
    beads.el's default table function and removes the CAPF from registered
    buffers, and clears both the entry and origin tables.
14. **Title matching** — with the default
    `gascity-beads-completion-title-match`, a bare word from a bead title
    returns that bead through `beads-completion-issue-table-from` and the
    `beads-issue-title` style; no ambient store is read.

The tests use `gascity-test-with-store-stubs` where the store boundary is
not the subject, and `cl-letf` on `gascity-store-fetch` for direct callback
control. The existing per-test store reset and leak checks apply.

### Gate

From the repository root, run the full quality gate:

```bash
scripts/gate.sh      # byte-compile with warnings as errors + whole ERT suite
scripts/lint.sh      # exact CI lint command (checkdoc + package-lint)
make -C doc          # Texinfo manual builds with the new section
```

The new module must compile in the whole-package invocation; a missing
forward `declare-function` in a view or in `gascity-terminal.el` is a build
failure, not a warning. The ERT suite must be added to the wildcard test
run and must not leave streams, processes, or repeating timers behind.

### Live acceptance

Because this is a user-facing completion path, the ERT suite is necessary
but not sufficient (REQ-009, AC-10). Run the documented interactive pass
through `scripts/e2e-harness.sh` in a fresh Emacs inside tmux:

- Local city: open a gascity view, type a partial id owned by one rig and
  confirm candidates from the city store and the owning rig store appear
  with beads.el's annotations and status grouping.
- Cross-rig: from a view pinned to one rig, complete an id owned by another
  rig and confirm that other rig's candidates appear (AC-2).
- Mail compose and agent/session detail: complete the same partial id and
  confirm the same city-wide candidate set (AC-3).
- Cold map: open a fresh view and invoke completion before the map lands;
  confirm no ambient-store candidates, no synchronous process, and that a
  repeat after the fill shows candidates (AC-4).
- Failure: make one store unavailable or slow (or use the existing
  offline/backoff path) and confirm other stores still answer; confirm the
  failed store heals on a later refresh (AC-5).
- Terminal: attach to an agent, type ordinary terminal keys and tmux
  shortcuts and confirm they reach the pty unchanged; enter the backend's
  copy/edit mode and confirm `M-TAB` completes bead ids (REQ-004, AC-10).
- Remote/TRAMP city: repeat the primary flow against
  `/ssh:localhost:~/bright-lights` and confirm reads occur on that host and
  local/remote caches do not mix (REQ-007).

Record the result, including the Emacs version, the gc version, the
beads.el commit (or the `be-4jmyf` state), and any limitation observed, in
`docs/qa/2026-12-02-city-wide-bead-capf.md`.

### Documentation check

The manual section must state:

- where completion works: gascity vui views, tabulated views, agent/session
  detail, mail compose, and gascity tmux attach buffers;
- the trigger: `completion-at-point`, normally `M-TAB` or `C-M-i`;
- the terminal limitation: live terminal keys are untouched; invoke
  completion from the backend's copy/edit mode;
- the customization: `gascity-beads-completion-enabled`,
  `gascity-beads-completion-ttl`, `gascity-beads-completion-title-match`,
  and the retry/refill delays;
- title matching: a bare word from a title completes through beads.el's
  `beads-issue-title` style; a hyphenated token must start with a known city
  prefix, and disabling `gascity-beads-completion-title-match` makes the
  gate strict-prefix-only;
- the prerequisite: beads.el with `beads-completion-issue-table-from` and
  `beads-completion-table-function` (`be-4jmyf`);
- the cold-map behavior: a first invocation may be empty while the city map
  and stores fill asynchronously, and it never queries the ambient store.

### Acceptance mapping

| Requirement | Verification |
| --- | --- |
| REQ-001 | Tests 2 and 5; live cross-store and failure passes |
| REQ-002 | Test 7 (city-first dedupe, origin recorded) |
| REQ-003 | Tests 2 and 14 (metadata plus title matching); code review finds no forked matcher/annotator/group/sorter |
| REQ-004 | Tests 8 and 9; live view, compose, detail, and terminal copy-mode pass |
| REQ-005 | Tests 3, 5, 10; no sync spawn test; gate |
| REQ-006 | Tests 4 and 6; cold-map live pass |
| REQ-007 | Test 11; remote live pass |
| REQ-008 | Full ERT suite, `scripts/gate.sh`, `scripts/lint.sh` |
| REQ-009 | Manual section, `NEWS.md`, QA report |
| REQ-010 | Prerequisite test; implementation preflight gate |
| REQ-011 | Tests 4, 6, 8; global mode assertion; no install outside a city |
