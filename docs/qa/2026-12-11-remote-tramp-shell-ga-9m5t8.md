# Remote TRAMP shell — ghostel login shell and vterm TRAMP fallback

- Date: 2026-12-11
- Bead: ga-9m5t8 (remote TRAMP city terminal: ghostel starts
  `/bin/sh`; vterm has the same login-shell gap)
- Environment: `emacs -nw -Q` (31.1) in tmux session `gce-9m5t8`,
  gascity loaded from this checkout (`-L lisp`), beads.el from the
  sibling checkout, ghostel 0.53 from the Guix profile
- City: `/ssh:localhost:/home/roman/bright-lights` (the local TRAMP
  test city, user `roman`, host `m1`)
- Driver: `emacsclient --socket-name gce-9m5t8 --eval …` with
  `timeout(1)` around every call (the `scripts/e2e-harness.sh` rule)

## What was exercised and observed

1. **`M-x ghostel-new` (the user's wrapper, `(ghostel '(4))`).** From
   the remote city's `default-directory` the terminal opened with the
   host's login prompt, not `sh-5.2$`:

   ```
   [roman@m1 bright-lights]$
   ```

   `M-x ghostel-new` is `(ghostel '(4))` in the user's init; the eval
   ran exactly that call.  The advice is installed when ghostel loads
   (`advice-member-p` on `ghostel--tramp-shell-spec` returned non-nil).

2. **`gascity-shell` from a real gascity view.** Opened
   `gascity-session-list` on the remote city, looked up `C-c s`
   (`gascity-shell` in `gascity-session-list-mode-map`) and invoked it.
   The shell opened in a city- and host-qualified buffer pinned to the
   city root:

   ```
   buffer "*gascity-shell@/ssh:localhost:/home/roman/bright-lights/*"
   dir    "/ssh:localhost:/home/roman/bright-lights/"
   prompt "[roman@m1 bright-lights]$"
   ```

   Typing `echo SHELL=$SHELL; echo PWD=$PWD; echo HOST=$(hostname)`
   into the shell showed the remote login environment:

   ```
   SHELL=/gnu/store/gbasb810gdmcxpnznrd2d0kqildv4mwc-bash-5.2.37/bin/bash
   PWD=/home/roman/bright-lights
   HOST=m1
   ```

3. **The fallback decision, before and after.** The host's `/etc/passwd`
   read is the primary repair; `gascity-remote-shell-fallback` is the
   last resort.  To reproduce the reported failure deterministically,
   `ghostel-tramp-shells` was pinned to the stock `(("ssh"
   login-shell))` and `process-file-shell-command` (the `getent`
   probe) was made to fail:

   ```elisp
   (let ((default-directory "/ssh:localhost:/home/roman/bright-lights/")
         (ghostel-tramp-shells '(("ssh" login-shell))))
     (cl-letf (((symbol-function 'process-file-shell-command)
                (lambda (&rest _) (error "getent: command not found"))))
       (list :before (progn
                       (advice-remove 'ghostel--tramp-shell-spec
                                      #'gascity-terminal--ghostel-tramp-shell-spec)
                       (prog1 (ghostel--resolve-shell-spec)
                         (advice-add 'ghostel--tramp-shell-spec :around
                                     #'gascity-terminal--ghostel-tramp-shell-spec)))
             :after (ghostel--resolve-shell-spec))))
   ```

   Result:

   ```
   :before ("/bin/sh")                                         ; the bug: sh-5.2$
   :after  ("/gnu/store/…-bash-5.2.37/bin/bash")               ; login prompt
   ```

   The `/etc/passwd` lookup itself resolved the shell live:

   ```elisp
   (gascity-terminal--remote-passwd-shell "/ssh:localhost:/home/roman/bright-lights/")
   ;; => "/gnu/store/gbasb810gdmcxpnznrd2d0kqildv4mwc-bash-5.2.37/bin/bash"
   ```

4. **vterm in a remote buffer.** Correction: vterm 0.0.2-3 *does*
   support TRAMP (`vterm-tramp-shells`, `make-process :file-handler
   t`).  Its stock `("ssh" login-shell)` entry has the same failed
   `getent` probe and no fallback, so it fell back to
   `shell-file-name` (`/bin/sh`) — the same `sh-5.2$` cause as
   ghostel.  With `vterm-tramp-shells '(("ssh" login-shell "bash"))`
   a remote vterm on `/ssh:localhost:/home/roman/bright-lights/`
   opened `[roman@m1 bright-lights]$`.  The earlier guard that claimed
   "no TRAMP support" was wrong and has been replaced by the same
   stock-entry login-shell fallback advice.  vterm's remote PTY spawn
   still hung on the real `shaper:2203` host during this pass, so
   ghostel remains the recommended remote terminal.

   Why it still hangs there: this vterm build hard-codes
   `/gnu/store/d9qjs8inps31x3av1jnij3n17m6c95vz-bash-minimal-5.2.37/bin/sh`
   as the PTY preamble program (`vterm--internal`'s `make-process`
   `:command`).  With `:file-handler t` TRAMP runs that program on the
   remote host; `shaper` has a different store closure and no such
   path (`ls` returns ENOENT), so the remote shell never starts.
   Localhost works because it shares the store.  This is a
   vterm/Guix packaging limitation, not a gascity one: the fix is to
   use a remote-available `sh` (e.g. `/bin/sh` or the connection-local
   shell) in vterm's preamble.  Ghostel does not have this problem.

5. **Explicit customizations are left alone.** ERT pins the decision:
   an explicit shell (`("ssh" "/bin/sh")`), explicit fallback
   (`("ssh" login-shell "/bin/zsh")`), explicit arguments
   (`("ssh" login-shell nil "-i")`) and a catch-all `t` entry all
   return `nil` from the ghostel fallback predicate, and the matching
   vterm cases return `nil` from
   `gascity-terminal--vterm-login-shell-fallback-p`, so neither advice
   rewrites them.

## Automated checks

```bash
make                                    # byte-compile, warnings as errors
EMACSLOADPATH="…" emacs --batch -Q -L lisp -L lisp/test -l ert -l gascity \
  -l lisp/test/gascity-terminal-remote-shell-test.el \
  --eval '(ert-run-tests-batch-and-exit "gascity-test-terminal")'
# => Ran 11 tests, 11 results as expected
```

The full `scripts/gate.sh` and `scripts/lint.sh` runs are recorded with
the bead's close notes.

## Follow-ups filed elsewhere

None.  The ghostel-side detection (`getent` through a TRAMP non-login
shell) could be fixed upstream by having ghostel read `/etc/passwd` or
accept a fallback by default; this bead keeps gascity's repair narrow
(only the stock unresolved `login-shell` entry) so an upstream fix
needs no gascity change.
