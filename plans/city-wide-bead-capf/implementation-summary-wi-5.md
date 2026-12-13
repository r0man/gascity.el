---
schema: gc.build.implementation-summary.v1
workflow: {id: ga-g21bz, formula: do-work}
methodology: {pack: gascity, name: build-basic}
producer: {formula: do-work, stage: implement, attempt: 1}
status: approved
trace:
  upstream:
    - path: beads/ga-64qi9
      hash: bead:ga-64qi9
      ids:
        - REQ-004
        - REQ-009
        - REQ-010
    - path: doc/gascity.texi
      hash: sha256:266f9bdc8bcf8a787d6645175de6a9086b6fbf6a26221aa1c018e42ff737a83c
    - path: NEWS.md
      hash: sha256:c6ba2cd2c55c85b4660f8d0d7654f53c14add9f9d2076a6ddedc2f66c237b9d5
  coverage:
    - id: REQ-004
      status: covered
    - id: REQ-009
      status: covered
    - id: REQ-010
      status: covered
---

| ID | Status |
| --- | --- |
| REQ-004 | covered |
| REQ-009 | covered |
| REQ-010 | covered |

## Summary

WI-5 of the city-wide, rig-aware bead completion plan: the user-facing
documentation for the feature (plan §12 and the "Documentation check"
section; REQ-009, REQ-004, REQ-010).  Commit `1b3e91f`
(`docs(beads-completion): document city-wide bead completion and NEWS
entry`) adds a new `Bead-id completion` node to the manual and one
`Unreleased` entry to `NEWS.md`.

The change is documentation only.  No lisp code, no ERT test, no gc
command, and no beads.el change was touched; the section documents the
shipped behavior of `lisp/gascity-beads-completion.el` and its install
sites (`gascity-view-created-functions`, the major-mode reinstall, and
`gascity-terminal--beads-integrate`) as they exist after WI-1 through
WI-4.

## Intended Behavior

A reader of the manual learns where city-wide bead completion works
(every gascity vui view, the tabulated lists, agent and session detail,
the mail compose buffer, and a gascity tmux attach buffer), how to
invoke it (`completion-at-point`, normally `M-TAB` or `C-M-i`, on at
least two characters of an id starting with a letter), and that the
candidate set is the city root store plus every rig store the city map
knows, with closed beads included, beads.el owning every candidate
property, annotation, group and sort, and the city store winning a
duplicate id.

The new section also states, as the documentation check requires:

- the title-match gate: a bare word from a title completes through
  beads.el's `beads-issue-title` style; a hyphenated token must start
  with a known city prefix (for example `ga-`) and an unknown prefix
  starts no lookup; `gascity-beads-completion-title-match` nil makes
  the gate strict-prefix-only;
- the terminal limitation: the attach buffer gets the table and CAPF
  without binding a key or changing a terminal keymap, so live keys and
  tmux shortcuts reach the pty unchanged; completion is invoked from
  `vterm-copy-mode`, `eat-copy-mode` or `term-line-mode`;
- the customization and delays: `gascity-beads-completion-enabled`,
  `-ttl` (300 s), `-title-match`, `-refill-min-interval` (30 s) and
  `-retry-delay` (60 s), plus `gascity-beads-completion-clear` as the
  running-session escape hatch, with a cross-reference to the option
  reference in Customization and Theming;
- the prerequisite: a beads.el providing
  `beads-completion-issue-table-from` and
  `beads-completion-table-function` (`be-4jmyf`), with
  `gascity-beads-completion-prerequisite-ok-p` as the runtime check;
- the cold-map behavior: the first invocation can return nothing while
  the city map and per-store lists fill asynchronously, retry later,
  and completion never reads the ambient `default-directory` store;
  outside a city nothing is installed.

The `What you get` feature map gains a one-line bullet linking to the
new node, and the terminal copy-mode paragraph in `Attached terminals`
points at it.

## Changed Files

- `doc/gascity.texi` — added the `Bead-id completion` node and its menu
  entry in `Buffers and Navigation` (matching, refresh/delays/enable,
  terminal copy/edit mode, prerequisite subsections), a feature-map
  bullet, and a cross-reference from the terminal copy-mode paragraph.
  The pre-existing `Bead-id completion` option defopts under
  `Customization and Theming` are unchanged and now referenced.
- `NEWS.md` — one `Unreleased` entry, `City-wide bead-id completion`,
  naming the feature, the title-match gate, the terminal copy/edit-mode
  workflow, and the beads.el `be-4jmyf` prerequisite.

## Verification

- First verification command: `make -C doc` (Texinfo manual to
  `doc/gascity.info` and then `make -C doc html` to
  `doc/gascity.html/`) — PASS with no makeinfo warnings.  The first
  attempt correctly failed on a reference to the node-less
  `Attached terminals` section (`gascity.texi:1229: @pxref reference to
  nonexistent node`); the reference was changed to `@ref{Actions}` and
  both builds then succeeded cleanly.
- Final proof command: `scripts/lint.sh` (the CI lint job's exact
  `make lint`) — PASS: checkdoc clean; package-lint was not installed
  locally (CI installs it).
- `scripts/gate.sh` (whole-package byte-compile with warnings as errors
  plus the whole ERT suite, including `make check-doc-drift`) — PASS:
  compile clean, `Ran 1146 tests, 1146 results as expected, 0
  unexpected`.
- Artifact validator: `GC_BEAD_ID=ga-9bobr
  .gc/scripts/checks/build-artifact-valid.sh` from the launcher rig
  root `/home/roman/workspace/gascity.el` — PASS
  (`build artifact valid: schema=gc.build.implementation-summary.v1`)
  after recording `gc.implementation.summary_path` on the workflow root
  `ga-g21bz`.  `ga-9bobr` is the implement step bead whose
  `gc.root_bead_id` is `ga-g21bz`; it carries the step's artifact
  metadata, which the workflow root itself does not.

## Remaining Risks

- The live acceptance pass and the QA report are WI-6 and out of scope
  here; this item documents the feature from its code, not from a live
  run.  If WI-6 finds that a documented detail differs from the
  observed behavior, the manual section is the file to correct.
- The section ships in the same `Unreleased` NEWS block as the feature
  itself; the entry is placed at the top of `Unreleased` per the
  file's newest-first convention and should be folded into the release
  notes when the block is cut.
- `make -C doc` needed `./autogen.sh && ./configure
  --with-beads-dir=$HOME/workspace/beads.el` in this fresh worktree
  before it could build; that is the documented clean-checkout
  sequence and not a change to the manual's build contract.
