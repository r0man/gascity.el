# Session and agent coverage

This matrix classifies every subcommand of `gc session` and `gc agent`
against its gascity.el home, or records why a verb is deliberately not
porcelain.  It is the machine-checked artifact behind REQ-001/AC-1 and
AC-2 (plan §6): `lisp/test/gascity-coverage-matrix-test.el` parses these
tables, asserts the fixed baseline below appears exactly once, checks that
every `Home` names a defined command, and — when `gc` is available — diffs
the tables against `gc session --help` and `gc agent --help`, so a new verb
fails the suite until it is added here.

Status values:

- `native` — gascity.el owns the view or command; the `Home` cell names the
  command/action and every key or menu that reaches it.
- `delegated` — the verb is reached through another package (bead work is
  beads.el's, never rendered here).
- `excluded` — deliberately not exposed as porcelain; the `Rationale` cell
  is required and `Home` is `—`.

The first table is the `gc session` / `gc agent` inventory.  The second
table documents the `gc runtime` verbs that belong to the runtime and drain
scheduler rather than to a human-facing view.

## Session and agent verbs

| Subcommand | Status | Home | Rationale |
| --- | --- | --- | --- |
| `session list` | native | `gascity-session-list` (`j s`) | — |
| `session new` | native | `gascity-session-new` (`a N`, session dispatch `N`, M-x) | — |
| `session attach` | native | `gascity-session-attach` (`a A`, session dispatch `A`, M-x) | — |
| `session logs` | native | `gascity-session-logs` (`a l`, session dispatch `L`, detail `f` follow, M-x) | — |
| `session submit` | native | `gascity-session-submit` / `gascity-session-submit-at-point` (`a !`, session dispatch `!`, M-x) | — |
| `session peek` | native | `gascity-session-peek` (`v` / `a v`) | — |
| `session nudge` | native | `gascity-session-nudge` (`M` / `a n`) | — |
| `session suspend` | native | `gascity-session-suspend` (`s` / `a s`) | — |
| `session wake` | native | `gascity-session-wake` (`w` / `a w`) | — |
| `session kill` | native | `gascity-session-kill` (`K` / `a k`) | — |
| `session reset` | native | `gascity-session-reset` (`R` / `a r`) | — |
| `session rename` | native | `gascity-session-rename` (session dispatch `m`) | — |
| `session close` | native | `gascity-session-close` (session dispatch `c`) | — |
| `session pin` | native | `gascity-session-pin` (session dispatch `p`) | — |
| `session unpin` | native | `gascity-session-unpin` (session dispatch `P`) | — |
| `session prune` | native | `gascity-session-prune` (session dispatch `x`) | — |
| `session wait` | excluded | — | script/agent dependency-wait primitive; no human key |
| `agent list` | native | `gascity-agents` (`j a`, the Agents view) | — |
| `agent add` | native | `gascity-agent-add` (`a +`, M-x) | — |
| `agent suspend` | native | `gascity-agent-config-suspend` / `gascity-agent-config-suspend-at-point` (`a S`, M-x) | — |
| `agent resume` | native | `gascity-agent-config-resume` / `gascity-agent-config-resume-at-point` (`a R`, M-x) | — |
| `agent is-foreign` | excluded | — | claim-vouching diagnostic with exit codes; no human key |

## Runtime verbs (documented non-porcelain exclusions)

These `gc runtime` verbs are commands to the runtime and the drain
scheduler.  They are not part of `gc session`/`gc agent --help`, have no
human-facing action, and stay outside the porcelain by design.

| Subcommand | Status | Home | Rationale |
| --- | --- | --- | --- |
| `runtime drain-ack` | excluded | — | worker lifecycle acknowledgement owned by the drain scheduler |
| `runtime heartbeat` | excluded | — | keeps a running session's idle window open during a long operation |
| `runtime request-restart` | excluded | — | controller-restart signal emitted by a worker, not by a person |
| `runtime drain-check` | excluded | — | exit-code probe the dispatcher uses to test drain state |
| `runtime check` | excluded | — | Runtime Provider Protocol validation of an executable |
| `runtime conformance` | excluded | — | golden RPP conformance suite for a runtime executable |
