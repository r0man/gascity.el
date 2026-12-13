;;; gascity-terminal.el --- gascity shim over beads.el's tmux terminal -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; This file is part of gascity.el.

;;; Commentary:

;; tmux terminal support for gascity, now owned by beads.el
;; (`beads-terminal' + `beads-terminal-tmux', WI-14).  This module is the
;; compatibility shim (WI-15): every symbol gascity's own code and history
;; used forwards to the `beads-terminal-tmux-*' implementation, and the
;; gascity custom options are aliases of the beads ones, so nothing else
;; in gascity has to move.
;;
;; What cannot live in beads stays here, wrapped around the attach:
;;
;; - the rig-store buffer qualification (`gascity-remote-buffer-name'
;;   with the city root) so local and remote attaches -- and two
;;   same-host cities' attachments -- coexist;
;; - the I/O-free `project' of `gascity-context-install-project'
;;   (project.el's VC walk over TRAMP on every redisplay was a real
;;   hang, dashboard-v3 D9);
;; - the city-scoped beads eldoc (`gascity-terminal--beads-integrate'):
;;   the one install path, from the city captured at attach time;
;; - the gascity key map (`C-c b' -> `gascity-bead-show-at-point');
;; - the debug log of the attach argv.
;;
;; beads.el stays free of gascity: the only gascity-specific parameter
;; is the tmux SOCKET, passed through `beads-terminal-attach'.

;;; Code:

(require 'seq)
(require 'beads-terminal)
(require 'beads-terminal-tmux)
(require 'gascity-custom)
(require 'gascity-context)
(require 'gascity-remote)

(declare-function gascity--log "gascity")
(declare-function gascity-bead-show-at-point "gascity-section")
(declare-function gascity-beads--bead-path-cached "gascity-section" (id))
(declare-function gascity-beads-completion-install "gascity-beads-completion"
                  (&optional buffer dir))
(declare-function gascity-rigs-cached-prefixes "gascity-context")
(declare-function ghostel-create "ghostel"
                  (&optional name display identity))

(defvar ghostel-tramp-shells)

;;; Forwarded surface: every symbol gascity's own code and history used
;;; is a thin forward to the beads.el implementation (WI-14/WI-15).

(defalias 'gascity-terminal--arm-preload #'beads-terminal-tmux--arm-preload)
(defalias 'gascity-terminal--arm-wheel #'beads-terminal-tmux--arm-wheel)
(defalias 'gascity-terminal--attach-argv #'beads-terminal-tmux--attach-argv)
(defalias 'gascity-terminal--attach-script #'beads-terminal-tmux--attach-script)
(defalias 'gascity-terminal--backend-class #'beads-terminal-tmux--backend-class)
(defalias 'gascity-terminal--backend-loaded-p #'beads-terminal-tmux--backend-loaded-p)
(defalias 'gascity-terminal--backend-reports-mouse-p #'beads-terminal-tmux--backend-reports-mouse-p)
(defalias 'gascity-terminal--client-term #'beads-terminal-tmux--client-term)
(defalias 'gascity-terminal--ghostel-available-p #'beads-terminal-tmux--ghostel-available-p)
(defalias 'gascity-terminal--ghostel-control-key #'beads-terminal-tmux--ghostel-control-key)
(defalias 'gascity-terminal--ghostel-send #'beads-terminal-tmux--ghostel-send)
(defalias 'gascity-terminal--host-argv #'beads-terminal-tmux--host-argv)
(defalias 'gascity-terminal--lines #'beads-terminal-tmux--lines)
(defalias 'gascity-terminal--live-buffer #'beads-terminal-tmux--live-buffer)
(defalias 'gascity-terminal--mouse-ensure-script #'beads-terminal-tmux--mouse-ensure-script)
(defalias 'gascity-terminal--mouse-teardown-script #'beads-terminal-tmux--mouse-teardown-script)
(defalias 'gascity-terminal-pane-cwd #'beads-terminal-tmux-pane-cwd)
(defalias 'gascity-terminal-preload-backend #'beads-terminal-tmux-preload-backend)
(defalias 'gascity-terminal--preload-when-idle #'beads-terminal-tmux--preload-when-idle)
(defalias 'gascity-terminal--remote-term #'beads-terminal-tmux--remote-term)
(defalias 'gascity-terminal-run #'beads-terminal-tmux-run)
(defalias 'gascity-terminal--run-async #'beads-terminal-tmux--run-async)
(defalias 'gascity-terminal--schedule-preload #'beads-terminal-tmux--schedule-preload)
(defalias 'gascity-terminal--scroll-backend #'beads-terminal-tmux--scroll-backend)
(defalias 'gascity-terminal-scroll-key #'beads-terminal-tmux-scroll-key)
(defalias 'gascity-terminal--scroll-sequence #'beads-terminal-tmux--scroll-sequence)
(defalias 'gascity-terminal-scroll-toggle #'beads-terminal-tmux-scroll-toggle)
(defalias 'gascity-terminal-scroll-wheel #'beads-terminal-tmux-scroll-wheel)
(defalias 'gascity-terminal--send-raw #'beads-terminal-tmux--send-raw)
(defalias 'gascity-terminal--sh #'beads-terminal-tmux--sh)
(defalias 'gascity-terminal--socket-args #'beads-terminal-tmux--socket-args)
(defalias 'gascity-terminal--status-format #'beads-terminal-tmux--status-format)
(defalias 'gascity-terminal--status-install #'beads-terminal-tmux--status-install)
(defalias 'gascity-terminal--status-refresh #'beads-terminal-tmux--status-refresh)
(defalias 'gascity-terminal--status-script #'beads-terminal-tmux--status-script)
(defalias 'gascity-terminal--status-segment #'beads-terminal-tmux--status-segment)
(defalias 'gascity-terminal--status-stop #'beads-terminal-tmux--status-stop)
(defalias 'gascity-terminal--status-string #'beads-terminal-tmux--status-string)
(defalias 'gascity-terminal--status-teardown #'beads-terminal-tmux--status-teardown)
(defalias 'gascity-terminal--status-tick #'beads-terminal-tmux--status-tick)
(defalias 'gascity-terminal--tagged #'beads-terminal-tmux--tagged)
(defalias 'gascity-terminal--teardown-script #'beads-terminal-tmux--teardown-script)
(defalias 'gascity-terminal--term-probe-sh #'beads-terminal-tmux--term-probe-sh)
(defalias 'gascity-terminal--term-to-probe #'beads-terminal-tmux--term-to-probe)
(defalias 'gascity-terminal--tmux #'beads-terminal-tmux--tmux)
(defalias 'gascity-terminal--tmux-sh #'beads-terminal-tmux--tmux-sh)
(defalias 'gascity-terminal--unshadow-keys #'beads-terminal-tmux--unshadow-keys)
(defalias 'gascity-terminal--wheel-mouse-sequence #'beads-terminal-tmux--wheel-mouse-sequence)
(defalias 'gascity-terminal--window-list #'beads-terminal-tmux--window-list)
(defalias 'gascity-terminal--working-dir #'beads-terminal-tmux--working-dir)
(defalias 'gascity-terminal-tmux-session-exists-p #'beads-terminal-tmux-session-exists-p)

;;; Buffer-local state and modes follow their implementation.

;; The one bead-id eldoc install path (gascity-beads-eldoc); declared
;; rather than required, so this module stays below it in the load order.
(declare-function gascity-beads-eldoc-install "gascity-beads-eldoc"
                  (&optional buffer dir))
(defvar gascity-beads-eldoc--scope)

(defvaralias 'gascity-terminal-scroll-mode 'beads-terminal-tmux-scroll-mode)
(defvaralias 'gascity-terminal-wheel-mode 'beads-terminal-tmux-wheel-mode)
(defvaralias 'gascity-terminal--scroll-wheel-first
  'beads-terminal-tmux--scroll-wheel-first)
(defvaralias 'gascity-terminal--preload-state
  'beads-terminal-tmux--preload-state)
(defvaralias 'gascity-terminal--status-session
  'beads-terminal-tmux--status-session)
(defvaralias 'gascity-terminal--status-socket
  'beads-terminal-tmux--status-socket)
(defvaralias 'gascity-terminal--status-directory
  'beads-terminal-tmux--status-directory)
(defvaralias 'gascity-terminal--status-string
  'beads-terminal-tmux--status-string)
(defvaralias 'gascity-terminal--status-timer
  'beads-terminal-tmux--status-timer)
(defvaralias 'gascity-terminal--status-mirrored
  'beads-terminal-tmux--status-mirrored)
(defvaralias 'gascity-terminal--status-process
  'beads-terminal-tmux--status-process)

;;; The gascity key map on top of beads' attach buffer

;; beads.el's own attach map binds `C-c b' to `beads-show-at-point'; in a
;; gascity city the id belongs to a rig store, so gascity keeps its own
;; map binding `C-c b' to `gascity-bead-show-at-point'.  The scroll
;; sub-mode itself is beads' (`gascity-terminal-scroll-toggle' and
;; `gascity-terminal-scroll-mode' are aliases).
(defvar-keymap gascity-terminal-attach-map
  :doc "Keys gascity adds to its tmux attach buffers.
Active wherever `gascity-terminal--attach-keys' is set (see
`gascity-terminal--install-keys').  Only `C-c'-prefixed keys belong
here: vterm forwards everything else to the pty
\(`vterm-keymap-exceptions'), and the backends' copy modes own the
plain keys."
  "C-c b" #'gascity-bead-show-at-point
  "C-c s" #'gascity-terminal-scroll-toggle)

(defvar-local gascity-terminal--attach-keys nil
  "Non-nil in a gascity attach buffer: activates `gascity-terminal-attach-map'.")

;; An emulation map rather than a layer over the local map: vterm's copy
;; mode swaps the buffer's local map for its own (and back), which would
;; drop a local layer exactly when point can reach an id.
;; `emulation-mode-map-alists' outranks local and minor-mode maps in every
;; state, and the map binds so little that nothing is shadowed.
(add-to-list 'emulation-mode-map-alists
             `((gascity-terminal--attach-keys . ,gascity-terminal-attach-map)))

(defun gascity-terminal--install-keys (buffer)
  "Wire BUFFER as an attach buffer.  Returns BUFFER.
Activates `gascity-terminal-attach-map' and arms the out-of-the-box
wheel mode when the backend needs it (`gascity-terminal--arm-wheel')."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (setq gascity-terminal--attach-keys t)
      ;; A user who attaches to an agent's tmux session sees the agent's
      ;; own screen with no clue how to come back.  Escape is forwarded
      ;; to the agent, so the way out is tmux's detach prefix; say so in
      ;; the header line, appended to whatever the backend already shows.
      (setq-local header-line-format
                  (concat (or header-line-format "")
                          (propertize "  detach: C-b d" 'face 'gascity-dim)))
      (gascity-terminal--arm-wheel buffer)))
  buffer)

(defun gascity-terminal--project-root (dir store)
  "Return the project root for an attach buffer pinned to DIR.
STORE, when non-nil, is the agent's rig store directory; it is the root
when DIR sits under it (a polecat worktree inside the rig checkout), so
`project-name' shows the rig, not the worktree leaf.  Otherwise DIR
itself.  Both are directory names already; the comparison is a string
prefix — no file access."
  (let ((dir (file-name-as-directory dir)))
    (if (and store (stringp store)
             (string-prefix-p (file-name-as-directory store) dir))
        (file-name-as-directory store)
      dir)))

(defun gascity-terminal--beads-integrate (buffer city)
  "Install bead-id eldoc and completion in the attach BUFFER for CITY.
CITY is the city context captured when the attach started (the
calling buffer's installed scope first, else `gascity-context-city-root',
else nil); it delegates to `gascity-beads-eldoc-install' — the one
install path every gascity buffer uses (REQ-001, TS-1) — so the
resolver is a function of the id, never the agent's store: an id from
another rig, or a city-store id, resolves to its own store (REQ-002).
After it, the city-wide bead completion installer is called for the same
city behind an `fboundp' guard: the attach buffer is created by the
terminal backend, not the view factory, so this is its install site per
plan §10.  Only the buffer-local table function and CAPF are set — no
terminal key is bound and no live-terminal keymap changes; completion
stays reachable from the backend's copy/edit mode (`vterm-copy-mode',
`eat-copy-mode', `term-line-mode') with M-TAB/C-M-i (REQ-004).
Nil CITY installs nothing and starts no fill (D8), and a beads.el
without the eldoc variables is left alone.  Nothing here spawns gc.
Returns BUFFER when installed, nil otherwise."
  (prog1 (gascity-beads-eldoc-install buffer city)
    (when (fboundp 'gascity-beads-completion-install)
      (gascity-beads-completion-install buffer city))))

(defun gascity-terminal-attach-tmux (session &optional socket dir store)
  "Attach to tmux SESSION in a terminal buffer, without blocking Emacs.
SOCKET selects a non-default tmux server when set.  DIR is the working
directory for the spawned terminal.  STORE is the agent's rig store
directory when the caller knows it (`gascity-agent-attach-tmux' passes
the memoized one); it scopes the buffer's `project' root.  Bead eldoc
is city-scoped, never store-scoped: the captured city decides the
per-id resolver (REQ-002).
Signals a `user-error' when SESSION is empty, or at once for a remote
method plain ssh cannot reach.

A live terminal for SESSION is raised at once.  Otherwise ONE
asynchronous pre-step on the city's host (`gascity-terminal--run-async':
a local shell, or a local `ssh -T' pipe for a remote city — never TRAMP)
checks that the session exists, resolves tmux there, asks for terminfo
of the TERM the local backend advertises when it may be missing
\(`gascity-terminal--term-to-probe'), checks DIR, and turns the
session's tmux status bar off; when it answers, the terminal opens.  A
missing session is echoed (\"Can't find tmux session …\"), never
signalled from the callback.  The command returns at once (D9).

When `default-directory' is remote (a view of a remote city), the
terminal is a LOCAL ssh running tmux there (`gascity-terminal--attach-argv'
— ssh methods only) with the tmux path the pre-step found (`ssh HOST
cmd' runs no login shell, so a Guix profile tmux may be off its PATH),
and forcing `beads-terminal-tmux-remote-term' when the host lacks terminfo
for the backend's TERM (gce-25q).  The buffer name is city-qualified so
local and remote attaches — and two same-host cities' attaches —
coexist; its `default-directory' is pinned to DIR on the host when the
pre-step found it there, else to the city directory the attach came
from.

Pinned local or remote, the buffer then gets gascity's I/O-free
`project' (`gascity-context-install-project'), bead eldoc from the
captured city (`gascity-terminal--beads-integrate') and, when
`beads-terminal-tmux-mode-line-status' is non-nil, the asynchronous tmux
status mirror (`gascity-terminal--status-install').  Returns the live
terminal buffer when one was raised, else nil."
  (unless (and session (stringp session) (not (string-empty-p session)))
    (user-error "No tmux session for this agent"))
  (let* ((origin default-directory)
         ;; The city the attach's bead eldoc resolves against, captured
         ;; NOW: a re-attach from an attach buffer pinned to a polecat
         ;; worktree has its city only in the installed scope, and the
         ;; buffer's `default-directory' may sit outside the city tree.
         (eldoc-city (or (bound-and-true-p gascity-beads-eldoc--scope)
                         (gascity-context-city-root origin)))
         (remote (and (file-remote-p origin) origin))
         ;; Built first: an unsupported TRAMP method fails here with its
         ;; clear `user-error', before anything runs.
         (_ (gascity-terminal--attach-argv session socket remote))
         (buf-name (gascity-remote-buffer-name
                    (format "*gc-agent-%s*" session) nil
                    (or (gascity-context-city-root)
                        (gascity-remote-prefix origin))))
         (existing (gascity-terminal--live-buffer buf-name)))
    (if existing
        (gascity-terminal-run nil buf-name)
      (let* ((term (and remote (gascity-terminal--term-to-probe remote)))
             (host-dir (and remote dir (stringp dir) (not (string-empty-p dir))
                            (file-local-name
                             (or (gascity-remote-localize-path dir remote) dir))))
             (status-off beads-terminal-tmux-mode-line-status)
             (script (gascity-terminal--attach-script
                      session socket :term (cdr term) :dir host-dir
                      :status-off status-off)))
        (message "Attaching %s…" session)
        (gascity-terminal--run-async
         origin script
         (lambda (result)
           (let ((default-directory origin))
             (gascity-terminal--attach-finish
              result session socket dir store remote buf-name term host-dir
              status-off eldoc-city))))
        nil))))

(defun gascity-terminal--install-session-buffer (buffer store city)
  "Install gascity's terminal wiring in BUFFER, a session terminal.
STORE, when non-nil, is the agent's rig store directory: it scopes the
buffer's `project' root (`gascity-terminal--project-root').  CITY is
the city the bead-id eldoc resolves against, captured by the caller
before the spawn; nil installs nothing.  The shared post-spawn install
of every session terminal: the I/O-free `project', the gascity attach
keys and the city bead eldoc.  No tmux status mirror is installed here
— the gc-attach path has not resolved a tmux session or socket.
Returns BUFFER."
  (when (buffer-live-p buffer)
    (gascity-context-install-project
     buffer (gascity-terminal--project-root
             (buffer-local-value 'default-directory buffer) store))
    (gascity-terminal--install-keys buffer)
    (gascity-terminal--beads-integrate buffer city))
  buffer)

(defun gascity-terminal-run-session-command (argv target dir)
  "Run the gc session-attach ARGV for TARGET in a terminal buffer.
ARGV is the local argv built by `gascity-session-attach' (a local
`gc session attach' or a local `ssh -t HOST gc session attach').
DIR is the city directory the attach came from — local, or remote for
an ssh-family city.  The terminal client is spawned through
`beads-terminal-run' (vterm > eat > term), from DIR for a local city
and from `\"~/\"' for a remote one so the spawn never does TRAMP I/O;
the buffer's `default-directory' is then pinned to DIR.  The buffer
gets the shared session install (`gascity-terminal--install-session-buffer')
and the host-qualified `*gc-agent-TARGET*' name.  Returns the terminal
buffer; the command loop never waits (D9, plan §3)."
  (unless (and target (stringp target) (not (string-empty-p target)))
    (user-error "No session for this agent"))
  (let* ((dir (file-name-as-directory dir))
         (remote (and (file-remote-p dir) dir))
         (city (or (bound-and-true-p gascity-beads-eldoc--scope) dir))
         (buf-name (gascity-remote-buffer-name
                    (format "*gc-agent-%s*" target) nil city))
         (buf (beads-terminal-run argv buf-name (if remote "~/" dir))))
    (when (buffer-live-p buf)
      ;; A remote city's local ssh spawned from `"~/"', but the buffer
      ;; belongs to the city: pin it there for eldoc, project and later
      ;; commands.  A local city pins the directory it spawned from.
      (with-current-buffer buf
        (setq default-directory dir)))
    (gascity-terminal--install-session-buffer buf nil city)
    buf))

(defun gascity-terminal--attach-finish (result session socket dir store remote
buf-name term host-dir status-off eldoc-city)
  "Open the attach terminal after the pre-step answered RESULT.
RESULT is (EXIT . STDOUT) of `gascity-terminal--attach-script'.
SESSION, SOCKET, DIR, STORE, REMOTE, BUF-NAME, TERM, HOST-DIR,
STATUS-OFF and ELDOC-CITY are the attach's, see
`gascity-terminal-attach-tmux'.  Runs from a timer: reports problems
in the echo area, never signals."
  (let ((lines (gascity-terminal--lines (cdr result))))
    (cond
     ((member "beads-no-session" lines)
      (message "Can't find tmux session: %s (agent may have stopped)" session))
     ((not (member "beads-ok" lines))
      (message "tmux attach %s failed: %s" session
               (if (car result)
                   (or (car (last lines)) (format "exit %s" (car result)))
                 "no answer from the host (timed out)")))
     (t
      (let* ((tmux (gascity-terminal--tagged lines "beads-tmux:"))
             (tmux (and tmux (not (string-empty-p tmux)) tmux))
             (term-ok (member "beads-term-ok" lines))
             (forced (cond ((car term) (car term))
                           ((and (cdr term) (not term-ok)) beads-terminal-tmux-remote-term))))
        (when (and remote (cdr term) term-ok)
          (puthash (cons (gascity-remote-prefix remote) (cons :terminfo (cdr term)))
                   t gascity-remote--executable-cache))
        (let* ((argv (gascity-terminal--attach-argv
                      session socket remote (and remote tmux) forced))
               (buf (progn
                      (when (fboundp 'gascity--log)
                        (gascity--log 'info "tmux attach: %s"
                                      (mapconcat #'identity argv " ")))
                      (gascity-terminal-run argv buf-name (if remote "~/" dir)))))
          (when (and remote (buffer-live-p buf))
            ;; The local ssh spawned from a local directory, but the
            ;; buffer belongs to the city: pin the agent's directory on
            ;; the host when the pre-step found it, else the city
            ;; directory the attach came from.
            (with-current-buffer buf
              (setq default-directory
                    (if (and host-dir (member "beads-dir-ok" lines))
                        (file-name-as-directory
                         (concat (gascity-remote-prefix remote) host-dir))
                      remote))))
          (gascity-terminal--install-session-buffer buf store eldoc-city)
          (when (buffer-live-p buf)
            (gascity-terminal--status-install buf session socket remote
                                              status-off))
          buf))))))

;;; A shell in the city, local or remote (ghostel)

;; ghostel is the only terminal backend with TRAMP support, and it has
;; two addressable gaps on a remote city:
;;
;; - `M-x ghostel-new' (ghostel's own command) detects the remote login
;;   shell by running `getent passwd $LOGNAME' through TRAMP.  A TRAMP
;;   non-login shell's PATH need not contain getent, so the probe fails
;;   and ghostel falls back to the connection-local `shell-file-name'
;;   (/bin/sh): the terminal opens at a bare `sh-5.2$' with no profile.
;;   The stock `ghostel-tramp-shells' entry has no fallback to catch
;;   that.  `gascity-terminal--ghostel-tramp-shell-spec' supplies one,
;;   but only for exactly that unresolved stock entry, so explicit
;;   shells, fallbacks, extra arguments and catch-all entries still win.
;;
;; - vterm has TRAMP support (`vterm-tramp-shells', `make-process
;;   :file-handler t'), but its remote shell probe has the same getent
;;   gap: the stock `login-shell' entry has no fallback, so it falls back
;;   to `/bin/sh'.  `gascity-terminal--vterm-tramp-shell' repairs exactly
;;   that stock entry, preserving explicit user choices.  (vterm's
;;   remote PTY spawn can still hang on some hosts; ghostel remains the
;;   recommended remote terminal, and `gascity-shell' uses it.)
;;
;; `gascity-shell' is the porcelain command on top: a ghostel terminal in
;; the city directory (the remote login shell over TRAMP), falling back
;; to beads.el's terminal backend only for a local city without ghostel.

(defconst gascity-terminal--login-shells
  '("bash" "zsh" "fish" "nu" "nushell")
  "Shell basenames ghostel starts as login+interactive shells.")

(defun gascity-terminal--login-shell-p (shell)
  "Return non-nil when SHELL is a shell ghostel starts login+interactive.
SHELL is a program name or path; nil, an empty string and an
unrecognized shell such as /bin/sh return nil."
  (and (stringp shell)
       (not (string-empty-p shell))
       (member (file-name-nondirectory shell) gascity-terminal--login-shells)
       t))

(defun gascity-terminal--passwd-login-shell (passwd user)
  "Return USER's login shell parsed from the /etc/passwd text PASSWD.
Nil when USER has no entry.  NIS-style `+/-' entries are ignored."
  (when (and (stringp passwd) (stringp user) (not (string-empty-p user)))
    (let ((prefix (concat user ":")))
      (seq-some
       (lambda (line)
         (when (and (string-prefix-p prefix line)
                    (not (memq (aref line 0) '(?+ ?-))))
           (let ((fields (split-string line ":")))
             (and (> (length fields) 6)
                  (let ((shell (nth 6 fields)))
                    (and (not (string-empty-p shell)) shell))))))
       (split-string passwd "\n")))))

(defun gascity-terminal--remote-passwd-shell (&optional dir)
  "Return the login shell of DIR's remote user from the host's /etc/passwd.
DIR defaults to `default-directory'; a local DIR, an unreadable file
or a missing entry returns nil."
  (let* ((dir (or dir default-directory))
         (prefix (file-remote-p dir)))
    (when prefix
      (let ((user (or (file-remote-p dir 'user) (user-login-name))))
        (ignore-errors
          (with-temp-buffer
            (insert-file-contents (concat prefix "/etc/passwd"))
            (gascity-terminal--passwd-login-shell (buffer-string) user)))))))

(defun gascity-terminal--remote-login-shell (&optional dir)
  "Return a usable login shell for DIR's remote host, or nil.
The user's /etc/passwd shell wins when it is one ghostel starts
login+interactive; otherwise the first usable
`gascity-remote-shell-fallback' entry is returned.  Absolute entries
are probed on the host; a bare name is assumed to be on its PATH."
  (let* ((dir (or dir default-directory))
         (prefix (file-remote-p dir))
         (passwd (and prefix (gascity-terminal--remote-passwd-shell dir))))
    (when prefix
      (or (and (gascity-terminal--login-shell-p passwd) passwd)
          (seq-find (lambda (candidate)
                      (or (not (file-name-absolute-p candidate))
                          (file-executable-p (concat prefix candidate))))
                    gascity-remote-shell-fallback)))))

(defun gascity-terminal--ghostel-login-shell-fallback-p (method shells)
  "Return non-nil when METHOD's SHELLS entry needs a fallback.
SHELLS is a `ghostel-tramp-shells' value.  True only for the stock
auto-detected shape: `login-shell' with no fallback slot, no extra
arguments, and no catch-all default entry.  An explicit shell,
fallback or argument list, or a catch-all entry, is the user's
answer and returns nil."
  (let ((entry (cdr (assoc method shells))))
    (and entry
         (eq (car entry) 'login-shell)
         (null (cadr entry))
         (null (cddr entry))
         (not (assoc t shells)))))

(defun gascity-terminal--ghostel-tramp-shell-spec (orig method)
  "Around `ghostel--tramp-shell-spec': repair a failed remote shell probe.
Calls ORIG for METHOD; when that resolves nothing for a remote buffer
whose entry is the stock unresolved `login-shell', return
`gascity-terminal--remote-login-shell' as a (PROGRAM . ARGS) spec
instead of letting ghostel fall back to `shell-file-name'.  Every
other case is ORIG's answer unchanged."
  (or (funcall orig method)
      (when (and (file-remote-p default-directory)
                 (gascity-terminal--ghostel-login-shell-fallback-p
                  method (and (boundp 'ghostel-tramp-shells)
                              ghostel-tramp-shells)))
        (let ((shell (gascity-terminal--remote-login-shell)))
          (and shell (cons shell nil))))))

(defun gascity-terminal--install-ghostel-remote-shell-fix ()
  "Advise ghostel's remote shell resolution, once."
  (when (fboundp 'ghostel--tramp-shell-spec)
    (unless (advice-member-p #'gascity-terminal--ghostel-tramp-shell-spec
                             'ghostel--tramp-shell-spec)
      (advice-add 'ghostel--tramp-shell-spec :around
                  #'gascity-terminal--ghostel-tramp-shell-spec))))


(defun gascity-terminal--vterm-login-shell-fallback-p (method shells)
  "Return non-nil when METHOD's SHELLS entry needs a remote fallback.
SHELLS is a `vterm-tramp-shells' value.  True only for the stock
auto-detected shape: `login-shell' with no fallback slot and no
catch-all default entry.  An explicit shell, a user fallback or a
catch-all entry is the user's answer and returns nil."
  (let ((entry (cdr (assoc method shells))))
    (and entry
         (or (eq (car entry) 'login-shell)
             (and (consp (car entry)) (eq (cadr (car entry)) 'login-shell)))
         (null (cadr entry))
         (not (assoc t shells)))))

(defun gascity-terminal--vterm-tramp-shell (orig method)
  "Around `vterm--tramp-get-shell': repair a failed remote shell probe.
Calls ORIG for METHOD; when that resolves nothing for a remote buffer
whose entry is the stock unresolved `login-shell', return
`gascity-terminal--remote-login-shell' instead of letting vterm fall
back to the connection-local `shell-file-name' (/bin/sh).  Every other
case is ORIG's answer unchanged."
  (or (funcall orig method)
      (when (and (file-remote-p default-directory)
                 (gascity-terminal--vterm-login-shell-fallback-p
                  method (and (boundp 'vterm-tramp-shells)
                              vterm-tramp-shells)))
        (gascity-terminal--remote-login-shell))))

(defun gascity-terminal--install-vterm-remote-shell-fix ()
  "Advise vterm's remote shell resolution, once."
  (when (fboundp 'vterm--tramp-get-shell)
    (unless (advice-member-p #'gascity-terminal--vterm-tramp-shell
                             'vterm--tramp-get-shell)
      (advice-add 'vterm--tramp-get-shell :around
                  #'gascity-terminal--vterm-tramp-shell))))

(defun gascity-terminal--install-optional-terminal-fixes (&optional file)
  "Install the ghostel/vterm advice now or when FILE loads.
FILE is the argument from `after-load-functions': nil installs against
whatever is already loaded, while a file name installs only that
backend once it has loaded.  Package-lint rejects
`with-eval-after-load' in packages, so the hook is the supported
late-load seam."
  (when (or (null file) (string-match-p "/ghostel" file))
    (gascity-terminal--install-ghostel-remote-shell-fix))
  (when (or (null file) (string-match-p "/vterm" file))
    (gascity-terminal--install-vterm-remote-shell-fix)))

;; Install for already-loaded backends now; catch later loads via a hook.
(gascity-terminal--install-optional-terminal-fixes)
(unless (memq #'gascity-terminal--install-optional-terminal-fixes
              after-load-functions)
  (add-hook 'after-load-functions
            #'gascity-terminal--install-optional-terminal-fixes))


(defun gascity-terminal--shell-directory (&optional dir)
  "Return the directory a shell should start in for DIR.
DIR wins; otherwise the city root, and failing that
`default-directory'.  The result ends in a slash."
  (file-name-as-directory
   (or dir (gascity-context-city-root) default-directory)))

(defun gascity-terminal--ghostel-ready-p ()
  "Return non-nil when ghostel is installed and can create a terminal."
  (and (require 'ghostel nil t)
       (fboundp 'ghostel-create)))

(defun gascity-terminal--shell-ghostel (dir city)
  "Open DIR in a new ghostel terminal, scoped to CITY.
CITY is the city the shell was opened from (nil outside a city); it
scopes the buffer's bead eldoc.  The buffer name follows the shared
view scheme: the city root when there is one, else the host-only
qualification.  Returns the terminal buffer."
  (let* ((name (gascity-remote-buffer-name
                "*gascity-shell*" dir (or city (file-remote-p dir))))
         (buf (ghostel-create
               name
               (append display-buffer--same-window-action
                       '((category . comint))))))
    (when (buffer-live-p buf)
      (with-current-buffer buf
        (setq default-directory dir)
        (gascity-context-install-project buf dir)
        (gascity-terminal--beads-integrate buf city)))
    buf))

(defun gascity-terminal--shell-beads (dir city)
  "Open a local shell in DIR through beads.el's terminal backend.
CITY qualifies the buffer name exactly as in
`gascity-terminal--shell-ghostel'.  Returns the terminal buffer."
  (let* ((shell (or (getenv "SHELL") shell-file-name "/bin/sh"))
         (shell (if (string-empty-p shell) "/bin/sh" shell)))
    (gascity-terminal-run (list shell)
                          (gascity-remote-buffer-name
                           "*gascity-shell*" dir
                           (or city (file-remote-p dir)))
                          dir)))

;;;###autoload
(defun gascity-shell (&optional dir)
  "Start a shell in DIR, defaulting to the city root.
With a prefix argument, read DIR interactively.  In a remote city the
shell is the remote user's login shell over TRAMP in a ghostel
terminal; ghostel's `getent' probe is backed by a /etc/passwd lookup
and `gascity-remote-shell-fallback'.  A local city uses ghostel when
it is installed and beads.el's terminal backend otherwise.  A remote
shell without ghostel signals a `user-error' rather than quietly
starting a local shell; vterm supports TRAMP but its remote PTY path
can hang, so ghostel is the reliable remote choice."
  (interactive
   (list (and current-prefix-arg
              (read-directory-name "Shell in: " nil default-directory t))))
  (let* ((dir (gascity-terminal--shell-directory dir))
         (city (or (bound-and-true-p gascity-beads-eldoc--scope)
                   (gascity-context-city-root)))
         (remote (file-remote-p dir))
         (default-directory dir))
    (cond
     ((gascity-terminal--ghostel-ready-p)
      (gascity-terminal--shell-ghostel dir city))
     (remote
      (user-error
       "Remote shell needs ghostel; install it (vterm's TRAMP PTY path can hang)"))
     (t (gascity-terminal--shell-beads dir city)))))

;;; Backend preload

;; The first attach of a session loads the terminal backend's library
;; (vterm, eat, term ...) while deciding the TERM: ~240 ms of blocked
;; command loop on a cold Emacs.  The first gascity view to open
;; schedules that load ahead of time, on genuine idle, once per session.
(add-hook 'gascity-view-created-functions #'beads-terminal-tmux--schedule-preload)

(provide 'gascity-terminal)
;;; gascity-terminal.el ends here
