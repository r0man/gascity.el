# Cursor preservation across refreshes — live QA (ga-1nwv7)

Date: 2026-11-29
City: `bright-lights` (`/home/roman/bright-lights`), reached locally over the
city-root context, never the ambient `GC_CITY` (`emacs-city`).
Emacs: 31.1 (`emacs -nw -Q`), GCC gascity.el + beads.el from source
(`load-prefer-newer`), `tmux -L dogfood -f /dev/null -s gce-e2e`.
Driver: `emacsclient --socket-name gce-e2e`, every call wrapped in
`timeout(30)`; the Emacs was started from `/tmp/gc-dogfood-init.el`
(the same fixture used by previous passes).

The pass exercised the two rendering paths changed by ga-1nwv7:

- the tabulated lists through `gascity-tabulated--refresh-display`, and
- the vui section views through the semantic re-render advice
  (`gascity-section--around-rerender`).

## No-op refresh (point, column, row identity unchanged)

To avoid touching real city state, each view was opened, point parked on a
middle row at column 4, refreshed with the view's `g` binding, and compared
after the store answer landed (5 s).

| View | Buffer | Result |
| --- | --- | --- |
| Agents (`j a`) | `*gascity-agents: bright-lights@...*` | point 175, col 4, row 3, same id |
| Sessions (`j s`) | `*gascity-sessions@...*` | point 141, col 34, row 2, same id |
| Runs (`j r`) | `*gascity-runs: bright-lights@...*` | point 296, col 4, row 10, same id |
| Events (`j e`) | `*gascity-events: bright-lights@...*` | point 1434, col 4, row 17, same id |
| Orders (`j o`) | `*gascity-orders@...*` | point 885, col 4, row 12, same id |
| Convoys (`j c`) | `*gascity-convoys@...*` | point 765, col 4, row 11, same id |
| Rigs (`j l`) | `*gascity-rigs@...*` | 2 rows; point/column stable |
| Health (`j h`) | `*gascity-health: bright-lights@...*` | point 206, col 4, row 6 (plain text view, no row ids) |
| Costs (`j $`) | `*gascity-costs: bright-lights@...*` | point 936, col 4, row 13 (plain text view, no row ids) |
| Dolt (`j d`) | `*gascity-dolt@...*` | 1 row; point/column stable |
| Rig dashboard | `*gascity-rig: hello-world@...*` | point 318, col 4, row 9, same id |

Cockpit (`j j`) refresh was tested both manually and by waiting 8 s for the
5 s dashboard tick with point parked on `agent:mayor`: point 440, row 12,
same semantic id before and after.

## Vanished row — tabulated list

Temporary session `bd.cursor-qa-tmp2` was created in `bright-lights`
(`gc session new bd.dog --no-attach`), which made the Sessions table:

```
1 bd.cursor-qa-tmp    asleep
2 bd.cursor-qa-tmp2   start-pending
3 core.control-dispatcher
4 hello-world/core.control-dispatcher
5 mayor
```

Point was parked on row 2 (`bd.cursor-qa-tmp2`), the row was closed
(`gc session close`), and `gascity-session-list-refresh` was run. Result:
point stayed at row 2, now on `core.control-dispatcher`, column 35, neither
`point-min` nor the old row. (`tabulated-list-print`'s own fallback would
have gone to line 1 here.)

## Vanished row — vui cockpit

Two temporary P1 beads were created in the city store. The cockpit Work
section then read:

```
17 bl-bdj    P1  ...
18 bl-rnkk   P1  cursor-qa-row-a
19 bl-crqn   P1  cursor-qa-row-b
20 bl-ldfx   P1  cursor-qa-row-b
21 bl-k7av   P1  cursor-qa-row-a
```

Point was parked on row 18 (`bead:bl-rnkk`); `gc bd close bl-rnkk` removed
it and `gascity-dashboard-refresh` ran. Point stayed on row 18, now
`bead:bl-crqn`, at column 8 — the next surviving row, not line 1.

## Two windows

Sessions table shown with `split-window` (selected above, non-selected
below), both `window-point`s on `bd.cursor-qa-tmp3` at row 2. Closing that
temporary session and refreshing left **both** window points at row 2
(`core.control-dispatcher`), not `point-min`.

Cockpit shown in two windows with both window points on `agent:mayor`; a
refresh left both window points on the same semantic row.

## Audit of the other absolute restores

The remaining custom re-renders named in the bead do not use a `point-min`
fallback for a vanished row:

- `gascity-mail-thread--render` and `gascity-costs--fill` save a line number
  and `forward-line` after the rebuild (clamped to end of buffer);
- `gascity-sling-formula--render-recipe` renders a fresh preview at
  `point-min` by design (no previous cursor to preserve);
- `gascity-run--goto-row` searches by `gascity-bead` identity;
- `gascity-store--refresh-shown` only schedules reads and never moves point.

Bead views (`j b`) are delegated to beads.el, which has the mirrored bead;
the fix here is intentionally self-contained in gascity.el (as the bead
requires for this repo).

## Cleanup

All QA beads were closed, all temporary sessions were closed, and the
`gce-e2e` tmux session was killed. No test city state remains from this pass.

## Verdict

PASS. Both fallbacks now land on the nearest surviving row at the captured
column, every window showing the buffer is restored, and a no-op refresh
(manual `g` or the dashboard tick) does not move point or column.
