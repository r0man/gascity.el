;;; gascity-runs-test.el --- ERT tests for the Runs view and run detail -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; This file is part of gascity.el.

;;; Commentary:

;; dashboard-v3 §7.6 (Runs) and §7.7 (run detail), from the real run
;; graphs captured in lisp/test/fixtures/v3 (three beads.el runs:
;; be-52m5 build-basic closed/skipped, be-bn2 build-basic failed,
;; be-qrpg do-work passed).  Pure tests stub the gc boundary; nothing
;; here runs gc.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'gascity)
(require 'gascity-test-helpers)

;;; Fixtures

(defconst gascity-runs-test--dir
  (expand-file-name "fixtures/v3/"
                    (file-name-directory (or load-file-name buffer-file-name)))
  "Directory of the captured gc payloads.")

(defun gascity-runs-test--json (name)
  "Return fixture NAME decoded as the reader decodes gc JSON."
  (gascity-reader-parse-json
   (with-temp-buffer
     (insert-file-contents (expand-file-name name gascity-runs-test--dir))
     (buffer-string))))

(defun gascity-runs-test--fixture-beads ()
  "Return the beads.el run graphs fixture, stamped with their store."
  (mapcar (lambda (b) (append b (list (cons 'gascity-rig "beads.el"))))
          (append (gascity-runs-test--json "emacs-city.bd-list-all-beads.el-runs.json")
                  nil)))

(defun gascity-runs-test--ts (seconds-ago)
  "Return an ISO timestamp SECONDS-AGO seconds before now (UTC)."
  (format-time-string "%FT%TZ" (- (float-time) seconds-ago) t))

(defconst gascity-runs-test--long-reason
  (concat "the control dispatcher refused the implementation step because "
          "the rig still has no git remote and the controller could not "
          "create the worktree from the remote default branch")
  "A failure reason longer than the 78-column view width.")

(defun gascity-runs-test--long-failure-beads ()
  "Return the fixture whose failed review loop carries a long reason."
  (mapcar
   (lambda (bead)
     (if (equal (alist-get 'id bead) "be-1bn")
         (let ((copy (copy-tree bead)))
           (setf (alist-get 'metadata copy)
                 (append `((gc.failure_class . "control_dispatch_error")
                           (gc.failure_reason . ,gascity-runs-test--long-reason))
                         (assq-delete-all
                          'gc.failure_reason
                          (assq-delete-all 'gc.failure_class
                                           (alist-get 'metadata copy)))))
           copy)
       bead))
   (gascity-runs-test--fixture-beads)))

(defun gascity-runs-test--metadata-close-reason-beads (&optional top-level)
  "Return the fixture whose failed review loop says why it failed only
in its close reason.  By default the reason lives in `metadata', the
shape `gc events' payload beads carry; with TOP-LEVEL, at the bead's
top level, the `gc bd list' shape.  `gc.failure_reason' is absent."
  (mapcar
   (lambda (bead)
     (if (equal (alist-get 'id bead) "be-1bn")
         (let* ((copy (copy-tree bead))
                (meta (append `((gc.failure_class . "control_dispatch_error")
                                ,@(unless top-level
                                    `((close_reason . ,gascity-runs-test--long-reason))))
                              (assq-delete-all
                               'close_reason
                               (assq-delete-all
                                'gc.failure_reason
                                (assq-delete-all 'gc.failure_class
                                                 (alist-get 'metadata copy)))))))
           (setf (alist-get 'metadata copy) meta)
           (if top-level
               (append copy `((close_reason . ,gascity-runs-test--long-reason)))
             copy))
       bead))
   (gascity-runs-test--fixture-beads)))

(defun gascity-runs-test--active-beads ()
  "Return the fixture with be-52m5 turned into a live run.
Its prepare step is done, requirements (and its iteration) in progress
under requirements-planner-1, everything else open."
  (mapcar
   (lambda (b)
     (let* ((meta (alist-get 'metadata b))
            (ref (alist-get 'gc.step_ref meta)))
       (cond
        ((equal (alist-get 'id b) "be-52m5")
         (append `((status . "in_progress")
                   (created_at . ,(gascity-runs-test--ts 7200))
                   (started_at . ,(gascity-runs-test--ts 7200))
                   (updated_at . ,(gascity-runs-test--ts 60))
                   (metadata . ,(cons '(gc.outcome . nil) meta)))
                 b))
        ((not (equal (alist-get 'gc.root_bead_id meta) "be-52m5")) b)
        ((equal ref "build-basic.prepare")
         (append `((metadata . ,(cons '(gc.outcome . "pass") meta))) b))
        ((member ref '("build-basic.requirements" "requirements.iteration.1"))
         (append `((status . "in_progress")
                   (assignee . "gc__requirements-planner-ec-fl8o")
                   (started_at . ,(gascity-runs-test--ts 180))
                   (updated_at . ,(gascity-runs-test--ts 180))
                   (metadata . ,(cons '(gc.outcome . nil) meta)))
                 b))
        (t (append `((status . "open")
                     (metadata . ,(cons '(gc.outcome . nil) meta)))
                   b)))))
   (gascity-runs-test--fixture-beads)))

(defconst gascity-runs-test--source-title
  (concat "Manual overhaul: Emacs-doc quality + shared demo fixture "
          "with gascity.el, default-theme screenshots, black-box QA")
  "A source business bead title longer than the header row.")

(defun gascity-runs-test--with-root-meta (beads id key value)
  "Return BEADS with root ID's metadata KEY set to VALUE.
A nil VALUE removes KEY from the root's metadata."
  (mapcar
   (lambda (b)
     (if (equal (alist-get 'id b) id)
         (let* ((copy (copy-tree b))
                (meta (alist-get 'metadata copy))
                (meta (if value
                          (cons (cons key value) (assq-delete-all key meta))
                        (assq-delete-all key meta))))
           (setf (alist-get 'metadata copy) meta)
           copy)
       b))
   beads))

(defun gascity-runs-test--source-convoy (&optional title)
  "Return a `gc convoy status' payload for be-hzrwd tracking be-tnd3z.
TITLE is the tracked member's title (default `gascity-runs-test--source-title')."
  `((convoy . ((id . "be-hzrwd") (status . "open")
               (title . "input convoy for be-tnd3z")))
    (children . [((id . "be-tnd3z") (status . "open")
                  (title . ,(or title gascity-runs-test--source-title)))])
    (progress . ((closed . 0) (total . 1)))))

(defconst gascity-runs-test--sessions
  `((sessions . [((id . "ec-fl8o")
                  (agent_name . "beads.el/gc.requirements-planner-1")
                  (state . "active")
                  (session_name . "gc__requirements-planner-ec-fl8o")
                  (work_dir . "/home/roman/workspace/beads.el"))]))
  "A `session list' payload with the live requirements planner.")

(defun gascity-runs-test--no-drain-beads ()
  "Return a flat `do-work' run and a standalone `review' run.
Neither has a drain, a source, or a stage table."
  (list
   `((id . "ga-flat") (status . "closed") (issue_type . "task")
     (metadata . ((gc.kind . "workflow") (gc.formula_name . "do-work")))
     (gascity-rig . "gascity.el"))
   `((id . "ga-prep") (status . "closed") (issue_type . "task")
     (metadata . ((gc.root_bead_id . "ga-flat")
                  (gc.step_ref . "do-work.prepare-worktree")
                  (gc.outcome . "pass")))
     (gascity-rig . "gascity.el"))
   `((id . "ga-impl") (status . "closed") (issue_type . "task")
     (metadata . ((gc.root_bead_id . "ga-flat")
                  (gc.step_ref . "do-work.implement")
                  (gc.outcome . "fail")))
     (dependencies . [((type . "blocks")
                       (depends_on_id . "ga-prep"))])
     (gascity-rig . "gascity.el"))
   `((id . "ga-close") (status . "closed") (issue_type . "task")
     (metadata . ((gc.root_bead_id . "ga-flat")
                  (gc.step_ref . "do-work.close-source-anchor")
                  (gc.outcome . "fail")))
     (dependencies . [((type . "blocks")
                       (depends_on_id . "ga-impl"))])
     (gascity-rig . "gascity.el"))
   `((id . "ga-review") (status . "closed") (issue_type . "task")
     (metadata . ((gc.kind . "workflow") (gc.formula_name . "review")))
     (gascity-rig . "gascity.el"))
   `((id . "ga-context") (status . "closed") (issue_type . "task")
     (metadata . ((gc.root_bead_id . "ga-review")
                  (gc.step_ref . "review.validate-report-context")
                  (gc.outcome . "pass")))
     (gascity-rig . "gascity.el"))
   `((id . "ga-report") (status . "closed") (issue_type . "task")
     (metadata . ((gc.root_bead_id . "ga-review")
                  (gc.step_ref . "review.write-review-report")
                  (gc.outcome . "pass")))
     (dependencies . [((type . "blocks")
                       (depends_on_id . "ga-context"))])
     (gascity-rig . "gascity.el"))))

(defun gascity-runs-test--index (beads)
  "Return the run index of BEADS, bypassing the identity cache."
  (setq gascity-runs--index-cache (cons nil nil))
  (gascity-runs-index beads))

(defun gascity-runs-test--summaries (beads)
  "Return the run summaries of BEADS."
  (let ((index (gascity-runs-test--index beads)))
    (mapcar (lambda (r) (gascity-runs-summary index r)) (plist-get index :roots))))

(defun gascity-runs-test--by-id (runs id)
  "Return the summary of run ID among RUNS."
  (seq-find (lambda (r) (equal (plist-get r :id) id)) runs))

(defun gascity-runs-test--load (data)
  "Return a ready load plist carrying DATA."
  (list :state 'ready :data data))

(cl-defun gascity-runs-test--ctx (beads &key filters view now sessions sources)
  "Return a Runs render context over BEADS.
SOURCES is the card source cache (convoy id → state) the view would have
read; nil renders every source as cold."
  (gascity-runs-context
   (list :beads (gascity-runs-test--load (list :beads beads))
         :sessions (gascity-runs-test--load sessions))
   filters view (or now (float-time)) "emacs-city" sources))

(defun gascity-runs-test--text (lines)
  "Return LINES (strings) as one plain string."
  (substring-no-properties (string-join lines "\n")))

(cl-defun gascity-runs-test--header (beads id &key city convoy source)
  "Return the run detail headline, identity and provenance lines of ID.
CITY names the buffer's city (default \"emacs-city\"); CONVOY is the
implementation-convoy \(CONVOY . PROGRESS\) pair; SOURCE is either a
source-state plist or the old \(:id :title :status\) single-source
plist."
  (let* ((index (gascity-runs-test--index beads))
         (root (seq-find (lambda (r) (equal (alist-get 'id r) id))
                         (plist-get index :roots)))
         (run (gascity-runs-summary index root))
         (source (if (and source (not (plist-get source :state)))
                     (list :state 'single
                           :id (plist-get source :id)
                           :title (plist-get source :title)
                           :status (plist-get source :status)
                           :count 1)
                   source))
         (ctx (list :run-id id :now (float-time) :index index
                    :city (or city "emacs-city")
                    :implementation-convoy convoy
                    :source source)))
    (append (gascity-run--header-lines run root ctx)
            (gascity-run--provenance-lines run root ctx))))

(defun gascity-runs-test--header-block (lines label)
  "Return the header LINES' LABEL row as a list of value strings.
The first element is the row's value, the rest are its wrapped
continuation lines (the rows starting with the label's 11-column
indent); nil when LINES has no such row."
  (let* ((prefix (format "  %-9s" label))
         (indent (make-string (length prefix) ?\s))
         (start (cl-position-if (lambda (l)
                                      (string-prefix-p prefix l))
                                lines)))
    (when start
      (let ((block (list (substring (nth start lines) (length prefix))))
            (rest (nthcdr (1+ start) lines)))
        (while (and rest
                    (string-prefix-p indent (substring-no-properties (car rest))))
          (setq block (append block
                              (list (substring (car rest) (length indent))))
                rest (cdr rest)))
        (mapcar #'substring-no-properties block)))))

(cl-defun gascity-runs-test--inspector-ctx (beads run-id &key now sessions events)
  "Return a run-detail context over BEADS for RUN-ID, as the inspector sees it.
NOW, SESSIONS and EVENTS are the drawer's clock, live sessions and events
load; EVENTS is an `gascity-ui-effective-load' plist."
  (list :run-id run-id
        :now (or now (float-time))
        :loads (list :beads (gascity-runs-test--load (list :beads beads)))
        :events events
        :index (gascity-runs-test--index beads)
        :sessions sessions :socket nil :convoy nil :view nil))

(defun gascity-runs-test--worker-session (id now &optional active-ago)
  "Return a live `session list' row for ID at NOW.
ACTIVE-AGO is how many seconds before NOW the session was last active
\(default 20).  The agent is the requirements planner the inspector
fixture assigns to its step."
  `((id . ,id)
    (agent_name . "beads.el/gc.requirements-planner-1")
    (state . "active")
    (last_active . ,(format-time-string
                     "%FT%TZ" (- now (or active-ago 20)) t))
    (session_name . "gc__requirements-planner-ec-fl8o")
    (work_dir . "/home/roman/workspace/beads.el")))

;;; Model: ladder, states, failure (§3.2)

(ert-deftest gascity-test-runs-summary-from-real-graphs ()
  "Each fixture run gets its state, ladder, label and progress."
  (let* ((runs (gascity-runs-test--summaries (gascity-runs-test--fixture-beads)))
         (skipped (gascity-runs-test--by-id runs "be-52m5"))
         (failed (gascity-runs-test--by-id runs "be-bn2"))
         (passed (gascity-runs-test--by-id runs "be-qrpg")))
    (should (= (length runs) 3))
    (should (eq (plist-get skipped :state) 'done))
    (should (equal (plist-get skipped :progress) "10/10"))
    (should (equal (plist-get skipped :outcome) "skipped"))
    (should (equal (plist-get skipped :rig) "beads.el"))
    ;; The failed run: the nested review loop failed, so the top-level
    ;; review step is the failed one on the ladder.
    (should (eq (plist-get failed :state) 'failed))
    (should (equal (plist-get failed :label) "review"))
    (should (equal (plist-get failed :progress) "9/10"))
    (should (equal (plist-get failed :failure) "control_dispatch_error"))
    (should (equal (substring-no-properties
                    (gascity-dashboard--ladder-string (plist-get failed :ladder)))
                   "◆◆◆◆◆◆◆✕◆◆"))
    (should (eq (plist-get passed :state) 'done))
    (should (equal (plist-get passed :formula) "do-work"))
    (should (equal (mapcar (lambda (s) (plist-get s :name)) (plist-get passed :ladder))
                   '("prepare-worktree" "implement" "close-source-anchor")))))

(defconst gascity-runs-test--latch-beads
  `((id . "bl-eh4k") (status . "in_progress") (issue_type . "task")
    (metadata . ((gc.kind . "workflow") (gc.formula_name . "e2e-demo-on")))
    (gascity-rig . "burningswell-cl"))
  "A v2 run root.")

(defun gascity-runs-test--latch-fixture ()
  "Return a run whose latch step carries both `gc.kind' workflow and a root."
  (list gascity-runs-test--latch-beads
        `((id . "bl-matt") (status . "in_progress") (issue_type . "task")
          (metadata . ((gc.kind . "workflow")
                       (gc.step_id . "e2e-demo-on.latch")
                       (gc.step_ref . "e2e-demo-on.latch")
                       (gc.root_bead_id . "bl-eh4k")))
          (gascity-rig . "burningswell-cl"))
        `((id . "bl-step") (status . "open") (issue_type . "task")
          (metadata . ((gc.root_bead_id . "bl-eh4k")
                       (gc.step_ref . "e2e-demo-on.work")))
          (gascity-rig . "burningswell-cl"))))

(ert-deftest gascity-test-runs-latch-step-is-a-graph-member ()
  "A latch step (`gc.kind' workflow plus `gc.root_bead_id') belongs to its
root's graph, not the run list: the root keeps its ladder instead of
rendering `Steps 0/0' while the latch shows up as its own run (ga-99g35)."
  (let* ((beads (gascity-runs-test--latch-fixture))
         (index (gascity-runs-test--index beads))
         (roots (mapcar (lambda (b) (alist-get 'id b)) (plist-get index :roots)))
         (run (gascity-runs-test--by-id
               (mapcar (lambda (r) (gascity-runs-summary index r))
                       (plist-get index :roots))
               "bl-eh4k")))
    (should (equal roots '("bl-eh4k")))
    (should (equal (mapcar (lambda (b) (alist-get 'id b))
                           (gascity-runs-graph index "bl-eh4k"))
                   '("bl-matt" "bl-step")))
    (should (equal (plist-get run :progress) "0/2"))
    (should (equal (mapcar (lambda (s) (plist-get s :name)) (plist-get run :ladder))
                   '("latch" "work")))
    (should-not (gascity-dashboard--run-root-p (cadr beads)))
    (should (equal (mapcar (lambda (b) (alist-get 'id b))
                           (gascity-dashboard--active-runs beads))
                   '("bl-eh4k")))))

(defun gascity-runs-test--drain-beads (member-status)
  "Return a run whose drain step `implement' has members in MEMBER-STATUS.
Shaped after burningswell's bs-8jif: the drain step stays open while
its member runs (roots naming it in `gc.drain_control_id') work."
  (let ((step (lambda (id ref status &optional kind deps)
                `((id . ,id) (status . ,status) (issue_type . "task")
                  (metadata . ((gc.root_bead_id . "bs-8jif") (gc.step_ref . ,ref)
                               ,@(and kind `((gc.kind . ,kind)))))
                  (dependencies . ,(vconcat
                                    (mapcar (lambda (d) `((type . "blocks")
                                                          (depends_on_id . ,d)))
                                            deps))))))
        (member (lambda (id status)
                  `((id . ,id) (status . ,status) (issue_type . "task")
                    (metadata . ((gc.kind . "workflow") (gc.formula_name . "do-work")
                                 (gc.drain_control_id . "bs-q2el")))))))
    (list `((id . "bs-8jif") (status . "in_progress") (issue_type . "task")
            (metadata . ((gc.kind . "workflow") (gc.formula_name . "build-basic"))))
          (funcall step "bs-4yih" "build-basic.decompose" "closed")
          (funcall step "bs-q2el" "build-basic.implement" "open" "drain"
                   '("bs-4yih" "bs-0c3f" "bs-b1o1"))
          (funcall step "bs-k89n" "build-basic.summarize" "open" nil '("bs-q2el"))
          (funcall member "bs-0c3f" member-status)
          (funcall member "bs-b1o1" "closed"))))

(ert-deftest gascity-test-runs-unit-counts-flat-in-flight ()
  "A flat run with an active step reports it in flight.
A `:work' row carries no `:member', so counting in-flight units through
an accessor that reads only deliverables would report zero (REQ-009,
REQ-011)."
  (let* ((beads
          (list `((id . "bl-flat") (status . "in_progress")
                  (issue_type . "task")
                  (metadata . ((gc.kind . "workflow")
                               (gc.formula_name . "do-work")))
                  (gascity-rig . "beads.el"))
                (gascity-runs-test--workflow-step
                 "bl-flat" "bl-impl" "do-work.implement" "in_progress")
                (gascity-runs-test--workflow-step
                 "bl-flat" "bl-close" "do-work.close" "open")))
         (index (gascity-runs-test--index beads))
         (root (seq-find (lambda (b) (equal (alist-get 'id b) "bl-flat"))
                         (plist-get index :roots)))
         (counts (gascity-runs-unit-counts index root)))
    (should (= (plist-get counts :in-flight) 1))
    (should (equal (plist-get counts :deliverables) '(0 . 0)))))

(ert-deftest gascity-test-runs-drain-step-active-while-members-run ()
  "An open drain step with a member run in progress is the active step
(`⬣'), in the shared ladder; with every member closed it is pending."
  (let* ((runs (gascity-runs-test--summaries (gascity-runs-test--drain-beads "in_progress")))
         (run (gascity-runs-test--by-id runs "bs-8jif")))
    (should (equal (substring-no-properties
                    (gascity-dashboard--ladder-string (plist-get run :ladder)))
                   "◆⬣·"))
    (should (equal (plist-get run :label) "implement"))
    (should (equal (plist-get run :progress) "1/3")))
  (let* ((runs (gascity-runs-test--summaries (gascity-runs-test--drain-beads "closed")))
         (run (gascity-runs-test--by-id runs "bs-8jif")))
    (should (equal (substring-no-properties
                    (gascity-dashboard--ladder-string (plist-get run :ladder)))
                   "◆··"))))

(defun gascity-runs-test--failing-drain-beads (&optional drain-outcome)
  "Return a live run whose implement drain step has a failed member run.
DRAIN-OUTCOME \"fail\" closes the drain step failed; nil leaves it open
while its members run.  The failed member run `bs-0c3f' carries the
failure class and reason on its failed prepare-worktree step."
  (let* ((root `((id . "bs-8jif") (status . "in_progress") (issue_type . "task")
                 (created_at . ,(gascity-runs-test--ts 7200))
                 (metadata . ((gc.kind . "workflow") (gc.formula_name . "build-basic")))
                 (gascity-rig . "burningswell-cl")))
         (step (lambda (id ref status &optional kind outcome deps)
                 `((id . ,id) (status . ,status) (issue_type . "task")
                   (metadata . ((gc.root_bead_id . "bs-8jif")
                                (gc.step_ref . ,ref)
                                ,@(and kind `((gc.kind . ,kind)))
                                ,@(and outcome `((gc.outcome . ,outcome)))))
                   (dependencies . ,(vconcat
                                     (mapcar (lambda (d)
                                               `((type . "blocks")
                                                 (depends_on_id . ,d)))
                                             deps)))
                   (gascity-rig . "burningswell-cl"))))
         (member (lambda (id status outcome)
                   `((id . ,id) (status . ,status) (issue_type . "task")
                     (metadata . ((gc.kind . "workflow") (gc.formula_name . "do-work")
                                  (gc.drain_control_id . "bs-q2el")
                                  ,@(and outcome `((gc.outcome . ,outcome)))))
                     (gascity-rig . "burningswell-cl")))))
    (list root
          (funcall step "bs-4yih" "build-basic.decompose" "closed" nil "pass")
          (funcall step "bs-q2el" "build-basic.implement"
                   (if drain-outcome "closed" "open") "drain" drain-outcome
                   '("bs-4yih"))
          (funcall step "bs-k89n" "build-basic.summarize" "open" nil nil
                   '("bs-q2el"))
          (funcall member "bs-0c3f" "closed" "fail")
          `((id . "bs-fail") (status . "closed") (issue_type . "task")
            (metadata . ((gc.root_bead_id . "bs-0c3f")
                         (gc.step_ref . "do-work.prepare-worktree")
                         (gc.outcome . "fail")
                         (gc.failure_class . "environment_missing_origin")
                         (gc.failure_reason . "rig checkout has no git remote")))
            (gascity-rig . "burningswell-cl"))
          (funcall member "bs-b1o1" "in_progress" nil))))

(ert-deftest gascity-test-runs-active-run-failed-drain-step ()
  "A root still in progress whose drain step failed is a failed step:
the summary names it, with the member run's failure class, while the
run state stays `active' (ga-g092a)."
  (let* ((runs (gascity-runs-test--summaries
                (gascity-runs-test--failing-drain-beads "fail")))
         (run (gascity-runs-test--by-id runs "bs-8jif"))
         (step (plist-get run :failed-step)))
    (should (eq (plist-get run :state) 'active))
    (should (equal (plist-get run :label) "implement"))
    (should step)
    (should (equal (plist-get step :name) "implement"))
    (should (equal (plist-get step :ref) "build-basic.implement"))
    (should (equal (plist-get step :member-ref) "do-work.prepare-worktree"))
    (should (equal (plist-get step :class) "environment_missing_origin"))
    (should (equal (plist-get step :reason) "rig checkout has no git remote"))
    (should (equal (plist-get step :member) "bs-0c3f"))))

(ert-deftest gascity-test-runs-active-run-failed-member-under-open-drain ()
  "An open drain step reads `active' while a member still runs, yet a
failed member run makes it the run's failed step: the summary keeps the
run active and carries the failure (ga-g092a)."
  (let* ((runs (gascity-runs-test--summaries
                (gascity-runs-test--failing-drain-beads nil)))
         (run (gascity-runs-test--by-id runs "bs-8jif"))
         (step (plist-get run :failed-step)))
    (should (eq (plist-get run :state) 'active))
    ;; The ladder step itself is active (a member is still in progress).
    (should (equal (substring-no-properties
                    (gascity-dashboard--ladder-string (plist-get run :ladder)))
                   "◆⬣·"))
    (should (equal (plist-get step :name) "implement"))
    (should (equal (plist-get step :class) "environment_missing_origin"))))

(ert-deftest gascity-test-runs-active-run-failed-nested-step ()
  "A failed bead beneath a pending top-level step marks that step failed
while the root is still in progress."
  (let* ((root `((id . "bs-nest") (status . "in_progress") (issue_type . "task")
                 (metadata . ((gc.kind . "workflow") (gc.formula_name . "build-basic")))
                 (gascity-rig . "burningswell-cl")))
         (step `((id . "bs-rev") (status . "open") (issue_type . "task")
                 (metadata . ((gc.root_bead_id . "bs-nest")
                              (gc.step_ref . "build-basic.review")))
                 (gascity-rig . "burningswell-cl")))
         (nested `((id . "bs-rev.1") (status . "closed") (issue_type . "task")
                   (metadata . ((gc.root_bead_id . "bs-nest")
                                (gc.step_ref . "build-basic.review.iteration.1")
                                (gc.outcome . "fail")
                                (gc.failure_class . "review_rejected")))
                   (gascity-rig . "burningswell-cl")))
         (runs (gascity-runs-test--summaries (list root step nested)))
         (run (gascity-runs-test--by-id runs "bs-nest"))
         (failed (plist-get run :failed-step)))
    (should (eq (plist-get run :state) 'active))
    (should (equal (plist-get failed :name) "review"))
    (should (equal (plist-get failed :ref) "build-basic.review"))
    (should (equal (plist-get failed :member-ref)
                   "build-basic.review.iteration.1"))
    (should (equal (plist-get failed :class) "review_rejected"))))

(ert-deftest gascity-test-runs-active-run-retried-loop-not-failed ()
  "A done step with a failed earlier iteration in a live run is not a
failed step: the retry succeeded, so the run stays unflagged."
  (let* ((root `((id . "bs-retry") (status . "in_progress") (issue_type . "task")
                 (metadata . ((gc.kind . "workflow") (gc.formula_name . "build-basic")))
                 (gascity-rig . "burningswell-cl")))
         (step `((id . "bs-rev") (status . "closed") (issue_type . "task")
                 (metadata . ((gc.root_bead_id . "bs-retry")
                              (gc.step_ref . "build-basic.review")
                              (gc.outcome . "pass")))
                 (gascity-rig . "burningswell-cl")))
         (failed-iter `((id . "bs-rev.1") (status . "closed") (issue_type . "task")
                        (metadata . ((gc.root_bead_id . "bs-retry")
                                     (gc.step_ref . "build-basic.review.iteration.1")
                                     (gc.outcome . "fail")
                                     (gc.failure_class . "review_rejected")))
                        (gascity-rig . "burningswell-cl")))
         (run (gascity-runs-test--by-id
               (gascity-runs-test--summaries (list root step failed-iter))
               "bs-retry")))
    (should (eq (plist-get run :state) 'active))
    (should (equal (plist-get run :progress) "1/1"))
    (should-not (plist-get run :failed-step))))

(ert-deftest gascity-test-runs-active-run-failed-step-card ()
  "The Runs card of an active run with a failed step carries the failure
summary, not just the ladder glyph (ga-g092a)."
  (let* ((beads (gascity-runs-test--failing-drain-beads "fail"))
         (ctx (gascity-runs-test--ctx beads))
         (text (gascity-runs-test--text (gascity-runs-lines ctx))))
    (should (string-match-p "^Active  1 · 1 sub-run$" text))
    (should (string-match-p "1/3 steps" text))
    (should (string-match-p
             "◆✕· +[0-9]+/[0-9]+ deliverables +implement +✕ build-basic.implement +environment…"
             text))
    (let* ((run (gascity-runs-test--by-id (plist-get ctx :runs) "bs-8jif"))
           (card (car (gascity-runs--card run ctx)))
           (pos (string-match "✕ build-basic.implement" card)))
      (should pos)
      (should (string-search "environment_missing_origin"
                             (get-text-property pos 'help-echo card))))))

(ert-deftest gascity-test-runs-failed-card-fits-failure-reason ()
  "A failed card's work line fits the view width and keeps the full
reason in help-echo (REQ-003, REQ-011, plan §2.3)."
  (let* ((beads (gascity-runs-test--long-failure-beads))
         (ctx (gascity-runs-test--ctx beads :filters '(:window "36500d")))
         (run (gascity-runs-test--by-id (gascity-runs-test--summaries beads)
                                        "be-bn2"))
         (card (car (gascity-runs--card run ctx)))
         (lines (split-string card "\n"))
         (line3 (nth 2 lines))
         (pos (string-match "the control dispatcher refused" line3)))
    (should (= (length lines) 3))
    (should (<= (string-width line3) gascity-dashboard--width))
    (should (string-suffix-p "…" (substring-no-properties line3)))
    (should pos)
    (should (equal (get-text-property pos 'help-echo line3)
                   gascity-runs-test--long-reason))))

(ert-deftest gascity-test-runs-failed-card-metadata-close-reason ()
  "A failed bead whose reason is only in `metadata.close_reason' (the
real `gc events' payload shape) still fills the failed card's reason
tail and `help-echo', exactly like the top-level `gc bd list' shape
\(REQ-003; review R2/E9)."
  (dolist (top-level '(nil t))
    (let* ((beads (gascity-runs-test--metadata-close-reason-beads top-level))
           (bead (seq-find (lambda (b) (equal (alist-get 'id b) "be-1bn")) beads))
           (info (gascity-runs--failure-info (list bead)))
           (graph (gascity-runs--failure (list bead)))
           (ctx (gascity-runs-test--ctx beads :filters '(:window "36500d")))
           (run (gascity-runs-test--by-id (gascity-runs-test--summaries beads)
                                          "be-bn2"))
           (card (car (gascity-runs--card run ctx)))
           (line3 (nth 2 (split-string card "\n")))
           (pos (string-match "the control dispatcher refused" line3)))
      (should (equal (car info) "control_dispatch_error"))
      (should (equal (cdr info) gascity-runs-test--long-reason))
      (should (equal graph gascity-runs-test--long-reason))
      (should (<= (string-width line3) gascity-dashboard--width))
      (should pos)
      (should (equal (get-text-property pos 'help-echo line3)
                     gascity-runs-test--long-reason)))))

(ert-deftest gascity-test-runs-active-run-worker ()
  "An active run's label is its active step; its worker is the live session."
  (let* ((runs (gascity-runs-test--summaries (gascity-runs-test--active-beads)))
         (run (gascity-runs-test--by-id runs "be-52m5")))
    (should (eq (plist-get run :state) 'active))
    (should (equal (plist-get run :label) "requirements"))
    (should (equal (plist-get run :progress) "1/10"))
    (should (equal (alist-get 'id (plist-get run :worker-bead)) "be-bcb5"))
    (let ((worker (gascity-runs--worker (plist-get run :worker-bead)
                                        (append (alist-get 'sessions
                                                           gascity-runs-test--sessions)
                                                nil)
                                        "emacs-city")))
      (should (equal (substring-no-properties (car worker))
                     "● requirements-planner-1  be-bcb5"))
      (should (gascity-agent-p (cdr worker))))))

(defun gascity-runs-test--nested-live-beads ()
  "Return a parent run whose only live worker sits in a nested drain sub-run.
Shaped after burningswell's bs-rve5l5 / bs-0gtp7l: the parent's drain
step is open, its member run is in progress, and the in-progress worker
bead lives in the member's graph -- the parent's own graph has none
\(ec-elkm5.5)."
  (list
   `((id . "bs-rve5l5") (status . "in_progress") (issue_type . "task")
     (created_at . ,(gascity-runs-test--ts 2700))
     (metadata . ((gc.kind . "workflow") (gc.formula_name . "build-basic")))
     (gascity-rig . "burningswell-cl"))
   `((id . "bs-q2el") (status . "open") (issue_type . "task")
     (metadata . ((gc.root_bead_id . "bs-rve5l5")
                  (gc.step_ref . "build-basic.implement")
                  (gc.kind . "drain")))
     (gascity-rig . "burningswell-cl"))
   `((id . "bs-0gtp7l") (status . "in_progress") (issue_type . "task")
     (created_at . ,(gascity-runs-test--ts 1560))
     (metadata . ((gc.kind . "workflow") (gc.formula_name . "do-work")
                  (gc.drain_control_id . "bs-q2el")))
     (gascity-rig . "burningswell-cl"))
   `((id . "bs-o7oxpu") (status . "in_progress") (issue_type . "task")
     (assignee . "gc__implementation-worker-ec-wisp")
     (updated_at . ,(gascity-runs-test--ts 60))
     (metadata . ((gc.root_bead_id . "bs-0gtp7l")
                  (gc.step_ref . "do-work.implement")))
     (gascity-rig . "burningswell-cl"))))

(defconst gascity-runs-test--implementation-sessions
  `((sessions . [((id . "ec-wisp")
                  (agent_name . "burningswell-cl/gc.implementation-worker-1")
                  (state . "active")
                  (session_name . "gc__implementation-worker-ec-wisp")
                  (work_dir . "/home/roman/burningswell"))]))
  "A `session list' payload with the live implementation worker.")

(ert-deftest gascity-test-runs-parent-liveness-through-subrun ()
  "A parent whose own graph has no live worker reports the live worker of
its nested drain sub-run -- naming the sub-run -- instead of reading
`no live worker' beside the live nested card (ec-elkm5.5)."
  (let* ((beads (gascity-runs-test--nested-live-beads))
         (runs (gascity-runs-test--summaries beads))
         (parent (gascity-runs-test--by-id runs "bs-rve5l5"))
         (ctx (gascity-runs-test--ctx
               beads :sessions gascity-runs-test--implementation-sessions))
         (text (gascity-runs-test--text (gascity-runs-lines ctx))))
    (should (eq (plist-get parent :state) 'active))
    ;; The parent itself owns no in-progress bead...
    (should-not (plist-get parent :worker-bead))
    ;; ...but it names the member run whose worker is live.
    (should (equal (plist-get (plist-get parent :live-subrun) :id) "bs-0gtp7l"))
    (should (equal (alist-get 'id (plist-get (plist-get parent :live-subrun)
                                             :worker-bead))
                   "bs-o7oxpu"))
    (should (string-match-p "● implementation-worker-1  bs-0gtp7l" text))
    (should (string-match-p "● implementation-worker-1  bs-o7oxpu" text))
    (should-not (string-match-p "no live worker" text))))

(ert-deftest gascity-test-runs-parent-liveness-deep-nest ()
  "Liveness is found through two levels of drain sub-runs."
  (let* ((rig "burningswell-cl")
         (beads
          (list
           `((id . "bs-rve5l5") (status . "in_progress") (issue_type . "task")
             (metadata . ((gc.kind . "workflow") (gc.formula_name . "build-basic")))
             (gascity-rig . ,rig))
           `((id . "bs-q2el") (status . "open") (issue_type . "task")
             (metadata . ((gc.root_bead_id . "bs-rve5l5")
                          (gc.step_ref . "build-basic.implement")
                          (gc.kind . "drain")))
             (gascity-rig . ,rig))
           ;; First hop: in progress, but no worker bead of its own.
           `((id . "bs-0gtp7l") (status . "in_progress") (issue_type . "task")
             (metadata . ((gc.kind . "workflow") (gc.formula_name . "do-work")
                          (gc.drain_control_id . "bs-q2el")))
             (gascity-rig . ,rig))
           `((id . "bs-deepstep") (status . "open") (issue_type . "task")
             (metadata . ((gc.root_bead_id . "bs-0gtp7l")
                          (gc.step_ref . "do-work.implement")
                          (gc.kind . "drain")))
             (gascity-rig . ,rig))
           ;; Second hop: carries the live worker.
           `((id . "bs-deeper") (status . "in_progress") (issue_type . "task")
             (metadata . ((gc.kind . "workflow") (gc.formula_name . "do-work")
                          (gc.drain_control_id . "bs-deepstep")))
             (gascity-rig . ,rig))
           `((id . "bs-deeper-worker") (status . "in_progress")
             (issue_type . "task")
             (assignee . "gc__implementation-worker-ec-wisp")
             (metadata . ((gc.root_bead_id . "bs-deeper")
                          (gc.step_ref . "do-work.implement")))
             (gascity-rig . ,rig))))
         (runs (gascity-runs-test--summaries beads))
         (parent (gascity-runs-test--by-id runs "bs-rve5l5")))
    (should (eq (plist-get parent :state) 'active))
    (should-not (plist-get parent :worker-bead))
    ;; The deepest run with the live worker is reported, not the first hop.
    (should (equal (plist-get (plist-get parent :live-subrun) :id) "bs-deeper"))
    (should (equal (alist-get 'id (plist-get (plist-get parent :live-subrun)
                                             :worker-bead))
                   "bs-deeper-worker"))))

(defun gascity-runs-test--workflow-step (root id ref status &optional kind deps outcome rig)
  "Return a step bead of run ROOT.
ID names the step, REF its `gc.step_ref'; KIND is the `gc.kind' (a
\"drain\", say), DEPS the ids it blocks on, OUTCOME its `gc.outcome' and
RIG its store (default \"beads.el\")."
  `((id . ,id) (status . ,status) (issue_type . "task")
    (metadata . ((gc.root_bead_id . ,root) (gc.step_ref . ,ref)
                 ,@(and kind `((gc.kind . ,kind)))
                 ,@(and outcome `((gc.outcome . ,outcome)))))
    (dependencies . ,(vconcat (mapcar (lambda (d) `((type . "blocks")
                                                   (depends_on_id . ,d)))
                                      deps)))
    (gascity-rig . ,(or rig "beads.el"))))

(defconst gascity-runs-test--deliverable-pairs
  '(("be-rtqte" . "be-b9jhp") ("be-95bl3" . "be-ybleu")
    ("be-k8nn0" . "be-rtqoj") ("be-vrjbu" . "be-wm8j0")
    ("be-o597j" . "be-w7pjp") ("be-gn247" . "be-s3joe")
    ("be-7japy" . "be-sqrl5") ("be-s61jf" . "be-dhu31"))
  "The eight (business . member) pairs of the rich run, in index order.")

(defun gascity-runs-test--deliverable-beads (&optional missing-business)
  "Return a build-basic run whose implement drain joins eight members.
The members are read in a deliberately shuffled order and carry the
string `gc.drain_index'/`gc.drain_count' values gc emits on the wire.
With MISSING-BUSINESS the eighth member names a bead absent from the
payload."
  (let* ((root "be-0kjzs")
         (drain "be-9sbk2")
         (pairs gascity-runs-test--deliverable-pairs)
         (members nil)
         (business nil))
    (dolist (i '(3 7 0 5 2 6 1 4))
      (let* ((pair (nth i pairs))
             (business-id (if (and missing-business (= i 7))
                              "be-not-loaded"
                            (car pair)))
             (member-id (cdr pair))
             (last (= i 7)))
        (setq business
              (append business
                      (when (or (not missing-business) (not last))
                        (list `((id . ,business-id)
                                (title . ,(format "Deliverable %d" (1+ i)))
                                (status . ,(if last "open" "closed"))
                                (issue_type . "task")
                                (gascity-rig . "beads.el"))))))
        (setq members
              (append members
                      (list `((id . ,member-id)
                              (status . ,(if last "in_progress" "closed"))
                              (issue_type . "task")
                              (metadata . ((gc.kind . "workflow")
                                           (gc.formula_name . "do-work")
                                           (gc.drain_control_id . ,drain)
                                           (gc.drain_member_id . ,business-id)
                                           (gc.drain_index . ,(number-to-string i))
                                           (gc.drain_count . "8")
                                           ,@(unless last
                                               `((gc.outcome . "pass")))))
                              (gascity-rig . "beads.el")))))))
    (append
     (list `((id . ,root) (status . "in_progress") (issue_type . "task")
             (metadata . ((gc.kind . "workflow")
                          (gc.formula_name . "build-basic")))
             (gascity-rig . "beads.el"))
           (gascity-runs-test--workflow-step root "be-nasax"
                                             "build-basic.prepare" "closed"
                                             nil nil "pass")
           (gascity-runs-test--workflow-step root drain
                                             "build-basic.implement" "open"
                                             "drain" '("be-nasax"))
           (gascity-runs-test--workflow-step root "be-o4q0j"
                                             "build-basic.summarize" "open"
                                             nil '("be-9sbk2")))
     members business)))

(ert-deftest gascity-test-runs-index-deliverables-ordered ()
  "The index joins each drain member to its business bead in
`gc.drain_index' order, though gc emits the index as a string and the
read order is shuffled (REQ-003, AC-1)."
  (let* ((beads (gascity-runs-test--deliverable-beads))
         (index (gascity-runs-test--index beads))
         (root (seq-find (lambda (b) (equal (alist-get 'id b) "be-0kjzs"))
                         (plist-get index :roots)))
         (members (gethash "be-9sbk2" (plist-get index :deliverables))))
    (should (= (length members) 8))
    (should (equal (mapcar (lambda (m) (cons (plist-get m :business-id)
                                             (plist-get m :member-id)))
                           members)
                   gascity-runs-test--deliverable-pairs))
    (should (equal (mapcar (lambda (m) (plist-get m :index)) members)
                   '(0 1 2 3 4 5 6 7)))
    (should (equal (mapcar (lambda (m) (plist-get m :count)) members)
                   '(8 8 8 8 8 8 8 8)))
    (should (equal (mapcar (lambda (m) (gascity-runs-state (plist-get m :member)))
                           members)
                   '(done done done done done done done active)))
    ;; The pair is by `gc.drain_member_id' only, never by position.
    (should (equal (alist-get 'id (plist-get (car members) :member)) "be-b9jhp"))
    (should (equal (alist-get 'title (gascity-runs-bead index "be-rtqte"))
                   "Deliverable 1"))
    (should-not (gascity-runs-bead index "be-invented"))
    ;; :drains keeps naming the member roots, the ladder's input.
    (should (= (length (gethash "be-9sbk2" (plist-get index :drains))) 8))
    (should (equal (mapcar (lambda (d) (plist-get (plist-get d :step) :name))
                           (gascity-runs-deliverables index root))
                   '("implement")))
    (should (equal (mapcar (lambda (s) (plist-get s :name))
                           (gascity-runs-ladder index root))
                   '("prepare" "implement" "summarize")))
    ;; The labels stay separate: 1/3 steps, 7/8 deliverables, 3 graph
    ;; beads, no failed unit (REQ-010).
    (should (equal (gascity-runs-unit-counts index root)
                   '(:steps (1 . 3) :deliverables (7 . 8) :beads 3
                            :in-flight 1 :failed 0)))))

(ert-deftest gascity-test-runs-index-deliverables-missing-business ()
  "A member naming a business bead absent from the payload keeps its id
and a nil bead; the spine still emits one row (REQ-003)."
  (let* ((beads (gascity-runs-test--deliverable-beads 'missing))
         (index (gascity-runs-test--index beads))
         (root (seq-find (lambda (b) (equal (alist-get 'id b) "be-0kjzs"))
                         (plist-get index :roots)))
         (members (gethash "be-9sbk2" (plist-get index :deliverables)))
         (missing (car (last members)))
         (units (gascity-runs-work-units index root))
         (row (seq-find (lambda (r) (equal (plist-get r :business-id)
                                           "be-not-loaded"))
                        units)))
    (should (= (length members) 8))
    (should (equal (plist-get missing :business-id) "be-not-loaded"))
    (should-not (plist-get missing :business))
    (should-not (gascity-runs-bead index "be-not-loaded"))
    (should (= (seq-count (lambda (r) (eq (plist-get r :unit-kind) :deliverable))
                          units)
               8))
    (should row)
    (should-not (plist-get row :business))
    (should (equal (plist-get row :member-id) "be-dhu31"))
    (should (equal (plist-get row :order) 9))))

(ert-deftest gascity-test-runs-inline-drain-one-unit ()
  "An inline drain (a drain node with no member roots) is exactly one
work row, with no deliverables invented (REQ-004, AC-4)."
  (let* ((beads (list `((id . "bl-demo") (status . "in_progress")
                        (issue_type . "task")
                        (metadata . ((gc.kind . "workflow")
                                     (gc.formula_name . "build-basic")))
                        (gascity-rig . "burningswell-cl"))
                      (gascity-runs-test--workflow-step
                       "bl-demo" "bl-impl" "build-basic.implement" "open"
                       "drain" nil nil "burningswell-cl")
                      (gascity-runs-test--workflow-step
                       "bl-demo" "bl-summ" "build-basic.summarize" "open"
                       nil nil nil "burningswell-cl")))
         (index (gascity-runs-test--index beads))
         (root (car (plist-get index :roots)))
         (units (gascity-runs-work-units index root)))
    (should-not (gascity-runs-deliverables index root))
    (should (equal (mapcar (lambda (r) (plist-get r :unit-kind)) units)
                   '(:work :work)))
    (should (equal (mapcar (lambda (r) (plist-get (plist-get r :step) :name)) units)
                   '("implement" "summarize")))
    (should (equal (mapcar (lambda (r) (plist-get r :order)) units) '(0 1)))
    (should (= (seq-count (lambda (r) (eq (plist-get r :unit-kind) :deliverable))
                          units)
               0))))

(ert-deftest gascity-test-runs-no-drain-no-deliverables ()
  "A flat run and a standalone review yield zero deliverables and their
top-level steps as work rows in ladder order (REQ-004, AC-3)."
  (dolist (case '(;; A flat do-work run: no drain node at all.
                  ("bl-flat" "do-work"
                   ("bl-prep" "do-work.prepare-worktree")
                   ("bl-impl" "do-work.implement")
                   ("bl-close" "do-work.close-source-anchor"))
                  ;; A standalone review run: no drain either.
                  ("bl-review" "review"
                   ("bl-rprep" "review.prepare")
                   ("bl-code" "review.code")
                   ("bl-final" "review.finalize"))))
    (let* ((root-id (nth 0 case))
           (formula (nth 1 case))
           (steps (nthcdr 2 case))
           (beads (append
                   (list `((id . ,root-id) (status . "in_progress")
                           (issue_type . "task")
                           (metadata . ((gc.kind . "workflow")
                                        (gc.formula_name . ,formula)))
                           (gascity-rig . "beads.el")))
                   (mapcar (lambda (step)
                             (gascity-runs-test--workflow-step
                              root-id (nth 0 step) (nth 1 step) "open"))
                           steps)))
           (index (gascity-runs-test--index beads))
           (root (seq-find (lambda (b) (equal (alist-get 'id b) root-id))
                           (plist-get index :roots)))
           (units (gascity-runs-work-units index root)))
      (should-not (gascity-runs-deliverables index root))
      (should (equal (mapcar (lambda (r) (plist-get r :unit-kind)) units)
                     '(:work :work :work)))
      (should (equal (mapcar (lambda (r) (plist-get (plist-get r :step) :name))
                             units)
                     (mapcar (lambda (r) (plist-get r :name))
                             (gascity-runs-ladder index root)))))))

(ert-deftest gascity-test-runs-order-step-ref-tiebreak ()
  "Same-depth steps order by `gc.step_ref', not by bead id; a dependency
cycle neither loops nor drops a node (REQ-002)."
  (let* ((root "bl-order")
         (beads (list `((id . ,root) (status . "in_progress")
                        (issue_type . "task")
                        (metadata . ((gc.kind . "workflow")
                                     (gc.formula_name . "build-basic")))
                        (gascity-rig . "beads.el"))
                      ;; Step ref order and id order disagree on purpose:
                      ;; "alpha" has the larger bead id.
                      (gascity-runs-test--workflow-step
                       root "bl-zzzz" "build-basic.alpha" "open")
                      (gascity-runs-test--workflow-step
                       root "bl-aaaa" "build-basic.zulu" "open")
                      ;; A cycle: the two depend on each other.
                      (gascity-runs-test--workflow-step
                       root "bl-cyc-a" "build-basic.beta" "open"
                       nil '("bl-cyc-b"))
                      (gascity-runs-test--workflow-step
                       root "bl-cyc-b" "build-basic.gamma" "open"
                       nil '("bl-cyc-a"))))
         (index (gascity-runs-test--index beads))
         (root-bead (seq-find (lambda (b) (equal (alist-get 'id b) root))
                              (plist-get index :roots)))
         (ladder (gascity-runs-ladder index root-bead))
         (names (mapcar (lambda (s) (plist-get s :name)) ladder))
         (units (gascity-runs-work-units index root-bead)))
    (should (= (length ladder) 4))
    (should (equal (seq-take names 2) '("alpha" "zulu")))
    (should (equal (plist-get (car ladder) :id) "bl-zzzz"))
    (should (equal (sort (copy-sequence names) #'string<)
                   '("alpha" "beta" "gamma" "zulu")))
    (should (equal (mapcar (lambda (r) (plist-get (plist-get r :step) :name)) units)
                   names))))

(ert-deftest gascity-test-runs-ladder-failed-only-in-failed-run ()
  "A failed bead beneath a closed step marks it failed only when the run
itself failed: a retried loop in a passing run keeps its step done."
  (let* ((beads (mapcar (lambda (b)
                          (if (equal (alist-get 'id b) "be-bn2")
                              (cons '(metadata . ((gc.kind . "workflow")
                                                  (gc.formula_name . "build-basic")
                                                  (gc.outcome . "pass")))
                                    b)
                            b))
                        (gascity-runs-test--fixture-beads)))
         (run (gascity-runs-test--by-id (gascity-runs-test--summaries beads) "be-bn2")))
    (should (eq (plist-get run :state) 'done))
    (should (equal (plist-get run :progress) "10/10"))))

(ert-deftest gascity-test-runs-window-seconds ()
  "Durations parse to seconds; anything else is no bound."
  (should (= (gascity-runs-window-seconds "24h") 86400))
  (should (= (gascity-runs-window-seconds "7d") 604800))
  (should (= (gascity-runs-window-seconds "90m") 5400))
  (should (= (gascity-runs-window-seconds "2w") 1209600))
  (should-not (gascity-runs-window-seconds "all"))
  (should-not (gascity-runs-window-seconds nil)))

(ert-deftest gascity-test-runs-failed-detection-window ()
  "Failed lists failed runs closed within the window; all closed runs are
history.  be-bn2 closed 2026-09-25T12:23:58Z."
  (let* ((runs (gascity-runs-test--summaries (gascity-runs-test--fixture-beads)))
         (at (lambda (iso) (gascity-ui-parse-time iso)))
         (ids (lambda (list) (mapcar (lambda (r) (plist-get r :id)) list))))
    (let ((parts (gascity-runs-partition runs nil (funcall at "2026-09-25T20:00:00Z"))))
      (should (equal (funcall ids (plist-get parts :failed)) '("be-bn2")))
      (should (null (plist-get parts :active)))
      ;; Newest first: be-52m5 (14:02) before be-bn2 (12:23) before be-qrpg.
      (should (equal (funcall ids (plist-get parts :closed))
                     '("be-52m5" "be-bn2" "be-qrpg")))
      (should (equal (plist-get parts :counts)
                     '((active . 0) (waiting . 0) (done . 2) (failed . 1)))))
    ;; Two days later: out of the default 24h failed window.
    (let ((parts (gascity-runs-partition runs nil (funcall at "2026-09-27T20:00:00Z"))))
      (should (null (plist-get parts :failed)))
      (should (= (length (plist-get parts :closed)) 3)))
    ;; A wider -W window brings it back and bounds the history too.
    (let ((parts (gascity-runs-partition runs '(:window "7d")
                                         (funcall at "2026-09-27T20:00:00Z"))))
      (should (equal (funcall ids (plist-get parts :failed)) '("be-bn2"))))
    (let ((parts (gascity-runs-partition runs '(:window "8h")
                                         (funcall at "2026-09-25T20:00:00Z"))))
      (should (equal (funcall ids (plist-get parts :closed)) '("be-52m5" "be-bn2"))))))

(ert-deftest gascity-test-runs-order-stable-on-equal-times ()
  "Runs with the same time sort by id, whatever the payload order."
  (let ((a (list :id "bl-70ac" :time "2026-09-23T21:21:16Z"))
        (b (list :id "bl-0q8w" :time "2026-09-23T21:21:16Z"))
        (c (list :id "bl-oyl4" :time "2026-09-24T07:47:00Z")))
    (should (equal (mapcar (lambda (r) (plist-get r :id))
                           (gascity-runs--newest-first (list a b c)))
                   '("bl-oyl4" "bl-0q8w" "bl-70ac")))
    (should (equal (gascity-runs--newest-first (list b c a))
                   (gascity-runs--newest-first (list a b c))))))

(ert-deftest gascity-test-runs-filter-rig-and-formula ()
  "`-r' and `-F' narrow every section and the counts; `city' is the HQ store."
  (let* ((runs (gascity-runs-test--summaries (gascity-runs-test--fixture-beads)))
         (now (gascity-ui-parse-time "2026-09-25T20:00:00Z")))
    (should (equal (mapcar (lambda (r) (plist-get r :id))
                           (plist-get (gascity-runs-partition
                                       runs '(:formula "do-work") now)
                                      :closed))
                   '("be-qrpg")))
    (should (null (plist-get (gascity-runs-partition runs '(:rig "city") now) :closed)))
    (should (= 3 (length (plist-get (gascity-runs-partition runs '(:rig "beads.el") now)
                                    :closed))))))

;;; Rendering

(ert-deftest gascity-test-runs-render-cards ()
  "Active and Failed render three-line cards: source, identity, work
\(plan §2.3, REQ-007/REQ-010)."
  (let* ((beads (gascity-runs-test--active-beads))
         (ctx (gascity-runs-test--ctx beads :sessions gascity-runs-test--sessions
                                      :filters '(:window "36500d")))
         (text (gascity-runs-test--text (gascity-runs-lines ctx))))
    (should (string-match-p
             "^Runs  emacs-city   1 active · 0 waiting · 1 done · 1 failed (all time) +H  /$"
             text))
    (should (string-match-p "^Active  1$" text))
    ;; Line 1 is the source; line 2 the run's identity and labeled counts.
    (should (string-match-p "^  ⬣ source loading…$" text))
    (should (string-match-p
             "^     be-52m5  build-basic · beads.el · running 2h +1/10 steps · [0-9]+ beads$"
             text))
    ;; Line 3 is the work: ladder, deliverables (none), label and worker.
    (should (string-match-p
             "^     ◆⬣········  requirements +● requirements-planner-1  be-bcb5$"
             text))
    (should (string-match-p "^Failed  1 · last 36500d$" text))
    (should (string-match-p "^  ✕ source loading…$" text))
    (should (string-match-p
             "^     be-bn2  build-basic · beads.el · .+ +9/10 steps · [0-9]+ beads$"
             text))
    (should (string-match-p
             "◆◆◆◆◆◆◆✕◆◆ +[0-9]+/[0-9]+ deliverables +review +control_dispatch_error$"
             text))
    ;; No history until `H'.
    (should-not (string-match-p "^Closed" text))))

(ert-deftest gascity-test-runs-card-is-one-thing ()
  "A card's three lines are one thing carrying the run and its live worker."
  (let* ((ctx (gascity-runs-test--ctx (gascity-runs-test--active-beads)
                                      :sessions gascity-runs-test--sessions))
         (card (car (gascity-runs--card
                     (gascity-runs-test--by-id (plist-get ctx :runs) "be-52m5")
                     ctx))))
    (should (string-search "\n" card))
    (let ((thing (get-text-property 0 'beads-thing card)))
      (should (eq (plist-get thing :kind) 'row))
      (should (eq (get-text-property (1- (length card)) 'beads-thing card) thing))
      (should (eq (get-text-property (string-search "\n" card) 'beads-thing card) thing)))
    (should (equal (get-text-property 0 'gascity-bead card) "be-52m5"))
    (should (equal (get-text-property 0 'gascity-run-rig card) "beads.el"))
    (should (gascity-agent-p (get-text-property 0 'gascity-agent card)))))

;;; Card source identity (WP-2, REQ-007/REQ-010/REQ-011/REQ-012)

(defun gascity-runs-test--source-cache (&rest pairs)
  "Return a card source cache from PAIRS, (CONVOY-ID . STATE)."
  (let ((cache (make-hash-table :test 'equal)))
    (dolist (pair pairs)
      (puthash (car pair) (cdr pair) cache))
    cache))

(defun gascity-runs-test--source-beads ()
  "Return the active fixture with each run root naming an input convoy."
  (let ((beads (gascity-runs-test--active-beads)))
    (dolist (pair '(("be-52m5" . "cv-live") ("be-bn2" . "cv-fail")
                    ("be-qrpg" . "cv-done")))
      (setq beads (gascity-runs-test--with-root-meta
                   beads (car pair) 'gc.var.convoy_id (cdr pair))))
    beads))

(defun gascity-runs-test--two-source-runs ()
  "Return two active `build-basic' runs, each with its own input convoy."
  (cl-loop for (root convoy) in '(("sr-a" "cv-a") ("sr-b" "cv-b"))
           append
           (list `((id . ,root) (status . "in_progress") (issue_type . "task")
                   (created_at . ,(gascity-runs-test--ts 600))
                   (metadata . ((gc.kind . "workflow")
                                (gc.formula_name . "build-basic")
                                (gc.var.convoy_id . ,convoy)))
                   (gascity-rig . "gascity.el"))
                 `((id . ,(concat root "-step")) (status . "in_progress")
                   (issue_type . "task")
                   (metadata . ((gc.root_bead_id . ,root)
                                (gc.step_ref . "build-basic.implement")))
                   (gascity-rig . "gascity.el")))))

(ert-deftest gascity-test-runs-step-ref-is-total ()
  "The one step order helper strips the formula prefix and never errors.
A ref without the prefix, a step id without a ref, and a bare bead all
keep a name (the ladder used to substring a prefixed ref only)."
  (should (equal (gascity-runs--step-ref
                  '((id . "x") (metadata . ((gc.step_ref . "f.a.b"))))
                  "f")
                 "a.b"))
  (should (equal (gascity-runs--step-ref
                  '((id . "x") (metadata . ((gc.step_ref . "foreign.a"))))
                  "f")
                 "foreign.a"))
  (should (equal (gascity-runs--step-ref
                  '((id . "x") (metadata . ((gc.step_id . "foreign.b"))))
                  "f")
                 "foreign.b"))
  (should (equal (gascity-runs--step-ref '((id . "x")) "f") "x")))

(ert-deftest gascity-test-runs-card-source-ready ()
  "Two active `build-basic' cards are distinguishable by their source
title and id, and each names the formula exactly once (REQ-007, AC-6)."
  (let* ((cache (gascity-runs-test--source-cache
                 '("cv-a" :state ready :id "bz-a" :title "Alpha feature"
                   :status "open" :count 1)
                 '("cv-b" :state ready :id "bz-b" :title "Beta feature"
                   :status "open" :count 1)))
         (ctx (gascity-runs-test--ctx (gascity-runs-test--two-source-runs)
                                      :sources cache))
         (text (gascity-runs-test--text (gascity-runs-lines ctx)))
         (run (gascity-runs-test--by-id (plist-get ctx :runs) "sr-a"))
         (lines (split-string (car (gascity-runs--card run ctx)) "\n")))
    (should (string-match-p "^  ⬣ Alpha feature +bz-a  open$" text))
    (should (string-match-p "^  ⬣ Beta feature +bz-b  open$" text))
    (should (string-match-p "^     sr-a  build-basic · gascity.el · " text))
    (should (= 3 (length lines)))
    (should (= 1 (seq-count (lambda (l) (string-match-p "build-basic" l))
                            lines)))))

(ert-deftest gascity-test-runs-card-source-multi ()
  "A multi-member input convoy names the convoy and its member count,
never a member pretending to be the source (REQ-001, AC-6)."
  (let* ((cache (gascity-runs-test--source-cache
                 '("cv-a" :state ready :id "cv-a" :title "Big convoy"
                   :status "open" :count 3)))
         (ctx (gascity-runs-test--ctx (gascity-runs-test--two-source-runs)
                                      :sources cache))
         (text (gascity-runs-test--text (gascity-runs-lines ctx))))
    (should (string-match-p "^  ⬣ Big convoy +cv-a  open  3 beads$" text))))

(ert-deftest gascity-test-runs-card-source-loading ()
  "A cold source renders `source loading…' while the rest of the card
renders: reading is never on the render path (REQ-007, REQ-012, AC-7)."
  (let* ((ctx (gascity-runs-test--ctx (gascity-runs-test--two-source-runs)))
         (run (gascity-runs-test--by-id (plist-get ctx :runs) "sr-a"))
         (card (car (gascity-runs--card run ctx)))
         (lines (split-string card "\n")))
    (should (equal (substring-no-properties (nth 0 lines)) "  ⬣ source loading…"))
    (should (string-match-p "^     sr-a  build-basic · gascity.el" (nth 1 lines)))
    (should (string-match-p "implement" (nth 2 lines)))))

(ert-deftest gascity-test-runs-card-source-loading-is-async ()
  "The card source read starts from the effect through the store, and a
pending read leaves the card rendered (REQ-007, AC-7)."
  (let ((orig (symbol-function 'gascity-store-fetch))
        fetched)
    (cl-letf (((symbol-function 'gascity-store-fetch)
               (lambda (args &rest rest)
                 (if (equal (car args) "convoy")
                     (progn (push (append args nil) fetched) nil)
                   (apply orig args rest)))))
      (gascity-runs-test--with-view (gascity-runs-test--source-beads)
          (progn (with-current-buffer buf (gascity-runs-mode))
                 (vui-component 'gascity-runs-app :initial-filters nil))
        (should (string-match-p "source loading…" (buffer-string)))
        (should (string-match-p "^     be-52m5  build-basic" (buffer-string)))
        (should (member '("convoy" "status" "cv-live") fetched))
        (should-not (member '("convoy" "status" "cv-done") fetched))))))

(ert-deftest gascity-test-runs-card-source-unavailable ()
  "A failed source read renders `source unavailable', never a guess
\(REQ-012)."
  (let* ((cache (gascity-runs-test--source-cache '("cv-a" . :unavailable)))
         (ctx (gascity-runs-test--ctx (gascity-runs-test--two-source-runs)
                                      :sources cache))
         (run (gascity-runs-test--by-id (plist-get ctx :runs) "sr-a"))
         (line1 (car (split-string (car (gascity-runs--card run ctx)) "\n"))))
    (should (equal (substring-no-properties line1) "  ⬣ source unavailable"))))

(ert-deftest gascity-test-runs-card-no-source ()
  "A run without `gc.var.convoy_id' says `(no source)' and keeps its
formula and root identity (REQ-001, AC-6)."
  (let* ((ctx (gascity-runs-test--ctx (gascity-runs-test--no-drain-beads)))
         (run (gascity-runs-test--by-id (plist-get ctx :runs) "ga-flat"))
         (lines (split-string (car (gascity-runs--card run ctx)) "\n")))
    (should (equal (substring-no-properties (nth 0 lines)) "  ◆ (no source)"))
    (should (string-match-p "^     ga-flat  do-work · gascity.el" (nth 1 lines)))))

(ert-deftest gascity-test-runs-card-deliverable-progress ()
  "A drain run labels its steps, beads and deliverables separately; a run
without a drain omits the deliverable phrase (REQ-010, AC-10)."
  (let* ((beads (gascity-runs-test--deliverable-beads))
         (ctx (gascity-runs-test--ctx beads))
         (run (gascity-runs-test--by-id (plist-get ctx :runs) "be-0kjzs"))
         (lines (split-string (car (gascity-runs--card run ctx)) "\n")))
    (should (string-match-p "1/3 steps · 3 beads" (nth 1 lines)))
    (should (string-match-p "7/8 deliverables" (nth 2 lines)))
    (should (string-match-p "◆⬣" (nth 2 lines)))
    (should (string-match-p "implement" (nth 2 lines)))
    ;; A flat run has no deliverables phrase, and keeps a state word.
    (let* ((flat (gascity-runs-test--no-drain-beads))
           (flat-ctx (gascity-runs-test--ctx flat))
           (flat-run (gascity-runs-test--by-id (plist-get flat-ctx :runs) "ga-flat"))
           (flat-lines (split-string (car (gascity-runs--card flat-run flat-ctx))
                                     "\n")))
      (should-not (string-match-p "deliverables" (nth 2 flat-lines)))
      (should (string-match-p "1/3 steps" (nth 1 flat-lines)))
      (should (string-match-p "implement" (nth 2 flat-lines))))))

(ert-deftest gascity-test-runs-card-source-effect-visible-only ()
  "The source effect reads only the state-bearing sections: closed
history never triggers a card source read (REQ-012, plan §2.2)."
  (let ((orig (symbol-function 'gascity-store-fetch))
        fetched)
    (cl-letf (((symbol-function 'gascity-store-fetch)
               (lambda (args &rest rest)
                 (if (equal (car args) "convoy")
                     (progn (push (append args nil) fetched) nil)
                   (apply orig args rest)))))
      (gascity-runs-test--with-view (gascity-runs-test--source-beads)
          (progn (with-current-buffer buf (gascity-runs-mode))
                 (vui-component 'gascity-runs-app :initial-filters nil))
        (should (member '("convoy" "status" "cv-live") fetched))
        (should (member '("convoy" "status" "cv-fail") fetched))
        (should-not (member '("convoy" "status" "cv-done") fetched))
        (gascity-runs-history)
        (should-not (member '("convoy" "status" "cv-done") fetched))))))

(defun gascity-runs-test--many-closed (n)
  "Return N closed do-work run roots (no graphs), one minute apart."
  (cl-loop for i below n
           collect `((id . ,(format "ga-h%02d" i)) (status . "closed")
                     (closed_at . ,(gascity-runs-test--ts (* 60 (1+ i))))
                     (metadata . ((gc.kind . "workflow") (gc.formula_name . "do-work")
                                  (gc.outcome . "pass")))
                     (gascity-rig . "gascity.el"))))

(defun gascity-runs-test--plain-run (id state time)
  "Return a minimal run summary ID in STATE dated TIME."
  (list :id id :state state :formula "build-basic" :rig "beads.el"
        :time time :ladder nil :label "" :progress "" :worker-bead nil
        :parent nil :outcome nil :failure nil))

(ert-deftest gascity-test-runs-partition-splits-active-waiting ()
  "`:in-progress' and `:waiting' are separate; `:active' keeps both (ga-jqt9q.2)."
  (let* ((runs (list (gascity-runs-test--plain-run "be-d" 'done "2026-09-23T10:00:00Z")
                     (gascity-runs-test--plain-run "be-a" 'active "2026-09-25T10:00:00Z")
                     (gascity-runs-test--plain-run "be-w" 'waiting "2026-09-24T10:00:00Z")))
         (parts (gascity-runs-partition runs nil
                                        (gascity-ui-parse-time "2026-09-25T20:00:00Z")))
         (ids (lambda (key) (mapcar (lambda (r) (plist-get r :id))
                                    (plist-get parts key)))))
    (should (equal (funcall ids :in-progress) '("be-a")))
    (should (equal (funcall ids :waiting) '("be-w")))
    (should (equal (funcall ids :active) '("be-a" "be-w")))
    (should (equal (plist-get parts :counts)
                   '((active . 1) (waiting . 1) (done . 1) (failed . 0))))))

(ert-deftest gascity-test-runs-waiting-section-is-separate ()
  "Waiting runs get their own section so the header matches the summary (ga-jqt9q.2)."
  (let* ((runs (list (gascity-runs-test--plain-run "be-live" 'active
                                                   (gascity-runs-test--ts 120))
                     (gascity-runs-test--plain-run "be-wait" 'waiting
                                                   (gascity-runs-test--ts 90000))))
         (ctx (list :city "emacs-city" :now (float-time) :filters nil
                    :loads (list :beads (gascity-runs-test--load (list :beads nil)))
                    :runs runs :sessions nil :socket nil :view nil))
         (text (gascity-runs-test--text (gascity-runs-lines ctx))))
    (should (string-match-p
             "^Runs  emacs-city   1 active · 1 waiting · 0 done · 0 failed" text))
    (should (string-match-p "^Active  1$" text))
    (should (string-match-p "^Waiting  1$" text))
    (should (string-match-p "^  ⬣ (no source)$" text))
    (should (string-match-p "^  · (no source)$" text))
    (should (string-match-p "^     be-live  build-basic" text))
    (should (string-match-p "^     be-wait  build-basic" text))
    (should (< (string-match-p "^Active" text) (string-match-p "be-live" text)))
    (should (< (string-match-p "be-live" text) (string-match-p "^Waiting" text)))
    (should (< (string-match-p "^Waiting" text) (string-match-p "be-wait" text)))))

(ert-deftest gascity-test-runs-waiting-section-hidden-when-empty ()
  "An empty Waiting section is not rendered in the default view (ga-jqt9q.2)."
  (let* ((runs (list (gascity-runs-test--plain-run "be-live" 'active
                                                   (gascity-runs-test--ts 120))))
         (ctx (list :city "emacs-city" :now (float-time) :filters nil
                    :loads (list :beads (gascity-runs-test--load (list :beads nil)))
                    :runs runs :sessions nil :socket nil :view nil))
         (text (gascity-runs-test--text (gascity-runs-lines ctx))))
    (should (string-match-p "^Active  1$" text))
    (should-not (string-match-p "^Waiting" text))
    ;; The state filter still shows an empty Waiting section.
    (let ((ctx (plist-put (copy-sequence ctx) :filters '(:state "waiting"))))
      (should (string-match-p "^Waiting  none$"
                              (gascity-runs-test--text (gascity-runs-lines ctx)))))))

(ert-deftest gascity-test-runs-history-paging ()
  "`H' shows closed runs newest first, 20 per page; `+' adds a page."
  (let* ((beads (gascity-runs-test--many-closed 45))
         (render (lambda (view)
                   (gascity-runs-test--text
                    (gascity-runs-lines (gascity-runs-test--ctx beads :view view)))))
         (rows (lambda (text) (cl-count-if (lambda (l) (string-match-p "^  ◆ ga-h" l))
                                           (split-string text "\n")))))
    (should-not (string-match-p "^Closed" (funcall render nil)))
    (let ((text (funcall render '(:history t :pages 1))))
      (should (string-match-p "^Closed  45 · all time$" text))
      (should (= (funcall rows text) 20))
      (should (string-match-p "^  ◆ ga-h00 " text))
      (should (string-match-p "^  … 25 more +\\+ more$" text)))
    (let ((text (funcall render '(:history t :pages 2))))
      (should (= (funcall rows text) 40))
      (should (string-match-p "^  … 5 more" text)))
    (let ((text (funcall render '(:history t :pages 3))))
      (should (= (funcall rows text) 45))
      (should-not (string-match-p "more$" text)))
    ;; `-s done' shows the history without `H' and hides the others.
    (let ((text (gascity-runs-test--text
                 (gascity-runs-lines (gascity-runs-test--ctx
                                      beads :filters '(:state "done"))))))
      (should (string-match-p "^Closed  45 · all time$" text))
      (should-not (string-match-p "^Active\\|^Failed" text))
      (should (string-match-p "filter  state done" text)))))

(ert-deftest gascity-test-runs-history-is-closed-not-done ()
  "Old failures count under `Closed', never a `Done' section (ga-x9gys.2).
The header counts every run all-time, while the Failed section is
windowed by `gascity-runs-failed-window'.  The history is the archive of
all closed runs, failed ones included, so it is titled `Closed': a run
is never simultaneously `failed' in the header and under `Done'."
  (let* ((beads (gascity-runs-test--fixture-beads))
         ;; Two days on: be-bn2's failure is outside the 24h Failed window.
         (now (gascity-ui-parse-time "2026-09-27T20:00:00Z"))
         (text (gascity-runs-test--text
                (gascity-runs-lines
                 (gascity-runs-test--ctx beads :now now :view '(:history t))))))
    (should (string-match-p
             "^Runs  emacs-city   0 active · 0 waiting · 2 done · 1 failed" text))
    (should (string-match-p "^Failed  none · last 24h$" text))
    ;; The all-time failed run is not lost: it is in the Closed history,
    ;; whose count reconciles with the header (2 done + 1 failed).
    (should (string-match-p "^Closed  3 · all time$" text))
    (should (string-match-p "^  ✕ be-bn2\\b" text))
    (should-not (string-match-p "^Done" text))))

(ert-deftest gascity-test-runs-count-labels ()
  "Header counts say all-time, Failed stays `last <window>', and Closed
names its basis (REQ-006).  A failed run older than the window still
counts in the header but is not in the Failed section."
  (let* ((beads (gascity-runs-test--fixture-beads))
         ;; Two days on: be-bn2's failure is outside the 24h Failed window.
         (now (gascity-ui-parse-time "2026-09-27T20:00:00Z"))
         (text (gascity-runs-test--text
                (gascity-runs-lines
                 (gascity-runs-test--ctx beads :now now :view '(:history t))))))
    (should (string-match-p
             "^Runs  emacs-city   0 active · 0 waiting · 2 done · 1 failed (all time) +H  /$"
             text))
    (should (string-match-p "^Failed  none · last 24h$" text))
    (should (string-match-p "^Closed  3 · all time$" text))
    ;; The all-time label never pushes the title past the view width: the
    ;; hint falls back to `H  /'.
    (should (<= (string-width (car (gascity-runs-lines
                                    (gascity-runs-test--ctx
                                     beads :now now :view '(:history t)))))
                78))
    ;; A window filter labels both windowed sections.
    (let ((filtered (gascity-runs-test--text
                     (gascity-runs-lines
                      (gascity-runs-test--ctx beads :now now
                                              :filters '(:window "7d")
                                              :view '(:history t))))))
      (should (string-match-p "^Failed  1 · last 7d$" filtered))
      (should (string-match-p "^Closed  3 · last 7d$" filtered))))
  ;; Inside the window the two bases still read as documented.
  (let* ((beads (gascity-runs-test--fixture-beads))
         (now (gascity-ui-parse-time "2026-09-25T20:00:00Z"))
         (text (gascity-runs-test--text
                (gascity-runs-lines
                 (gascity-runs-test--ctx beads :now now :view '(:history t))))))
    (should (string-match-p "^Failed  1 · last 24h$" text))
    (should (string-match-p "^Closed  3 · all time$" text))))

(ert-deftest gascity-test-runs-history-columns ()
  "History rows gain a dim stage/step/failure/worker facts line within
the 78-column budget; cards keep their v2 shape (REQ-006)."
  (let* ((beads (gascity-runs-test--fixture-beads))
         (now (gascity-ui-parse-time "2026-09-27T20:00:00Z"))
         (ctx (gascity-runs-test--ctx beads :now now :view '(:history t)))
         (index (plist-get ctx :index))
         (failed (gascity-runs-test--by-id (plist-get ctx :runs) "be-bn2"))
         (done (gascity-runs-test--by-id (plist-get ctx :runs) "be-52m5"))
         (facts (gascity-runs--row-facts failed index))
         (done-facts (gascity-runs--row-facts done index)))
    ;; The pure facts: stage label, formula.step, failure class/reason.
    (should (equal (plist-get facts :stage) "Review"))
    (should (equal (plist-get facts :step) "build-basic.review"))
    (should (equal (plist-get facts :failure)
                   "hard: control_dispatch_error"))
    (should (equal (plist-get facts :worker) "-"))
    ;; A done run falls back to its last ladder step and has no failure.
    (should (equal (plist-get done-facts :stage) "Finalization"))
    (should (equal (plist-get done-facts :step) "build-basic.publish"))
    (should (equal (plist-get done-facts :failure) "-"))
    ;; Every history row is one v2 line plus a facts line; the facts line
    ;; is exactly the 2+12+3+21+3+22+3+12 = 78 budget.
    (let* ((lines (gascity-runs-lines ctx))
           (pos (cl-loop for line in lines
                         for i from 0
                         when (string-match-p "^  ✕ be-bn2\\b" line)
                         return i))
           (row (nth pos lines))
           (facts-line (nth (1+ pos) lines)))
      (should (integerp pos))
      (should (string-match-p "^  stage " facts-line))
      (should (= 78 (string-width facts-line)))
      (should (<= (string-width row) 78))
      ;; The facts line is part of the row's object and drawer thing.
      (should (eq (plist-get (get-text-property 0 'beads-thing facts-line) :kind)
                  'row))
      (should (eq (get-text-property 0 'beads-thing facts-line)
                  (get-text-property 0 'beads-thing row)))
      (should (equal (get-text-property 0 'gascity-bead facts-line) "be-bn2"))
      (should (equal (get-text-property 0 'gascity-run-rig facts-line)
                     "beads.el"))
      ;; Every history row and facts line stays within the view width.
      (dolist (line (gascity-runs-lines ctx))
        (when (string-match-p "^  [◆✕·] " line)
          (should (<= (string-width line) 78))))
      (should (= 78 (string-width facts-line))))))

(ert-deftest gascity-test-runs-facts-line-budgets ()
  "Each facts column budgets its value apart from its dim label (REQ-002).
The labels shorten to stage/step/fail/work and the widths are data in
`gascity-runs--facts-columns', giving the values 6/16/17/7 columns
instead of the old 4/15/16/6 while the line stays 78 columns."
  (let* ((facts (list :stage "Review"
                      :step "build-basic.review"
                      :failure "control_dispatch_error: final attempt 3: no poller"
                      :worker "control"))
         (line (gascity-runs--facts-line facts))
         (budgets (mapcar (lambda (col)
                            (- (nth 2 col) (1+ (length (nth 1 col)))))
                          gascity-runs--facts-columns)))
    ;; The column table is data: (KEY LABEL WIDTH), WIDTH including the
    ;; label and its one trailing space.
    (should (equal '((stage "stage" 12) (step "step" 21)
                     (failure "fail" 22) (worker "work" 12))
                   gascity-runs--facts-columns))
    ;; Every value budget grew over the old 4/15/16/6.
    (should (equal '(6 16 17 7) budgets))
    (should (cl-every #'> budgets '(4 15 16 6)))
    ;; The line is exactly 2 + 12 + 3 + 21 + 3 + 22 + 3 + 12 = 78.
    (should (equal 78 (string-width line)))
    (should (string-match-p "^  stage " line))
    ;; `Review' fits whole; the step, failure and worker cells fit their
    ;; own budgets; the separators are unchanged.
    (should (string-match-p "stage Review " line))
    (should (string-match-p "step build-basic\\.rev…" line))
    (should (string-match-p "fail control_dispatch…" line))
    (should (string-match-p " · work control" line))
    ;; A cut value keeps its full text in help-echo.
    (let ((pos (string-match "control_dispatch…" line)))
      (should pos)
      (should (equal (plist-get facts :failure)
                     (get-text-property pos 'help-echo line))))
    (let ((pos (string-match "build-basic\\.rev…" line)))
      (should pos)
      (should (equal (plist-get facts :step)
                     (get-text-property pos 'help-echo line))))
    ;; The worker delta face still applies on a changed row.
    (let* ((changed (gascity-runs--facts-line facts t))
           (pos (string-match "work control" changed))
           (face (and pos (get-text-property (+ pos 5) 'face changed))))
      (should pos)
      (should (memq 'gascity-changed (if (listp face) face (list face)))))))

(ert-deftest gascity-test-runs-render-loading-and-error ()
  "Before the read lands every section shows `…'; a failed read with no
data shows the error line; the view never blanks."
  (let* ((pending (gascity-runs-context (list :beads '(:state pending)
                                              :sessions '(:state pending))
                                        nil nil (float-time) "emacs-city"))
         (text (gascity-runs-test--text (gascity-runs-lines pending))))
    (should (string-match-p "^Active  …$" text))
    (should (string-match-p "^Failed  …$" text)))
  (let* ((err (gascity-runs-context (list :beads '(:state error :error "boom"))
                                    nil nil (float-time) "emacs-city"))
         (text (gascity-runs-test--text (gascity-runs-lines err))))
    (should (string-match-p "■ gc bd list: boom   g retry" text))))

;;; Keys, filter menu, jump

(ert-deftest gascity-test-runs-keys ()
  "The Runs and run detail maps carry the §5/§7.6/§7.7 keys."
  (dolist (pair '(("g" . gascity-runs-refresh) ("RET" . gascity-runs-activate)
                  ("F" . gascity-runs-follow)
                  ("b" . gascity-runs-root-bead) ("H" . gascity-runs-history)
                  ("+" . gascity-runs-more) ("/" . gascity-runs-filter)
                  ("i" . gascity-runs-agent-detail) ("v" . gascity-runs-agent-peek)
                  ("t" . gascity-runs-agent-tmux) ("TAB" . gascity-thing-forward)
                  ("SPC" . gascity-thing-toggle) ("q" . quit-window)
                  ("j" . gascity-jump-prefix) ("?" . gascity-dispatch)))
    (should (eq (keymap-lookup gascity-runs-mode-map (car pair)) (cdr pair))))
  (dolist (pair '(("g" . gascity-run-refresh) ("RET" . gascity-run-activate)
                  ("o" . gascity-run-open-artifact)
                  ("b" . gascity-run-root-bead) ("C" . gascity-run-toggle-control)
                  ("I" . gascity-run-inspect) ("w" . gascity-run-copy-id)
                  ("!" . gascity-run-diagnose)
                  ("i" . gascity-runs-agent-detail) ("t" . gascity-runs-agent-tmux)
                  ("SPC" . gascity-thing-toggle) ("N" . gascity-section-next)))
    (should (eq (keymap-lookup gascity-run-mode-map (car pair)) (cdr pair))))
  (should (commandp 'gascity-runs))
  (should (commandp 'gascity-run-show)))

(ert-deftest gascity-test-runs-filter-letters ()
  "The Runs `/' menu uses the §5.5 letters, `x' resets."
  (dolist (key '("-r" "-F" "-s" "-W" "x"))
    (should (transient-get-suffix 'gascity-runs-filter key))))

(ert-deftest gascity-test-runs-jump-r-opens-runs ()
  "`j r' calls the Runs command."
  (let (called)
    (cl-letf (((symbol-function 'gascity-runs)
               (lambda () (interactive) (setq called t))))
      (gascity-jump-runs)
      (should called))))

;;; Mounted views (movement, toggles, RET)

(defvar gascity-runs-test--events []
  "Events the serve stub answers for `gc events --since'.")

(defvar gascity-runs-test--served nil
  "Plist overriding the serve stub's answers: :beads, :sessions and
:convoys (an alist convoy id → `convoy status' payload).
A delivery test sets it between refreshes to change one fact.")

(defvar gascity-runs-test--reads nil
  "Reads the serve stub has answered, newest first, for read assertions.")

(defun gascity-runs-test--serve (beads)
  "Return a canned `gascity-reader-read-async' serving BEADS for beads.el."
  (lambda (args callback &optional _errback &rest _)
    (let ((beads (or (plist-get gascity-runs-test--served :beads) beads))
          (sessions (or (plist-get gascity-runs-test--served :sessions)
                        gascity-runs-test--sessions))
          (convoys (plist-get gascity-runs-test--served :convoys)))
      (push (copy-sequence args) gascity-runs-test--reads)
      (funcall
       callback
       (pcase args
         (`("rig" "list") (gascity-runs-test--json "emacs-city.rig-list.json"))
         (`("session" "list") sessions)
         (`("convoy" "status" ,id)
          (or (cdr (assoc id convoys))
              `((convoy . ((id . ,id) (status . "closed") (title . "input")))
                (progress . ((closed . 7) (total . 7))))))
         ;; The inspector's recent events: none by default, so a rendered
         ;; drawer is deterministic.  A line-mode read's payload is
         ;; (GOOD . BAD), exactly as `gascity-reader-read-async' delivers it.
         (`("events" . ,_) (cons gascity-runs-test--events 0))
         (`("bd" "list" . ,rest)
          (if (member "beads.el" rest)
              (let ((business (delq nil
                                    (mapcar (lambda (b)
                                              (gascity-runs--meta
                                               b 'gc.drain_member_id))
                                            beads))))
                (vconcat (seq-filter
                          (lambda (b)
                            (if (member "gc.kind=workflow" rest)
                                (gascity-dashboard--run-root-p b)
                              ;; A drain member's business bead is a
                              ;; plain bead; a payload may carry it and
                              ;; the index's :beads must then find it.
                              (or (gascity-dashboard--root-of b)
                                  (member (alist-get 'id b) business))))
                          beads)))
            []))
         (_ (error "Unexpected read %S" args))))
      nil)))

(defmacro gascity-runs-test--with-view (beads mount &rest body)
  "Mount MOUNT (a vui component form) over BEADS; run BODY in its buffer."
  (declare (indent 2))
  `(let ((vui-render-delay nil)
         (gascity-runs-filters nil)
         (gascity-runs-failed-window "36500d")
         (buf (get-buffer-create "*gascity-runs-test*")))
     (setq gascity-runs--index-cache (cons nil nil))
     (cl-letf (((symbol-function 'gascity-reader-read-async)
                (gascity-runs-test--serve ,beads))
               ((symbol-function 'gascity-rigs-cached) (lambda (&rest _) nil))
               ((symbol-function 'gascity-rigs-remember) (lambda (r &rest _) r)))
       (unwind-protect
           (save-window-excursion
             (vui-mount ,mount (buffer-name buf))
             (with-current-buffer buf ,@body))
         (kill-buffer buf)))))

(ert-deftest gascity-test-runs-movement-and-toggles ()
  "TAB visits section headers and whole cards in order; SPC opens a card's
ladder drawer, folds a section; RET opens the run detail with its rig."
  (gascity-runs-test--with-view (gascity-runs-test--active-beads)
      (progn (with-current-buffer buf (gascity-runs-mode))
             (vui-component 'gascity-runs-app :initial-filters nil))
    (let* ((starts (beads-thing-starts))
           (kinds (mapcar (lambda (p) (plist-get (get-text-property p 'beads-thing) :kind))
                          starts)))
      (should (equal kinds '(section row section row)))
      ;; The title line is decoration.
      (should-not (get-text-property (point-min) 'beads-thing))
      (goto-char (point-min))
      (gascity-thing-forward 1)
      (should (looking-at "Active"))
      (gascity-thing-forward 1)
      (should (looking-at "  ⬣ "))
      ;; The card's other two lines belong to the same thing: TAB skips them.
      (gascity-thing-forward 1)
      (should (looking-at "Failed"))
      (gascity-thing-backward 1)
      (should (looking-at "  ⬣ ")))
    ;; SPC: the ladder drawer, one line per step.
    (gascity-thing-toggle)
    (should (string-match-p "│ ◆ prepare +be-5aht" (buffer-string)))
    (should (string-match-p "│ ⬣ requirements" (buffer-string)))
    (gascity-runs-refresh)
    (should (string-match-p "│ ◆ prepare" (buffer-string)))
    (goto-char (point-min))
    (re-search-forward "^     be-52m5  build-basic")
    (gascity-thing-toggle)
    (should-not (string-match-p "│ ◆ prepare" (buffer-string)))
    ;; RET on the card's work line opens the detail, scoped to the rig.
    (forward-line 1)
    (let (opened)
      (cl-letf (((symbol-function 'gascity-run-show)
                 (lambda (run &optional _convoy rig) (setq opened (list run rig)))))
        (gascity-runs-activate))
      (should (equal opened '("be-52m5" "beads.el"))))
    ;; `F' follows the same run the momentary launch offer pointed at
    ;; (ga-40tbg.4), and refuses when point holds no run.
    (let (opened)
      (cl-letf (((symbol-function 'gascity-run-show)
                 (lambda (run &optional _convoy rig) (setq opened (list run rig)))))
        (gascity-runs-follow))
      (should (equal opened '("be-52m5" "beads.el"))))
    (goto-char (point-min))
    (should-error (gascity-runs-follow) :type 'user-error)
    ;; `H' adds the history; SPC on a header folds it.
    (gascity-runs-history)
    (should (string-match-p "^Closed  2 · all time$" (buffer-string)))
    (goto-char (point-min))
    (re-search-forward "^Failed")
    (beginning-of-line)
    (gascity-thing-toggle)
    (should (string-match-p "^▸ Failed" (buffer-string)))
    (should-not (string-match-p "^     be-bn2  build-basic" (buffer-string)))))

(ert-deftest gascity-test-runs-filter-rerenders-and-remembers ()
  "A `/' change applies at once and is remembered for the city."
  (gascity-runs-test--with-view (gascity-runs-test--active-beads)
      (progn (with-current-buffer buf (gascity-runs-mode))
             (vui-component 'gascity-runs-app :initial-filters nil))
    (gascity-filter-set :state "failed")
    (should-not (string-match-p "^Active" (buffer-string)))
    (should (string-match-p "^Failed" (buffer-string)))
    (should (equal (plist-get (cdar gascity-runs-filters) :state) "failed"))
    (should (member "build-basic" gascity-runs--formulas))
    (funcall gascity-filter-reset-function)
    (should (string-match-p "^Active" (buffer-string)))))

(ert-deftest gascity-test-runs-root-bead-and-worker-keys ()
  "`b' shows the run's root bead in its rig store; `i' on a card reaches
the live worker, and says so when there is none."
  (gascity-runs-test--with-view (gascity-runs-test--active-beads)
      (progn (with-current-buffer buf (gascity-runs-mode))
             (vui-component 'gascity-runs-app :initial-filters nil))
    (goto-char (point-min))
    (re-search-forward "^     be-52m5  build-basic")
    (let (shown detail)
      (cl-letf (((symbol-function 'gascity-beads--show-in-store)
                 (lambda (id store) (setq shown (list id store))))
                ((symbol-function 'gascity-beads--rig-store-cached)
                 (lambda (rig) (concat "/stores/" rig "/")))
                ((symbol-function 'gascity-polecat-detail-at-point)
                 (lambda () (interactive)
                   (setq detail (gascity-agent-name (gascity-agent-at-point))))))
        (gascity-runs-root-bead)
        (should (equal shown '("be-52m5" "/stores/beads.el/")))
        (gascity-runs-agent-detail)
        (should (equal detail "beads.el/gc.requirements-planner-1"))
        (re-search-forward "^     be-bn2  build-basic")
        (should-error (gascity-runs-agent-detail) :type 'user-error)))))

;;; Run detail

(defun gascity-runs-test--tree-names (nodes)
  "Return NODES as a nested list of names."
  (mapcar (lambda (n)
            (if (plist-get n :children)
                (cons (plist-get n :name)
                      (gascity-runs-test--tree-names (plist-get n :children)))
              (plist-get n :name)))
          nodes))

(ert-deftest gascity-test-run-tree-from-real-graph ()
  "The step tree nests iterations and loops under their step, drain members
under the drain step, and hides control nodes until asked."
  (let* ((beads (gascity-runs-test--fixture-beads))
         (index (gascity-runs-test--index beads))
         (root (seq-find (lambda (r) (equal (alist-get 'id r) "be-bn2"))
                         (plist-get index :roots)))
         (graph (gascity-runs-graph index "be-bn2"))
         (tree (gascity-run-tree root graph))
         (names (gascity-runs-test--tree-names tree)))
    (should (equal (mapcar (lambda (n) (if (consp n) (car n) n)) names)
                   '("prepare" "requirements" "plan" "plan-review" "decompose"
                     "implement" "summarize-implementation" "review" "finalize"
                     "publish")))
    (should (equal (assoc "requirements" names) '("requirements" "iteration 1")))
    (should (equal (assoc "review" names)
                   '("review" "setup-build-basic-review"
                     ("build-basic-review-loop"
                      ("iteration 1" "acceptance-review" "test-evidence-review"
                       "simplicity-review" "synthesize-review"
                       "apply-review-findings"))
                     "iteration 1")))
    ;; Eight drain members (work items, no step ref) under implement.
    (should (= 8 (length (cdr (assoc "implement" names)))))
    ;; Control nodes: spec / scope-check / workflow-finalize.
    (let ((all (flatten-tree (gascity-runs-test--tree-names
                              (gascity-run-tree root graph t)))))
      (should (member "workflow-finalize" all))
      (should (member "spec" all))
      (should (member "test-evidence-review-scope-check" all)))
    (should-not (member "spec" (flatten-tree names)))))

(ert-deftest gascity-test-run-plans-from-root-metadata ()
  "The plans line lists every gc.build.*_path once, in metadata order."
  (let* ((root (seq-find (lambda (b) (equal (alist-get 'id b) "be-52m5"))
                         (gascity-runs-test--fixture-beads)))
         (plans (gascity-run-plans root)))
    (should (equal (mapcar (lambda (p) (file-name-nondirectory (cdr p))) plans)
                   '("decomposition.md" "factory-run.md" "implementation-summary.md"
                     "implementation-plan.md" "requirements.md" "review-report.md")))
    (should (equal (cdar plans)
                   "/home/roman/workspace/beads.el/plans/project-switch-scope/decomposition.md"))))

(ert-deftest gascity-test-run-plans-relative-to-work-dir ()
  "A relative plan path is joined to the run's gc.work_dir."
  (let ((root '((id . "hw-hry")
                (metadata . ((gc.build.review_report_path
                              . "plans/x/review-report.md")
                             (gc.work_dir . "/home/roman/hello-world"))))))
    (should (equal (gascity-run-plans root)
                   '(("gc.build.review_report_path"
                      . "/home/roman/hello-world/plans/x/review-report.md"))))))

(defmacro gascity-runs-test--with-detail (beads run &rest body)
  "Mount the run detail of RUN over BEADS; run BODY in its buffer."
  (declare (indent 2))
  `(gascity-runs-test--with-view ,beads
       (progn (with-current-buffer buf
                (gascity-run-mode)
                (setq gascity-run--current-run ,run
                      gascity-run--current-rig "beads.el"))
              (vui-component 'gascity-run-app :run-id ,run :city "emacs-city"))
     ,@body))

(defun gascity-runs-test--expand-machinery ()
  "Expand the folded Machinery section in the current run detail buffer."
  (goto-char (point-min))
  (when (re-search-forward "^▸ Machinery" nil t)
    (goto-char (match-beginning 0))
    (gascity-thing-toggle)))

(ert-deftest gascity-test-run-detail-renders-active-run ()
  "The detail leads with the source headline, identity and Work spine,
keeps the step tree under a folded Machinery section, and preserves the
step folds, drawer and C control toggle."
  (gascity-test-with-fixture-home
    (gascity-runs-test--with-detail (gascity-runs-test--active-beads) "be-52m5"
      (let ((text (buffer-string)))
        (should (string-match-p "\\`  input — tracks 0 beads$" text))
        (should (string-match-p "^  be-93dg  closed  0 beads +run be-52m5 build-basic · beads.el · running 2h$"
                                text))
        (should (string-match-p "^Work  1/10 steps · 1 in flight · 0 failed · 37 beads$"
                                text))
        (should (string-match-p "^  ◆ prepare +be-5aht +pass +run-operator" text))
        (should (string-match-p
                 "^  ⬣ requirements +be-fy7m +iter 1 +● requirements-… +running 3m$"
                 text))
        (should (string-match-p "^  ▸ review +be-mqhp +· loop" text))
        (should (string-match-p "^  Run      be-52m5 · 37 beads · formula build-basic$"
                                text))
        (should (string-match-p "^▸ Machinery" text))
        (should-not (string-match-p "setup-build-basic-review" text)))
      ;; SPC on a Machinery fold row expands it in place; state survives
      ;; a refresh.
      (gascity-runs-test--expand-machinery)
      (goto-char (point-min))
      (re-search-forward "^Machinery")
      (re-search-forward "^  ▸ review")
      (gascity-thing-toggle)
      (should (string-match-p "^  ▾ review" (buffer-string)))
      (should (string-match-p "^    · setup-build-basic-review" (buffer-string)))
      (gascity-run-refresh)
      (should (string-match-p "^  ▾ review" (buffer-string)))
      ;; SPC on a step row opens its drawer.
      (goto-char (point-min))
      (re-search-forward "^  ⬣ requirements")
      (gascity-thing-toggle)
      (should (string-match-p
               "│ step     build-basic.requirements  be-fy7m  in_progress"
               (buffer-string)))
      (should (string-match-p "│ attempt  1 · iteration bead be-bcb5"
                              (buffer-string)))
      (should (string-match-p
               "│ worker   gc__requirements-planner-ec-fl8o  ● requirements-planner-1"
               (buffer-string)))
      (should (string-match-p "│ artifacts run   decomposition.md (missing)"
                              (buffer-string)))
      (should (string-match-p "│ failure  (none)" (buffer-string)))
      ;; C shows the control nodes inside the already-expanded Machinery.
      (gascity-run-toggle-control)
      (should (string-match-p "control nodes shown (C)" (buffer-string)))
      (should (string-match-p "workflow-finalize" (buffer-string))))))

(ert-deftest gascity-test-run-detail-keys-act ()
  "RET on a step opens its bead in the run's store, on a plan visits it on
the city's host; `b' opens the root; `i' reaches the live assignee."
  (gascity-runs-test--with-detail (gascity-runs-test--active-beads) "be-52m5"
    (let (shown visited detail)
      (cl-letf (((symbol-function 'gascity-beads--show-in-store)
                 (lambda (id store) (setq shown (list id store))))
                ((symbol-function 'gascity-beads--rig-store-cached)
                 (lambda (rig) (concat "/stores/" rig "/")))
                ((symbol-function 'find-file)
                 (lambda (f &rest _) (setq visited f)))
                ((symbol-function 'file-exists-p) (lambda (&rest _) t))
                ((symbol-function 'gascity-polecat-detail-at-point)
                 (lambda () (interactive)
                   (setq detail (gascity-agent-name (gascity-agent-at-point))))))
        (goto-char (point-min))
        (re-search-forward "^  ◆ prepare")
        (gascity-run-activate)
        (should (equal shown '("be-5aht" "/stores/beads.el/")))
        (gascity-run-root-bead)
        (should (equal shown '("be-52m5" "/stores/beads.el/")))
        (goto-char (point-min))
        (re-search-forward "requirements.md")
        (backward-char 2)
        (gascity-run-activate)
        (should (string-suffix-p "project-switch-scope/requirements.md" visited))
        ;; On a remote city the plan opens on its host (R6).
        (let ((default-directory "/ssh:host:/home/roman/emacs-city/"))
          (gascity-run-activate)
          (should (equal visited (concat "/ssh:host:/home/roman/workspace/beads.el/"
                                         "plans/project-switch-scope/requirements.md"))))
        (goto-char (point-min))
        (re-search-forward "^  ⬣ requirements")
        (gascity-runs-agent-detail)
        (should (equal detail "beads.el/gc.requirements-planner-1"))
        (goto-char (point-min))
        (re-search-forward "^  ◆ prepare")
        (should-error (gascity-runs-agent-detail) :type 'user-error)))))

(ert-deftest gascity-test-run-detail-acts-without-a-rig-use-the-run-s-store ()
  "RET/`b' resolve the store from the payload when no rig was passed.
This is how `M-x gascity-run-show' opens a run: the buffer knows only
its city, so the step bead's `gascity-rig' stamp must supply the store
or the delegation opens the bead in the city store and fails."
  (gascity-runs-test--with-detail (gascity-runs-test--active-beads) "be-52m5"
    (let (shown)
      (cl-letf (((symbol-function 'gascity-beads--show-in-store)
                 (lambda (id store) (setq shown (list id store))))
                ((symbol-function 'gascity-beads--rig-store-cached)
                 (lambda (rig) (concat "/stores/" rig "/"))))
        (setq gascity-run--current-rig nil)
        (goto-char (point-min))
        (re-search-forward "^  ◆ prepare")
        (gascity-run-activate)
        (should (equal shown '("be-5aht" "/stores/beads.el/")))
        (gascity-run-root-bead)
        (should (equal shown '("be-52m5" "/stores/beads.el/")))))))

(ert-deftest gascity-test-run-artifact-open ()
  "`o' and RET visit the header's plan and formula source and a step
  drawer's artifact; each one carries the `gascity-run-file' property
  (REQ-002)."
  (gascity-runs-test--with-detail (gascity-runs-test--active-beads) "be-52m5"
    (let (visited)
      (cl-letf (((symbol-function 'find-file)
                 (lambda (f &rest _) (setq visited f)))
                ((symbol-function 'file-exists-p) (lambda (&rest _) t)))
        ;; The header's plans entry.
        (goto-char (point-min))
        (re-search-forward "^  Plans")
        (re-search-forward "requirements\\.md")
        (backward-char 2)
        (should (get-text-property (point) 'gascity-run-file))
        (gascity-run-open-artifact)
        (should (string-suffix-p "project-switch-scope/requirements.md" visited))
        ;; `o' visits exactly what RET visits.
        (setq visited nil)
        (gascity-run-activate)
        (should (string-suffix-p "project-switch-scope/requirements.md" visited))
        ;; The header's formula source entry.
        (setq visited nil)
        (goto-char (point-min))
        (re-search-forward "^  Formula source")
        (re-search-forward "build-basic\\.formula\\.toml")
        (backward-char 2)
        (should (get-text-property (point) 'gascity-run-file))
        (gascity-run-open-artifact)
        (should (string-suffix-p "build-basic.formula.toml" visited))
        ;; A step drawer's artifact.
        (setq visited nil)
        (goto-char (point-min))
        (re-search-forward "^  ⬣ requirements")
        (gascity-thing-toggle)
        (re-search-forward "│ artifacts run   ")
        (re-search-forward "decomposition\\.md")
        (backward-char 2)
        (should (get-text-property (point) 'gascity-run-file))
        (gascity-run-open-artifact)
        (should (string-suffix-p "project-switch-scope/decomposition.md" visited)))
      ;; A row that is not an artifact says so.
      (goto-char (point-min))
      (re-search-forward "^  ⬣ requirements")
      (should-error (gascity-run-open-artifact) :type 'user-error))))

(ert-deftest gascity-test-run-artifact-missing ()
  "A local missing artifact is a clear `No such file' error and leaves
  the buffer intact; a remote artifact is never stat'ed on the way to
  the file-name handler (REQ-002)."
  (gascity-runs-test--with-detail (gascity-runs-test--active-beads) "be-52m5"
    (let ((before (buffer-string)))
      (goto-char (point-min))
      (re-search-forward "^  Plans")
      (re-search-forward "requirements\\.md")
      (backward-char 2)
      (should (string-match-p
               "No such file"
               (condition-case err
                   (progn (gascity-run-open-artifact) "")
                 (user-error (error-message-string err)))))
      (should (equal (buffer-string) before))
      (should (get-text-property (point) 'gascity-run-file)))
    ;; A remote path keeps the file-name handler's own error: no local stat.
    (let ((default-directory "/ssh:host:/home/roman/emacs-city/") visited)
      (cl-letf (((symbol-function 'find-file)
                 (lambda (f &rest _) (setq visited f)))
                ((symbol-function 'file-exists-p)
                 (lambda (&rest _) (error "stat on a remote artifact"))))
        (gascity-run-visit-file "/home/roman/workspace/beads.el/plans/x.md"))
      (should (equal visited
                     "/ssh:host:/home/roman/workspace/beads.el/plans/x.md")))))

(ert-deftest gascity-test-run-header-provenance ()
  "The detail names the source headline, identity and distinct provenance
labels: Run, Source, Store, Scope, Formula, Key, Formula source, Plans
and Implementation convoy (REQ-001, REQ-006)."
  (gascity-test-with-fixture-home
    (let* ((beads (gascity-runs-test--with-root-meta
                   (gascity-runs-test--active-beads)
                   "be-52m5" 'gc.var.convoy_id "be-hzrwd"))
           (convoy (cons '((id . "be-93dg") (status . "closed") (title . "input"))
                         '((closed . 7) (total . 7))))
           (source (list :state 'single :id "be-tnd3z"
                         :title "Triage the demo fixture" :status "open" :count 1))
           (text (gascity-runs-test--text
                  (gascity-runs-test--header beads "be-52m5"
                                             :convoy convoy :source source))))
      (should (string-match-p "\\`  Triage the demo fixture$" text))
      (should (string-match-p "^  be-tnd3z  open +run be-52m5 build-basic · beads.el · running 2h$"
                              text))
      (should (string-match-p "^  Run      be-52m5 · 37 beads · formula build-basic$" text))
      (should (string-match-p "^  Source   input convoy be-hzrwd · 1 tracked member$" text))
      (should (string-match-p "^  Store    rig:beads.el   rig beads.el   city emacs-city$"
                              text))
      (should (string-match-p "^  Scope    (none)$" text))
      (should (string-match-p "^  Formula  build-basic  contract graph.v2$" text))
      (should (string-match-p
               "^  Key      graphv2-root:be-93dg:build-basic:296b212076d7ae2e:default$"
               text))
      (should (string-match-p "^  Formula source ~/.gc/cache/…/build-basic.formula.toml$"
                              text))
      (should (string-match-p "^  Plans    decomposition.md · factory-run.md" text))
      (should (string-match-p "^  Implementation convoy be-93dg  closed 7/7  input$" text)))))

(ert-deftest gascity-test-run-header-absent ()
  "A root without optional provenance shows `(none)'/'city store' only
  where the row exists for that fact: no Key or Formula source row, no
  empty label, and nothing derived or invented (REQ-006)."
  (gascity-test-with-fixture-home
    (let* ((beads
            (mapcar
             (lambda (b)
               (if (equal (alist-get 'id b) "be-52m5")
                   (let ((meta (seq-remove
                                (lambda (cell)
                                  (memq (car cell)
                                        '(gc.root_store_ref gc.var.rig_name
                                          gc.graphv2_root_key gc.formula_source
                                          gc.scope_ref gc.var.convoy_id
                                          gc.input_convoy_id
                                          gc.build.implementation_convoy_id)))
                                (alist-get 'metadata b))))
                     (cons (cons 'metadata meta)
                           (seq-remove (lambda (cell) (eq (car cell) 'metadata)) b)))
                 b))
             (gascity-runs-test--active-beads)))
           (text (gascity-runs-test--text
                  (gascity-runs-test--header beads "be-52m5"))))
      (should (string-match-p "^  Store    city store   city emacs-city$" text))
      (should (string-match-p "^  Scope    (none)$" text))
      (should (string-match-p "^  Formula  build-basic  contract graph.v2$" text))
      (should-not (string-match-p "^  Key " text))
      (should-not (string-match-p "^  Formula source " text))
      (should-not (string-match-p "graphv2-root" text))
      (should-not (string-match-p "^  Implementation convoy " text))
      (should (string-match-p "^  \(no source\)" text)))))

(ert-deftest gascity-test-run-detail-source-headline-rich ()
  "A single source renders its wrapped title as the headline and its
id/status on the identity line, with the source id in `gascity-bead'."
  (let* ((source (list :state 'single :id "be-tnd3z"
                       :title "Triage the demo fixture" :status "open" :count 1))
         (lines (gascity-runs-test--header (gascity-runs-test--active-beads)
                                           "be-52m5" :source source))
         (text (gascity-runs-test--text lines))
         (identity (seq-find (lambda (l) (string-match-p "be-tnd3z" l)) lines)))
    (should (string-match-p "\\`  Triage the demo fixture$" text))
    (should identity)
    (should (equal (get-text-property (string-match "be-tnd3z" identity)
                                      'gascity-bead identity)
                   "be-tnd3z"))
    (should (string-match-p "run be-52m5 build-basic · beads.el · running 2h"
                            identity))))

(ert-deftest gascity-test-run-detail-source-headline-multi ()
  "A multi-member source is the convoy title plus `— tracks N beads'."
  (let* ((source (list :state 'multi :id "be-hzrwd"
                       :title "input convoy" :status "open" :count 3))
         (text (gascity-runs-test--text
                (gascity-runs-test--header (gascity-runs-test--active-beads)
                                           "be-52m5" :source source))))
    (should (string-match-p "\\`  input convoy — tracks 3 beads$" text))
    (should (string-match-p "^  be-hzrwd  open  3 beads" text))))

(ert-deftest gascity-test-run-detail-source-headline-no-source ()
  "A run with no source falls back to the formula and says `(no source)'."
  (let* ((text (gascity-runs-test--text
                (gascity-runs-test--header (gascity-runs-test--active-beads)
                                           "be-52m5" :source (list :state 'none)))))
    (should (string-match-p "\\`  build-basic$" text))
    (should (string-match-p "^  \(no source\)" text))))

(ert-deftest gascity-test-run-detail-source-headline-unavailable ()
  "An unavailable source says so and never guesses a title."
  (let* ((text (gascity-runs-test--text
                (gascity-runs-test--header (gascity-runs-test--active-beads)
                                           "be-52m5"
                                           :source (list :state 'unavailable)))))
    (should (string-match-p "\\`  build-basic$" text))
    (should (string-match-p "^  source unavailable" text))))

(ert-deftest gascity-test-run-detail-truncation-help-echo ()
  "A long source title is wrapped/cut inside the view width and the full
title rides in `help-echo'."
  (let* ((source (list :state 'single :id "be-tnd3z"
                       :title gascity-runs-test--source-title
                       :status "open" :count 1))
         (lines (gascity-runs-test--header (gascity-runs-test--active-beads)
                                           "be-52m5" :source source))
         (headline (seq-take-while (lambda (l) (not (string-match-p "be-tnd3z" l)))
                                   lines)))
    (should headline)
    (dolist (line headline)
      (should (<= (string-width line) gascity-dashboard--width))
      (should (equal (get-text-property 0 'help-echo line)
                     gascity-runs-test--source-title)))))

(ert-deftest gascity-test-run-source-row-from-convoy ()
  "The detail reads the source convoy named by `gc.var.convoy_id' through
the store and renders its single tracked member as the headline; the
implementation convoy is a separate provenance row."
  (let ((gascity-runs-test--served
         (list :beads (gascity-runs-test--with-root-meta
                       (gascity-runs-test--active-beads)
                       "be-52m5" 'gc.var.convoy_id "be-hzrwd")
               :convoys (list (cons "be-hzrwd"
                                    (gascity-runs-test--source-convoy))))))
    (gascity-runs-test--with-detail (gascity-runs-test--active-beads) "be-52m5"
      (let ((text (buffer-string)))
        (should (string-match-p "\\`  Manual overhaul" text))
        (should (string-match-p "^  be-tnd3z  open" text))
        (should (string-match-p "^  Implementation convoy be-93dg  closed 7/7  input$" text))))))

(ert-deftest gascity-test-run-source-row-ret-opens-source-bead ()
  "RET on the source identity line opens the business bead, not the
workflow root, in the run's store."
  (let ((gascity-runs-test--served
         (list :beads (gascity-runs-test--with-root-meta
                       (gascity-runs-test--active-beads)
                       "be-52m5" 'gc.var.convoy_id "be-hzrwd")
               :convoys (list (cons "be-hzrwd"
                                    (gascity-runs-test--source-convoy))))))
    (gascity-runs-test--with-detail (gascity-runs-test--active-beads) "be-52m5"
      (let (shown)
        (cl-letf (((symbol-function 'gascity-beads--show-in-store)
                   (lambda (id store) (setq shown (list id store))))
                  ((symbol-function 'gascity-beads--rig-store-cached)
                   (lambda (rig) (concat "/stores/" rig "/"))))
          (goto-char (point-min))
          (re-search-forward "be-tnd3z")
          (goto-char (match-beginning 0))
          (gascity-run-activate)
          (should (equal shown '("be-tnd3z" "/stores/beads.el/"))))))))

(ert-deftest gascity-test-run-source-row-omitted-without-convoy ()
  "A standalone run root (no `gc.var.convoy_id') says `(no source)' and
never reads a source convoy; the implementation convoy is still read."
  (let ((gascity-runs-test--served
         (list :beads (gascity-runs-test--with-root-meta
                       (gascity-runs-test--active-beads)
                       "be-52m5" 'gc.var.convoy_id nil)
               :convoys (list (cons "be-93dg"
                                    (gascity-runs-test--source-convoy))))))
    (setq gascity-runs-test--reads nil)
    (gascity-runs-test--with-detail (gascity-runs-test--active-beads) "be-52m5"
      (should (string-match-p "^  \(no source\)" (buffer-string)))
      (should (equal (seq-filter (lambda (args) (equal (car args) "convoy"))
                                 gascity-runs-test--reads)
                     '(("convoy" "status" "be-93dg")))))))

(ert-deftest gascity-test-run-source-row-unresolvable ()
  "A source convoy with no tracked member renders the convoy as a
multi-member source with zero beads, never a fabricated member."
  (let ((gascity-runs-test--served
         (list :beads (gascity-runs-test--with-root-meta
                       (gascity-runs-test--active-beads)
                       "be-52m5" 'gc.var.convoy_id "be-hzrwd")
               :convoys
               (list (cons "be-hzrwd"
                           '((convoy . ((id . "be-hzrwd") (status . "open")
                                        (title . "input convoy for be-tnd3z")))))))))
    (gascity-runs-test--with-detail (gascity-runs-test--active-beads) "be-52m5"
      (should (string-match-p "input convoy for be-tnd3z — tracks 0 beads"
                              (buffer-string)))
      (should (string-match-p "^  Implementation convoy be-93dg" (buffer-string))))))

;;; Work spine (run-view work spine §1.3-§1.7)

(defun gascity-runs-test--prop-anywhere (line prop)
  "Return the first non-nil value of text property PROP in LINE."
  (let ((i 0) found)
    (while (and (not found) (< i (length line)))
      (setq found (get-text-property i prop line)
            i (1+ i)))
    found))

(defun gascity-runs-test--render-lines (regexp)
  "Return the rendered buffer lines matching REGEXP, properties kept."
  (seq-filter (lambda (line) (string-match-p regexp line))
              (split-string (buffer-string) "\n")))

(defun gascity-runs-test--section-body (title next)
  "Return the plain body lines after section TITLE up to NEXT.
NEXT is a regexp matching the line that ends the body."
  (let* ((lines (split-string (buffer-string) "\n"))
         (start (cl-position-if
                 (lambda (line)
                   (string-prefix-p title (substring-no-properties line)))
                 lines))
         (rest (and start (nthcdr (1+ start) lines)))
         (end (and rest
                   (cl-position-if
                    (lambda (line)
                      (string-match-p next (substring-no-properties line)))
                    rest))))
    (mapcar #'substring-no-properties (if end (seq-take rest end) rest))))

(defun gascity-runs-test--deliverable-run-with-graphs (&optional missing-business)
  "Return the deliverable run with a three-step graph under every member.
The eighth member is active: its first two steps are done and its third
is in flight, so the pair reads `2/3 active close-source-anchor'."
  (append
   (gascity-runs-test--deliverable-beads missing-business)
   (mapcan
    (lambda (pair)
      (let* ((member (cdr pair))
             (active (equal member "be-dhu31"))
             (step (lambda (n ref status outcome deps)
                     (gascity-runs-test--workflow-step
                      member (concat member (format "-s%d" n)) ref status
                      nil deps outcome))))
        (list (funcall step 1 "do-work.prepare-worktree" "closed" "pass" nil)
              (funcall step 2 "do-work.implement" "closed" "pass"
                       (list (concat member "-s1")))
              (funcall step 3 "do-work.close-source-anchor"
                       (if active "in_progress" "closed")
                       (unless active "pass")
                       (list (concat member "-s2"))))))
    gascity-runs-test--deliverable-pairs)))

(defun gascity-runs-test--spine-run (id formula steps &optional extra-meta)
  "Return a run ID of FORMULA whose top-level STEPS are (BEAD NAME STATUS DEPS).
DEPS is optional; EXTRA-META is appended to the root's metadata."
  (append
   (list `((id . ,id) (status . "in_progress") (issue_type . "task")
           (metadata . ((gc.kind . "workflow")
                        (gc.formula_name . ,formula)
                        ,@extra-meta))
           (gascity-rig . "beads.el")))
   (mapcar (lambda (step)
             (gascity-runs-test--workflow-step
              id (nth 0 step) (concat formula "." (nth 1 step)) (nth 2 step)
              nil (nth 3 step)))
           steps)))

(ert-deftest gascity-test-run-detail-deliverable-pairs ()
  "Every drain member renders one paired deliverable row in drain order.
The business title half carries the business bead and the member line
the member root; the eighth pair reads `2/3 active close-source-anchor'
while the first seven read `3/3 pass' (REQ-003, AC-1)."
  (gascity-runs-test--with-detail
      (gascity-runs-test--deliverable-run-with-graphs) "be-0kjzs"
    (let* ((pairs gascity-runs-test--deliverable-pairs)
           (titles (gascity-runs-test--render-lines "^    [^ ] [0-9]+  "))
           (members (gascity-runs-test--render-lines "^    └ do-work ")))
      (should (string-match-p
               "^  ⬣ implement +be-9sbk2 +drain 7/8 · 1 in flight"
               (buffer-string)))
      (should (= (length titles) 8))
      (should (= (length members) 8))
      ;; No pair is invented, dropped or reordered: the ids come from
      ;; `gc.drain_member_id', ordered by `gc.drain_index'.
      (should (equal (mapcar (lambda (line)
                               (gascity-runs-test--prop-anywhere line 'gascity-bead))
                             titles)
                     (mapcar #'car pairs)))
      (should (equal (mapcar (lambda (line)
                               (gascity-runs-test--prop-anywhere
                                line 'gascity-run-member))
                             members)
                     (mapcar #'cdr pairs)))
      ;; The halves are distinct objects at point (REQ-008).
      (should (seq-every-p
               (lambda (line)
                 (gascity-runs-test--prop-anywhere line 'gascity-run-business))
               titles))
      (should-not (seq-some
                   (lambda (line)
                     (gascity-runs-test--prop-anywhere line 'gascity-run-business))
                   members))
      (let ((plain (mapcar #'substring-no-properties members)))
        (should (= 7 (seq-count (lambda (line)
                                  (string-match-p "3/3 pass" line))
                                plain)))
        (should (string-match-p "2/3 active +close-source-anch…"
                                (car (last plain))))))))

(ert-deftest gascity-test-run-detail-missing-business-bead ()
  "A business bead missing from the payload renders an id-only row with
`(not loaded)' and no invented title (REQ-003)."
  (gascity-runs-test--with-detail
      (gascity-runs-test--deliverable-run-with-graphs 'missing) "be-0kjzs"
    (let ((titles (gascity-runs-test--render-lines "^    [^ ] 8  ")))
      (should (= 1 (length titles)))
      (should (string-match-p "be-not-loaded  (not loaded)\\s-*$"
                              (substring-no-properties (car titles))))
      (should-not (string-match-p "Deliverable 8" (buffer-string)))
      (should (equal (gascity-runs-test--prop-anywhere (car titles)
                                                       'gascity-bead)
                     "be-not-loaded")))))

(ert-deftest gascity-test-run-detail-flat-and-standalone ()
  "A flat do-work run and a standalone review keep the same order, the
same provenance labels and the same keys; neither invents a member row
\(REQ-004, AC-3)."
  (gascity-test-with-fixture-home
    (let* ((flat (gascity-runs-test--spine-run
                  "ga-flat" "do-work"
                  '(("ga-p" "prepare-worktree" "closed")
                    ("ga-i" "implement" "in_progress" ("ga-p"))
                    ("ga-c" "close-source-anchor" "open" ("ga-i")))
                  '((gc.var.convoy_id . "ga-src"))))
           (review (gascity-runs-test--spine-run
                    "ga-rev" "review"
                    '(("ga-r1" "prepare" "closed")
                      ("ga-r2" "write" "in_progress" ("ga-r1"))))))
      (let ((gascity-runs-test--served
             (list :beads flat
                   :convoys (list (cons "ga-src"
                                        (gascity-runs-test--source-convoy
                                         "drain unit 6"))))))
        (gascity-runs-test--with-detail flat "ga-flat"
          (let ((text (buffer-string)))
            (should (string-match-p "\\`  drain unit 6" text))
            (should (string-match-p "^  be-tnd3z  open +run ga-flat do-work"
                                    text))
            ;; No drain members: the deliverable phrase is omitted, never
            ;; an unlabeled or zero ratio (REQ-010).
            (should (string-match-p
                     "^Work  1/3 steps · 1 in flight · 0 failed · 3 beads"
                     text))
            (should (string-match-p
                     "^  Source   input convoy ga-src · 1 tracked member"
                     text))
            (should (string-match-p "^  Formula  do-work" text))
            (should (string-match-p "^▸ Machinery" text))
            (should-not (string-match-p "└ do-work" text))
            (should-not (string-match-p "^  Implementation convoy" text))
            (should-not (string-match-p "^  convoy " text)))))
      ;; Standalone: no source, no drain and no stage table.
      (gascity-store-clear)
      (gascity-runs-test--with-detail review "ga-rev"
        (let ((text (buffer-string)))
          (should (string-match-p "\\`  review" text))
          (should (string-match-p "^  (no source) +run ga-rev review" text))
          (should (string-match-p "^Work  1/2 steps · 1 in flight" text))
          (should-not (string-match-p "^  Source " text))
          (should-not (string-match-p "└ do-work" text))
          (should-not (string-match-p "^  convoy " text)))))))

(ert-deftest gascity-test-run-detail-inline-drain ()
  "An inline drain is exactly one Work row with no member children
\(REQ-004, AC-4)."
  (let* ((root "ga-inline")
         (beads (list `((id . ,root) (status . "in_progress")
                        (issue_type . "task")
                        (metadata . ((gc.kind . "workflow")
                                     (gc.formula_name . "build-basic")))
                        (gascity-rig . "beads.el"))
                      (gascity-runs-test--workflow-step
                       root "ga-prep" "build-basic.prepare" "closed"
                       nil nil "pass")
                      (gascity-runs-test--workflow-step
                       root "ga-impl" "build-basic.implement" "open"
                       "drain" '("ga-prep"))
                      (gascity-runs-test--workflow-step
                       root "ga-summ" "build-basic.summarize" "open"
                       nil '("ga-impl")))))
    (gascity-runs-test--with-detail beads root
      (let ((text (buffer-string)))
        (should (string-match-p "^  · implement +ga-impl +drain" text))
        (should-not (string-match-p "└ " text))
        (should-not (string-match-p "^    [^ ] [0-9]+  " text)))
      (should (= 3 (length (gascity-runs-test--render-lines "^  [◆⬣·✕] ")))))))

(ert-deftest gascity-test-run-detail-machinery-fold ()
  "Machinery starts folded and SPC expands it to the unchanged flat step
tree; `C' and `T' keep working inside it and restore it byte-for-byte
\(REQ-005, AC-9)."
  (gascity-runs-test--with-detail (gascity-runs-test--active-beads) "be-52m5"
    (should (string-match-p "^▸ Machinery" (buffer-string)))
    (should-not (string-match-p "setup-build-basic-review" (buffer-string)))
    (gascity-runs-test--expand-machinery)
    (let ((expanded (substring-no-properties (buffer-string))))
      (should (string-match-p "^Machinery" expanded))
      ;; The pre-change flat renderer's rows, unchanged.
      (should (string-match-p
               "^  ◆ prepare +be-5aht +pass +run-operator" expanded))
      (should (string-match-p
               "^  ⬣ requirements +be-fy7m +iter 1 +● requirements-…"
               expanded))
      (should (string-match-p "^  ▸ review" expanded))
      ;; A separate loop fold still expands inside Machinery.
      (goto-char (point-min))
      (should (re-search-forward "^  ▸ review" nil t))
      (gascity-thing-toggle)
      (should (string-match-p "^    · setup-build-basic-review"
                              (buffer-string)))
      (let ((baseline (gascity-runs-test--section-body "Machinery" "^Keys")))
        ;; `T' shows the needs forest and toggles back byte-for-byte.
        (gascity-run-toggle-tree)
        (should (string-match-p "needs tree shown (T)" (buffer-string)))
        (should (string-match-p "setup-build-basic-review" (buffer-string)))
        (gascity-run-toggle-tree)
        (should (equal (gascity-runs-test--section-body "Machinery" "^Keys")
                       baseline))
        ;; `C' adds the control nodes and toggles back byte-for-byte.
        (gascity-run-toggle-control)
        (should (string-match-p "control nodes shown (C)" (buffer-string)))
        (should (string-match-p "workflow-finalize" (buffer-string)))
        (gascity-run-toggle-control)
        (should (equal (gascity-runs-test--section-body "Machinery" "^Keys")
                       baseline))))))

(ert-deftest gascity-test-run-detail-provenance-labels ()
  "`input convoy' and `implementation convoy' are distinct labels; the
implementation row is omitted when the two coincide and no row is
called `convoy' alone (REQ-006)."
  (gascity-test-with-fixture-home
    ;; The fixture root has gc.input_convoy_id = gc.var.convoy_id = be-93dg.
    (gascity-runs-test--with-detail (gascity-runs-test--active-beads) "be-52m5"
      (let ((text (buffer-string)))
        (should (string-match-p "^  Source   input convoy be-93dg" text))
        (should-not (string-match-p "^  Implementation convoy" text))
        (should-not (string-match-p "^  convoy " text))))
    ;; A different implementation convoy is a second, labeled fact.
    (gascity-store-clear)
    (let* ((beads (gascity-runs-test--with-root-meta
                   (gascity-runs-test--active-beads)
                   "be-52m5" 'gc.build.implementation_convoy_id "be-implv"))
           (gascity-runs-test--served
            (list :beads beads
                  :convoys (list (cons "be-implv"
                                       '((convoy . ((id . "be-implv")
                                                    (status . "open")
                                                    (title . "impl convoy")))
                                         (progress . ((closed . 1)
                                                      (total . 4)))))))))
      (gascity-runs-test--with-detail beads "be-52m5"
        (let ((text (buffer-string)))
          (should (string-match-p "^  Source   input convoy be-93dg" text))
          (should (string-match-p
                   "^  Implementation convoy be-implv  open 1/4  impl convoy"
                   text))
          (should-not (string-match-p "^  convoy " text)))))))

(ert-deftest gascity-test-run-detail-closed-slice-convoy-not-run-convoy ()
  "A closed slice convoy repointed into `gc.input_convoy_id' is labelled
as the implementation convoy, never as the run or source convoy; the
open launch convoy from `gc.var.convoy_id' stays the source (ec-elkm5.7)."
  (gascity-test-with-fixture-home
    (let* ((beads (gascity-runs-test--with-root-meta
                   (gascity-runs-test--with-root-meta
                    (gascity-runs-test--active-beads)
                    "be-52m5" 'gc.var.convoy_id "be-open")
                   "be-52m5" 'gc.input_convoy_id "be-slice"))
           (open '((convoy . ((id . "be-open") (status . "open")
                              (title . "launch input convoy")))
                   (children . [((id . "be-tnd3z") (status . "open")
                                 (title . "Triage the demo fixture"))])
                   (progress . ((closed . 0) (total . 1)))))
           (slice '((convoy . ((id . "be-slice") (status . "closed")
                               (title . "slice implementation convoy")))
                    (progress . ((closed . 8) (total . 8)))))
           (gascity-runs-test--served
            (list :beads beads
                  :convoys (list (cons "be-open" open)
                                 (cons "be-slice" slice)))))
      (gascity-runs-test--with-detail beads "be-52m5"
        (let ((text (buffer-string)))
          ;; The open launch convoy is the source, not the closed slice.
          (should (string-match-p "^  Source   input convoy be-open · 1 tracked member"
                                  text))
          ;; The closed slice convoy is named by its relation to the run.
          (should (string-match-p
                   "^  Implementation convoy be-slice  closed 8/8  slice implementation convoy"
                   text))
          ;; No row calls a convoy `convoy' alone or `run convoy', and the
          ;; run half of the header never carries the slice convoy id.
          (should-not (string-match-p "^  convoy " text))
          (should-not (string-match-p "run convoy" text))
          (should-not (string-match-p "^  Source .*be-slice" text))
          (should-not (string-match-p "^  Run .*be-slice" text)))))))

(ert-deftest gascity-test-run-detail-counts-labeled ()
  "The Work summary labels steps, deliverables, in-flight, failed and
beads separately; no bare ratio appears (REQ-010)."
  (gascity-runs-test--with-detail
      (gascity-runs-test--deliverable-run-with-graphs) "be-0kjzs"
    (let ((summary (car (gascity-runs-test--render-lines "^Work  "))))
      (should summary)
      (should (string-match-p
               "^Work  1/3 steps · 7/8 deliverables · 1 in flight · 0 failed · 3 beads"
               (substring-no-properties summary)))
      ;; Every ratio is immediately followed by its word.
      (let ((plain (substring-no-properties summary)))
        (while (string-match "\\([0-9]+\\)/\\([0-9]+\\)\\( ·\\|$\\)" plain)
          (should-not (string-match-p "\\([0-9]+\\)/\\([0-9]+\\)\\( ·\\|$\\)"
                                      plain))
          (setq plain (substring plain (match-end 0))))
        (should (string-match-p "beads" (substring-no-properties summary)))))))

(ert-deftest gascity-test-run-detail-keys-per-half ()
  "RET, SPC, I, w and `!' act on the half of a deliverable row at point,
and the business half says honestly that RET opens the bead
\(REQ-008, AC-9)."
  (gascity-runs-test--with-detail
      (gascity-runs-test--deliverable-run-with-graphs) "be-0kjzs"
    (let (shown opened killed messages)
      (cl-letf (((symbol-function 'gascity-beads--show-in-store)
                 (lambda (id store) (setq shown (list id store))))
                ((symbol-function 'gascity-beads--rig-store-cached)
                 (lambda (rig) (concat "/stores/" rig "/")))
                ((symbol-function 'gascity-run-show)
                 (lambda (run &optional _convoy rig)
                   (setq opened (list run rig))))
                ((symbol-function 'kill-new) (lambda (id &rest _) (setq killed id)))
                ((symbol-function 'message)
                 (lambda (fmt &rest args)
                   (setq messages (cons (apply #'format fmt args) messages)))))
        ;; The business half of the eighth deliverable.
        (goto-char (point-min))
        (should (re-search-forward "^    [^ ] 8  Deliverable 8" nil t))
        (backward-char 1)
        (gascity-run-copy-id)
        (should (equal killed "be-s61jf"))
        (gascity-run-activate)
        (should (equal shown '("be-s61jf" "/stores/beads.el/")))
        (setq messages nil)
        (gascity-run-inspect)
        (gascity-thing-toggle)
        (gascity-run-diagnose)
        (should (= 3 (seq-count (lambda (m) (equal m "Business bead; RET opens it"))
                                messages)))
        (should-not opened)
        ;; The member half of the same pair.
        (goto-char (point-min))
        (should (re-search-forward "^    └ do-work +be-dhu31" nil t))
        (gascity-run-copy-id)
        (should (equal killed "be-dhu31"))
        (gascity-run-activate)
        (should (equal opened '("be-dhu31" "beads.el")))
        (setq messages nil)
        (gascity-run-inspect)
        (should (string-match-p "│ root     be-dhu31" (buffer-string)))
        (let ((err (should-error (gascity-run-diagnose) :type 'user-error)))
          (should (string-match-p "Member run has no failed step"
                                  (error-message-string err))))))))

(ert-deftest gascity-test-run-detail-collapse-done ()
  "Above 40 work units completed rows collapse behind one
`◆ N done · show' row while the active unit stays visible; toggling the
row shows them all (REQ-011, AC-10)."
  (let* ((steps (append
                 (cl-loop for i from 1 to 40
                          collect (list (format "ga-s%02d" i)
                                        (format "s%02d" i) "closed"))
                 (list '("ga-active" "s41" "in_progress"))))
         (beads (gascity-runs-test--spine-run "ga-many" "custom-formula" steps)))
    (gascity-runs-test--with-detail beads "ga-many"
      (let ((text (buffer-string)))
        (should (string-match-p "^  ◆ 40 done · show$" text))
        (should (string-match-p "ga-active" text))
        (should-not (string-match-p "ga-s40" text)))
      (goto-char (point-min))
      (should (re-search-forward "^  ◆ 40 done" nil t))
      (gascity-thing-toggle)
      (let ((text (buffer-string)))
        (should-not (string-match-p "40 done · show" text))
        (should (string-match-p "ga-s40" text))
        (should (string-match-p "ga-s01" text))))))

(ert-deftest gascity-test-run-detail-stage-table-labels-only ()
  "A formula with a stage table adds contiguous header lines and changes
nothing else; a formula without one is structurally identical apart
from the headers (REQ-009, AC-5)."
  (let* ((steps '(("ga-a" "prepare" "closed")
                  ("ga-b" "implement" "in_progress" ("ga-a"))
                  ("ga-c" "review" "open" ("ga-b"))))
         (mapped (gascity-runs-test--spine-run "ga-mapped" "build-basic" steps))
         (plain (gascity-runs-test--spine-run "ga-plain" "custom-formula" steps))
         (headers '("  Intake" "  Implementation" "  Review"))
         (mapped-body nil)
         (plain-body nil)
         (end "^  Run \\|^▸ Machinery\\|^Machinery\\|^Keys"))
    (gascity-runs-test--with-detail mapped "ga-mapped"
      (setq mapped-body (gascity-runs-test--section-body "Work" end))
      (should (equal (seq-filter (lambda (line) (member line headers))
                                 mapped-body)
                     headers))
      ;; A header heads a contiguous run: the unit after it belongs to
      ;; the named stage and the flat order is unchanged.
      (let ((plain-rows (seq-remove (lambda (line) (member line headers))
                                    mapped-body)))
        (should (string-match-p "^  ◆ prepare" (nth 0 plain-rows)))
        (should (string-match-p "^  ⬣ implement" (nth 1 plain-rows)))
        (should (string-match-p "^  · review" (nth 2 plain-rows)))
        (should (= (length plain-rows) 3))))
    (gascity-store-clear)
    (gascity-runs-test--with-detail plain "ga-plain"
      (setq plain-body (gascity-runs-test--section-body "Work" end))
      (should-not (seq-some (lambda (line) (member line headers)) plain-body)))
    ;; Apart from the headers the two runs render identically.
    (should (equal (seq-remove (lambda (line) (member line headers))
                               mapped-body)
                   plain-body))))

(ert-deftest gascity-test-run-header-width ()
  "Every header row is at most 78 columns, including a real 59-column
  graph key and a longer one that is truncated with `…' (REQ-003)."
  (let* ((now (float-time))
         (time (format-time-string "%FT%TZ" (- now 3600) t))
         (key59 (concat "graphv2-root:" (make-string 46 ?a)))
         (key70 "graphv2-root:ga-c4pou:do-work:7ec5a43679a84153:drain=ga-kuvhc:ga-kci2d")
         (root
          (lambda (key)
            `((id . "hw-wide") (status . "closed") (closed_at . ,time)
              (metadata . ((gc.kind . "workflow")
                           (gc.formula_name . "build-basic")
                           (gc.formula_contract . "graph.v2")
                           (gc.graphv2_root_key . ,key)
                           (gc.formula_source
                            . ,(concat "/home/roman/workspace/"
                                       (make-string 90 ?s)
                                       "/build-basic.formula.toml"))
                           (gc.scope_ref . ,(concat "stage." (make-string 80 ?s)))
                           (gc.root_store_ref . "rig:a-rather-long-rig-name")
                           (gc.var.rig_name . "a-rather-long-rig-name"))))))
         )
    (should (= 59 (length key59)))
    (dolist (key (list key59 key70))
      (let ((lines (gascity-runs-test--header
                    (list (funcall root key)) "hw-wide"
                    :city "a-rather-long-city-name")))
        (ert-info ((format "key width %d" (length key)))
          (dolist (line lines)
            (ert-info ((format "row %S" (substring-no-properties line)))
              (should (<= (string-width line) gascity-dashboard--width))))
          (let ((key-line (seq-find (lambda (l) (string-match-p "^  Key " l))
                                    lines)))
            (should key-line)
            (if (= (length key) 59)
                (should (string-match-p (regexp-quote key) key-line))
              (should (string-match-p "…" key-line)))))))))

(ert-deftest gascity-test-run-header-names-failed-step-class-and-reason ()
  "A failed run's header names the failed step, its `gc.failure_class' and
the full reason (wrapped, never clipped), and says `not recorded' for a
root with no close reason instead of inventing one (ec-elkm5.8)."
  (let* ((beads (gascity-runs-test--long-failure-beads))
         (lines (gascity-runs-test--header beads "be-bn2"))
         (step (gascity-runs-test--header-block lines "step"))
         (class (gascity-runs-test--header-block lines "class"))
         (reason (gascity-runs-test--header-block lines "reason"))
         (close (gascity-runs-test--header-block lines "close")))
    (should (equal (car step) "build-basic.review  be-fkq"))
    (should (equal (car class) "control_dispatch_error"))
    ;; The complete reason is in the buffer, wrapped over several rows.
    (should reason)
    (should (> (length reason) 1))
    (should (equal (string-join reason " ")
                   gascity-runs-test--long-reason))
    (should (equal close '("not recorded")))
    (should (<= (apply #'max (mapcar #'string-width lines))
                gascity-dashboard--width))))

(ert-deftest gascity-test-run-header-close-reason-when-recorded ()
  "A closed run's header shows the root's close reason verbatim."
  (let* ((beads
          (mapcar
           (lambda (b)
             (if (equal (alist-get 'id b) "be-52m5")
                 (let ((copy (copy-tree b)))
                   (setf (alist-get 'metadata copy)
                         (cons '(close_reason . "published to main")
                               (assq-delete-all
                                'close_reason (alist-get 'metadata copy))))
                   copy)
               b))
           (gascity-runs-test--fixture-beads)))
         (lines (gascity-runs-test--header beads "be-52m5")))
    (should (equal (gascity-runs-test--header-block lines "close")
                   '("published to main")))))

(ert-deftest gascity-test-run-detail-failed-step-row-names-class ()
  "The failed step's row carries its failure class (ec-elkm5.8)."
  (gascity-runs-test--with-detail (gascity-runs-test--long-failure-beads) "be-bn2"
    (let ((text (buffer-string)))
      ;; The failing ladder step names the class the Runs card shows too.
      (should (string-match-p
               "review +be-fkq +✕ loop +control_dispatc" text))
      ;; The row's full class/reason is reachable by help-echo.
      (goto-char (point-min))
      (re-search-forward "^  ▾ review +be-fkq")
      (should (string-suffix-p
               (concat " · control_dispatch_error: "
                       gascity-runs-test--long-reason)
               (get-text-property (match-beginning 0) 'help-echo))))))

(ert-deftest gascity-test-run-detail-failed-run-opens-failure ()
  "A failed run's Work spine and Machinery tree name the failure."
  (gascity-runs-test--with-detail (gascity-runs-test--fixture-beads) "be-bn2"
    (let ((text (buffer-string)))
      (should (string-match-p "run be-bn2 build-basic" text))
      (should (string-match-p "^Work  9/10 steps · 1/1 deliverables · 0 in flight · 1 failed · 45 beads"
                              text)))
    (gascity-runs-test--expand-machinery)
    (let ((text (buffer-string)))
      (should (string-match-p "^  ▾ review +be-fkq +✕ loop" text))
      (should (string-match-p "^    ▾ build-basic-review-loop +be-1bn +✕ loop" text)))))

(ert-deftest gascity-test-run-detail-agrees-with-ladder ()
  "The detail's top-level steps carry the ladder's state and ids: be-bn2's
review is ✕ in both (its nested loop failed), and every row id is the
step id the ladder drawer shows.  Acceptance item 7."
  (let* ((index (gascity-runs-test--index (gascity-runs-test--fixture-beads)))
         (root (seq-find (lambda (r) (equal (alist-get 'id r) "be-bn2"))
                         (plist-get index :roots)))
         (graph (gascity-runs-graph index "be-bn2"))
         (ladder (gascity-runs-ladder index root))
         (tree (gascity-run-annotate (gascity-run-tree root graph) root graph ladder)))
    (should (equal (mapcar (lambda (n) (alist-get 'id (plist-get n :bead))) tree)
                   (mapcar (lambda (s) (plist-get s :id)) ladder)))
    (should (equal (mapcar (lambda (n) (plist-get n :state)) tree)
                   (mapcar (lambda (s) (plist-get s :state)) ladder)))
    ;; The nested loop that failed, and the step above it, are ✕.
    (let* ((review (seq-find (lambda (n) (equal (plist-get n :name) "review")) tree))
           (loop (seq-find (lambda (n) (equal (plist-get n :name)
                                              "build-basic-review-loop"))
                           (plist-get review :children))))
      (should (eq (plist-get review :state) 'failed))
      (should (eq (plist-get loop :state) 'failed))))
  (gascity-runs-test--with-detail (gascity-runs-test--fixture-beads) "be-bn2"
    (gascity-runs-test--expand-machinery)
    (let ((text (buffer-string)))
      ;; Rows name the step ids of the ladder drawer (be-yam, not be-59r).
      (should (string-match-p "^  ◆ requirements +be-yam +iter 1" text))
      (should (string-match-p "^  ▾ review +be-fkq +✕ loop" text))
      (should (string-match-p "^    ▾ build-basic-review-loop +be-1bn +✕ loop" text))
      (should-not (string-match-p "be-59r" text)))
    ;; The iteration id is in the drawer.
    (goto-char (point-min))
    (re-search-forward "^  ◆ requirements")
    (gascity-thing-toggle)
    (should (string-match-p "│ attempt  1 · iteration bead be-59r"
                            (buffer-string)))))

(ert-deftest gascity-test-run-detail-flat-fallback ()
  "A formula with no stage table keeps today's flat rows byte-identical
\(depth 0, no stage headers); only the summary gains the bead count."
  (gascity-runs-test--with-detail (gascity-runs-test--fixture-beads) "be-qrpg"
    (let ((text (buffer-string)))
      (should (string-match-p "^Work  3/3 steps · 0 in flight · 0 failed · 6 beads" text))
      (should-not (string-match-p "Intake\|Implementation\|Finalization" text))
      (should (string-match-p
               "^  ◆ prepare-worktree +be-pr6j +pass +run-operator" text))
      (should (string-match-p "^  ◆ implement +be-3rij +iter 1" text))
      (should (string-match-p "^  ◆ close-source-anchor +be-j571 +pass" text)))))

(defun gascity-runs-test--needs-and-forest (beads run)
  "Return (TREE NEEDS FOREST) for RUN over BEADS, as the detail builds it."
  (let* ((index (gascity-runs-test--index beads))
         (root (seq-find (lambda (r) (equal (alist-get 'id r) run))
                         (plist-get index :roots)))
         (graph (gascity-runs-graph index run))
         (formula (gascity-runs--meta root 'gc.formula_name))
         (tree (gascity-run-tree root graph))
         (needs (gascity-run--needs-map graph formula)))
    (list tree needs (gascity-run--needs-forest tree needs))))

(ert-deftest gascity-test-run-needs-forest ()
  "The build-basic graph becomes a needs forest: the prepare → requirements →
plan → plan-review → decompose chain, implement's branch point below it, and
the review → finalize → publish component in deterministic tree order."
  (let* ((pairs (gascity-runs-test--needs-and-forest
                 (gascity-runs-test--fixture-beads) "be-bn2"))
         (needs (nth 1 pairs))
         (forest (nth 2 pairs)))
    (should (equal (mapcar (lambda (cell)
                             (cons (plist-get (car cell) :name) (cdr cell)))
                           forest)
                   '(("prepare" . 0) ("requirements" . 1) ("plan" . 2)
                     ("plan-review" . 3) ("decompose" . 4)
                     ("implement" . 5) ("summarize-implementation" . 6)
                     ("review" . 0) ("finalize" . 1) ("publish" . 2))))
    ;; The map records prerequisite step paths, including implement's
    ;; blocks edge to decompose (never the out-of-graph drain members).
    (should (equal (gethash "plan-review" needs) '("plan")))
    (should (equal (gethash "decompose" needs)
                   '("plan-review" "decompose.iteration.1")))
    (should (equal (gethash "implement" needs) '("decompose")))))

(ert-deftest gascity-test-run-needs-cycle ()
  "A cyclic component renders every node once, terminates, and marks the
node that would close the cycle with a dim `(cycle)' help-echo."
  (let* ((a (list :bead '((id . "cyc-a")) :path "a" :name "a" :children nil))
         (b (list :bead '((id . "cyc-b")) :path "b" :name "b" :children nil))
         (needs (make-hash-table :test 'equal)))
    (puthash "a" '("b") needs)
    (puthash "b" '("a") needs)
    (let* ((forest (gascity-run--needs-forest (list a b) needs))
           (notes (delq nil (mapcar (lambda (cell)
                                      (plist-get (car cell) :needs-note))
                                    forest))))
      (should (equal (mapcar (lambda (cell)
                               (cons (plist-get (car cell) :path) (cdr cell)))
                             forest)
                     '(("a" . 0) ("b" . 1))))
      (should (= 1 (length notes)))
      (should (string-match-p "(cycle)" (car notes)))
      (should (equal (get-text-property 0 'help-echo (car notes))
                     "dependency cycle closes here"))
      (should (equal (get-text-property 0 'face (car notes)) 'gascity-dim)))))

(ert-deftest gascity-test-run-needs-needs-field ()
  "A `needs' string list is normalized as a formula step ref, not passed to
`gascity-dashboard--step-path' as if it were a bead id."
  (let* ((prep `((id . "nf-prep")
                 (status . "closed")
                 (metadata . ((gc.step_ref . "build-basic.prepare")))))
         (req `((id . "nf-req")
                (status . "open")
                (needs . ["build-basic.prepare"])
                (metadata . ((gc.step_ref . "build-basic.requirements")))))
         (needs (gascity-run--needs-map (list prep req) "build-basic")))
    (should (equal (gethash "requirements" needs) '("prepare")))
    (should-not (gethash "build-basic.prepare" needs))
    (should-not (gethash "build-basic.requirements" needs))))

(ert-deftest gascity-test-run-needs-flat-fallback ()
  "A formula with no graph edge data renders the v2 layout byte-identically
whether or not the tree state is on."
  (let* ((root `((id . "hw-unk") (status . "in_progress")
                 (issue_type . "task")
                 (metadata . ((gc.kind . "workflow")
                              (gc.formula_name . "mystery")))))
         (step `((id . "hw-one") (status . "closed")
                 (issue_type . "task")
                 (metadata . ((gc.root_bead_id . "hw-unk")
                              (gc.step_ref . "mystery.one")
                              (gc.outcome . "pass")))))
         (ctx (list :run-id "hw-unk" :now (float-time)
                    :loads (list :beads (gascity-runs-test--load
                                         (list :beads (list root step))))
                    :index (gascity-runs-test--index (list root step))
                    :sessions nil :socket nil :convoy nil
                    :view '(:collapsed nil :drawers nil :expanded nil
                            :stage-collapsed nil :control nil))))
    (let* ((render (lambda (tree)
                     (gascity-runs-test--text
                      (seq-remove (lambda (line)
                                    (string-match-p "\\`Machinery " line))
                                  (gascity-run-lines
                                   (plist-put (copy-sequence ctx) :view
                                              (plist-put (copy-sequence
                                                          (plist-get ctx :view))
                                                         :tree tree)))))))
           (flat (funcall render nil))
           (tree (funcall render t)))
      (should (string-match-p "^  ◆ one +hw-one +pass" flat))
      (should (equal flat tree)))))

(ert-deftest gascity-test-run-needs-toggle ()
  "`T' re-renders the Machinery tree as a needs-indented forest with
`↳ needs <parent>' on cross-stage rows, and toggling back restores the
flat rows byte-for-byte."
  (gascity-runs-test--with-detail (gascity-runs-test--fixture-beads) "be-bn2"
    (gascity-runs-test--expand-machinery)
    (let ((flat (buffer-string)))
      (should-not (string-match-p "↳ needs" flat))
      (gascity-run-toggle-tree)
      (let ((tree (buffer-string)))
        (should (string-match-p "prepare" tree))
        (should (string-match-p "requirements" tree))
        (should (string-match-p "review" tree))
        (should (string-match-p "^    ◆ requirements" tree))
        (dolist (line (split-string tree "\n"))
          (when (get-text-property 0 'gascity-bead line)
            (should (<= (string-width (substring-no-properties line)) 78)))))
      (gascity-run-toggle-tree)
      (should (equal (buffer-string) flat)))))

(ert-deftest gascity-test-run-detail-cold-store ()
  "A pending store keeps the run header and the Steps section, shows no
stage groups, and never signals."
  (let* ((ctx (list :run-id "be-bn2" :now (float-time)
                    :loads '(:beads (:state pending))
                    :index (gascity-runs-test--index nil)
                    :sessions nil :socket nil :convoy nil :view nil))
         (text (gascity-runs-test--text (gascity-run-lines ctx))))
    (should (string-match-p "^· be-bn2" text))
    (should (string-match-p "^Work  …" text))
    (should-not (string-match-p "Intake\|Review\|Finalization" text))))

(ert-deftest gascity-test-run-detail-empty-graph ()
  "A mapped formula with an empty graph renders the five stage headers
at 0/0 and no members, never an error."
  (let* ((root `((id . "hw-empty") (status . "in_progress")
                 (issue_type . "task")
                 (metadata . ((gc.kind . "workflow")
                              (gc.formula_name . "build-basic")))))
         (index (gascity-runs-test--index (list root)))
         (ctx (list :run-id "hw-empty" :now (float-time)
                    :loads (list :beads (gascity-runs-test--load
                                         (list :beads (list root))))
                    :index index :sessions nil :socket nil :convoy nil
                    :view nil))
         (text (gascity-runs-test--text (gascity-run-lines ctx))))
    (should (string-match-p "^Work  0/0 steps · 0 in flight · 0 failed · 0 beads" text))
    (should-not (string-match-p "Intake\|Implementation\|Review\|Approval\|Finalization"
                                text))
    (should-not (string-match-p "^    " text))))

(ert-deftest gascity-test-run-detail-not-found ()
  "A run id in no store renders a not-found line, never a blank pane."
  (gascity-runs-test--with-detail (gascity-runs-test--fixture-beads) "be-nope"
    (should (string-match-p "run be-nope not found in the city's stores   g retry"
                            (buffer-string)))))

(ert-deftest gascity-test-run-show-per-run-buffer ()
  "`gascity-run-show' opens `*gascity-run: ID*' through the view factory;
the same run again refreshes in place."
  (let ((bases nil) (mounts 0))
    (cl-letf (((symbol-function 'gascity-view-get-buffer-create)
               (lambda (base &optional _dir)
                 (push base bases)
                 (get-buffer-create (concat base "<fake>"))))
              ((symbol-function 'gascity-context-city-for-view)
               (lambda (&rest _) "/home/roman/emacs-city/"))
              ((symbol-function 'gascity-context-city-name) (lambda (&rest _) "emacs-city"))
              ((symbol-function 'gascity-section-refresh-instance)
               (lambda (_buf) (> mounts 0)))
              ((symbol-function 'vui-mount) (lambda (&rest _) (cl-incf mounts)))
              ((symbol-function 'pop-to-buffer) #'ignore))
      (unwind-protect
          (progn
            (gascity-run-show "be-52m5" nil "beads.el")
            (gascity-run-show "be-52m5" nil "beads.el")
            (should (equal bases '("*gascity-run: be-52m5*" "*gascity-run: be-52m5*")))
            (should (= mounts 1))
            (with-current-buffer "*gascity-run: be-52m5*<fake>"
              (should (derived-mode-p 'gascity-run-mode))
              (should (equal gascity-run--current-rig "beads.el"))))
        (when (get-buffer "*gascity-run: be-52m5*<fake>")
          (kill-buffer "*gascity-run: be-52m5*<fake>"))))))

;;; Inspector (run-view-v2 §3)

(defun gascity-runs-test--inspector-run (tmp now)
  "Return the beads of a synthetic live requirements run in work dir TMP.
The root records a plan artifact; the requirements step records the
same plan (deduped), a publish artifact, a check script and a formula
input (both excluded), and its iteration records a missing artifact.
NOW pins the lease and heartbeat stamps."
  (list
   `((id . "hw-live") (status . "in_progress") (issue_type . "task")
     (created_at . ,(gascity-runs-test--ts 7200))
     (updated_at . ,(gascity-runs-test--ts 60))
     (metadata . ((gc.kind . "workflow")
                  (gc.formula_name . "build-basic")
                  (gc.work_dir . ,tmp)
                  (gc.build.plan_path . "plans/requirements.md"))))
   `((id . "hw-step") (status . "in_progress")
     (assignee . "gc__requirements-planner-ec-fl8o")
     (lease_expires_at . ,(format-time-string "%FT%TZ" (+ now 180) t))
     (heartbeat_at . ,(format-time-string "%FT%TZ" (- now 30) t))
     (updated_at . ,(gascity-runs-test--ts 60))
     (metadata . ((gc.root_bead_id . "hw-live")
                  (gc.step_ref . "build-basic.requirements")
                  (gc.attempt . "2")
                  (gc.work_dir . ,tmp)
                  (gc.build.requirements_path . "plans/requirements.md")
                  (gc.publish_artifact_path . "out/publish.md")
                  (gc.check_path . ".gc/checks/nope.sh")
                  (gc.var.plan_path . "plans/nope.md"))))
   `((id . "hw-iter") (status . "in_progress")
     (assignee . "gc__requirements-planner-ec-fl8o")
     (metadata . ((gc.root_bead_id . "hw-live")
                  (gc.step_ref . "requirements.iteration.1")
                  (gc.attempt . "2")
                  (gc.iteration . "1")
                  (gc.close_source_anchor.summary_path
                   . "plans/summary.md"))))))

(ert-deftest gascity-test-run-inspector-normal ()
  "A live step's inspector shows its facts, worker with liveness and lease,
run and step artifacts with sizes/ages and RET-able paths, the three
newest matching events, and a healthy `(none)' failure; a missing
artifact says so without erroring, and check/input paths stay out."
  (let* ((now (float (floor (float-time))))
         (tmp (make-temp-file "gascity-inspector-" t)))
    (unwind-protect
        (let* ((plan (expand-file-name "plans/requirements.md" tmp))
               (publish (expand-file-name "out/publish.md" tmp)))
          (make-directory (file-name-directory plan) t)
          (make-directory (file-name-directory publish) t)
          (with-temp-file plan (insert (make-string 12345 ?x)))
          (with-temp-file publish (insert (make-string 500 ?y)))
          (set-file-times plan (seconds-to-time (- now 180)))
          (set-file-times publish (seconds-to-time (- now 180)))
          (let* ((beads (gascity-runs-test--inspector-run tmp now))
                 (step (nth 1 beads))
                 (iteration (nth 2 beads))
                 (event (lambda (type ago bead)
                          `((type . ,type)
                            (ts . ,(format-time-string "%FT%TZ" (- now ago) t))
                            (payload . ((bead . ((id . ,bead))))))))
                 (events (list (funcall event "bead.reopened" 400 "hw-step")
                               (funcall event "bead.updated" 100 "hw-step")
                               (funcall event "bead.claimed" 200 "hw-iter")
                               (funcall event "bead.closed" 300 "hw-step")
                               (funcall event "order.fired" 10 "hw-other")))
                 (ctx (gascity-runs-test--inspector-ctx
                       beads "hw-live" :now now
                       :sessions (vector (gascity-runs-test--worker-session
                                          "ec-fl8o" now 20))
                       :events (list :state 'ready :data (cons events 0))))
                 (lines (gascity-run--step-drawer step iteration ctx))
                 (text (gascity-runs-test--text lines)))
            (should (equal (nth 0 lines)
                           "step     build-basic.requirements  hw-step  in_progress"))
            (should (equal (nth 1 lines)
                           "attempt  2 · iteration 1 · iteration bead hw-iter"))
            (should (string-prefix-p "timing   "
                                     (substring-no-properties (nth 2 lines))))
            (should (equal (substring-no-properties (nth 3 lines)) "attempts"))
            (should (equal (substring-no-properties (nth 4 lines))
                           "  2   in_progr… ● requirements-pl…           — (none)"))
            (should (equal (nth 5 lines)
                           (concat "worker   gc__requirements-planner-ec-fl8o"
                                   "  ● requirements-planner-1"
                                   "  session live · active 20s ago"
                                   "  claim lease 3m left · heartbeat 30s ago")))
            (should (equal (nth 6 lines)
                           "artifacts run   requirements.md (12 KB, 3m)"))
            (should (equal (nth 7 lines)
                           "artifacts step  publish.md (500 B, 3m) · summary.md (missing)"))
            ;; The three newest matching events, newest first; older and
            ;; unrelated events are left out.
            (should (equal (mapcar (lambda (line) (nth 1 (split-string line)))
                                   (seq-take (seq-drop lines 8) 3))
                           '("bead.updated" "bead.claimed" "bead.closed")))
            (should-not (string-match-p "bead\\.reopened" text))
            (should (equal (nth 11 lines) "failure  (none)"))
            (should (= (length lines) 12))
            ;; The check script and the formula input are never artifacts.
            (should-not (string-match-p "nope\\." text))
            ;; The root plan is shown once, and RET visits the local file.
            (should-not (string-match-p "requirements\\.md" (nth 7 lines)))
            (let ((offset (string-match "requirements\\.md" (nth 6 lines))))
              (should (equal (get-text-property offset 'gascity-run-file
                                                (nth 6 lines))
                             plan)))))
      (delete-directory tmp t))))

(ert-deftest gascity-test-run-inspector-failed ()
  "The be-bn2 fixture's failed review anchor names the class and reason
of the failed review loop beneath it."
  (let* ((beads (gascity-runs-test--fixture-beads))
         (step (seq-find (lambda (b) (equal (alist-get 'id b) "be-fkq")) beads))
         (ctx (gascity-runs-test--inspector-ctx beads "be-bn2"))
         (text (gascity-runs-test--text
                (gascity-run--step-drawer step nil ctx))))
    (should (string-match-p "^step     build-basic\\.review  be-fkq" text))
    (should (string-match-p "^failure  hard: control_dispatch_error" text))))

(ert-deftest gascity-test-run-inspector-no-session-no-artifacts ()
  "A step with no worker and no artifacts renders its facts, `no session'
and `(no recent events)', without an artifact line or an error."
  (let* ((root '((id . "hw-bare") (status . "in_progress")
                 (metadata . ((gc.kind . "workflow")
                              (gc.formula_name . "build-basic")))))
         (step '((id . "hw-bare-step") (status . "open")
                 (metadata . ((gc.root_bead_id . "hw-bare")
                              (gc.step_ref . "build-basic.prepare")))))
         (ctx (gascity-runs-test--inspector-ctx (list root step) "hw-bare"))
         (text (gascity-runs-test--text
                (gascity-run--step-drawer step nil ctx))))
    (should (string-match-p "^step     build-basic\\.prepare  hw-bare-step  open"
                            text))
    (should (string-match-p "^worker   no session" text))
    (should-not (string-match-p "artifacts" text))
    (should (string-match-p "^events   (no recent events)" text))
    (should (string-match-p "^failure  (none)" text))))

(ert-deftest gascity-test-run-inspector-cold-store ()
  "With no beads in the store the detail keeps its pending state, shows no
stage groups, and the inspector still renders without signaling."
  (let* ((ctx (list :run-id "hw-cold" :now (float-time)
                    :loads '(:beads (:state pending))
                    :index (gascity-runs-test--index nil)
                    :sessions nil :socket nil :convoy nil
                    :view (list :drawers '("step:hw-cold"))))
         (text (gascity-runs-test--text (gascity-run-lines ctx)))
         (step '((id . "hw-cold") (status . "open")
                 (metadata . ((gc.step_ref . "build-basic.prepare"))))))
    (should (string-match-p "^· hw-cold" text))
    (should (string-match-p "^Work  …" text))
    (should-not (string-match-p "Intake\\|Review\\|Finalization" text))
    (should (string-match-p "^worker   no session"
                            (gascity-runs-test--text
                             (gascity-run--step-drawer step nil ctx))))
    ;; The pending state also mounts through the component itself.
    (let ((buf (get-buffer-create "*gascity-run-test-pending*"))
          (vui-render-delay nil))
      (cl-letf (((symbol-function 'gascity-runs-use-beads)
                 (lambda (&rest _) '(:status pending)))
                ((symbol-function 'gascity-store-use)
                 (lambda (&rest _) '(:status pending)))
                ((symbol-function 'gascity-rigs-remember)
                 (lambda (r &rest _) r)))
        (unwind-protect
            (progn
              (vui-mount (vui-component 'gascity-run-app :run-id "hw-cold" :city nil)
                         (buffer-name buf))
              (with-current-buffer buf
                (should (string-match-p "^· hw-cold" (buffer-string)))
                (should (string-match-p "^Work  …" (buffer-string)))
                (should-not (string-match-p "Intake" (buffer-string)))))
          (kill-buffer buf))))))

(ert-deftest gascity-test-run-inspector-remote-artifacts ()
  "Under a TRAMP city the inspector never stats an artifact, and still
labels the worker's session and claim facts apart."
  (let* ((now (float (floor (float-time))))
         (beads (gascity-runs-test--inspector-run
                 "/home/roman/workspace/beads.el" now))
         (step (append `((lease_expires_at .
                          ,(format-time-string "%FT%TZ" (- now 240) t))
                         (heartbeat_at .
                          ,(format-time-string "%FT%TZ" (- now 540) t)))
                       (nth 1 beads)))
         (iteration (nth 2 beads))
         (ctx (gascity-runs-test--inspector-ctx
               beads "hw-live" :now now
               :sessions (vector (gascity-runs-test--worker-session
                                  "ec-fl8o" now 20))))
         (calls nil)
         (default-directory "/ssh:host:/home/roman/emacs-city/"))
    (cl-letf (((symbol-function 'file-attributes)
               (lambda (path &rest _)
                 (when (string-match-p "beads\\.el" (format "%s" path))
                   (push path calls))
                 nil)))
      (let ((text (gascity-runs-test--text
                   (gascity-run--step-drawer step iteration ctx))))
        (should (string-match-p "artifacts run   requirements\\.md (remote: not checked)"
                                text))
        (should (string-match-p "publish\\.md (remote: not checked)" text))
        (should (string-match-p "summary\\.md (remote: not checked)" text))
        (should (string-match-p "session live · active 20s ago" text))
        (should (string-match-p
                 "claim lease lapsed 4m ago · heartbeat 9m ago (Pi heartbeat gap)"
                 text))
        (should-not calls)))))

(ert-deftest gascity-test-run-inspector-live-session-lapsed-lease ()
  "A live worker whose claim lease lapsed is not reported dead.
The session row is the liveness fact (`session live · active 20s ago');
the lapsed lease is the bead's claim fact, and because the session was
active after the deadline it reads as the Pi heartbeat gap (ga-p2lfj)
the cockpit leaves unflagged (ga-o7vtw)."
  (let* ((now (float (floor (float-time))))
         (step `((id . "hw-step") (status . "in_progress")
                 (assignee . "gc__requirements-planner-ec-fl8o")
                 (lease_expires_at .
                  ,(format-time-string "%FT%TZ" (- now 240) t))
                 (heartbeat_at .
                  ,(format-time-string "%FT%TZ" (- now 540) t))))
         (ctx (gascity-runs-test--inspector-ctx
               (list step) "hw-step" :now now
               :sessions (vector (gascity-runs-test--worker-session
                                  "ec-fl8o" now 20))))
         (line (substring-no-properties
                (gascity-run--worker-line step nil ctx))))
    (should (equal line
                   (concat "worker   gc__requirements-planner-ec-fl8o"
                           "  ● requirements-planner-1"
                           "  session live · active 20s ago"
                           "  claim lease lapsed 4m ago · heartbeat 9m ago"
                           " (Pi heartbeat gap)")))
    (should-not (string-match-p "assignee/session gone" line))))

(ert-deftest gascity-test-run-inspector-live-session-stale-claim ()
  "A live session silent past the claim deadline reads stale, exactly as
the cockpit's Needs you rule reads the same pair (ga-o7vtw)."
  (let* ((now (float (floor (float-time))))
         (step `((id . "hw-step") (status . "in_progress")
                 (assignee . "gc__requirements-planner-ec-fl8o")
                 (lease_expires_at .
                  ,(format-time-string "%FT%TZ" (- now 240) t))
                 (heartbeat_at .
                  ,(format-time-string "%FT%TZ" (- now 540) t))))
         (ctx (gascity-runs-test--inspector-ctx
               (list step) "hw-step" :now now
               :sessions (vector (gascity-runs-test--worker-session
                                  "ec-fl8o" now 900))))
         (line (substring-no-properties
                (gascity-run--worker-line step nil ctx))))
    (should (string-match-p "session live · active 15m ago" line))
    (should (string-match-p "claim lease lapsed 4m ago" line))
    (should (string-match-p "(stale claim)" line))
    (should-not (string-match-p "Pi heartbeat gap" line))))

(ert-deftest gascity-test-run-inspector-dead-session-lapsed-lease ()
  "With no live session, a lapsed lease says the assignee is gone and
keeps the lease age, rather than implying a live-but-lapsed claim."
  (let* ((now (float (floor (float-time))))
         (step `((id . "hw-step") (status . "in_progress")
                 (assignee . "mockup-builder-1")
                 (lease_expires_at .
                  ,(format-time-string "%FT%TZ" (- now 300) t))
                 (heartbeat_at .
                  ,(format-time-string "%FT%TZ" (- now 540) t))))
         (ctx (gascity-runs-test--inspector-ctx
               (list step) "hw-step" :now now))
         (line (substring-no-properties
                (gascity-run--worker-line step nil ctx))))
    (should (equal line
                   (concat "worker   mockup-builder-1  ○ mockup-builder-1"
                           "  assignee/session gone"
                           "  claim lease lapsed 5m ago · heartbeat 9m ago")))
    (should-not (string-match-p "session live" line))))

(ert-deftest gascity-test-run-inspector-events-render-from-line-payload ()
  "An open drawer renders the newest matching events from the store's
line-mode (GOOD . BAD) payload, and leaves unrelated events out."
  (let ((gascity-runs-test--events
         `[((type . "bead.updated")
            (ts . ,(gascity-runs-test--ts 100))
            (payload . ((bead . ((id . "be-fy7m"))))))
           ((type . "bead.claimed")
            (ts . ,(gascity-runs-test--ts 200))
            (payload . ((bead . ((id . "be-bcb5"))))))
           ((type . "order.fired")
            (ts . ,(gascity-runs-test--ts 10))
            (payload . ((bead . ((id . "be-other"))))))]))
    (gascity-runs-test--with-detail (gascity-runs-test--active-beads) "be-52m5"
      (goto-char (point-min))
      (re-search-forward "^  ⬣ requirements")
      (gascity-thing-toggle)
      (should (string-match-p "│ events   bead.updated be-fy7m"
                              (buffer-string)))
      (should (string-match-p "│ events   bead.claimed be-bcb5"
                              (buffer-string)))
      (should-not (string-match-p "order\\.fired" (buffer-string))))))

(ert-deftest gascity-test-run-inspector-events-read-is-store-gated ()
  "The inspector reads events only while a drawer is open, with the
cockpit's exact argv (same window, line mode)."
  (let ((reads nil))
    (gascity-runs-test--with-detail (gascity-runs-test--active-beads) "be-52m5"
      (let ((orig (symbol-function 'gascity-reader-read-async)))
        (cl-letf (((symbol-function 'gascity-reader-read-async)
                   (lambda (args callback &optional errback &rest _)
                     (when (equal (car-safe args) "events")
                       (push (copy-sequence args) reads))
                     (funcall orig args callback errback))))
          (should-not reads)
          (goto-char (point-min))
          (re-search-forward "^  ⬣ requirements")
          (gascity-thing-toggle)
          (should reads)
          (should (seq-every-p (lambda (args)
                                 (equal args '("events" "--since" "2h")))
                               reads)))))))

(ert-deftest gascity-test-run-inspector-events-pending-is-silent ()
  "A cold pending events load emits no events line at all: the inspector
must not claim there are no recent events before it has read them."
  (let* ((beads (gascity-runs-test--active-beads))
         (step (seq-find (lambda (b) (equal (alist-get 'id b) "be-fy7m")) beads))
         (iteration (seq-find (lambda (b) (equal (alist-get 'id b) "be-bcb5"))
                              beads))
         (pending (gascity-runs-test--inspector-ctx
                   beads "be-52m5" :events '(:state pending)))
         (ready (gascity-runs-test--inspector-ctx
                 beads "be-52m5" :events '(:state ready :data nil))))
    (should (null (gascity-run--event-lines step iteration pending)))
    (should-not (string-match-p "no recent events"
                                (gascity-runs-test--text
                                 (gascity-run--step-drawer step iteration pending))))
    ;; A load that really has no matching event still says so.
    (should (equal (gascity-run--event-lines step iteration ready)
                   '("events   (no recent events)")))))

;;; Duration-primary timing (ga-txnfs)

(defun gascity-runs-test--timing-bead (status outcome start end &optional created)
  "Return a bead for the duration-primary timing tests.
START and END are ISO strings (or nil), CREATED the `created_at'."
  (list (cons 'id "hw-time")
        (cons 'status status)
        (cons 'created_at created)
        (cons 'started_at start)
        (cons 'closed_at end)
        (cons 'updated_at (or end start created))
        (cons 'metadata (list (cons 'gc.outcome outcome)))))

(ert-deftest gascity-test-runs-timing-states ()
  "One timing renderer: running for active, took for done and failed,
`—' for pending, and `~' for a start inferred from `created_at'."
  (let* ((now (gascity-ui-parse-time "2026-09-25T20:00:00Z"))
         (timing (lambda (bead) (gascity-runs-timing bead now))))
    ;; Done: closed - started.
    (let ((result (funcall timing
                      (gascity-runs-test--timing-bead
                       "closed" "pass"
                       "2026-09-25T19:55:00Z" "2026-09-25T19:57:00Z"
                       "2026-09-25T19:50:00Z"))))
      (should (eq (plist-get result :state) 'done))
      (should (equal (plist-get result :label) "took 2m"))
      (should (equal (plist-get result :verb) "took"))
      (should-not (plist-get result :inferred))
      (should (string-match-p "started 2026-09-25T19:55:00Z" (plist-get result :help)))
      (should (string-match-p "closed 2026-09-25T19:57:00Z" (plist-get result :help)))
      (should (string-match-p "closed 3m ago" (plist-get result :help))))
    ;; Active: now - started.
    (let ((result (funcall timing
                      (gascity-runs-test--timing-bead
                       "in_progress" nil
                       "2026-09-25T19:58:00Z" nil
                       "2026-09-25T19:40:00Z"))))
      (should (eq (plist-get result :state) 'active))
      (should (equal (plist-get result :label) "running 2m"))
      (should (equal (plist-get result :verb) "running"))
      (should (string-match-p "running 2m" (plist-get result :help)))
      (should (string-match-p "started 2026-09-25T19:58:00Z" (plist-get result :help))))
    ;; Failed: time to failure, same wording as done.
    (let ((result (funcall timing
                      (gascity-runs-test--timing-bead
                       "closed" "fail"
                       "2026-09-25T19:55:00Z" "2026-09-25T19:57:00Z"))))
      (should (eq (plist-get result :state) 'failed))
      (should (equal (plist-get result :label) "took 2m")))
    ;; Pending: no fabricated duration, not its creation age.
    (let ((result (funcall timing
                      (gascity-runs-test--timing-bead
                       "open" nil nil nil "2026-09-25T19:50:00Z"))))
      (should (eq (plist-get result :state) 'pending))
      (should (equal (plist-get result :label) "—"))
      (should-not (plist-get result :start))
      (should-not (plist-get result :seconds))
      (should (string-match-p "not started" (plist-get result :help))))
    ;; Missing started_at: fall back to created_at, marked inferred.
    (let ((result (funcall timing
                      (gascity-runs-test--timing-bead
                       "closed" "pass" nil "2026-09-25T19:57:00Z"
                       "2026-09-25T19:50:00Z"))))
      (should (plist-get result :inferred))
      (should (equal (plist-get result :label) "took ~7m"))
      (should (string-match-p "(created)" (plist-get result :help))))
    ;; A closed bead with no start and no creation time stays unknown.
    (let ((result (funcall timing
                      (gascity-runs-test--timing-bead
                       "closed" "pass" nil "2026-09-25T19:57:00Z"))))
      (should (equal (plist-get result :label) "—"))
      (should-not (plist-get result :seconds)))
    ;; Queue wait: the real gap between creation and a real claim.
    (let ((result (funcall timing
                      (gascity-runs-test--timing-bead
                       "closed" "pass"
                       "2026-09-25T19:55:00Z" "2026-09-25T19:57:00Z"
                       "2026-09-25T19:50:00Z"))))
      (should (= (plist-get result :queue-seconds) 300)))))

(ert-deftest gascity-test-runs-timing-cell-help-and-width ()
  "The time cell is at most 11 columns and carries the absolute and
relative stamps in its help-echo."
  (let* ((now (gascity-ui-parse-time "2026-09-25T20:00:00Z"))
         (bead (gascity-runs-test--timing-bead
                "closed" "pass"
                "2026-09-25T19:55:00Z" "2026-09-25T19:57:00Z"))
         (cell (gascity-runs--timing-cell bead now 11)))
    (should (= (string-width cell) 11))
    (should (equal (substring-no-properties cell) "    took 2m"))
    (let ((help (get-text-property (string-match "took" cell) 'help-echo cell)))
      (should (string-match-p "2026-09-25T19:55:00Z" help))
      (should (string-match-p "closed 3m ago" help)))))

(ert-deftest gascity-test-runs-card-timing-wording ()
  "The Runs card and history row say `running' for an active run and
`took' for a closed one, with the relative age in help-echo."
  (let* ((beads (gascity-runs-test--active-beads))
         (ctx (gascity-runs-test--ctx beads))
         (lines (gascity-runs-lines ctx))
         (line (seq-find (lambda (l) (string-match-p "be-52m5  build-basic" l))
                         lines)))
    (should line)
    (should (string-match-p "running 2h" line))
    (should-not (string-match-p "started 2h" line))
    (let ((help (get-text-property (string-match "running" line) 'help-echo line)))
      (should (string-match-p "started 20" help))
      (should (string-match-p "updated [0-9]+[smhd] ago" help))))
  ;; A closed fixture run took its whole wall time (its history row).
  (let* ((beads (gascity-runs-test--fixture-beads))
         (index (gascity-runs-test--index beads))
         (root (seq-find (lambda (b) (equal (alist-get 'id b) "be-52m5")) beads))
         (run (gascity-runs-summary index root))
         (ctx (list :now (float-time) :index index))
         (line (car (gascity-runs--history-row run ctx))))
    (should (string-match-p "took 3h" line))
    (let ((help (get-text-property (string-match "took" line) 'help-echo line)))
      (should (string-match-p "started 2026-09-25T10:46:49Z" help))
      (should (string-match-p "closed 2026-09-25T14:02:44Z" help)))))

(ert-deftest gascity-test-runs-timing-no-created-age-for-pending-step ()
  "A pending step shows `—', never the age of its creation.
The same helper powers the Runs card, the cockpit and the detail."
  (let* ((now (gascity-ui-parse-time "2026-09-25T20:00:00Z"))
         (bead (gascity-runs-test--timing-bead
                "open" nil nil nil "2026-09-25T19:00:00Z"))
         (timing (gascity-runs-timing bead now)))
    (should (equal (plist-get timing :label) "—"))
    (should-not (string-match-p "took\\|running" (plist-get timing :help)))))

;;; Attempt history (run-view-v3 §A, REQ-001)

(defun gascity-runs-test--attempts-run (now)
  "Return the beads of a synthetic review step with three attempts.
Attempt 1 passed NOW-2h ago in a live run-operator-1 session, attempt 2
failed `hard: control_dispatch_error' NOW-1h ago in a live
implementer-1 session, and attempt 3 passed NOW-1m ago in a live
implementer-2 session.  A nested formula step under attempt 2 and an
unrelated step are not attempts.  NOW pins every timestamp."
  (let ((ts (lambda (ago) (format-time-string "%FT%TZ" (- now ago) t))))
    (list
     `((id . "hw-attempts") (status . "in_progress") (issue_type . "task")
       (created_at . ,(funcall ts 9000))
       (metadata . ((gc.kind . "workflow")
                    (gc.formula_name . "build-basic"))))
     `((id . "hw-review") (status . "in_progress")
       (updated_at . ,(funcall ts 30))
       (metadata . ((gc.root_bead_id . "hw-attempts")
                    (gc.step_ref . "build-basic.review")
                    (gc.kind . "ralph")
                    (gc.attempt . "3"))))
     `((id . "hw-a1") (status . "closed")
       (assignee . "gc__run-operator-ec-a1")
       ;; A healthy attempt's close reason must not read as a failure.
       (close_reason . "passed with notes")
       (created_at . ,(funcall ts 9000))
       (started_at . ,(funcall ts 9000))
       (closed_at . ,(funcall ts 7200))
       (metadata . ((gc.root_bead_id . "hw-attempts")
                    (gc.step_ref . "review.iteration.1")
                    (gc.logical_bead_id . "hw-review")
                    (gc.attempt . "1")
                    (gc.outcome . "pass"))))
     `((id . "hw-a2") (status . "closed")
       (assignee . "gc__implementer-1-ec-a2")
       (created_at . ,(funcall ts 5400))
       (started_at . ,(funcall ts 5400))
       (closed_at . ,(funcall ts 3600))
       (metadata . ((gc.root_bead_id . "hw-attempts")
                    (gc.step_ref . "review.iteration.2")
                    (gc.logical_bead_id . "hw-review")
                    (gc.attempt . "2")
                    (gc.outcome . "fail")
                    (gc.failure_class . "hard")
                    (gc.failure_reason . "control_dispatch_error"))))
     `((id . "hw-a3") (status . "closed")
       (assignee . "gc__implementer-2-ec-a3")
       (created_at . ,(funcall ts 1860))
       (started_at . ,(funcall ts 1860))
       (closed_at . ,(funcall ts 60))
       (metadata . ((gc.root_bead_id . "hw-attempts")
                    (gc.step_ref . "review.iteration.3")
                    (gc.logical_bead_id . "hw-review")
                    (gc.attempt . "3")
                    (gc.outcome . "pass"))))
     ;; A nested formula step below an iteration has two extra path
     ;; segments (`review.iteration.2.review.acceptance-review'), so it
     ;; must never be mistaken for an attempt.
     `((id . "hw-nested") (status . "closed")
       (closed_at . ,(funcall ts 3500))
       (metadata . ((gc.root_bead_id . "hw-attempts")
                    (gc.step_ref . "review.iteration.2.review.acceptance-review")
                    (gc.attempt . "1")
                    (gc.outcome . "pass"))))
     `((id . "hw-other") (status . "open")
       (metadata . ((gc.root_bead_id . "hw-attempts")
                    (gc.step_ref . "build-basic.prepare")))))))

(defun gascity-runs-test--attempt-sessions ()
  "Return the live `session list' rows, one per attempt worker."
  [((id . "ec-a1")
    (agent_name . "gascity.el/gc.run-operator-1")
    (state . "active")
    (session_name . "gc__run-operator-ec-a1"))
   ((id . "ec-a2")
    (agent_name . "gascity.el/gc.implementer-1")
    (state . "active")
    (session_name . "gc__implementer-1-ec-a2"))
   ((id . "ec-a3")
    (agent_name . "gascity.el/gc.implementer-2")
    (state . "active")
    (session_name . "gc__implementer-2-ec-a3"))])

(ert-deftest gascity-test-run-attempt-history ()
  "A step's drawer stacks one attempt row per iteration/attempt bead,
oldest first: number, outcome, live worker, relative time and
`class: reason' (`(none)' when healthy).  Nested formula steps below an
iteration are not attempts, and no row exceeds the dashboard width."
  (let* ((now (float (floor (float-time))))
         (beads (gascity-runs-test--attempts-run now))
         (step (seq-find (lambda (b) (equal (alist-get 'id b) "hw-review"))
                         beads))
         (ctx (gascity-runs-test--inspector-ctx
               beads "hw-attempts" :now now
               :sessions (gascity-runs-test--attempt-sessions)))
         (attempts (gascity-run--attempt-beads step ctx))
         (lines (gascity-run--attempt-lines step ctx))
         (rows (mapcar #'substring-no-properties (cdr lines))))
    (should (equal (mapcar (lambda (b) (alist-get 'id b)) attempts)
                   '("hw-a1" "hw-a2" "hw-a3")))
    (should (equal (substring-no-properties (car lines)) "attempts"))
    (should (equal rows
                   '("  1   pass      ● run-operator-1      took 30m (none)"
                     "  2   fail      ● implementer-1       took 30m hard: control_dispa…"
                     "  3   pass      ● implementer-2       took 30m (none)")))
    (should (seq-every-p (lambda (row) (<= (string-width row) 68)) rows))
    ;; Without a live-session payload the rows name the assignee's role
    ;; and carry no liveness glyph.
    (let ((cold (gascity-run--attempt-lines
                 step (gascity-runs-test--inspector-ctx
                       beads "hw-attempts" :now now))))
      (should-not (string-match-p "[●○]"
                                  (gascity-runs-test--text cold))))))

(ert-deftest gascity-test-run-attempt-history-drawer ()
  "The drawer places the attempt block after its attempt line and before
its worker, keeping the step line and collapsed row shape unchanged."
  (let* ((now (float (floor (float-time))))
         (beads (gascity-runs-test--attempts-run now))
         (step (seq-find (lambda (b) (equal (alist-get 'id b) "hw-review"))
                         beads))
         (ctx (gascity-runs-test--inspector-ctx
               beads "hw-attempts" :now now
               :sessions (gascity-runs-test--attempt-sessions)))
         (drawer (gascity-run--step-drawer step nil ctx))
         (text (gascity-runs-test--text drawer)))
    (should (equal (substring-no-properties (nth 0 drawer))
                   "step     build-basic.review  hw-review  in_progress"))
    ;; Step line, the step's own attempt line, then the stacked block.
    (should (equal (substring-no-properties (nth 1 drawer)) "attempt  3"))
    (should (equal
             (mapcar #'substring-no-properties (seq-take (seq-drop drawer 3) 4))
             '("attempts"
               "  1   pass      ● run-operator-1      took 30m (none)"
               "  2   fail      ● implementer-1       took 30m hard: control_dispa…"
               "  3   pass      ● implementer-2       took 30m (none)")))
    (should (string-prefix-p "worker   " (substring-no-properties
                                          (nth 7 drawer))))
    (should (string-prefix-p "failure  " (substring-no-properties
                                          (car (last drawer)))))
    (should (string-suffix-p "hard: control_dispatch_error" text))))

(ert-deftest gascity-test-run-attempt-failure-help-echo ()
  "An attempt row's failure cell keeps its 20 columns, and the full
class/reason rides in help-echo when it is cut (REQ-003 regression)."
  (let* ((now (float (floor (float-time))))
         (beads (gascity-runs-test--attempts-run now))
         (attempt (seq-find (lambda (b) (equal (alist-get 'id b) "hw-a2")) beads))
         (ctx (gascity-runs-test--inspector-ctx
               beads "hw-attempts" :now now
               :sessions (gascity-runs-test--attempt-sessions)))
         (line (gascity-run--attempt-line attempt ctx))
         (cell (substring line (string-match "hard:" line))))
    (should (= (string-width (substring-no-properties cell))
               (alist-get 'failure gascity-run--attempt-widths)))
    (should (equal (get-text-property 0 'help-echo cell)
                   "hard: control_dispatch_error"))))

(ert-deftest gascity-test-run-attempt-history-nested ()
  "A nested loop's iteration is found by `gc.logical_bead_id' alone.
The be-52m5 fixture's review step (be-mqhp) and its iteration be-wki0
are unlinked once the iteration's `gc.step_ref' is absent, so only the
logical link can find it; the review steps beneath the iteration are
never attempts of the loop above them."
  (let* ((beads (mapcar (lambda (b)
                          (if (equal (alist-get 'id b) "be-wki0")
                              (let ((copy (copy-tree b)))
                                (setf (alist-get 'metadata copy)
                                      (assq-delete-all
                                       'gc.step_ref (alist-get 'metadata copy)))
                                copy)
                            b))
                        (gascity-runs-test--fixture-beads)))
         (step (seq-find (lambda (b) (equal (alist-get 'id b) "be-mqhp")) beads))
         (ctx (gascity-runs-test--inspector-ctx beads "be-52m5"))
         (attempts (gascity-run--attempt-beads step ctx)))
    (should (equal (mapcar (lambda (b) (alist-get 'id b)) attempts)
                   '("be-wki0")))
    (should (string-match-p "1   skipped"
                            (gascity-runs-test--text
                             (gascity-run--attempt-lines step ctx))))
    ;; The nested loop's own iteration is the loop's only attempt, not
    ;; every review step beneath it.
    (let* ((loop (seq-find (lambda (b) (equal (alist-get 'id b) "be-1bn")) beads))
           (loop-ctx (gascity-runs-test--inspector-ctx beads "be-bn2")))
      (should (equal (mapcar (lambda (b) (alist-get 'id b))
                             (gascity-run--attempt-beads loop loop-ctx))
                     '("be-5v6"))))))

(ert-deftest gascity-test-run-latest-attempt-child ()
  "An `.attempt.N' worker bead is the latest iteration of its step.
mol-scoped-work's implement step carries an attempt bead instead of a
loop iteration; timing and the session join must use it (guix-city
dogfood, ga-69xc3)."
  (let* ((step '((id . "rn-vct") (status . "open")))
         (attempt '((id . "rn-5fd") (status . "in_progress")
                    (metadata . ((gc.attempt . "1")
                                 (gc.step_ref .
                                  "mol-scoped-work.implement.attempt.1")))))
         (node (list :bead step :path "implement"
                     :children
                     (list (list :bead attempt :path "implement.attempt.1"
                                 :children nil)))))
    (let ((latest (gascity-run--latest-iteration node)))
      (should latest)
      (should (equal (alist-get 'id (plist-get latest :bead)) "rn-5fd")))))

(ert-deftest gascity-test-runs-run-on-line-skips-leading-padding ()
  "RET resolves a run card from point at the line start after `n'/`p'."
  (with-temp-buffer
    (insert "  ")
    (let ((beg (point)))
      (insert "run-card")
      (put-text-property beg (point) 'gascity-run-rig "beads.el")
      (put-text-property beg (point) 'gascity-bead "be-52m5"))
    (goto-char (point-min))
    (should (equal (gascity-runs--run-on-line) '("be-52m5" . "beads.el")))
    (goto-char (point-max))
    (should (equal (gascity-runs--run-on-line) '("be-52m5" . "beads.el")))))

(ert-deftest gascity-test-run-attempt-history-empty ()
  "A step with no iteration beads renders no attempt rows and no
`attempts' heading; the rest of the drawer is unchanged."
  (let* ((beads (gascity-runs-test--fixture-beads))
         (step (seq-find (lambda (b) (equal (alist-get 'id b) "be-5aht")) beads))
         (ctx (gascity-runs-test--inspector-ctx beads "be-52m5"))
         (drawer (gascity-run--step-drawer step nil ctx)))
    (should (null (gascity-run--attempt-beads step ctx)))
    (should (null (gascity-run--attempt-lines step ctx)))
    (should-not (string-match-p "attempts" (gascity-runs-test--text drawer)))
    (should (string-prefix-p "step     build-basic.prepare  be-5aht  closed"
                             (car drawer)))))

;;; Member rows (run-view-v3 §E2, REQ-007)

(defun gascity-runs-test--member-beads (state)
  "Return the fixture with its drain-member run be-qrpg in STATE.
STATE `live' makes be-qrpg and its implement step in progress;
`failed' closes be-qrpg and fails its implement step with class
`hard' and reason `member_failed'; `done' leaves the fixture alone."
  (mapcar
   (lambda (bead)
     (let ((id (alist-get 'id bead))
           (meta (alist-get 'metadata bead)))
       (pcase (cons state id)
         (`(live . "be-qrpg")
          (append `((status . "in_progress")
                    (metadata . ,(cons '(gc.outcome . nil) meta)))
                  bead))
         (`(live . "be-3rij")
          (append `((status . "in_progress")
                    (assignee . "gc__implementation-worker-ec-7a34")
                    (updated_at . ,(gascity-runs-test--ts 60))
                    (metadata . ,(cons '(gc.outcome . nil) meta)))
                  bead))
         (`(failed . "be-qrpg")
          (append `((status . "closed")
                    (metadata . ,(cons '(gc.outcome . "fail") meta)))
                  bead))
         (`(failed . "be-3rij")
          (append `((status . "closed")
                    (metadata . ,(append '((gc.outcome . "fail")
                                           (gc.failure_class . "hard")
                                           (gc.failure_reason . "member_failed"))
                                         meta)))
                  bead))
         (`(failed . "be-ab44")
          ;; The step's latest iteration is what the ladder reads, so it
          ;; must fail too for the member to read failed.
          (append `((status . "closed")
                    (metadata . ,(append '((gc.outcome . "fail")
                                           (gc.failure_class . "hard")
                                           (gc.failure_reason . "member_failed"))
                                         meta)))
                  bead))
         (_ bead))))
   (gascity-runs-test--fixture-beads)))

(defun gascity-runs-test--long-member-beads ()
  "Return the failed member fixture with a long failure reason."
  (mapcar
   (lambda (bead)
     (if (member (alist-get 'id bead) '("be-qrpg" "be-3rij" "be-ab44"))
         (let ((copy (copy-tree bead)))
           (setf (alist-get 'metadata copy)
                 (append `((gc.failure_reason . ,gascity-runs-test--long-reason))
                         (assq-delete-all 'gc.failure_reason
                                          (alist-get 'metadata copy))))
           copy)
       bead))
   (gascity-runs-test--member-beads 'failed)))

(defun gascity-runs-test--failure-block-text (lines)
  "Return the joined text of the `failure  ' rows in drawer LINES.
The rows are the line starting `failure  ' and the continuation rows
aligned under its value; the leading label/indent is dropped."
  (let* ((prefix "failure  ")
         (indent (make-string (length prefix) ?\s))
         (start (cl-position-if (lambda (l)
                                      (string-prefix-p prefix
                                                       (substring-no-properties l)))
                                lines)))
    (when start
      (let ((values (list (substring (nth start lines) (length prefix))))
            (rest (nthcdr (1+ start) lines)))
        (while (and rest
                    (string-prefix-p indent (substring-no-properties (car rest))))
          (setq values (append values
                               (list (substring (car rest) (length indent))))
                rest (cdr rest)))
        (string-join (mapcar (lambda (v) (string-trim (substring-no-properties v)))
                             values)
                     " ")))))

(ert-deftest gascity-test-run-drawer-failure-wraps-full-reason ()
  "The step and drain-member drawers wrap a long failure into several
lines inside the drawer width, so the whole class and reason are
readable in the buffer, and every line keeps the full text in
`help-echo' (REQ-003, ec-elkm5.8)."
  (let* ((step-reason gascity-runs-test--long-reason)
         (root `((id . "hw-long") (status . "in_progress")
                 (metadata . ((gc.kind . "workflow")
                              (gc.formula_name . "build-basic")))))
         (step `((id . "hw-long-step") (status . "closed")
                  (metadata . ((gc.root_bead_id . "hw-long")
                               (gc.step_ref . "build-basic.review")
                               (gc.outcome . "fail")
                               (gc.failure_class . "control_dispatch_error")
                               (gc.failure_reason . ,step-reason)))))
         (ctx (gascity-runs-test--inspector-ctx (list root step) "hw-long"))
         (full (concat "control_dispatch_error: " step-reason))
         (rows (gascity-run--failure-line full))
         (drawer (gascity-run--step-drawer step nil ctx)))
    ;; The drawer's failure rows are the wrapped lines, not one clipped row.
    (should (> (length rows) 1))
    (should (equal (gascity-runs-test--failure-block-text drawer) full))
    (should (string-prefix-p "failure  " (substring-no-properties (car rows))))
    (dolist (line rows)
      (should (<= (+ 4 (string-width line)) gascity-dashboard--width))
      (should-not (string-match-p "…" (substring-no-properties line)))
      (should (equal (get-text-property 0 'help-echo line) full))))
  (let* ((beads (gascity-runs-test--long-member-beads))
         (ctx (gascity-runs-test--inspector-ctx beads "be-bn2"))
         (member (seq-find (lambda (b) (equal (alist-get 'id b) "be-qrpg"))
                           beads))
         (lines (gascity-run--member-drawer member (plist-get ctx :index) ctx))
         (text (gascity-runs-test--failure-block-text lines))
         (failure-rows (seq-filter
                        (lambda (l)
                          (and (>= (string-width l) (length "failure  "))
                               (string-prefix-p "failure  "
                                                (substring-no-properties l))))
                        lines)))
    (should text)
    (should (string-suffix-p gascity-runs-test--long-reason text))
    (should (> (length failure-rows) 0))
    (dolist (line lines)
      (should (<= (+ 4 (string-width line)) gascity-dashboard--width)))
    (should (equal (get-text-property 0 'help-echo (car failure-rows))
                   text))))

(ert-deftest gascity-test-run-member-inspect ()
  "`I' on a `└ …' drain-member row opens the member's own drawer, for a
live and a closed member, instead of reporting \"No step here\"."
  (dolist (state '(live done))
    (gascity-runs-test--with-detail (gascity-runs-test--member-beads state)
        "be-bn2"
      (goto-char (point-min))
      (should (re-search-forward "└ .*be-qrpg" nil t))
      (gascity-run-inspect)
      (let ((text (buffer-string)))
        (should (string-match-p "│ root     be-qrpg" text))
        (should (string-match-p "│ formula  do-work  [0-9]+/[0-9]+" text))
        (should (string-match-p "│ failure  " text))
        (should (string-match-p "│ RET run" text)))
      ;; Toggling again closes it.
      (gascity-run-inspect)
      (should-not (string-match-p "│ root     be-qrpg" (buffer-string)))
      ;; RET still drills into the member's run detail.
      (let (opened)
        (cl-letf (((symbol-function 'gascity-run-show)
                   (lambda (run &optional _convoy rig)
                     (setq opened (list run rig)))))
          (gascity-run-activate))
        (should (equal (car opened) "be-qrpg"))
        (should (equal (cadr opened) "beads.el"))))))

(ert-deftest gascity-test-run-member-copy ()
  "`w' on a `└ …' member row copies the member's root bead id."
  (dolist (state '(live done))
    (gascity-runs-test--with-detail (gascity-runs-test--member-beads state)
        "be-bn2"
      (let (copied)
        (cl-letf (((symbol-function 'kill-new)
                   (lambda (s &optional _replace) (setq copied s))))
          (goto-char (point-min))
          (should (re-search-forward "└ .*be-qrpg" nil t))
          (gascity-run-copy-id)
          (should (equal copied "be-qrpg")))))))

(ert-deftest gascity-test-run-member-diagnose ()
  "`!' on a member row echoes the member's own failed step and class;
a healthy member is a clear user-error.  Point and the buffer stay put
in both cases."
  (gascity-runs-test--with-detail (gascity-runs-test--member-beads 'failed)
      "be-bn2"
    (goto-char (point-min))
    (should (re-search-forward "└ .*be-qrpg" nil t))
    (let ((pos (point)) (text (buffer-string)) (shown nil))
      (cl-letf (((symbol-function 'message)
                 (lambda (format-string &rest args)
                   (setq shown (apply #'format format-string args)))))
        (gascity-run-diagnose))
      (should (string-match-p "do-work\\.implement" shown))
      (should (string-match-p "hard: member_failed" shown))
      (should (= (point) pos))
      (should (equal (buffer-string) text)))))

(ert-deftest gascity-test-run-member-diagnose-healthy ()
  "`!' on a healthy member row says there is no failed step, without
opening a buffer or moving point."
  (gascity-runs-test--with-detail (gascity-runs-test--member-beads 'live)
      "be-bn2"
    (goto-char (point-min))
    (should (re-search-forward "└ .*be-qrpg" nil t))
    (let ((pos (point)))
      (should-error (gascity-run-diagnose) :type 'user-error)
      (should (= (point) pos)))))

;;; Inspector actions (run-view-v2 §3)

(ert-deftest gascity-test-run-detail-copy-id ()
  "`w' copies the bead id at point: the step's on a step row and the
iteration's on the drawer's iteration line."
  (gascity-runs-test--with-detail (gascity-runs-test--fixture-beads) "be-bn2"
    (let (copied)
      (cl-letf (((symbol-function 'kill-new)
                 (lambda (s &optional _replace) (setq copied s))))
        (gascity-runs-test--expand-machinery)
        (goto-char (point-min))
        (re-search-forward "^  ▾ review")
        (gascity-run-copy-id)
        (should (equal copied "be-fkq"))
        ;; The requirements row shows `iter 1'; its drawer names the
        ;; iteration bead, and w there copies that id.
        (goto-char (point-min))
        (re-search-forward "^  ◆ requirements")
        (gascity-thing-toggle)
        (goto-char (point-min))
        (re-search-forward "attempt  1 · iteration bead be-59r")
        (gascity-run-copy-id)
        (should (equal copied "be-59r"))))))

(ert-deftest gascity-test-run-detail-inspect-toggles-drawer ()
  "`I' opens the inspector for a leaf step and for a fold row (without
changing the fold), closes it again, and refuses a stage header."
  (gascity-runs-test--with-detail (gascity-runs-test--fixture-beads) "be-bn2"
    (gascity-runs-test--expand-machinery)
    (goto-char (point-min))
    (re-search-forward "^  ◆ prepare")
    (gascity-run-inspect)
    (should (string-match-p "│ step     build-basic.prepare  be-e29"
                            (buffer-string)))
    (gascity-run-inspect)
    (should-not (string-match-p "│ step     build-basic.prepare"
                                (buffer-string)))
    ;; A fold row: I opens its inspector while its children keep their
    ;; own fold state.
    (goto-char (point-min))
    (re-search-forward "^  ▾ review")
    (gascity-run-inspect)
    (let ((text (buffer-string)))
      (should (string-match-p "│ step     build-basic.review  be-fkq" text))
      (should (string-match-p "^    ▾ build-basic-review-loop" text)))
    (gascity-run-inspect)
    (should-not (string-match-p "│ step     build-basic.review" (buffer-string)))
    ;; A section header is not a step.
    (goto-char (point-min))
    (re-search-forward "^Machinery")
    (should-error (gascity-run-inspect) :type 'user-error)))

(ert-deftest gascity-test-run-detail-diagnose-reveals-machinery ()
  "`!' expands the folded Machinery section, moves point to the failed
step's row and echoes the ref, class and reason."
  (gascity-runs-test--with-detail (gascity-runs-test--fixture-beads) "be-bn2"
    (should (string-match-p "^▸ Machinery" (buffer-string)))
    (let (shown)
      (cl-letf (((symbol-function 'message)
                 (lambda (format-string &rest args)
                   (setq shown (apply #'format format-string args)))))
        (gascity-run-diagnose))
      (should (string-match-p "^Machinery" (buffer-string)))
      (should (equal (get-text-property (point) 'gascity-bead) "be-fkq"))
      (should (string-match-p
               "✕ build-basic\\.review  hard: control_dispatch_error" shown)))))

(ert-deftest gascity-test-run-detail-diagnose-falls-back-to-top ()
  "When the failed row cannot be located `!' lands at the top of the
buffer instead of failing silently."
  (gascity-runs-test--with-detail (gascity-runs-test--fixture-beads) "be-bn2"
    (cl-letf (((symbol-function 'gascity-runs-failed-step)
               (lambda (&rest _)
                 '(:name "review" :id "be-gone" :ref "build-basic.review"))))
      (gascity-run-diagnose))
    (should (= (point) (point-min)))))

(ert-deftest gascity-test-run-detail-diagnose-expands-folded-ancestors ()
  "`!' re-opens a folded loop above the failed bead before landing on it."
  (gascity-runs-test--with-detail (gascity-runs-test--fixture-beads) "be-bn2"
    (gascity-runs-test--expand-machinery)
    ;; Fold the failing loop: its nested rows disappear.
    (goto-char (point-min))
    (re-search-forward "^    ▾ build-basic-review-loop")
    (gascity-thing-toggle)
    (should (string-match-p "^    ▸ build-basic-review-loop" (buffer-string)))
    ;; The collapsed fold row still names its own bead; its child row is
    ;; what disappears.
    (should-not (string-match-p "be-5v6" (buffer-string)))
    (cl-letf (((symbol-function 'gascity-runs-failed-step)
               (lambda (&rest _)
                 '(:name "review" :id "be-1bn"
                   :ref "build-basic.review.build-basic-review-loop"
                   :class "hard" :reason "control_dispatch_error"))))
      (gascity-run-diagnose))
    (should (string-match-p "^    ▾ build-basic-review-loop" (buffer-string)))
    (should (equal (get-text-property (point) 'gascity-bead) "be-1bn"))))

(ert-deftest gascity-test-run-detail-diagnose-without-failure ()
  "A healthy run has no failed step to jump to."
  (gascity-runs-test--with-detail (gascity-runs-test--fixture-beads) "be-qrpg"
    (should-error (gascity-run-diagnose) :type 'user-error)))

(ert-deftest gascity-test-run-detail-drawer-targets-resolve ()
  "Drawer bead, artifact and worker lines carry the row's identity
properties, so RET/i/v/t resolve from the drawer without new commands."
  (gascity-runs-test--with-detail (gascity-runs-test--active-beads) "be-52m5"
    (let (opened visited detail)
      (cl-letf (((symbol-function 'gascity-beads--show-in-store)
                 (lambda (id _store) (setq opened id)))
                ((symbol-function 'gascity-beads--rig-store-cached)
                 (lambda (rig) (concat "/stores/" rig "/")))
                ((symbol-function 'find-file)
                 (lambda (file &rest _) (setq visited file)))
                ((symbol-function 'file-exists-p) (lambda (&rest _) t))
                ((symbol-function 'gascity-polecat-detail-at-point)
                 (lambda () (interactive)
                   (setq detail (gascity-agent-name (gascity-agent-at-point))))))
        (goto-char (point-min))
        (re-search-forward "^  ⬣ requirements")
        (gascity-thing-toggle)
        ;; The step line's bead is the step.
        (goto-char (point-min))
        (re-search-forward "│ step     build-basic.requirements  be-fy7m")
        (gascity-run-activate)
        (should (equal opened "be-fy7m"))
        ;; The attempt line names the iteration bead, and RET at the end
        ;; of that line still resolves it.
        (goto-char (point-min))
        (re-search-forward "iteration bead be-bcb5")
        (gascity-run-activate)
        (should (equal opened "be-bcb5"))
        ;; The artifact label visits its file.
        (goto-char (point-min))
        (re-search-forward "decomposition\\.md (missing)")
        (goto-char (match-beginning 0))
        (gascity-run-activate)
        (should (string-suffix-p "decomposition.md" visited))
        ;; The worker line reaches the live assignee.
        (goto-char (point-min))
        (re-search-forward "│ worker   gc__requirements-planner-ec-fl8o")
        (gascity-runs-agent-detail)
        (should (equal detail "beads.el/gc.requirements-planner-1"))
        ;; `v' peeks the session id gc accepts, not the qualified agent
        ;; name (a pool worker's agent name is not a session id).  `t'
        ;; already attaches by session name; both resolve the same id.
        (let (peeked)
          (cl-letf (((symbol-function 'gascity-session-peek--show)
                     (lambda (target _lines) (setq peeked target))))
            (goto-char (point-min))
            (re-search-forward "│ worker   gc__requirements-planner-ec-fl8o")
            (gascity-runs-agent-peek))
          (should (equal peeked "gc__requirements-planner-ec-fl8o")))
        (let (attached)
          (cl-letf (((symbol-function 'gascity-terminal-attach-tmux)
                     (lambda (session &rest _) (setq attached session))))
            (goto-char (point-min))
            (re-search-forward "│ worker   gc__requirements-planner-ec-fl8o")
            (gascity-runs-agent-tmux))
          (should (equal attached "gc__requirements-planner-ec-fl8o")))))))

;;; Web handoff (run-view-v3 §C, REQ-004)

(ert-deftest gascity-test-run-web-url ()
  "The run's web URL is the verified route under the configured base.
Trailing slashes are trimmed, both path segments are percent-encoded,
and no scope query is fabricated: the web app appends it only when the
scope resolves."
  (should (equal (gascity-run-web-url "be-52m5" "emacs-city"
                                      "http://127.0.0.1:8372")
                 "http://127.0.0.1:8372/city/emacs-city/runs/be-52m5"))
  ;; A trailing slash (or several) never doubles the separator.
  (should (equal (gascity-run-web-url "be-52m5" "emacs-city"
                                      "http://127.0.0.1:8372//")
                 "http://127.0.0.1:8372/city/emacs-city/runs/be-52m5"))
  ;; Both segments are URL-hexified, so a space or slash cannot escape
  ;; its path segment.
  (should (equal (gascity-run-web-url "be 52/5" "emacs city"
                                      "http://127.0.0.1:8372")
                 "http://127.0.0.1:8372/city/emacs%20city/runs/be%2052%2F5"))
  ;; The base defaults to the defcustom.
  (let ((gascity-dashboard-url "http://127.0.0.1:8372"))
    (let ((url (gascity-run-web-url "be-52m5" "emacs-city")))
      (should (equal url
                     "http://127.0.0.1:8372/city/emacs-city/runs/be-52m5"))
      (should-not (string-match-p "\\?" url)))))

(ert-deftest gascity-test-run-web-url-browse-and-copy ()
  "`B' opens the run in the browser and `Y' copies the same URL."
  (let ((gascity-dashboard-url "http://127.0.0.1:8372")
        (browsed nil) (copied nil) (shown nil))
    (gascity-runs-test--with-detail (gascity-runs-test--fixture-beads) "be-bn2"
      (setq gascity-run--city "emacs-city")
      (cl-letf (((symbol-function 'browse-url)
                 (lambda (url &rest _) (setq browsed url)))
                ((symbol-function 'kill-new)
                 (lambda (string &optional _replace) (setq copied string)))
                ((symbol-function 'message)
                 (lambda (format-string &rest args)
                   (setq shown (apply #'format format-string args)))))
        (gascity-run-browse-url)
        (should (equal browsed
                       "http://127.0.0.1:8372/city/emacs-city/runs/be-bn2"))
        (should (equal shown browsed))
        (setq browsed nil)
        (gascity-run-copy-url)
        (should-not browsed)
        (should (equal copied
                       "http://127.0.0.1:8372/city/emacs-city/runs/be-bn2"))
        (should (equal shown (concat "Copied " copied)))))))

(ert-deftest gascity-test-run-web-url-absent ()
  "With no configured dashboard the builder is nil and `B'/`Y' only say
how to configure it: nothing is browsed and nothing is copied."
  (let ((gascity-dashboard-url nil))
    (should-not (gascity-run-web-url "be-52m5" "emacs-city"))
    (should-not (gascity-run-web-url "be-52m5" "emacs-city" ""))
    (should-not (gascity-run-web-url "be-52m5" "emacs-city" "//"))
    (should-not (gascity-run-web-url nil "emacs-city" "http://127.0.0.1:8372"))
    (should-not (gascity-run-web-url "be-52m5" "" "http://127.0.0.1:8372")))
  (let ((browsed nil) (copied nil) (messages nil))
    (gascity-runs-test--with-detail (gascity-runs-test--fixture-beads) "be-bn2"
      (setq gascity-run--city "emacs-city")
      (cl-letf (((symbol-function 'browse-url)
                 (lambda (&rest _) (setq browsed t)))
                ((symbol-function 'kill-new)
                 (lambda (&rest _) (setq copied t)))
                ((symbol-function 'message)
                 (lambda (format-string &rest args)
                   (push (apply #'format format-string args) messages))))
        (gascity-run-browse-url)
        (gascity-run-copy-url)
        (should-not browsed)
        (should-not copied)
        (should (equal messages
                       '("No dashboard URL configured; set gascity-dashboard-url"
                         "No dashboard URL configured; set gascity-dashboard-url")))))))

;;; Render guard (§8.3 R2, §8.4)

(ert-deftest gascity-test-runs-render-remote-is-io-free ()
  "Rendering Runs (with history and drawers) and the run detail on a
remote city touches no file: every read is served, the render is pure."
  (gascity-test-ensure-mock-method)
  (let ((gascity-store-synchronous-delivery t)
        (tramp-verbose 0)
        (default-directory "/mock::/home/roman/emacs-city/"))
    (setf (gascity-store--host-primed
           (gascity-store--host (file-remote-p default-directory)))
          t)
    (gascity-test-with-render-guard
      (gascity-runs-test--with-view (gascity-runs-test--active-beads)
          (progn (with-current-buffer buf (gascity-runs-mode))
                 (vui-component 'gascity-runs-app :initial-filters nil))
        (should (string-match-p "^     be-52m5  build-basic" (buffer-string)))
        (gascity-runs-history)
        (goto-char (point-min))
        (re-search-forward "^     be-52m5  build-basic")
        (gascity-thing-toggle)
        (should (string-match-p "│ ◆ prepare" (buffer-string))))
      (gascity-runs-test--with-detail (gascity-runs-test--fixture-beads) "be-bn2"
        (should (string-match-p "^Work  9/10 steps · 1/1 deliverables · 0 in flight · 1 failed · 45 beads" (buffer-string)))
        (gascity-run-toggle-control)
        (goto-char (point-min))
        (re-search-forward "^  ◆ prepare")
        (gascity-thing-toggle))
      (should (null gascity-test-render-guard-violations)))))

;;; Live deltas and last update (run-view-v3 §D, REQ-005)

(defun gascity-runs-test--changed-lines ()
  "Return the buffer lines carrying the `gascity-changed' face."
  (let (lines)
    (save-excursion
      (goto-char (point-min))
      (while (not (eobp))
        (let ((end (line-end-position))
              (p (point))
              (found nil))
          (while (< p end)
            (when (memq 'gascity-changed
                        (ensure-list (get-text-property p 'face)))
              (setq found t))
            (setq p (1+ p)))
          (when found
            (push (buffer-substring-no-properties (point) end) lines)))
        (forward-line 1)))
    (nreverse lines)))

(defun gascity-runs-test--stamp ()
  "Return the buffer's `updated HH:MM:SS' stamp, or nil."
  (save-excursion
    (goto-char (point-min))
    (when (re-search-forward "updated [0-9][0-9]:[0-9][0-9]:[0-9][0-9]" nil t)
      (match-string-no-properties 0))))

(defun gascity-runs-test--sessions-with-agent (agent)
  "Return a `session list' payload naming the requirements planner AGENT."
  `((sessions . [((id . "ec-fl8o")
                  (agent_name . ,agent)
                  (state . "active")
                  (session_name . "gc__requirements-planner-ec-fl8o")
                  (work_dir . "/home/roman/workspace/beads.el"))])))

(defun gascity-runs-test--close-step (beads step-ref)
  "Return BEADS with the step STEP-REF closed as passed."
  (mapcar (lambda (b)
            (if (equal (alist-get 'gc.step_ref (alist-get 'metadata b)) step-ref)
                (append `((status . "closed")
                          (closed_at . ,(gascity-runs-test--ts 60))
                          (metadata . ,(cons '(gc.outcome . "pass")
                                             (alist-get 'metadata b))))
                        b)
              b))
          beads))

(ert-deftest gascity-test-run-delta-first-paint ()
  "First paint marks no row and shows no `updated' stamp."
  (let ((gascity-store-synchronous-delivery t)
        (gascity-runs-test--served nil))
    (gascity-runs-test--with-detail (gascity-runs-test--active-beads) "be-52m5"
      (should-not (gascity-runs-test--changed-lines))
      (should-not (gascity-runs-test--stamp)))))

(ert-deftest gascity-test-run-delta-refresh ()
  "A delivery that changes a worker marks exactly that row, stamps the
section, and keeps point and folds."
  (let ((gascity-store-synchronous-delivery t)
        (gascity-runs-test--served nil))
    (gascity-runs-test--with-detail (gascity-runs-test--active-beads) "be-52m5"
      (goto-char (point-min))
      (re-search-forward "^  ▸ review")
      (gascity-thing-toggle)
      (should (string-match-p "^  ▾ review" (buffer-string)))
      (goto-char (point-min))
      (re-search-forward "^  ⬣ requirements")
      (let ((p (point)))
        (setq gascity-runs-test--served
              (list :sessions (gascity-runs-test--sessions-with-agent
                               "beads.el/gc.requirements-planner-2")))
        (gascity-run-refresh)
        (let ((lines (gascity-runs-test--changed-lines)))
          (should (= (length lines) 1))
          (should (string-match-p "requirements" (car lines)))
          ;; The wider duration cell truncates the long worker name; the
          ;; changed marker still identifies the changed worker row.
          (should (string-match-p "requirements-" (car lines))))
        (should (gascity-runs-test--stamp))
        (should (string-match-p "^  ▾ review" (buffer-string)))
        (should (string-match-p "requirements" (thing-at-point 'line t)))))))

(ert-deftest gascity-test-run-delta-noop ()
  "A second delivery with identical facts keeps the highlight and stamp."
  (let ((gascity-store-synchronous-delivery t)
        (gascity-runs-test--served nil))
    (gascity-runs-test--with-detail (gascity-runs-test--active-beads) "be-52m5"
      (setq gascity-runs-test--served
            (list :sessions (gascity-runs-test--sessions-with-agent
                             "beads.el/gc.requirements-planner-2")))
      (gascity-run-refresh)
      (let ((lines (gascity-runs-test--changed-lines))
            (stamp (gascity-runs-test--stamp)))
        (should (= (length lines) 1))
        (should stamp)
        ;; A no-op delivery: the same facts leave text and stamp untouched.
        (gascity-run-refresh)
        (should (equal (gascity-runs-test--changed-lines) lines))
        (should (equal (gascity-runs-test--stamp) stamp))))))

(ert-deftest gascity-test-run-delta-timestamp ()
  "The stamp is the delivery's :updated-at; nil and 0 omit it."
  (let* ((beads (gascity-runs-test--active-beads))
         (base (gascity-runs-test--inspector-ctx beads "be-52m5"))
         (stamped (gascity-runs-test--text
                   (gascity-run-lines (plist-put (copy-sequence base)
                                                 :last-update 1793882386))))
         (none (gascity-runs-test--text
                (gascity-run-lines (plist-put (copy-sequence base)
                                              :last-update nil))))
         (zero (gascity-runs-test--text
                (gascity-run-lines (plist-put (copy-sequence base)
                                              :last-update 0)))))
    (should (string-match-p
             (concat "^Work +1/10 steps · 1 in flight · 0 failed · 37 beads · updated "
                     (format-time-string "%H:%M:%S" 1793882386))
             stamped))
    (should-not (string-match-p "updated" none))
    (should-not (string-match-p "updated" zero))))

(ert-deftest gascity-test-runs-delta ()
  "First paint is clean; a changed progress highlights that card's cells."
  (let ((gascity-store-synchronous-delivery t)
        (gascity-runs-test--served nil))
    (gascity-runs-test--with-view (gascity-runs-test--active-beads)
        (progn (with-current-buffer buf (gascity-runs-mode))
               (vui-component 'gascity-runs-app :initial-filters nil))
      (should-not (gascity-runs-test--changed-lines))
      (should-not (gascity-runs-test--stamp))
      (setq gascity-runs-test--served
            (list :beads (gascity-runs-test--close-step
                          (gascity-runs-test--active-beads)
                          "build-basic.plan")))
      (gascity-runs-refresh)
      (let ((lines (gascity-runs-test--changed-lines)))
        ;; All three lines of the changed card: its state glyph, its
        ;; progress cell and its worker cell.
        (should (= (length lines) 3))
        (should (seq-some (lambda (l) (string-match-p "be-52m5" l)) lines))
        (should (seq-some (lambda (l) (string-match-p "2/10" l)) lines)))
      (should (gascity-runs-test--stamp)))))

(provide 'gascity-runs-test)
;;; gascity-runs-test.el ends here
