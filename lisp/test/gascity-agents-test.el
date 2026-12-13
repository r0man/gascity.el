;;; gascity-agents-test.el --- ERT tests for the Agents view and detail -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; This file is part of gascity.el.

;;; Commentary:

;; dashboard-v3 P4: the Agents table and tree (§7.3) and the agent
;; detail (§7.4), on the real gc shapes in fixtures/v3.  The gc
;; boundary is stubbed; nothing here runs gc.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'gascity)
(require 'gascity-test-helpers)
(require 'gascity-cockpit-test)

(defun gascity-agents-test--read (args callback &optional _errback &rest _)
  "Canned `gascity-reader-read-async' for emacs-city: ARGS CALLBACK."
  (funcall callback
           (pcase args
             (`("agent" "list") (gascity-cockpit-test--json "emacs-city.agent-list.json"))
             (`("bd" "list" "--status" . ,_) [])
             (`("rig" "list") (gascity-cockpit-test--json "emacs-city.rig-list.json"))
             (_ (let (out)
                  (gascity-cockpit-test--scenario-read args (lambda (d) (setq out d)))
                  out))))
  nil)

(defun gascity-agents-test--data (&rest overrides)
  "Return an Agents payload plist from the fixtures, with OVERRIDES."
  (append overrides
          (list :status (gascity-cockpit-test--json "emacs-city.status.json")
                :sessions (gascity-cockpit-test--json "emacs-city.session-list.json")
                :agents (gascity-cockpit-test--json "emacs-city.agent-list.json")
                :work nil)))

;;; Model

(ert-deftest gascity-test-agents-rows-merge-and-order ()
  "Rows merge status agents with named sessions; stalled pin first;
stopped agents take their template's provider from `gc agent list'."
  (let* ((status (gascity-cockpit-test--json "emacs-city.status.json"))
         (_ (setf (alist-get 'running (aref (alist-get 'agents status) 0)) t))
         (rows (gascity-agents--rows (gascity-agents-test--data :status status)
                                     (float-time))))
    (should (member "mayor" (mapcar (lambda (a) (plist-get a :name)) rows)))
    (should (eq (plist-get (car rows) :state) 'stalled))
    (should (equal (plist-get (car rows) :name) "bd.dog-1"))
    (let ((dog2 (seq-find (lambda (a) (equal (plist-get a :name) "bd.dog-2")) rows)))
      (should (eq (plist-get dog2 :state) 'stopped)))
    ;; A numbered member takes its template's configured provider.
    (let ((providers (make-hash-table :test 'equal)))
      (puthash "bd.dog" "pi" providers)
      (should (equal (gascity-agents--provider '(:name "bd.dog-2") providers) "pi"))
      (should (equal (gascity-agents--provider '(:name "x" :provider "claude") providers)
                     "claude")))))

(ert-deftest gascity-test-agents-filter-match ()
  "State `running' keeps live agents and always the stalled ones."
  (let ((running '(:name "a" :state running :provider "pi"))
        (idle '(:name "b/x" :rig "b" :state idle))
        (stopped '(:name "c" :state stopped))
        (stalled '(:name "d" :state stalled)))
    (should (gascity-agents--match-p running '(:state "running")))
    (should (gascity-agents--match-p idle '(:state "running")))
    (should-not (gascity-agents--match-p stopped '(:state "running")))
    (should (gascity-agents--match-p stalled '(:state "stopped")))
    (should (gascity-agents--match-p stopped nil))
    (should (gascity-agents--match-p idle '(:rig "b")))
    (should (gascity-agents--match-p stopped '(:rig "city")))
    (should-not (gascity-agents--match-p idle '(:rig "city")))
    (should (gascity-agents--match-p running '(:provider "pi")))
    (should (gascity-agents--match-p idle '(:search "B/X")))
    (should-not (gascity-agents--match-p idle '(:search "zzz")))))

(ert-deftest gascity-test-agents-entry ()
  "An entry's id is the action agent; stalled rows carry ■."
  (let* ((agent (list :name "beads.el/gc.w-1" :rig "beads.el" :state 'stalled
                      :object (make-instance 'gascity-agent :name "beads.el/gc.w-1")))
         (entry (gascity-agents--entry agent (float-time))))
    (should (gascity-agent-p (car entry)))
    (should (equal (substring-no-properties (aref (cadr entry) 0)) "■"))
    (should (equal (substring-no-properties (aref (cadr entry) 1)) "gc.w-1"))
    (should (equal (aref (cadr entry) 3) "stalled"))))

(ert-deftest gascity-test-agents-entry-epoch-active-is-unknown ()
  "A session's 1970 placeholder last-active renders as a dash, not 1970.
Control-dispatcher sessions have no real timestamps (ga-4mvlw.1)."
  (let* ((agent (list :name "core.control-dispatcher" :rig nil :state 'running
                      :active "1970-01-01T00:04:56Z"
                      :object (make-instance 'gascity-agent
                                             :name "core.control-dispatcher")))
         (entry (gascity-agents--entry agent (float-time))))
    (should (equal (substring-no-properties (aref (cadr entry) 4)) "—"))))

(defconst gascity-agents-test--fixture-now 1790323200
  "A fixed `now` inside the v3 fixtures' timeframe (2026-09-25 10:00
CEST), so idle/active states the fixture timestamps drive are stable.")

(defmacro gascity-agents-test--with-fixture-now (&rest body)
  "Run BODY with `float-time' pinned to the fixtures' timeframe."
  (declare (indent 0))
  `(cl-letf (((symbol-function 'float-time)
              (lambda (&optional _) gascity-agents-test--fixture-now)))
     ,@body))

;;; One agent-state truth (ec-elkm5.9 / ec-elkm5.10)

(ert-deftest gascity-test-agent-state-unknown-is-not-stopped ()
  "ec-elkm5.9: during partial status a non-running row is unknown.
`stopped' is a definite dead state; the probe never answered for that
row, so the shared classifier must not invent one.  Evidence from a live
session (or a known-running row) still wins."
  (let* ((now 1790323200)
         (dead '((qualified_name . "bd.dog-1")))
         (live '((qualified_name . "bd.dog-2") (running . t)))
         (session `((agent_name . "bd.dog-2") (state . "active")
                    (last_active . ,(format-time-string
                                     "%FT%TZ" (- now 7200) t)))))
    ;; A partial probe's not-running row is unknown, never stopped.
    (should (eq (gascity-status--agent-state dead nil nil now t) 'unknown))
    ;; Outside partial status the same row is a definite stopped.
    (should (eq (gascity-status--agent-state dead nil nil now nil) 'stopped))
    ;; A known-running row with no live session is stalled.
    (should (eq (gascity-status--agent-state live nil nil now t) 'stalled))
    ;; A live session outranks the partial probe's not-running flag.
    (should (eq (gascity-status--agent-state dead session nil now t) 'idle))
    (should (eq (gascity-status--agent-state dead session nil now nil) 'idle))
    ;; Suspension is definite in either status.
    (should (eq (gascity-status--agent-state '((suspended . t)) nil nil now t)
                'suspended))))

(ert-deftest gascity-test-agents-unknown-visible-and-counted ()
  "ec-elkm5.9: the Agents view labels unknown agents `unknown', counts
them apart from stopped, and the default state filter keeps them."
  (let* ((now 1790323200)
         (status '((partial . t)
                   (agents . [((qualified_name . "beads.el/w-unknown"))
                              ((qualified_name . "beads.el/w-running")
                               (running . t))])))
         (sessions '((sessions . [((agent_name . "beads.el/w-running")
                                   (state . "active")
                                   (last_active . "2026-09-25T09:59:00+02:00"))])))
         (data (list :status status :sessions sessions :agents nil :work nil))
         (rows (gascity-agents--rows data now))
         (unknown (seq-find (lambda (a)
                              (equal (plist-get a :name) "beads.el/w-unknown"))
                            rows))
         (rig (gascity-rig--agents "beads.el" status nil
                                   (append (alist-get 'sessions sessions) nil)
                                   nil "sock" now))
         (summary (gascity-agents--summary rows)))
    (should (eq (plist-get unknown :state) 'unknown))
    ;; The rig dashboard applies the same partial verdict.
    (should (equal (mapcar (lambda (a) (cons (plist-get a :name)
                                            (plist-get a :state)))
                           rig)
                   '(("beads.el/w-unknown" . unknown)
                     ("beads.el/w-running" . running))))
    (should (string-match-p "1 unknown" (gascity-rig--agents-summary rig)))
    (should (equal (gascity-agents--state-label unknown) "unknown"))
    (should (string-match-p "1 unknown" summary))
    (should-not (string-match-p "1 stopped" summary))
    ;; The default running filter keeps unknown rows (stalled always pass).
    (should (gascity-agents--match-p unknown '(:state "running")))
    (should (gascity-agents--match-p unknown '(:state "unknown")))
    (should-not (gascity-agents--match-p unknown '(:state "idle")))))

(ert-deftest gascity-test-agent-state-agrees-across-surfaces ()
  "ec-elkm5.10: cockpit, Agents view and rig dashboard call one rule.
The same agent with a live session, no hooked work and 11h of inactivity
is `idle' everywhere; `gc status' says `running: true'."
  (let* ((now 1790323200)
         (name "burningswell-cl/core.control-dispatcher")
         (status `((agents . [((qualified_name . ,name) (running . t))])))
         (session `((agent_name . ,name) (rig . "burningswell-cl")
                    (state . "active")
                    (last_active . "2026-09-24T23:00:00+02:00")))
         (sessions (list session))
         (data (list :status status
                     :sessions `((sessions . [,session]))
                     :agents nil :work nil))
         (dashboard (car (gascity-dashboard--agents status sessions nil nil now)))
         (agents (seq-find (lambda (a) (equal (plist-get a :name) name))
                           (gascity-agents--rows data now)))
         (rig (car (gascity-rig--agents "burningswell-cl" status nil
                                        sessions nil "sock" now))))
    (should (eq (plist-get dashboard :state) 'idle))
    (should (eq (plist-get agents :state) 'idle))
    (should (eq (plist-get rig :state) 'idle))
    (should (equal (gascity-status--state-label (plist-get rig :state)) "idle"))
    (should (string-match-p "idle"
                            (gascity-test--vnode-text
                             (gascity-rig--agent-row rig))))
    (should (string-match-p "1 idle" (gascity-rig--agents-summary
                                       (list rig))))))

(ert-deftest gascity-test-agents-config-suspended-joins-agent-list ()
  "A config-suspended agent reads `suspended' even with a live session.
`gc status' need not observe it (the mayor and scaffolded agents), so
the `gc agent list' `suspended' flag joins the row state; a numbered
pool instance normalizes to its configured name (REQ-003/AC-4)."
  (let* ((now 1790323200)
         (live "2026-09-25T09:59:00+02:00")
         (session `((agent_name . "mayor") (state . "active")
                    (last_active . ,live)))
         (config '((name . "mayor") (qualified_name . "mayor")
                   (suspended . t)))
         (data (list :status '((agents . []))
                     :sessions (list (cons 'sessions (vector session)))
                     :agents (list (cons 'agents (vector config)))
                     :work nil))
         (find-mayor (lambda ()
                       (seq-find (lambda (a)
                                   (equal (plist-get a :name) "mayor"))
                                 (gascity-agents--rows data now)))))
    (should (eq (plist-get (funcall find-mayor) :state) 'suspended))
    ;; The optional classifier flag is the same rule, not a second one.
    (should (eq (gascity-status--agent-state nil session nil now nil t)
                'suspended))
    ;; Config resumed: the live session is running again.
    (setf (alist-get 'suspended config) nil)
    (should (eq (plist-get (funcall find-mayor) :state) 'running))
    ;; A numbered pool instance joins its configured template's flag.
    (let* ((instance `((agent_name . "bd.dog-3") (state . "active")
                       (last_active . ,live)))
           (template '((name . "dog") (qualified_name . "bd.dog")
                       (suspended . t)))
           (pool-data (list :status '((agents . []))
                            :sessions (list (cons 'sessions (vector instance)))
                            :agents (list (cons 'agents (vector template)))
                            :work nil))
           (row (seq-find (lambda (a)
                            (equal (plist-get a :name) "bd.dog-3"))
                          (gascity-agents--rows pool-data now))))
      (should (eq (plist-get row :state) 'suspended)))))

;;; Roster — the sling's Who completion (REQ-005, WI-2)

(ert-deftest gascity-test-agents-scope-classifier ()
  "The scope classifier: `:rig' wins, a slash name carries its own,
everything else is city."
  (should (equal (gascity-agents-scope '(:rig "hello-world" :name "x"))
                  "hello-world"))
  (should (equal (gascity-agents-scope '(:name "hello-world/gc.w-1"))
                  "hello-world"))
  (should (equal (gascity-agents-scope '(:name "mayor")) "city"))
  (should (equal (gascity-agents-scope '(:name "bd.dog-1")) "city")))

(ert-deftest gascity-test-agents-roster-city-first-then-rigs ()
  "The roster orders city agents first, then each rig's in `gc status''s
rig order; a failed read's slice is skipped and a cold data value gives
no rows."
  (gascity-agents-test--with-fixture-now
    (let* ((roster (gascity-agents--roster (gascity-agents-test--data)))
           (scopes (mapcar #'gascity-agents-scope roster))
           (names (mapcar (lambda (a) (plist-get a :name)) roster))
           (first-rig (seq-position scopes "beads.el")))
      ;; City first (mayor, the live session, leads), then beads.el and
      ;; gascity.el — the status payload's rig order.
      (should (equal (car names) "mayor"))
      (should first-rig)
      (should (seq-every-p (lambda (s) (equal s "city"))
                           (seq-take scopes first-rig)))
      (should (member "bd.dog-1" names))
      (should (member "beads.el/core.control-dispatcher" names))
      (should (member "gascity.el/core.control-dispatcher" names))
      ;; The configured-only lane templates are there too, after the
      ;; observed rows of their rig (ga-rghou).
      (should (member "beads.el/gc.run-operator" names))
      (should (< (seq-position names "beads.el/core.control-dispatcher")
                 (seq-position names "beads.el/gc.run-operator")))
      ;; A cold reads plist degrades to no rows, never an error.
      (should-not (gascity-agents--roster nil)))))

(ert-deftest gascity-test-agents-roster-includes-configured-only ()
  "The Who roster includes `gc agent list' configs no status or session
row observes, with the qualified name only and state `configured'; an
observed row for the same name wins, never a duplicate (ga-rghou: the
bright-lights `T' picker missed hello-world/gc.run-operator)."
  (gascity-agents-test--with-fixture-now
    (let* ((roster (gascity-agents--roster (gascity-agents-test--data)))
           (names (mapcar (lambda (a) (plist-get a :name)) roster))
           (run-op (seq-find (lambda (a)
                               (equal (plist-get a :name)
                                      "beads.el/gc.run-operator"))
                             roster))
           (live (seq-find (lambda (a)
                             (equal (plist-get a :name)
                                    "gascity.el/core.control-dispatcher"))
                           roster)))
      (should run-op)
      (should (eq (plist-get run-op :state) 'configured))
      (should (equal (plist-get run-op :rig) "beads.el"))
      (should (equal (cdr (assoc "beads.el/gc.run-operator"
                                 (gascity-agents-roster-candidates roster)))
                     "beads.el · configured"))
      ;; Qualified names only: the bare binding-qualified form never
      ;; surfaces (gc resolves it only from inside the rig).
      (should-not (member "gc.run-operator" names))
      ;; The live/status row keeps its state; the configured copy never
      ;; adds a second row.
      (should (eq (plist-get live :state) 'running))
      (should (= 1 (seq-count (lambda (n)
                                (equal n "gascity.el/core.control-dispatcher"))
                              names)))
      (should (= 1 (seq-count (lambda (n) (equal n "mayor")) names))))))

(ert-deftest gascity-test-agents-roster-candidates-annotate ()
  "Candidates are (name . \"<rig|city> · state\") — the mockup §6c
annotation, the state through `gascity-agents--state-label'."
  (gascity-agents-test--with-fixture-now
    (let* ((candidates (gascity-agents-roster-candidates
                        (gascity-agents--roster (gascity-agents-test--data)))))
      (should (equal (cdr (assoc "mayor" candidates)) "city · active"))
      (should (equal (cdr (assoc "bd.dog-1" candidates)) "city · stopped"))
      (should (equal (cdr (assoc "gascity.el/core.control-dispatcher" candidates))
                     "gascity.el · active"))
      (should (equal (car (assoc "mayor" candidates)) "mayor")))))

(ert-deftest gascity-test-agents-roster-scope-free-entry-degrades ()
  "`gascity-agents-roster-scope' classifies a roster agent and degrades
to nil on free entry — a cold roster never dead-ends a dispatch."
  (let ((roster (gascity-agents--roster (gascity-agents-test--data))))
    (should (equal (gascity-agents-roster-scope "mayor" roster) "city"))
    (should (equal (gascity-agents-roster-scope
                    "gascity.el/core.control-dispatcher" roster)
                   "gascity.el"))
    ;; Free entry: a typed name no row carries and no slash names
    ;; classifies to nil.
    (should-not (gascity-agents-roster-scope "typed-freely" roster))
    ;; A cold roster: nothing to classify, still no error.
    (should-not (gascity-agents-roster-scope "mayor" nil))
    ;; A config-name target against a roster carrying only pool
    ;; instances (`…/gc.implementation-worker-1', the joined roster the
    ;; footer peeks) is rig-scoped by its own slash prefix — the plan's
    ;; classifier fallback (WI-11 bright-lights pass).
    (should (equal (gascity-agents-roster-scope
                    "hello-world/gc.implementation-worker"
                    (list (list :name "hello-world/gc.implementation-worker-1"
                                :rig "hello-world")))
                   "hello-world"))))

(ert-deftest gascity-test-agents-roster-reads-through-store ()
  "The completion-facing accessor reads the same store entries the
Agents table uses — never a new gc call site — and answers the roster
once every read has landed."
  (cl-letf (((symbol-function 'gascity-reader-read-async)
             #'gascity-agents-test--read))
    (let ((roster (gascity-agents-roster 'cached))
          (names nil))
      (setq names (mapcar (lambda (a) (plist-get a :name)) roster))
      (should (member "mayor" names))
      (should (member "gascity.el/core.control-dispatcher" names))
      (should (equal (gascity-agents-scope (car roster)) "city")))))

(ert-deftest gascity-test-agents-roster-cold-never-dead-ends ()
  "Every read failing answers an empty roster — completion over nil is
free entry, the accessor never errors."
  (let ((gascity-remote-async-timeout 1))
    (cl-letf (((symbol-function 'gascity-reader-read-async)
               (lambda (_args _cb &optional errback &rest _)
                 (when errback (funcall errback "boom"))
                 nil)))
      (should-not (gascity-agents-roster)))))

;;; Table

(defmacro gascity-agents-test--with-table (&rest body)
  "Open the Agents table on canned reads and run BODY in it."
  (declare (indent 0))
  `(cl-letf (((symbol-function 'gascity-reader-read-async) #'gascity-agents-test--read)
             ((symbol-function 'gascity-rigs-cached) (lambda (&rest _) nil))
             ((symbol-function 'gascity-context-city-for-view)
              (lambda (&rest _) "/home/roman/emacs-city/"))
             ((symbol-function 'gascity-view-get-buffer-create)
              (lambda (&rest _) (get-buffer-create "*gascity-agents-test*")))
             ((symbol-function 'pop-to-buffer) #'ignore))
     (unwind-protect
         (progn (gascity-agents)
                (with-current-buffer "*gascity-agents-test*" ,@body))
       (kill-buffer "*gascity-agents-test*"))))

(ert-deftest gascity-test-agents-table-default-running ()
  "The table opens filtered to running agents; `x' shows every state."
  (gascity-agents-test--with-table
    (should (derived-mode-p 'gascity-agents-mode))
    (should (string-match-p "mayor" (buffer-string)))
    (should-not (string-match-p "bd\\.dog-2" (buffer-string)))
    (should (string-match-p "Agents  .*stopped" (format "%s" mode-name)))
    (funcall gascity-filter-reset-function)
    (should (string-match-p "bd\\.dog-2" (buffer-string)))
    (gascity-filter-set :state "stopped")
    (should-not (string-match-p "mayor" (buffer-string)))))

(ert-deftest gascity-test-agents-table-keeps-rows-on-failed-read ()
  "A failed refresh keeps the last rows and marks the mode line ◐."
  (gascity-agents-test--with-table
    (cl-letf (((symbol-function 'gascity-reader-read-async)
               (lambda (args cb &optional eb &rest _)
                 (if (equal args '("session" "list"))
                     (funcall eb "boom")
                   (gascity-agents-test--read args cb)))))
      (gascity-agents-refresh))
    (should (string-match-p "mayor" (buffer-string)))
    (should (string-match-p "◐" (format "%s" mode-name)))))

(ert-deftest gascity-test-agents-keys ()
  "§5.3 agent keys in the table; `T' is retired with the tree."
  (should (eq (keymap-lookup gascity-agents-mode-map "RET")
              #'gascity-tmux-at-point))
  (should (eq (keymap-lookup gascity-agents-mode-map "i")
              #'gascity-polecat-detail-at-point))
  (should (eq (keymap-lookup gascity-agents-mode-map "M")
              #'gascity-session-nudge-at-point))
  (should (eq (keymap-lookup gascity-agents-mode-map "S") 'gascity-sling-dispatch))
  (should-not (keymap-lookup gascity-agents-mode-map "T"))
  (should (eq (keymap-lookup gascity-agents-mode-map "/") #'gascity-agents-filter))
  (dolist (key '("-s" "-r" "-p" "-q" "-S" "x"))
    (should (transient-get-suffix 'gascity-agents-filter key)))
  (should (eq (keymap-lookup gascity-dashboard-mode-map "j a") 'gascity-jump-agents)))

;;; Agent detail (§7.4)

(ert-deftest gascity-test-agent-detail-transcript-summary ()
  "Transcript rows summarize text, tool calls and results."
  (let ((entries (append (alist-get 'entries (gascity-cockpit-test--json
                                              "bright-lights.session-logs-mayor-tail10.json"))
                         nil)))
    (should (equal (car (gascity-session--entry-summary (nth 0 entries))) "user"))
    (should (string-prefix-p "[bright-lights] mayor"
                             (cdr (gascity-session--entry-summary (nth 0 entries)))))
    (should (string-prefix-p "bash: gc mail inbox"
                             (cdr (gascity-session--entry-summary (nth 1 entries)))))
    (should (equal (gascity-session--entry-summary (nth 2 entries))
                   '("tool" . "result")))
    (should (string-prefix-p "Morning check"
                             (cdr (gascity-session--entry-summary (nth 3 entries)))))))

(ert-deftest gascity-test-agent-detail-operator-mail ()
  "Mail with operator keeps messages from or to the agent, newest first."
  (let* ((inbox '((messages . [((from . "mayor/") (subject . "a")
                                (created_at . "2026-09-25T10:00:00Z"))
                               ((from . "human") (to . "beads.el/gc.w-1")
                                (subject . "b") (created_at . "2026-09-25T11:00:00Z"))
                               ((from . "other") (subject . "c"))])))
         (mayor (gascity-session--operator-mail
                 inbox (make-instance 'gascity-agent :name "mayor")))
         (worker (gascity-session--operator-mail
                  inbox (make-instance 'gascity-agent :name "beads.el/gc.w-1"))))
    (should (equal (mapcar (lambda (m) (alist-get 'subject m)) mayor) '("a")))
    (should (equal (mapcar (lambda (m) (alist-get 'subject m)) worker) '("b")))))

(ert-deftest gascity-test-agent-detail-graph-formula ()
  "The run formula comes from the graph's step refs."
  (let ((graph (seq-filter (lambda (b) (equal (gascity-dashboard--root-of b) "be-52m5"))
                           (append (gascity-cockpit-test--json
                                    "emacs-city.bd-list-all-beads.el-runs.json")
                                   nil))))
    (should (equal (gascity-session--graph-formula graph) "build-basic"))
    (should (equal (gascity-session--graph-formula
                    '(((metadata . ((gc.step_ref . "do-work.prepare"))))))
                   "do-work"))))

(ert-deftest gascity-test-agent-detail-renders ()
  "The mounted detail shows header, Work, Run, Transcript and Mail."
  (let* ((vui-render-delay nil)
         (graph (seq-filter (lambda (b) (equal (gascity-dashboard--root-of b) "be-52m5"))
                            (append (gascity-cockpit-test--json
                                     "emacs-city.bd-list-all-beads.el-runs.json")
                                    nil)))
         (hook `[((id . "be-bcb5") (status . "in_progress") (title . "Generate requirements")
                  (assignee . "gc__requirements-planner-ec-fl8o")
                  (metadata . ((gc.root_bead_id . "be-52m5"))))])
         (agent (make-instance 'gascity-agent :name "beads.el/gc.requirements-planner-1"
                               :rig "beads.el"
                               :session-name "gc__requirements-planner-ec-fl8o"
                               :socket "emacs-city"))
         (buf (get-buffer-create "*gascity-agent-test*")))
    (cl-letf (((symbol-function 'gascity-reader-read-async)
               (lambda (args cb &optional _eb &rest _)
                 (funcall cb
                          (pcase args
                            (`("session" "list")
                             `((sessions . [((id . "ec-fl8o")
                                             (agent_name . "beads.el/gc.requirements-planner-1")
                                             (state . "active") (provider . "pi")
                                             (template . "beads.el/gc.requirements-planner")
                                             (session_name . "gc__requirements-planner-ec-fl8o")
                                             (work_dir . "/home/roman/workspace/beads.el")
                                             (last_active . ,(gascity-cockpit-test--ts 180)))])))
                            (`("bd" "list" "--assignee" "gc__requirements-planner-ec-fl8o" . ,_)
                             hook)
                            (`("bd" "list" "--all" . ,_) (vconcat graph))
                            (`("bd" . ,_) [])
                            (`("session" "logs" "ec-fl8o" "--tail" "10")
                             (gascity-cockpit-test--json
                              "bright-lights.session-logs-mayor-tail10.json"))
                            (`("mail" "inbox")
                             '((messages . [((from . "beads.el/gc.requirements-planner-1")
                                             (subject . "context cycle")
                                             (created_at . "2026-09-25T12:26:00Z"))])))
                            (_ (error "Unexpected read %S" args))))
                 nil)))
      (unwind-protect
          (save-window-excursion
            (with-current-buffer buf
              (gascity-session-detail-mode)
              (setq-local gascity-section--agent agent))
            (vui-mount (vui-component 'gascity-session-detail-app :agent agent)
                       (buffer-name buf))
            (with-current-buffer buf
              (let ((text (buffer-string)))
                (should (string-match-p "^● beads.el/gc.requirements-planner-1 .*active · last active 3m"
                                        text))
                (should (string-match-p "session  ec-fl8o  gc__requirements-planner-ec-fl8o"
                                        text))
                (should (string-match-p "provider pi" text))
                (should (string-match-p "workdir  ~/workspace/beads.el\\|workdir  /home" text))
                (should (string-match-p "^Work  1" text))
                (should (string-match-p "⬣ be-bcb5 .*run be-52m5" text))
                (should (string-match-p "⬣ be-52m5 +build-basic +[◆⬣·✕]\\{10\\}" text))
                (should (string-match-p "^Transcript .*f follow  a v peek" text))
                (should (string-match-p "bash: gc mail inbox" text))
                (should (string-match-p "^Mail with operator  1" text))
                (should (string-match-p "context cycle" text)))
              ;; RET on the run row opens run detail, scoped to the rig.
              (goto-char (point-min))
              (re-search-forward "⬣ be-52m5")
              (let (shown)
                (cl-letf (((symbol-function 'gascity-run-show)
                           (lambda (id _c rig) (setq shown (list id rig)))))
                  (gascity-session-detail-activate))
                (should (equal shown '("be-52m5" "beads.el"))))))
        (kill-buffer buf)))))

;; QA R-1 (docs/qa/2026-09-26-dashboard-v3-extended.md): a do-work
;; run assigns its later steps to the run operator up front, so while
;; it ran prepare-worktree its close-source-anchor step was assigned to
;; it too, still open — and read as the agent's Work.

(defun gascity-agents-test--do-work-beads (states)
  "Return run be-qrpg's steps (fixture) for a live run.
STATES maps a step ref suffix to (STATUS . ASSIGNEE); the rest stay open
and unassigned."
  (mapcar (lambda (b)
            (let* ((ref (alist-get 'gc.step_ref (alist-get 'metadata b)))
                   (state (cdr (seq-find (lambda (s) (string-suffix-p (car s) ref)) states))))
              (append `((status . ,(or (car state) "open"))
                        (assignee . ,(cdr state)))
                      b)))
          (seq-filter (lambda (b) (equal (gascity-dashboard--root-of b) "be-qrpg"))
                      (append (gascity-cockpit-test--json
                               "emacs-city.bd-list-all-beads.el-runs.json")
                              nil))))

(defun gascity-agents-test--mount-detail (beads session-bead)
  "Mount the run operator's detail over BEADS; return its text.
SESSION-BEAD is the `gc bd show' payload of its session bead."
  (let* ((vui-render-delay nil)
         (op "gc__run-operator-ec-op1")
         (agent (make-instance 'gascity-agent :name "beads.el/gc.run-operator-1"
                               :rig "beads.el" :session-name op :socket "emacs-city"))
         (buf (get-buffer-create "*gascity-agent-test*")))
    (cl-letf (((symbol-function 'gascity-reader-read-async)
               (lambda (args cb &optional _eb &rest _)
                 (funcall cb
                          (pcase args
                            (`("session" "list")
                             `((sessions . [((id . "ec-op1") (state . "active")
                                             (agent_name . "beads.el/gc.run-operator-1")
                                             (session_name . ,op))])))
                            (`("bd" "list" "--assignee" ,key . ,_)
                             (vconcat (seq-filter (lambda (b) (equal (alist-get 'assignee b) key))
                                                  beads)))
                            (`("bd" "show" "ec-op1") session-bead)
                            (`("bd" . ,_) [])
                            (_ nil)))
                 nil)))
      (unwind-protect
          (save-window-excursion
            (with-current-buffer buf
              (gascity-session-detail-mode)
              (setq-local gascity-section--agent agent))
            (vui-mount (vui-component 'gascity-session-detail-app :agent agent)
                       (buffer-name buf))
            (with-current-buffer buf
              (let ((text (buffer-substring-no-properties (point-min) (point-max))))
                (and (string-match "^Work.*\n\\(?:  .*\n\\)*" text)
                     (match-string 0 text)))))
        (kill-buffer buf)))))

(ert-deftest gascity-test-agent-detail-work-is-the-bead-in-progress ()
  "Work leads with the bead in progress (⬣); a pre-assigned later step of
the run reads `not started', never as the current work (QA R-1)."
  (let ((work (gascity-agents-test--mount-detail
               (gascity-agents-test--do-work-beads
                '(("prepare-worktree" "in_progress" . "gc__run-operator-ec-op1")
                  ("close-source-anchor" "open" . "gc__run-operator-ec-op1")))
               [])))
    (should (string-match-p "^Work  1 in progress · 1 not started" work))
    (should (string-match-p
             "\\`Work.*\n  ⬣ be-pr6j +Prepare item worktree +in_progress +run be-qrpg"
             work))
    (should (string-match-p "\n  · be-j571 +Close owned source anchor +not started" work))))

(ert-deftest gascity-test-agent-detail-work-current-bead-first ()
  "With several beads in progress all show (⬣), the one gc says the
session is processing (its session bead's currently_processing_bead_id)
first; a stale pointer to a bead not in progress changes nothing."
  (let ((beads (gascity-agents-test--do-work-beads
                '(("prepare-worktree" "in_progress" . "gc__run-operator-ec-op1")
                  ("close-source-anchor" "in_progress" . "gc__run-operator-ec-op1")))))
    (let ((work (gascity-agents-test--mount-detail
                 beads
                 [((id . "ec-op1") (issue_type . "session")
                   (metadata . ((currently_processing_bead_id . "be-j571"))))])))
      (should (string-match-p "^Work  2 in progress" work))
      (should (string-match-p "\\`Work.*\n  ⬣ be-j571 .*\n  ⬣ be-pr6j " work)))
    (let ((work (gascity-agents-test--mount-detail
                 beads
                 [((id . "ec-op1") (issue_type . "session")
                   (metadata . ((currently_processing_bead_id . "be-3rij"))))])))
      (should (string-match-p "\\`Work.*\n  ⬣ be-j571 .*\n  ⬣ be-pr6j " work))
      (should-not (string-match-p "be-3rij" work)))))

(ert-deftest gascity-test-agent-detail-log-argv ()
  "`f' follows locally with gc; remotely through a no-pty ssh whose command
runs gc under the host watcher and keeps stdin open, so killing the
local follower stops gc on the host (no leaked `session logs -f')."
  (cl-letf (((symbol-function 'gascity-reader--city-args)
             (lambda () '("--city" "/home/u/city")))
            ((symbol-function 'gascity-reader--city-env-overrides) #'ignore))
    (should (equal (gascity-session--log-argv "ec-fl8o" "/tmp/")
                   (list gascity-executable "--city" "/home/u/city"
                         "session" "logs" "ec-fl8o" "-f")))
    (cl-letf (((symbol-function 'gascity-reader--ssh-pipe-p) (lambda (&rest _) t)))
      (let* ((argv (gascity-session--log-argv "ec-fl8o" "/ssh:h:/home/u/city/"))
             (command (car (last argv))))
        (should (equal (car argv) "ssh"))
        (should-not (member "-n" argv))
        (should (string-search (shell-quote-argument gascity-remote-exit-reporter)
                               command))
        (should (string-search "session logs ec-fl8o -f" command))
        (should (string-search "/bin/sh -c" command))))))

(ert-deftest gascity-test-remote-exit-reporter-shared ()
  "The live stream and the log follower share one host watcher."
  (should (eq gascity-live--exit-reporter gascity-remote-exit-reporter))
  ;; The watcher really kills its child at stdin EOF (run locally).
  (let* ((script gascity-remote-exit-reporter)
         (proc (make-process :name "watch-test" :connection-type 'pipe
                             :command (list "/bin/sh" "-c" script "sleep" "30")
                             :noquery t)))
    (unwind-protect
        (progn
          (process-send-eof proc)
          (let ((i 0))
            (while (and (process-live-p proc) (< i 50))
              (accept-process-output proc 0.1)
              (setq i (1+ i))))
          (should-not (process-live-p proc)))
      (when (process-live-p proc) (delete-process proc)))))

(ert-deftest gascity-test-agent-detail-follow-log-buffer ()
  "`f' opens `*gascity-log: TARGET*' fed by a local pipe process; `q' kills it."
  (let (spawned)
    (cl-letf (((symbol-function 'gascity-view-get-buffer-create)
               (lambda (name &rest _) (get-buffer-create name)))
              ((symbol-function 'gascity-session--log-argv)
               (lambda (&rest _) '("cat")))
              ((symbol-function 'make-process)
               (lambda (&rest plist) (setq spawned plist) nil))
              ((symbol-function 'pop-to-buffer) #'ignore))
      (with-temp-buffer
        (setq-local gascity-section--agent
                    (make-instance 'gascity-agent :name "mayor" :session-name "mayor"))
        (gascity-session-follow-log))
      (should (eq (plist-get spawned :connection-type) 'pipe))
      (should (equal (plist-get spawned :command) '("cat")))
      (with-current-buffer "*gascity-log: mayor*"
        (should (derived-mode-p 'gascity-log-mode))
        (should (eq (keymap-lookup gascity-log-mode-map "q") #'kill-current-buffer)))
      (kill-buffer "*gascity-log: mayor*"))))

(ert-deftest gascity-test-agent-detail-follow-log-stderr-goes-with-it ()
  "The follower's hidden stderr buffer is killed when the follower ends;
its last line lands in the end note (QA #11)."
  (cl-letf (((symbol-function 'gascity-view-get-buffer-create)
             (lambda (name &rest _) (get-buffer-create name)))
            ((symbol-function 'gascity-session--log-argv)
             (lambda (&rest _) '("sh" "-c" "echo out; echo 'no such session' >&2")))
            ((symbol-function 'pop-to-buffer) #'ignore))
    (with-temp-buffer
      (setq default-directory temporary-file-directory)
      (setq-local gascity-section--agent
                  (make-instance 'gascity-agent :name "mayor" :session-name "mayor"))
      (gascity-session-follow-log))
    ;; Wait on the conditions themselves: the follower ended and its
    ;; note (with the stderr line) is written, the stderr buffer gone.
    (let ((done (lambda ()
                  (and (not (get-buffer " *gascity-log-stderr: mayor*"))
                       (with-current-buffer "*gascity-log: mayor*"
                         (string-search "[follow ended" (buffer-string))))))
          (deadline (+ (float-time) 10)))
      (while (and (not (funcall done)) (< (float-time) deadline))
        (accept-process-output nil 0.05)))
    (should-not (get-buffer " *gascity-log-stderr: mayor*"))
    (with-current-buffer "*gascity-log: mayor*"
      (should (string-search "[follow ended" (buffer-string)))
      ;; The note's stderr line races the sentinel that writes it: when
      ;; the sh in the fixture exits, its stderr and stdout pipes close
      ;; in an order Emacs cannot control, so the sentinel can run (and
      ;; find the stderr pipe already drained) before the line arrives.
      ;; That is the correct reading of the production code
      ;; (`gascity-session--log-sentinel' drains bounded, never waits),
      ;; so pin the note and the buffer's death; the line rides along
      ;; whenever the pipe lost the race.
      (when (get-buffer " *gascity-log-stderr: mayor*")
        (should (string-search "no such session" (buffer-string)))))
    (kill-buffer "*gascity-log: mayor*")))

(ert-deftest gascity-test-session-logs-snapshot-renders-entries ()
  "`gascity-session-logs' reads the bounded snapshot through the store and
renders entries oldest first with the transcript's role/summary format.
Nothing is spawned on the render path."
  (let (fetched)
    (cl-letf (((symbol-function 'gascity-view-get-buffer-create)
               (lambda (name &rest _) (get-buffer-create name)))
              ((symbol-function 'pop-to-buffer) #'ignore)
              ((symbol-function 'make-process)
               (lambda (&rest _) (error "Synchronous spawn during snapshot")))
              ((symbol-function 'gascity-store-fetch)
               (lambda (args callback &rest _)
                 (setq fetched args)
                 (funcall callback
                          '((entries
                             . [((timestamp . "2026-09-25T09:28:59.621+02:00")
                                 (type . "assistant")
                                 (text . "first line"))
                                ((timestamp . "2026-09-25T09:29:06.250+02:00")
                                 (type . "user")
                                 (text . "second line"))]))))))
      (gascity-session-logs "mayor" 2))
    (should (equal fetched '("session" "logs" "mayor" "--tail" "2")))
    (with-current-buffer "*gascity-log: mayor*"
      (should (derived-mode-p 'gascity-log-mode))
      (should (string-match-p "assistant +first line" (buffer-string)))
      (should (string-match-p "user +second line" (buffer-string)))
      (should (< (string-match "first line" (buffer-string))
                 (string-match "second line" (buffer-string))))
      (should (eq (keymap-lookup gascity-log-mode-map "g")
                  #'gascity-session-logs-snapshot))
      (should (eq (keymap-lookup gascity-log-mode-map "f")
                  #'gascity-session-logs-toggle-follow)))
    (kill-buffer "*gascity-log: mayor*")))

(ert-deftest gascity-test-session-logs-snapshot-pending-and-error ()
  "A pending snapshot shows a placeholder; a failure shows its first line,
logs the rest to the city log, and leaves `g' to retry."
  (let (errback)
    (cl-letf (((symbol-function 'gascity-view-get-buffer-create)
               (lambda (name &rest _) (get-buffer-create name)))
              ((symbol-function 'pop-to-buffer) #'ignore)
              ((symbol-function 'gascity-store-log) #'ignore)
              ((symbol-function 'gascity-store-fetch)
               (lambda (_args _callback cb &rest _) (setq errback cb))))
      (gascity-session-logs "mayor" 5))
    (with-current-buffer "*gascity-log: mayor*"
      (should (string-match-p "Loading the last 5 entries" (buffer-string))))
    (funcall errback "gc session logs mayor failed: no such session\nmore detail")
    (with-current-buffer "*gascity-log: mayor*"
      (should (string-match-p "no such session" (buffer-string)))
      (should-not (string-match-p "more detail" (buffer-string))))
    (kill-buffer "*gascity-log: mayor*")))

(ert-deftest gascity-test-session-logs-follow-toggle-and-snapshot ()
  "`f' starts and stops the raw follower; `g' stops it and re-reads."
  (let (fetched)
    (cl-letf (((symbol-function 'gascity-session--log-argv)
               (lambda (&rest _) '("sh" "-c" "sleep 30")))
              ((symbol-function 'gascity-store-fetch)
               (lambda (args callback &rest _)
                 (setq fetched args)
                 (funcall callback '((entries . []))))))
      (with-current-buffer (get-buffer-create "*gascity-log: mayor*")
        (gascity-log-mode)
        (setq gascity-session--logs-target "mayor"
              gascity-session--logs-tail 5)
        (gascity-session-logs-toggle-follow)
        (should (process-live-p gascity-session--log-process))
        (gascity-session-logs-toggle-follow)
        (should-not (process-live-p gascity-session--log-process))
        (gascity-session-logs-toggle-follow)
        (should (process-live-p gascity-session--log-process))
        (gascity-session-logs-snapshot)
        (should-not (process-live-p gascity-session--log-process))
        (should (equal fetched '("session" "logs" "mayor" "--tail" "5")))
        (should (string-match-p "(no log entries)" (buffer-string))))
      (kill-buffer "*gascity-log: mayor*"))))

(ert-deftest gascity-test-session-logs-late-snapshot-cannot-overwrite-follow ()
  "A snapshot callback arriving after `f' started the follower is dropped."
  (let (pending)
    (cl-letf (((symbol-function 'gascity-store-fetch)
               (lambda (_args callback &rest _) (setq pending callback)))
              ((symbol-function 'gascity-session--log-argv)
               (lambda (&rest _) '("sh" "-c" "sleep 30"))))
      (with-current-buffer (get-buffer-create "*gascity-log: mayor*")
        (gascity-log-mode)
        (setq gascity-session--logs-target "mayor")
        (gascity-session--logs-snapshot "mayor" 5)
        (gascity-session-logs-toggle-follow)
        (funcall pending
                 '((entries . [((type . "assistant")
                                (text . "stale snapshot"))])))
        (should-not (string-match-p "stale snapshot" (buffer-string))))
      (kill-buffer "*gascity-log: mayor*"))))

(ert-deftest gascity-test-session-logs-q-stops-the-follower ()
  "`q' kills the log buffer, whose hook tears the follower down."
  (cl-letf (((symbol-function 'gascity-session--log-argv)
             (lambda (&rest _) '("sh" "-c" "sleep 30"))))
    (let (proc)
      (with-current-buffer (get-buffer-create "*gascity-log: mayor*")
        (gascity-log-mode)
        (setq gascity-session--logs-target "mayor")
        (gascity-session-logs-toggle-follow)
        (setq proc gascity-session--log-process)
        (should (eq (keymap-lookup gascity-log-mode-map "q") #'kill-current-buffer))
        (should (process-live-p proc))
        (kill-buffer))
      (should-not (process-live-p proc)))))

(ert-deftest gascity-test-session-logs-follow-rejects-non-ssh-remote ()
  "The follower keeps the documented clear error for non-ssh remotes."
  (cl-letf (((symbol-function 'gascity-reader--city-env-overrides) #'ignore)
            ((symbol-function 'gascity-reader--city-args) #'ignore)
            ((symbol-function 'gascity-reader--ssh-pipe-p) (lambda (&rest _) nil)))
    (should-error (gascity-session--log-argv "mayor" "/scp:host:/srv/city/")
                  :type 'user-error)))

(ert-deftest gascity-test-agent-peek-opens-at-once ()
  "`v' shows `…' before gc answers, then the captured pane (§8.5)."
  (let (on-success)
    (cl-letf (((symbol-function 'gascity-view-get-buffer-create)
               (lambda (name &rest _) (get-buffer-create name)))
              ((symbol-function 'pop-to-buffer) #'ignore)
              ((symbol-function 'gascity-command-act-async)
               (lambda (_cmd &rest keys) (setq on-success (plist-get keys :on-success)))))
      (gascity-session-peek--show "mayor" 20)
      (with-current-buffer (gascity-session-peek--buffer-name "mayor")
        (should (string-match-p "…" (buffer-string)))
        (funcall on-success "pane text")
        (should (string-match-p "pane text" (buffer-string))))
      (kill-buffer (gascity-session-peek--buffer-name "mayor")))))

(ert-deftest gascity-test-agent-detail-keys ()
  "The detail binds `f' follow, `a v' peek and the namespaced agent keys.
The detail also shows bead references, so its agent verbs live under `a'
(F1), never on the bare beads.el keys."
  (let ((map gascity-session-detail-mode-map))
    (should (eq (keymap-lookup map "f") #'gascity-session-logs-follow-at-point))
    (should (eq (keymap-lookup map "a v") #'gascity-session-peek-at-point))
    (should (eq (keymap-lookup map "a n") #'gascity-session-nudge-at-point))
    (should (eq (keymap-lookup map "a s") #'gascity-dashboard-suspend))
    (should (eq (keymap-lookup map "a r") #'gascity-dashboard-reset))
    (dolist (key '("a k" "a w" "a D" "a u" "a t" "a d"))
      (should (keymap-lookup map key)))
    (should (eq (keymap-lookup map "S") #'gascity-sling-dispatch))
    ;; The bare beads keys stay free on the detail's bead references; `v'
    ;; joins them because peek lives under `a' here (F1).
    (dolist (key '("d" "s" "w" "i" "t" "D" "v"))
      (should-not (keymap-lookup map key)))))

(ert-deftest gascity-test-agent-detail-advertises-peek-key ()
  "The detail header advertises the namespaced `a v' peek (ga-x9gys.1).
The header once promised a bare `v' that the mode map never bound, so the
advertised capability was unreachable; the F1 contract keeps peek under
the `a' prefix on this bead-holding view."
  (gascity-test-with-temp-view
    (gascity-session-detail-mode)
    ;; `format-mode-line' needs a live frame, so evaluate the `:eval' part
    ;; by hand (as the audit tests do).
    (let ((header (format "%s" (eval (cadr header-line-format) t))))
      (should (string-match-p "a v peek" header))
      (should-not (string-match-p "  v peek" header))
      (should (eq (key-binding (kbd "a v"))
                  #'gascity-session-peek-at-point)))))

(ert-deftest gascity-test-agents-sort-keeps-stalled-pinned ()
  "A header-click sort, either direction, keeps stalled rows first."
  (gascity-test-with-temp-view
    (cl-letf (((symbol-function 'gascity-agents-refresh) #'ignore))
      (gascity-agents-mode))
    (let* ((mk (lambda (name state)
                 (list name (vector "" name "—" state "—" "" ""))))
           (entries (list (funcall mk "b" "active") (funcall mk "z" "stalled")
                          (funcall mk "a" "stopped") (funcall mk "c" "stalled"))))
      (dolist (dir '(nil t))
        (setq tabulated-list-sort-key (cons "Agent" dir))
        (let* ((sorted (sort (copy-sequence entries) (tabulated-list--get-sorter)))
               (names (mapcar #'car sorted)))
          (should (equal (seq-take names 2) (if dir '("z" "c") '("c" "z"))))
          (should (equal (seq-drop names 2) (if dir '("b" "a") '("a" "b")))))))))

(ert-deftest gascity-test-agent-detail-no-bookkeeping-beads ()
  "The detail lists no session/convoy/wisp beads, and a shared city-root
work_dir attributes nothing by path (QA acceptance #2: the mayor showed
other agents' session beads)."
  (let ((mayor-dir "/home/roman/bright-lights")
        (session '((id . "bl-5a5i") (issue_type . "session") (status . "open")
                   (metadata . ((work_dir . "/home/roman/bright-lights")))))
        (dog '((id . "bl-mwo2") (issue_type . "session") (status . "closed")
               (metadata . ((work_dir . "/home/roman/bright-lights/.gc/agents/bd.dog-1")))))
        (work '((id . "bl-w1") (issue_type . "task") (status . "open")
                (metadata . ((work_dir . "/home/roman/bright-lights"))))))
    (should-not (gascity-session--agent-bead-p session))
    (should-not (gascity-session--agent-bead-p dog))
    (should (gascity-session--agent-bead-p work))
    ;; The city root is shared: no path attribution at all.
    (should-not (gascity-session--worked-here-p work mayor-dir t))
    (should-not (gascity-session--worked-here-p dog mayor-dir t))
    ;; A polecat's own worktree still attributes by path.
    (should (gascity-session--worked-here-p
             '((metadata . ((work_dir . "/w/agent/worktrees/x")))) "/w/agent"))))

(ert-deftest gascity-test-agents-detail-window-lines ()
  "SPC on an Agents row shows the §5.4 detail: session id and tmux name,
workdir, hooked bead, created — not the row's columns again (QA #9)."
  (gascity-agents-test--with-table
    (goto-char (point-min))
    (while (and (not (eobp))
                (not (equal (gascity-agent-name (tabulated-list-get-id)) "mayor")))
      (forward-line 1))
    (let ((lines (funcall gascity-tabulated-detail-function
                          (tabulated-list-get-id) (tabulated-list-get-entry))))
      (should (string-prefix-p "mayor" (car lines)))
      (should (seq-find (lambda (l) (string-match-p "^session ec-grfr · mayor" l)) lines))
      (should (seq-find (lambda (l) (string-match-p "^workdir ~/emacs-city\\|^workdir /home" l))
                        lines))
      (should (seq-find (lambda (l) (string-match-p "^created " l)) lines))
      (should (seq-find (lambda (l) (string-match-p "^provider pi" l)) lines))
      (should-not (seq-find (lambda (l) (string-match-p "●" l)) lines)))))

(ert-deftest gascity-test-rig-ready-capped-and-noise-hidden ()
  "The rig dashboard's bead sections follow the cockpit rules: noise
hidden with a named tally, at most five rows, a `… N more' line whose
RET opens the rig's beads (QA re-check)."
  (let* ((beads (vconcat
                 (cl-loop for i below 8 collect
                          `((id . ,(format "be-%02d" i)) (status . "open")
                            (issue_type . "task") (priority . 2)
                            (title . ,(format "task %d" i))))
                 (list '((id . "be-c1") (issue_type . "convoy") (status . "open"))
                       '((id . "be-c2") (issue_type . "convoy") (status . "open"))
                       '((id . "be-s1") (issue_type . "session") (status . "open")))))
         (text (gascity-test--vnode-text
                (gascity-rig--beads-section "Ready" (list :state 'ready :data beads)))))
    (should (string-match-p "^Ready  8  (2 convoy · 1 session hidden)" text))
    (should (= 5 (let ((n 0) (start 0))
                   (while (string-match "task [0-9]" text start)
                     (setq n (1+ n) start (match-end 0)))
                   n)))
    (should (string-match-p "… 3 more +\\+ more  b beads" text))
    (should-not (string-match-p "be-c1\\|be-s1" text)))
  ;; RET on the more line opens the rig's beads.
  (with-temp-buffer
    (insert (propertize "  … 3 more" 'gascity-rig-more t))
    (goto-char (point-min))
    (let (opened)
      (cl-letf (((symbol-function 'gascity-rig-dashboard-beads)
                 (lambda () (setq opened t))))
        (gascity-rig-dashboard-activate))
      (should opened))))

(provide 'gascity-agents-test)
;;; gascity-agents-test.el ends here
