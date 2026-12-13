;;; gascity-session-agent-test.el --- Session/agent porcelain commands -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; This file is part of gascity.el.

;;; Commentary:

;; WI-1 of the session/agent porcelain plan (§1, §4; REQ-002, REQ-003,
;; REQ-004, REQ-005, REQ-006, REQ-008, REQ-011): the new command
;; classes, their validation, and the pure cached-target helpers.
;;
;; Everything here is offline.  Command construction reads no process,
;; and the helpers read only the payload store — the guard test stubs
;; the synchronous gc boundary and fails if a command line or helper
;; reaches it.  The interactive verbs, the logs view, the terminal
;; attach path, keys, the coverage matrix and documentation land in
;; their own work items and are deliberately not exercised here.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'gascity)
(require 'gascity-test-helpers)

;;; Fixtures

(defconst gascity-session-agent-test--agents
  '((agents . [((name . "dog") (qualified_name . "bd.dog") (scope . "city"))
               ((name . "gc.design-author")
                (qualified_name . "gascity.el/gc.design-author")
                (scope . "rig"))]))
  "A `gc agent list' payload: one city-scoped and one rig-scoped template.")

(defconst gascity-session-agent-test--sessions
  '((sessions . [((template . "gascity.el/gc.design-author"))
                 ((template . "dog"))
                 ((template . "gascity.el/gc.design-author"))]))
  "A `gc session list' payload with a duplicate observed template.")

(defun gascity-session-agent-test--argv (command)
  "Return COMMAND's argv after its executable."
  (gascity-command-arguments command))

(defun gascity-session-agent-test--store (agent-list session-list)
  "Return a `gascity-store-peek' stub answering AGENT-LIST and SESSION-LIST."
  (lambda (args &optional _dir)
    (pcase args
      (`("agent" "list") agent-list)
      (`("session" "list") session-list)
      (_ nil))))

;;; Command-line construction (plan §1)

(ert-deftest gascity-test-session-agent-subcommands ()
  "The new classes derive the intended gc subcommand."
  (should (equal (gascity-command-subcommand (gascity-command-session-new))
                 "session new"))
  (should (equal (gascity-command-subcommand (gascity-command-session-attach))
                 "session attach"))
  (should (equal (gascity-command-subcommand (gascity-command-session-logs))
                 "session logs"))
  (should (equal (gascity-command-subcommand (gascity-command-session-submit))
                 "session submit"))
  (should (equal (gascity-command-subcommand (gascity-command-agent-add))
                 "agent add"))
  (should (equal (gascity-command-subcommand (gascity-command-agent-suspend))
                 "agent suspend"))
  (should (equal (gascity-command-subcommand (gascity-command-agent-resume))
                 "agent resume")))

(ert-deftest gascity-test-session-new-command-line ()
  "`session new' emits --no-attach always, plus the optional title/alias."
  (should (equal (gascity-session-agent-test--argv
                  (gascity-command-session-new :template "helper"))
                 '("session" "new" "helper" "--json" "--no-attach")))
  (should (equal (gascity-session-agent-test--argv
                  (gascity-command-session-new
                   :template "helper" :alias "sky" :title "Debug auth"))
                 '("session" "new" "helper" "--json"
                   "--alias" "sky" "--title" "Debug auth" "--no-attach")))
  (should (equal (gascity-session-agent-test--argv
                  (gascity-command-session-new
                   :template "helper" :title-hint "fix the login loop"))
                 '("session" "new" "helper" "--json"
                   "--title-hint" "fix the login loop" "--no-attach")))
  (should (member "--json"
                  (gascity-session-agent-test--argv
                   (gascity-command-session-new :template "helper")))))

(ert-deftest gascity-test-session-attach-command-line ()
  "`session attach' carries only the target and no --json (gc has none)."
  (should (equal (gascity-session-agent-test--argv
                  (gascity-command-session-attach :target "mayor"))
                 '("session" "attach" "mayor")))
  (should-not (member "--json"
                      (gascity-session-agent-test--argv
                       (gascity-command-session-attach :target "mayor")))))

(ert-deftest gascity-test-session-logs-command-line ()
  "`session logs' carries the bounded snapshot flags."
  (should (equal (gascity-session-agent-test--argv
                  (gascity-command-session-logs :target "mayor"))
                 '("session" "logs" "mayor" "--json")))
  (should (equal (gascity-session-agent-test--argv
                  (gascity-command-session-logs
                   :target "mayor" :tail "20" :follow t))
                 '("session" "logs" "mayor" "--json" "--tail" "20" "--follow")))
  (should (equal (gascity-session-agent-test--argv
                  (gascity-command-session-logs
                   :target "mayor" :tail "0" :follow nil))
                 '("session" "logs" "mayor" "--json" "--tail" "0"))))

(ert-deftest gascity-test-session-submit-command-line ()
  "`session submit' serializes both positionals and every intent."
  (should (equal (gascity-session-agent-test--argv
                  (gascity-command-session-submit
                   :target "mayor" :message "status update"))
                 '("session" "submit" "mayor" "status update")))
  (dolist (intent '("default" "follow_up" "interrupt_now"))
    (should (equal (gascity-session-agent-test--argv
                    (gascity-command-session-submit
                     :target "mayor" :message "hi" :intent intent))
                   (list "session" "submit" "mayor" "hi"
                         "--intent" intent))))
  (should-not (member "--json"
                      (gascity-session-agent-test--argv
                       (gascity-command-session-submit
                        :target "mayor" :message "hi")))))

(ert-deftest gascity-test-agent-add-command-line ()
  "`agent add' serializes its scaffold flags and never the legacy --dir."
  (should (equal (gascity-session-agent-test--argv
                  (gascity-command-agent-add :name "worker"))
                 '("agent" "add" "--name" "worker")))
  (should (equal (gascity-session-agent-test--argv
                  (gascity-command-agent-add
                   :name "worker" :prompt-template "worker.md" :suspended t))
                 '("agent" "add" "--name" "worker"
                   "--prompt-template" "worker.md" "--suspended")))
  (let ((argv (gascity-session-agent-test--argv
               (gascity-command-agent-add
                :name "worker" :prompt-template "worker.md" :suspended t))))
    (should-not (member "--dir" argv))
    (should-not (member "-d" argv))))

(ert-deftest gascity-test-agent-config-command-lines ()
  "Config suspend/resume carry the configured name as a positional."
  (should (equal (gascity-session-agent-test--argv
                  (gascity-command-agent-suspend :name "dog"))
                 '("agent" "suspend" "dog")))
  (should (equal (gascity-session-agent-test--argv
                  (gascity-command-agent-resume :name "dog"))
                 '("agent" "resume" "dog")))
  (should-not (member "--json"
                      (gascity-session-agent-test--argv
                       (gascity-command-agent-suspend :name "dog")))))

;;; Validation (plan §1, REQ-008)

(ert-deftest gascity-test-session-new-validation ()
  "A template is required; title and title-hint are mutually exclusive."
  (should (equal (gascity-command-validate (gascity-command-session-new))
                 "a session template is required"))
  (should (equal (gascity-command-validate
                  (gascity-command-session-new :template "  "))
                 "a session template is required"))
  (should-not (gascity-command-validate
               (gascity-command-session-new :template "helper")))
  (should-not (gascity-command-validate
               (gascity-command-session-new
                :template "helper" :title "T")))
  (should-not (gascity-command-validate
               (gascity-command-session-new
                :template "helper" :title-hint "hint")))
  (should (equal (gascity-command-validate
                  (gascity-command-session-new
                   :template "helper" :title "T" :title-hint "hint"))
                 "`title' and `title-hint' are mutually exclusive")))

(ert-deftest gascity-test-session-attach-and-logs-validation ()
  "Attach/logs require a target; logs' tail must be a non-negative integer."
  (should (equal (gascity-command-validate (gascity-command-session-attach))
                 "a session target is required"))
  (should-not (gascity-command-validate
               (gascity-command-session-attach :target "mayor")))
  (should (equal (gascity-command-validate (gascity-command-session-logs))
                 "a session target is required"))
  (should-not (gascity-command-validate
               (gascity-command-session-logs :target "mayor")))
  (dolist (tail '("0" "1" "250"))
    (should-not (gascity-command-validate
                 (gascity-command-session-logs :target "mayor" :tail tail))))
  (dolist (tail '("-1" "1.5" "ten"))
    (should (equal (gascity-command-validate
                    (gascity-command-session-logs :target "mayor" :tail tail))
                   "`tail' must be a non-negative integer"))))

(ert-deftest gascity-test-session-submit-validation ()
  "Submit requires a target and message; intent must be a known value."
  (should (equal (gascity-command-validate (gascity-command-session-submit))
                 "a session target is required"))
  (should (equal (gascity-command-validate
                  (gascity-command-session-submit :target "mayor"))
                 "a message is required"))
  (should-not (gascity-command-validate
               (gascity-command-session-submit
                :target "mayor" :message "hi")))
  (dolist (intent '("default" "follow_up" "interrupt_now"))
    (should-not (gascity-command-validate
                 (gascity-command-session-submit
                  :target "mayor" :message "hi" :intent intent))))
  (should (equal (gascity-command-validate
                  (gascity-command-session-submit
                   :target "mayor" :message "hi" :intent "later"))
                 "`intent' must be one of default, follow_up or interrupt_now")))

(ert-deftest gascity-test-agent-validation ()
  "Agent names are required and must be path-free words."
  (should (equal (gascity-command-validate (gascity-command-agent-add))
                 "an agent name is required"))
  (should (equal (gascity-command-validate
                  (gascity-command-agent-add :name "  "))
                 "an agent name is required"))
  (dolist (name '("worker" "my.worker_1-x" "Mayor2"))
    (should-not (gascity-command-validate
                 (gascity-command-agent-add :name name))))
  (dolist (name '("bad/name" "../worker" ".hidden" "has space"))
    (should (equal (gascity-command-validate
                    (gascity-command-agent-add :name name))
                   "an agent name must be a path-free word")))
  (should (equal (gascity-command-validate (gascity-command-agent-suspend))
                 "an agent name is required"))
  (should-not (gascity-command-validate
               (gascity-command-agent-suspend :name "dog")))
  (should (equal (gascity-command-validate (gascity-command-agent-resume))
                 "an agent name is required"))
  (should-not (gascity-command-validate
               (gascity-command-agent-resume :name "dog"))))

;;; Cached target helpers (plan §4, REQ-011)

(ert-deftest gascity-test-session-new-templates ()
  "Templates union configured agents and observed session templates."
  (cl-letf (((symbol-function 'gascity-store-peek)
             (gascity-session-agent-test--store
              gascity-session-agent-test--agents
              gascity-session-agent-test--sessions)))
    (should (equal (gascity-session-new--templates)
                   '("dog" "gascity.el/gc.design-author")))))

(ert-deftest gascity-test-session-new-templates-cold-store ()
  "A cold store yields nil templates, not an error."
  (cl-letf (((symbol-function 'gascity-store-peek) (lambda (&rest _) nil)))
    (should-not (gascity-session-new--templates))
    (should-not (gascity-action--configured-agent-names))))

(ert-deftest gascity-test-configured-agent-names ()
  "Configured names normalize city entries by name and rig ones by qualified name."
  (cl-letf (((symbol-function 'gascity-store-peek)
             (gascity-session-agent-test--store
              gascity-session-agent-test--agents nil)))
    (should (equal (gascity-action--configured-agent-names)
                   '("dog" "gascity.el/gc.design-author")))))

(ert-deftest gascity-test-agent-config-name ()
  "At-point agents normalize to their configured name, pool suffix included."
  (cl-letf (((symbol-function 'gascity-store-peek)
             (gascity-session-agent-test--store
              gascity-session-agent-test--agents nil)))
    (should (equal (gascity-agent-config-name
                    (gascity-agent :name "gascity.el/gc.design-author-1"))
                   "gascity.el/gc.design-author"))
    (should (equal (gascity-agent-config-name
                    (gascity-agent :name "bd.dog-1"))
                   "dog"))
    (should (equal (gascity-agent-config-name "gascity.el/gc.design-author")
                   "gascity.el/gc.design-author"))
    (should (equal (gascity-agent-config-name "dog") "dog"))
    (let ((err (should-error (gascity-agent-config-name "bd.cat-1")
                             :type 'user-error)))
      (should (string-match-p "No configured agent bd.cat-1 in this city"
                              (error-message-string err))))
    (should-error (gascity-agent-config-name nil) :type 'user-error)))

;;; No render-time gc (REQ-011)

(ert-deftest gascity-test-session-agent-no-synchronous-gc ()
  "Building command lines and reading the helpers never spawns a sync gc."
  (let ((sync-calls nil))
    (cl-letf (((symbol-function 'gascity-reader-read)
               (lambda (&rest _) (push :read sync-calls) nil))
              ((symbol-function 'process-file)
               (lambda (&rest _) (push :process sync-calls) 0))
              ((symbol-function 'gascity-store-peek)
               (gascity-session-agent-test--store
                gascity-session-agent-test--agents
                gascity-session-agent-test--sessions)))
      (gascity-session-agent-test--argv
       (gascity-command-session-new :template "dog" :alias "rex"))
      (gascity-session-agent-test--argv
       (gascity-command-session-attach :target "dog"))
      (gascity-session-agent-test--argv
       (gascity-command-session-logs :target "dog" :tail "10"))
      (gascity-session-agent-test--argv
       (gascity-command-session-submit
        :target "dog" :message "hi" :intent "default"))
      (gascity-session-agent-test--argv
       (gascity-command-agent-add :name "worker"))
      (gascity-session-agent-test--argv
       (gascity-command-agent-suspend :name "dog"))
      (gascity-session-agent-test--argv
       (gascity-command-agent-resume :name "dog"))
      (gascity-session-new--templates)
      (gascity-action--configured-agent-names)
      (gascity-agent-config-name "bd.dog-1")
      (should-not sync-calls))))

(provide 'gascity-session-agent-test)
;;; gascity-session-agent-test.el ends here
