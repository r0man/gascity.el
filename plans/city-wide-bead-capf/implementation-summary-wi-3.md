---
schema: gc.build.implementation-summary.v1
workflow: {id: ga-lg466, formula: do-work}
methodology: {pack: gascity, name: build-basic}
producer: {formula: do-work, stage: implement, attempt: 1}
status: approved
trace:
  upstream:
    - path: beads/ga-purg0
      hash: bead:ga-purg0
    - path: lisp/gascity-beads-completion.el
      hash: sha256:3aec2b3fb722d768bac3c838c20fbcb6fd27c3945745b3f5e64157d1e81396ae
    - path: lisp/gascity-terminal.el
      hash: sha256:165f71ea513b6de2806d8f1d12077c362b99c269bfe537b57f71613185cde509
    - path: lisp/test/gascity-beads-completion-test.el
      hash: sha256:c1fcc984c99cd9d4311c76ef2db2e0e174ae2a17e63ea10966e7772a36cd993e
  coverage:
    - id: REQ-004
      status: covered
    - id: REQ-009
      status: covered
    - id: REQ-011
      status: covered
---

| ID | Status |
| --- | --- |
| REQ-004 | covered |
| REQ-009 | covered |
| REQ-011 | covered |

## Summary

WI-3 of the city-wide, rig-aware bead completion plan: buffer wiring,
terminal install, and the clear/disable escape hatch (plan §10, §11) on top
of WI-1's cache/merge layer and WI-2's prefix gate and table.

`gascity-beads-completion-install` resolves the city with
`gascity-context-city-root`, captures the scope and the completion module's
own map snapshot in permanent-local `gascity-beads-completion--scope` /
`gascity-beads-completion--map`, registers the buffer in a weakly-keyed
registry, and applies the wiring. `gascity-beads-completion--apply` sets the
buffer-local `beads-completion-table-function` to
`gascity-beads-completion-table` and adds `beads-completion-at-point` to the
local `completion-at-point-functions`.
`gascity-beads-completion--reinstall` repairs the wiring after a major-mode
switch, guarded by the permanent-local scope and the enable option.
`gascity-beads-completion-clear` restores beads.el's default table function
in registered live buffers, removes the CAPF, and clears the cache and the
scoped origin table.

The table's map lookup moved to `gascity-beads-completion--buffer-map`: the
buffer's captured completion snapshot wins when its scope matches, then the
warm map of the captured scope, and only then the eldoc buffer map. A
worktree-pinned attach or a direct install without the eldoc installer
therefore never re-derives its city from `default-directory`.

Install sites are the plan's three: the `gascity-view-created-functions`
hook, the `after-change-major-mode-hook` reinstall, and the
`gascity-terminal--beads-integrate` call for the attach buffer, behind an
`fboundp` guard after the eldoc install. No key is bound, no live-terminal
keymap changes, and `beads-completion-mode` (or any global mode) is never
called.

## Intended Behavior

A gascity-owned buffer opened inside a city (vui view, tabulated list,
agent/session detail, compose buffer, or a tmux attach) completes bead ids
against the whole city: `M-TAB`/`C-M-i` in `completion-at-point` context
reaches `beads-completion-at-point`, which calls the buffer-local
`gascity-beads-completion-table` (REQ-004, plan §10).

The captured city is authoritative for the life of the buffer. A major-mode
switch drops the auto buffer-local table function and CAPF;
`after-change-major-mode-hook` re-applies both from the permanent-local
scope, so views that enable their mode after the factory installed the wiring
keep completing. Changing `default-directory` to a worktree outside the city,
or installing directly without the eldoc installer, still resolves the
captured city's map — never the ambient directory.

The attach buffer gets the same contract after `gascity-terminal--beads-integrate`
installs eldoc. Only the table function and the CAPF are set, so no live
terminal key is stolen: normal keys still reach the pty and completion stays
reachable from the backend's copy/edit mode (`vterm-copy-mode`,
`eat-copy-mode`, `term-line-mode`).

Outside a city tree the installer is a no-op: nothing is captured, nothing
is registered, and no map fill starts, so beads.el's own behavior is
untouched (REQ-011). A nil `gascity-beads-completion-enabled` is likewise a
no-op, giving docs and users a supported enablement path (REQ-009).
`gascity-beads-completion-clear` is the running-session escape hatch: it
restores the default table function, removes the CAPF from every registered
live buffer, and drops the caches; it never enables or disables beads.el's
global completion mode.

## Changed Files

- `lisp/gascity-beads-completion.el` — buffer-local scope/map captures, the
  weak buffer registry, `--map-for-scope`, `--buffer-map`, `--apply`,
  `gascity-beads-completion-install`, `--reinstall`,
  `gascity-beads-completion-clear`, and the two hook registrations; the
  completion table now resolves its map through `--buffer-map`.
- `lisp/gascity-terminal.el` — `gascity-terminal--beads-integrate` calls the
  completion installer for the attach buffer behind an `fboundp` guard, with
  the matching `declare-function`.
- `lisp/test/gascity-beads-completion-test.el` — 6 new ERT tests: install
  wiring without a global mode, major-mode survival, the captured-own-map
  lookup without the eldoc installer, the no-city no-op, the enable-option
  no-op, terminal keymap preservation, and clear restoring the default and
  emptying registry and caches.
- `plans/city-wide-bead-capf/implementation-summary-wi-3.md` — this summary.

## Verification

- First verification command: `emacs --batch -Q -L ./lisp -L ./lisp/test
  -l ert -l ./lisp/test/gascity-beads-completion-test.el --eval
  '(ert-run-tests-batch-and-exit "gascity-test-beads-completion")'` — PASS:
  all completion tests passed, including the 6 new WI-3 tests.
- Final proof command: `scripts/gate.sh` (whole-package byte-compile with
  warnings as errors + whole ERT suite) — PASS: compile clean, 1142/1142
  tests passed, 0 unexpected. `scripts/lint.sh` (the CI lint job's exact
  `make lint`) — PASS: checkdoc clean (package-lint was not installed
  locally; CI installs it).

| ID | Status |
| --- | --- |
| REQ-004 | covered |
| REQ-009 | covered |
| REQ-011 | covered |

## Remaining Risks

- Invalidation hooks and offline reconciliation for the completion cache are
  WI-4, and docs (manual, NEWS) are WI-5; until then a live event invalidates
  the eldoc map but the completion entries only refresh through their TTL.
- `gascity-beads-completion-clear` leaves the captured permanent-local scope
  in place. That is deliberate (a later install/refresh can reuse it, and the
  enable option is the disable path), but it means a user who calls only
  `clear` without disabling the option gets the wiring back on the next
  major-mode switch — documented behavior for the escape hatch.
- The weak registry is keyed by buffer object; a killed buffer is forgotten
  without a prune pass, but `clear` only reaches buffers that are still live,
  which matches the plan.
- Live acceptance on a real city and on `bright-lights` over TRAMP is the
  separate WI-6 step; no live pass was run in this implementation step.
