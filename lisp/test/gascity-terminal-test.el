;;; gascity-terminal-test.el --- Terminal session-command tests -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; This file is part of gascity.el.

;;; Commentary:

;; WI-4 of the session/agent porcelain decomposition (plan §3): the
;; resume-aware attach spawns through `beads-terminal-run' and then
;; installs the shared session wiring — the I/O-free project, the
;; gascity attach keys and the city bead eldoc — without the tmux status
;; mirror.  A remote city spawns the local terminal client from
;; `"~/"' and pins the buffer to the remote city afterwards.  The
;; terminal backend and the eldoc install are stubbed; no process runs.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'gascity)
(require 'gascity-test-helpers)
(require 'gascity-terminal)

(defvar gascity-test-terminal--counter 0
  "Counter making the stubbed terminal buffers unique per test.")

(defun gascity-test-terminal--stub-run (spawn-state)
  "Return a `beads-terminal-run' stub recording into SPAWN-STATE.
SPAWN-STATE is a cons (CAPTURED . BUFFER); CAPTURED receives
\(ARGV BUFFER-NAME DIR)."
  (lambda (argv buffer-name dir)
    (setcar spawn-state (list argv buffer-name dir))
    (cdr spawn-state)))

(ert-deftest gascity-test-terminal-run-session-command-installs-local ()
  "A local session terminal gets the project, attach keys and bead eldoc.
The tmux status mirror is not installed (no tmux session was resolved)."
  (let* ((city (file-name-as-directory (make-temp-file "gascity-term-city-" t)))
         (buffer (generate-new-buffer
                  (format " *gascity-term-%s*"
                          (cl-incf gascity-test-terminal--counter))))
         (spawn (cons nil buffer))
         (eldoc nil)
         (status-install nil))
    (unwind-protect
        (cl-letf (((symbol-function 'beads-terminal-run)
                   (gascity-test-terminal--stub-run spawn))
                  ((symbol-function 'gascity-beads-eldoc-install)
                   (lambda (buf scope) (setq eldoc (list buf scope)) buf))
                  ((symbol-function 'gascity-beads-completion-install)
                   (lambda (&rest _) nil))
                  ((symbol-function 'gascity-terminal--status-install)
                   (lambda (&rest _) (setq status-install t))))
          (should (eq (gascity-terminal-run-session-command
                       '("gc" "session" "attach" "sess") "sess" city)
                      buffer))
          (should (equal (nth 2 (car spawn)) city))
          (should (string-prefix-p "*gc-agent-sess" (nth 1 (car spawn))))
          (with-current-buffer buffer
            (should (equal default-directory city))
            (should (equal gascity-context-project-root city))
            (should gascity-terminal--attach-keys))
          (should (equal (cadr eldoc) city))
          (should-not status-install))
      (when (buffer-live-p buffer) (kill-buffer buffer))
      (ignore-errors (delete-directory city t)))))

(ert-deftest gascity-test-terminal-run-session-command-remote-spawn-dir ()
  "A remote city spawns from `\"~/\"' and is pinned to the remote city.
The buffered install then runs against the remote city, never from
TRAMP I/O on the spawn path."
  (let* ((city "/ssh:example.test:/home/u/city/")
         (buffer (generate-new-buffer
                  (format " *gascity-term-%s*"
                          (cl-incf gascity-test-terminal--counter))))
         (spawn (cons nil buffer))
         (eldoc nil))
    (unwind-protect
        (cl-letf (((symbol-function 'beads-terminal-run)
                   (gascity-test-terminal--stub-run spawn))
                  ((symbol-function 'gascity-beads-eldoc-install)
                   (lambda (buf scope) (setq eldoc (list buf scope)) buf))
                  ((symbol-function 'gascity-beads-completion-install)
                   (lambda (&rest _) nil))
                  ((symbol-function 'gascity-terminal--status-install)
                   (lambda (&rest _) (error "no tmux status mirror"))))
          (should (eq (gascity-terminal-run-session-command
                       '("ssh" "-t" "example.test" "gc" "session" "attach" "sess")
                       "sess" city)
                      buffer))
          (should (equal (nth 2 (car spawn)) "~/"))
          (with-current-buffer buffer
            (should (equal default-directory city))
            (should (equal gascity-context-project-root city))
            (should gascity-terminal--attach-keys))
          (should (equal (cadr eldoc) city)))
      (when (buffer-live-p buffer) (kill-buffer buffer)))))

(ert-deftest gascity-test-terminal-run-session-command-requires-target ()
  "A blank session target is refused before any terminal spawn."
  (let ((spawned nil))
    (cl-letf (((symbol-function 'beads-terminal-run)
               (lambda (&rest _) (setq spawned t) nil)))
      (should-error (gascity-terminal-run-session-command
                     '("gc" "session" "attach") "" default-directory)
                    :type 'user-error)
      (should-not spawned))))

(provide 'gascity-terminal-test)
;;; gascity-terminal-test.el ends here
