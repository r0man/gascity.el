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

;;; Interactive verbs (plan §2, REQ-002/REQ-003/REQ-006/REQ-008/REQ-010/REQ-011)

(defun gascity-session-agent-test--actions (thunk)
  "Run THUNK recording `gascity-command-act-async' calls, oldest first.
Return a list of (COMMAND . KEYS), one per call.  Nothing is started."
  (let (calls)
    (cl-letf (((symbol-function 'gascity-command-act-async)
               (lambda (command &rest keys)
                 (push (cons command keys) calls)
                 nil)))
      (funcall thunk))
    (nreverse calls)))

(defun gascity-session-agent-test--echo (keys &rest on-success-args)
  "Call KEYS' `:on-success' with ON-SUCCESS-ARGS; return the echoed texts."
  (let (messages)
    (cl-letf (((symbol-function 'message)
               (lambda (format-string &rest args)
                 (push (apply #'format format-string args) messages))))
      (apply (plist-get keys :on-success) on-success-args))
    (nreverse messages)))

(ert-deftest gascity-test-session-new-verb-builds-command ()
  "`session new' prompts from the cached store and starts one action lane.
It emits --no-attach, never attaches/peeks, and never creates a bead."
  (let (calls completions forbidden)
    (cl-letf (((symbol-function 'gascity-store-peek)
               (gascity-session-agent-test--store
                gascity-session-agent-test--agents
                gascity-session-agent-test--sessions))
              ((symbol-function 'completing-read)
               (lambda (_prompt collection &rest _)
                 (setq completions collection)
                 "gascity.el/gc.design-author"))
              ((symbol-function 'read-string)
               (lambda (prompt &rest _)
                 (cond ((string-prefix-p "Alias" prompt) "sky")
                       ((string-prefix-p "Title (empty" prompt) "Debug auth")
                       (t (error "unexpected prompt %s" prompt)))))
              ((symbol-function 'gascity-command-session-attach)
               (lambda (&rest _) (push :attach forbidden)))
              ((symbol-function 'gascity-command-session-peek)
               (lambda (&rest _) (push :peek forbidden)))
              ((symbol-function 'gascity-command-bd-create)
               (lambda (&rest _) (push :bead forbidden))))
      (setq calls (gascity-session-agent-test--actions
                   (lambda () (call-interactively #'gascity-session-new)))))
    (should (equal completions '("dog" "gascity.el/gc.design-author")))
    (should (= 1 (length calls)))
    (should-not forbidden)
    (let* ((command (caar calls))
           (keys (cdar calls)))
      (should (eq (eieio-object-class command) 'gascity-command-session-new))
      (should (equal (gascity-session-agent-test--argv command)
                     '("session" "new" "gascity.el/gc.design-author" "--json"
                       "--alias" "sky" "--title" "Debug auth" "--no-attach")))
      (should (functionp (plist-get keys :on-success)))
      (should (equal (gascity-session-agent-test--echo
                      keys '((session_id . "ec-1") (alias . "sky")))
                     '("New session ec-1 (a A to attach, a l for logs)")))
      (should (equal (gascity-session-agent-test--echo keys nil)
                     '("New session sky (a A to attach, a l for logs)"))))))

(ert-deftest gascity-test-session-new-verb-title-hint ()  "`session new' reads a title hint only when the title is empty."
  (let (calls)
    (cl-letf (((symbol-function 'gascity-store-peek)
               (gascity-session-agent-test--store nil nil))
              ((symbol-function 'completing-read) (lambda (&rest _) "helper"))
              ((symbol-function 'read-string)
               (lambda (prompt &rest _)
                 (cond ((string-prefix-p "Alias" prompt) "")
                       ((string-prefix-p "Title (empty" prompt) "")
                       ((string-prefix-p "Title hint" prompt) "fix the login loop")
                       (t (error "unexpected prompt %s" prompt))))))
      (setq calls (gascity-session-agent-test--actions
                   (lambda () (call-interactively #'gascity-session-new)))))
    (should (equal (gascity-session-agent-test--argv (caar calls))
                   '("session" "new" "helper" "--json"
                     "--title-hint" "fix the login loop" "--no-attach")))))

(ert-deftest gascity-test-session-new-verb-drops-conflicting-hint ()
  "A programmatic caller cannot pass both title and title-hint."
  (let ((calls (gascity-session-agent-test--actions
                (lambda () (gascity-session-new "helper" "sky" "T" "hint")))))
    (let ((argv (gascity-session-agent-test--argv (caar calls))))
      (should (member "--title" argv))
      (should-not (member "--title-hint" argv)))))

(ert-deftest gascity-test-session-submit-verb-builds-command ()
  "`session submit' sends one line with the chosen intent, no confirmation."
  (let (calls confirmations)
    (cl-letf (((symbol-function 'gascity-action--read-session)
               (lambda (&rest _) "mayor"))
              ((symbol-function 'gascity-action--read-submit-intent)
               (lambda () "follow_up"))
              ((symbol-function 'read-string) (lambda (&rest _) "status update"))
              ((symbol-function 'yes-or-no-p)
               (lambda (&rest _) (push :confirmed confirmations) t))
              ((symbol-function 'y-or-n-p)
               (lambda (&rest _) (push :confirmed confirmations) t)))
      (setq calls (gascity-session-agent-test--actions
                   (lambda () (call-interactively #'gascity-session-submit)))))
    (should (= 1 (length calls)))
    (should-not confirmations)
    (should (equal (gascity-session-agent-test--argv (caar calls))
                   '("session" "submit" "mayor" "status update"
                     "--intent" "follow_up")))
    (should (equal (gascity-action--success-text (caar calls) "mayor" nil)
                   "Submitted to mayor"))))

(ert-deftest gascity-test-session-submit-verb-all-intents ()
  "Every intent reaches the command line, and RET keeps `default'."
  (dolist (intent '("default" "follow_up" "interrupt_now"))
    (let ((calls (gascity-session-agent-test--actions
                  (lambda () (gascity-session-submit "mayor" "hi" intent)))))
      (should (equal (gascity-session-agent-test--argv (caar calls))
                     (list "session" "submit" "mayor" "hi"
                           "--intent" intent)))))
  (let ((read-default nil))
    (cl-letf (((symbol-function 'completing-read)
               (lambda (_prompt collection _predicate _require _initial _hist
                        default &rest _)
                 (setq read-default (list collection default))
                 default)))
      (should (equal (gascity-action--read-submit-intent) "default")))
    (should (equal (car read-default)
                   '("default" "follow_up" "interrupt_now")))
    (should (equal (cadr read-default) "default"))))

(ert-deftest gascity-test-session-submit-compose-path ()  "A prefix argument composes, and only finishing sends the action."
  (let ((current-prefix-arg '(4))
        compose-finish calls)
    (cl-letf (((symbol-function 'gascity-action--read-session)
               (lambda (&rest _) "mayor"))
              ((symbol-function 'gascity-action--read-submit-intent)
               (lambda () "interrupt_now"))
              ((symbol-function 'read-string)
               (lambda (&rest _) (error "read-string in compose path")))
              ((symbol-function 'gascity-compose)
               (lambda (&rest args)
                 (setq compose-finish (plist-get args :finish))
                 nil)))
      (setq calls (gascity-session-agent-test--actions
                   (lambda () (call-interactively #'gascity-session-submit))))
      (should-not calls)
      (should (functionp compose-finish))
      (setq calls (gascity-session-agent-test--actions
                   (lambda () (funcall compose-finish "multi\nline")))))
    (should (= 1 (length calls)))
    (should (equal (gascity-session-agent-test--argv (caar calls))
                   '("session" "submit" "mayor" "multi\nline"
                     "--intent" "interrupt_now")))))

(ert-deftest gascity-test-session-submit-at-point-uses-live-target ()
  "The at-point form submits to the live session id from `--session-at-point'."
  (let (calls)
    (cl-letf (((symbol-function 'gascity-action--session-at-point)
               (lambda () "ec-1"))
              ((symbol-function 'gascity-action--read-submit-intent)
               (lambda () "default"))
              ((symbol-function 'read-string) (lambda (&rest _) "hi")))
      (setq calls (gascity-session-agent-test--actions
                   (lambda () (call-interactively
                               #'gascity-session-submit-at-point)))))
    (should (equal (gascity-session-agent-test--argv (caar calls))
                   '("session" "submit" "ec-1" "hi" "--intent" "default")))))

(ert-deftest gascity-test-agent-config-suspend-verb-confirms ()  "Config suspend confirms with the reconciler wording, then runs."
  (let (calls confirm-text)
    (cl-letf (((symbol-function 'gascity-action--configured-agent-names)
               (lambda () '("dog")))
              ((symbol-function 'completing-read) (lambda (&rest _) "dog"))
              ((symbol-function 'gascity-action--confirm)
               (lambda (format-string &rest args)
                 (setq confirm-text (apply #'format format-string args))
                 t)))
      (setq calls (gascity-session-agent-test--actions
                   (lambda () (call-interactively #'gascity-agent-config-suspend)))))
    (should (equal confirm-text
                   "Suspend agent dog in the city config? The reconciler will skip it."))
    (should (= 1 (length calls)))
    (should (equal (gascity-session-agent-test--argv (caar calls))
                   '("agent" "suspend" "dog")))
    (should (equal (gascity-action--success-text (caar calls) "dog" nil)
                   "Config-suspended dog"))))

(ert-deftest gascity-test-agent-config-suspend-abort ()  "Declining the config-suspend confirmation starts nothing."
  (let ((calls (gascity-session-agent-test--actions
                (lambda ()
                  (cl-letf (((symbol-function 'gascity-action--configured-agent-names)
                             (lambda () '("dog")))
                            ((symbol-function 'completing-read)
                             (lambda (&rest _) "dog"))
                            ((symbol-function 'gascity-action--confirm)
                             (lambda (&rest _) nil)))
                    (call-interactively #'gascity-agent-config-suspend))))))
    (should-not calls)))

(ert-deftest gascity-test-agent-config-resume-verb-no-confirm ()  "Config resume is a quick mutation: no confirmation, config wording."
  (let (calls confirmations)
    (cl-letf (((symbol-function 'gascity-action--configured-agent-names)
               (lambda () '("dog")))
              ((symbol-function 'completing-read) (lambda (&rest _) "dog"))
              ((symbol-function 'gascity-action--confirm)
               (lambda (&rest _) (push :confirmed confirmations) t)))
      (setq calls (gascity-session-agent-test--actions
                   (lambda () (call-interactively #'gascity-agent-config-resume)))))
    (should-not confirmations)
    (should (equal (gascity-session-agent-test--argv (caar calls))
                   '("agent" "resume" "dog")))
    (should (equal (gascity-action--success-text (caar calls) "dog" nil)
                   "Config-resumed dog"))))

(ert-deftest gascity-test-agent-config-at-point-verbs ()
  "At-point config suspend/resume normalize pool instances to config names."
  (let ((agent (gascity-agent :name "gascity.el/gc.design-author-1"))
        suspend-calls resume-calls)
    (cl-letf (((symbol-function 'gascity-store-peek)
               (gascity-session-agent-test--store
                gascity-session-agent-test--agents nil))
              ((symbol-function 'gascity-agent-at-point) (lambda () agent))
              ((symbol-function 'gascity-action--confirm)
               (lambda (&rest _) t)))
      (setq suspend-calls (gascity-session-agent-test--actions
                           (lambda ()
                             (call-interactively
                              #'gascity-agent-config-suspend-at-point))))
      (setq resume-calls (gascity-session-agent-test--actions
                          (lambda ()
                            (call-interactively
                             #'gascity-agent-config-resume-at-point)))))
    (should (equal (gascity-session-agent-test--argv (caar suspend-calls))
                   '("agent" "suspend" "gascity.el/gc.design-author")))
    (should (equal (gascity-session-agent-test--argv (caar resume-calls))
                   '("agent" "resume" "gascity.el/gc.design-author")))))

(ert-deftest gascity-test-agent-add-verb-builds-command ()
  "`agent add' starts one scaffold action and echoes the name and suspension."
  (let ((calls (gascity-session-agent-test--actions
                (lambda () (gascity-agent-add "helper" "agents/helper.md" t)))))
    (should (= 1 (length calls)))
    (let ((argv (gascity-session-agent-test--argv (caar calls))))
      (should (equal argv '("agent" "add" "--name" "helper"
                            "--prompt-template" "agents/helper.md" "--suspended")))
      (should-not (member "--dir" argv)))
    (should (equal (gascity-session-agent-test--echo (cdar calls) '((id . "x")))
                   '("Added agent helper, suspended")))
    (should (equal (gascity-action--success-text (caar calls) "helper" nil)
                   "Added agent helper"))))

(ert-deftest gascity-test-agent-add-verb-interactive-path ()  "The interactive form validates the name, converts the template path,
and asks about suspension only without a prefix argument."
  (let ((root "/city/")
        (asked nil)
        calls)
    (cl-letf (((symbol-function 'gascity-context-city-root-cached)
               (lambda (&optional _) root))
              ((symbol-function 'gascity-context-city-root)
               (lambda (&optional _) root))
              ((symbol-function 'read-string) (lambda (&rest _) "helper"))
              ((symbol-function 'read-file-name)
               (lambda (_prompt dir &rest _)
                 (should (equal dir root))
                 "/city/agents/helper.md"))
              ((symbol-function 'file-regular-p) (lambda (&rest _) t))
              ((symbol-function 'y-or-n-p)
               (lambda (&rest _) (push :asked asked) nil)))
      (setq calls (gascity-session-agent-test--actions
                   (lambda () (call-interactively #'gascity-agent-add)))))
    (should (equal asked '(:asked)))
    (should (equal (gascity-session-agent-test--argv (caar calls))
                   '("agent" "add" "--name" "helper"
                     "--prompt-template" "agents/helper.md")))
    ;; A prefix argument suspends without asking.
    (setq asked nil)
    (let ((current-prefix-arg '(4)))
      (cl-letf (((symbol-function 'gascity-context-city-root-cached)
                 (lambda (&optional _) root))
                ((symbol-function 'read-string) (lambda (&rest _) "helper"))
                ((symbol-function 'read-file-name) (lambda (&rest _) ""))
                ((symbol-function 'y-or-n-p)
                 (lambda (&rest _) (push :asked asked) t)))
        (setq calls (gascity-session-agent-test--actions
                     (lambda () (call-interactively #'gascity-agent-add))))))
    (should-not asked)
    (should (member "--suspended"
                    (gascity-session-agent-test--argv (caar calls))))))

(ert-deftest gascity-test-agent-add-verb-validates-locally ()  "The name is a path-free word and the template stays inside the city."
  (cl-letf (((symbol-function 'read-string) (lambda (&rest _) "bad/name")))
    (should-error (gascity-action--read-agent-name) :type 'user-error))
  (dolist (name '("helper" "my.helper_1-x" "Mayor2"))
    (cl-letf (((symbol-function 'read-string) (lambda (&rest _) name)))
      (should (equal (gascity-action--read-agent-name) name))))
  (let ((root "/city/"))
    (cl-letf (((symbol-function 'read-file-name) (lambda (&rest _) "")))
      (should-not (gascity-action--agent-template-path root)))
    (cl-letf (((symbol-function 'read-file-name)
               (lambda (&rest _) "/city/agents/helper.md"))
              ((symbol-function 'file-regular-p) (lambda (&rest _) t)))
      (should (equal (gascity-action--agent-template-path root)
                     "agents/helper.md")))
    (cl-letf (((symbol-function 'read-file-name)
               (lambda (&rest _) "/elsewhere/helper.md"))
              ((symbol-function 'file-regular-p) (lambda (&rest _) t)))
      (should-error (gascity-action--agent-template-path root)
                    :type 'user-error))
    (cl-letf (((symbol-function 'read-file-name)
               (lambda (&rest _) "/city/agents"))
              ((symbol-function 'file-regular-p) (lambda (&rest _) nil)))
      (should-error (gascity-action--agent-template-path root)
                    :type 'user-error))))

(ert-deftest gascity-test-agent-add-verb-host-local-template ()  "A TRAMP-prefixed template answer becomes a city-relative host path."
  (let ((root "/ssh:localhost:/city/"))
    (cl-letf (((symbol-function 'read-file-name)
               (lambda (&rest _) "/ssh:localhost:/city/agents/helper.md"))
              ((symbol-function 'file-regular-p) (lambda (&rest _) t)))
      (should (equal (gascity-action--agent-template-path root)
                     "agents/helper.md")))))

(ert-deftest gascity-test-agent-add-refreshes-agents-view ()
  "The shared post-mutation refresh also repaints the Agents view."
  (let (refreshed)
    (cl-letf (((symbol-function 'gascity-agents-refresh)
               (lambda (&optional _) (push :refresh refreshed))))
      (with-temp-buffer
        (setq major-mode 'gascity-agents-mode)
        (gascity--refresh-current-view)))
    (should (equal refreshed '(:refresh)))))

(ert-deftest gascity-test-verbs-cold-roster-free-entry ()  "A cold roster still accepts typed templates and agent names."
  (let (calls)
    (cl-letf (((symbol-function 'gascity-store-peek) (lambda (&rest _) nil))
              ((symbol-function 'completing-read)
               (lambda (prompt &rest _)
                 (if (string-prefix-p "Session template" prompt)
                     "brand-new-template" "brand-new")))
              ((symbol-function 'read-string) (lambda (&rest _) "")))
      (setq calls (gascity-session-agent-test--actions
                   (lambda () (call-interactively #'gascity-session-new))))
      (should (equal (gascity-session-agent-test--argv (caar calls))
                     '("session" "new" "brand-new-template" "--json"
                       "--no-attach")))
      (setq calls (gascity-session-agent-test--actions
                   (lambda ()
                     (cl-letf (((symbol-function 'gascity-action--confirm)
                                (lambda (&rest _) t)))
                       (call-interactively #'gascity-agent-config-suspend)))))
      (should (equal (gascity-session-agent-test--argv (caar calls))
                     '("agent" "suspend" "brand-new"))))))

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
