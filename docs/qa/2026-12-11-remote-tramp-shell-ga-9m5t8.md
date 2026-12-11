# Remote TRAMP shell — ghostel login shell and the vterm guard

- Date: 2026-12-11
- Bead: ga-9m5t8 (remote TRAMP city terminal: ghostel starts
  `/bin/sh` and vterm cannot open a remote shell)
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

4. **vterm in a remote buffer.** `(let ((default-directory
   "/ssh:localhost:/home/roman/bright-lights/")) (vterm))` signalled:

   ```
   "ERROR: Vterm has no TRAMP support; use ‘gascity-shell’ or M-x ghostel-new"
   ```

   and started nothing.  The same `(vterm)` from a local
   `default-directory` opened `*vterm*` normally (the guard did not
   fire), so local vterm use is unchanged.

5. **Explicit customizations are left alone.** ERT pins the decision:
   an explicit shell (`("ssh" "/bin/sh")`), explicit fallback
   (`("ssh" login-shell "/bin/zsh")`), explicit arguments
   (`("ssh" login-shell nil "-i")`) and a catch-all `t` entry all
   return `nil` from
   `gascity-terminal--ghostel-login-shell-fallback-p`, so the advice
   never rewrites them.

## Automated checks

```bash
make                                    # byte-compile, warnings as errors
EMACSLOADPATH="…" emacs --batch -Q -L lisp -L lisp/test -l ert -l gascity \
  -l lisp/test/gascity-terminal-remote-shell-test.el \
  --eval '(ert-run-tests-batch-and-exit "gascity-test-terminal")'
# => Ran 15 tests, 15 results as expected
```

The full `scripts/gate.sh` and `scripts/lint.sh` runs are recorded with
the bead's close notes.

## Follow-ups filed elsewhere

None.  The ghostel-side detection (`getent` through a TRAMP non-login
shell) could be fixed upstream by having ghostel read `/etc/passwd` or
accept a fallback by default; this bead keeps gascity's repair narrow
(only the stock unresolved `login-shell` entry) so an upstream fix
needs no gascity change.
