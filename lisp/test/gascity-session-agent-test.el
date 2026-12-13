;;; gascity-session-agent-test.el --- Session/agent porcelain tests -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; This file is part of gascity.el.

;;; Commentary:

;; WI-4 of the session/agent porcelain decomposition (plan §3, REQ-004,
;; REQ-010, REQ-011, REQ-013): the resume-aware `gc session attach'
;; command and its terminal dispatch.  The gc boundary is stubbed;
;; nothing here runs gc or opens a real terminal.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'gascity)
(require 'gascity-test-helpers)

(defun gascity-session-agent-test--city ()
  "Return a fresh local city directory (with `city.toml')."
  (let ((dir (file-name-as-directory (make-temp-file "gascity-attach-city-" t))))
    (with-temp-file (expand-file-name "city.toml" dir) (insert ""))
    dir))

;;; Command class

(ert-deftest gascity-test-session-attach-argv ()
  "`session attach' emits the subcommand and target, and no `--json'."
  (let ((command (gascity-command-session-attach :target "sess")))
    (should (equal (gascity-command-arguments command)
                   '("session" "attach" "sess")))
    (should-not (gascity-command-validate command))))

(ert-deftest gascity-test-session-attach-requires-target ()
  "A blank attach target is rejected locally."
  (should (equal (gascity-command-validate (gascity-command-session-attach))
                 "a session target is required")))

;;; Terminal argv

(ert-deftest gascity-test-session-attach-argv-local ()
  "A local city runs gc directly with the city-targeting tokens."
  (let* ((city (gascity-session-agent-test--city))
         (gascity-context-city city)
         (default-directory city)
         (gascity-executable "gc"))
    (should (equal (gascity-action--session-attach-argv "sess" city)
                   (list "gc" "--city" city "session" "attach" "sess")))
    (unwind-protect
        (delete-directory city t)
      (ignore-errors (delete-directory city t)))))

(ert-deftest gascity-test-session-attach-argv-ssh-remote ()
  "An ssh-family remote city runs gc on the host through `ssh -t'."
  (let* ((city "/ssh:example.test:/home/u/city/")
         (gascity-context-city city)
         (default-directory city)
         (gascity-executable "gc")
         (executable "/gnu/store/test-gc/bin/gc"))
    (cl-letf (((symbol-function 'gascity-remote-find-executable)
               (lambda (&rest _) executable)))
      (should (equal (gascity-action--session-attach-argv "sess" city)
                     (append '("ssh" "-t" "example.test")
                             (mapcar #'shell-quote-argument
                                     (list executable "--city" "/home/u/city/"
                                           "session" "attach" "sess"))))))))

(ert-deftest gascity-test-session-attach-non-ssh-remote-errors ()
  "A non-ssh TRAMP method has no terminal transport and says so."
  (let* ((city "/sudo::/tmp/gascity-city/")
         (gascity-context-city city)
         (default-directory city))
    (should-error (gascity-action--session-attach-argv "sess" city)
                  :type 'user-error)))

(ert-deftest gascity-test-session-attach-spawns-terminal-once ()
  "The prompted attach builds the argv and calls the terminal path once.
It never enters the action lane and never confirms."
  (let* ((city (gascity-session-agent-test--city))
         (gascity-context-city city)
         (default-directory city)
         (gascity-executable "gc")
         (calls nil))
    (unwind-protect
        (cl-letf (((symbol-function 'gascity-action--read-session)
                   (lambda (&rest _) "sess"))
                  ((symbol-function 'gascity-terminal-run-session-command)
                   (lambda (argv target dir)
                     (push (list argv target dir) calls)
                     nil))
                  ((symbol-function 'gascity-command-execute-interactive)
                   (lambda (&rest _) (error "attach must not use the action lane")))
                  ((symbol-function 'gascity-action--confirm)
                   (lambda (&rest _) (error "attach must not confirm"))))
          (gascity-session-attach "sess")
          (should (equal calls
                         (list (list (list "gc" "--city" city
                                           "session" "attach" "sess")
                                     "sess" city)))))
      (ignore-errors (delete-directory city t)))))

(provide 'gascity-session-agent-test)
;;; gascity-session-agent-test.el ends here
