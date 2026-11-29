;;; gascity-cockpit-test.el --- ERT tests for the dashboard-v3 cockpit -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; This file is part of gascity.el.

;;; Commentary:

;; Tests for dashboard-v3 phases P0 (hygiene) and P2 (the cockpit):
;; the shared visual language (`gascity-ui'), the §5.5 filter menus,
;; and the cockpit's pure selectors and rendering.  Pure tests stub the
;; gc boundary; nothing here runs gc.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'gascity)
(require 'gascity-test-helpers)

;;; Relative times (§6.1)

(ert-deftest gascity-test-ui-relative-time ()
  "Relative times read `12s', `3m', `2h', `yesterday', `Sep 22'."
  (let ((now (gascity-ui-parse-time "2026-09-25T14:00:00Z")))
    (should (equal (gascity-ui-relative-time "2026-09-25T13:59:48Z" now) "12s"))
    (should (equal (gascity-ui-relative-time "2026-09-25T13:57:00Z" now) "3m"))
    (should (equal (gascity-ui-relative-time "2026-09-25T12:00:00+00:00" now) "2h"))
    ;; Local offsets and nanoseconds parse like UTC.
    (should (equal (gascity-ui-relative-time
                    "2026-09-25T15:30:00.293914966+02:00" now)
                   "30m"))
    (should (equal (gascity-ui-relative-time "2026-09-22T09:00:00Z" now)
                   (format-time-string "%b %e"
                                       (gascity-ui-parse-time
                                        "2026-09-22T09:00:00Z"))))
    (should (equal (gascity-ui-relative-time nil now) ""))
    (should (equal (gascity-ui-relative-time "garbage" now) ""))
    ;; ISO in help-echo.
    (should (equal (get-text-property
                    0 'help-echo (gascity-ui-time "2026-09-25T13:57:00Z" now))
                   "2026-09-25T13:57:00Z"))))

(ert-deftest gascity-test-ui-epoch-timestamps-render-unknown ()
  "gc's 1970 placeholder timestamps render as an explicit dash.
Control-dispatcher sessions carry `1970-01-01T00:04:56Z' when gc has
no real created/last-active time (ga-4mvlw.1); showing the epoch date
looks like a real but absurd time."
  (let ((now (gascity-ui-parse-time "2026-09-25T14:00:00Z"))
        (epoch "1970-01-01T00:04:56Z"))
    (should (gascity-ui-epoch-time-p epoch))
    (should-not (gascity-ui-epoch-time-p "2026-09-25T13:57:00Z"))
    (should-not (gascity-ui-epoch-time-p nil))
    (should-not (gascity-ui-epoch-time-p "garbage"))
    (should (equal (gascity-ui-relative-time epoch now) "—"))
    (should (equal (gascity-ui-time epoch now) "—"))
    (should (equal (gascity-ui-ago epoch now) "—"))
    (should (equal (gascity-ui-clock epoch) ""))))

(ert-deftest gascity-test-ui-relative-time-yesterday ()
  "A timestamp on the previous calendar day, over 24h old, is `yesterday'."
  (let* ((now (float-time (encode-time (list 0 0 23 25 9 2026 nil -1 nil))))
         (then (float-time (encode-time (list 0 0 9 24 9 2026 nil -1 nil)))))
    (should (equal (gascity-ui-relative-time (- then 3600) now) "yesterday"))))

;;; Filter menus (§5.5)

(defconst gascity-test--filter-prefixes
  '(gascity-rig-list-filter gascity-session-list-filter
    gascity-convoy-list-filter gascity-mail-inbox-filter
    gascity-order-list-filter gascity-dolt-list-filter)
  "Every tabulated view's `/' menu.")

(defun gascity-test--prefix-has-key (prefix key)
  "Return the command bound to KEY in transient PREFIX, or nil."
  (condition-case nil
      (let ((suffix (transient-get-suffix prefix key)))
        (and suffix (plist-get (cdr suffix) :command)))
    (error nil)))

(ert-deftest gascity-test-filter-menus-apply-on-change ()
  "Every list `/' menu has `-S' sort, no Apply step, `x' reset where it filters."
  (dolist (prefix gascity-test--filter-prefixes)
    (should (eq (gascity-test--prefix-has-key prefix "-S")
                'gascity-tabulated-sort-by))
    (should-not (gascity-test--prefix-has-key prefix "a"))
    (unless (eq prefix 'gascity-dolt-list-filter)
      (should (eq (gascity-test--prefix-has-key prefix "x")
                  'gascity-filter-reset)))))

(ert-deftest gascity-test-filter-letters ()
  "Filter letters follow §5.5: `-s' state, `-r' rig, `-u' unread, `-t' type."
  (should (gascity-test--prefix-has-key 'gascity-session-list-filter "-s"))
  (should (gascity-test--prefix-has-key 'gascity-session-list-filter "-r"))
  (should (gascity-test--prefix-has-key 'gascity-rig-list-filter "-s"))
  (should (gascity-test--prefix-has-key 'gascity-convoy-list-filter "-s"))
  (should (gascity-test--prefix-has-key 'gascity-mail-inbox-filter "-u"))
  (should (gascity-test--prefix-has-key 'gascity-order-list-filter "-t")))

(ert-deftest gascity-test-filter-set-refreshes-list ()
  "A filter change stores the plist value and refreshes the list at once;
`x' clears every key."
  (let ((refreshes 0))
    (with-temp-buffer
      (cl-letf (((symbol-function 'gascity-session-list-refresh)
                 (lambda (&rest _) (cl-incf refreshes)))
                ((symbol-function 'gascity-live-attach)
                 #'ignore))
        (gascity-session-list-mode)
        (gascity-filter-set :state "active")
        (should (equal gascity-session-list--filter '(:state "active")))
        (gascity-filter-set :rig "beads")
        (should (equal (plist-get gascity-session-list--filter :rig) "beads"))
        (gascity-filter-set :state nil)
        (should (equal gascity-session-list--filter '(:rig "beads")))
        (should (= refreshes 3))
        (funcall gascity-filter-reset-function)
        (should (null gascity-session-list--filter))
        (should (= refreshes 4))
        (should (string-match-p "\\[beads\\]\\|\\[all\\]"
                                (gascity-filter-describe
                                 "rig…" (gascity-filter-value :rig))))))))

(ert-deftest gascity-test-S-is-sling-in-every-list ()
  "`S' is sling in every tabulated view; sort moved to `/ -S' (§5.3)."
  (dolist (map (list gascity-rig-list-mode-map gascity-session-list-mode-map
                     gascity-convoy-list-mode-map gascity-mail-inbox-mode-map
                     gascity-order-list-mode-map gascity-dolt-list-mode-map))
    (should (eq (keymap-lookup map "S") #'gascity-sling-dispatch))))

;;; Fixtures (real gc shapes, lisp/test/fixtures/v3)

(defconst gascity-cockpit-test--dir
  (expand-file-name "fixtures/v3/"
                    (file-name-directory (or load-file-name buffer-file-name)))
  "Directory of the captured gc payloads.")

(defun gascity-cockpit-test--json (name)
  "Return fixture NAME decoded as the reader decodes gc JSON."
  (gascity-reader-parse-json
   (with-temp-buffer
     (insert-file-contents (expand-file-name name gascity-cockpit-test--dir))
     (buffer-string))))

(defun gascity-cockpit-test--jsonl (name)
  "Return fixture NAME (JSON Lines) decoded as a list of events."
  (with-temp-buffer
    (insert-file-contents (expand-file-name name gascity-cockpit-test--dir))
    (delq nil (mapcar (lambda (line)
                        (and (not (string-empty-p line))
                             (gascity-reader-parse-json line)))
                      (split-string (buffer-string) "\n")))))

(defun gascity-cockpit-test--ts (seconds-ago)
  "Return an ISO timestamp SECONDS-AGO seconds before now (UTC)."
  (format-time-string "%FT%TZ" (- (float-time) seconds-ago) t))

(defun gascity-cockpit-test--load (data)
  "Return a ready load plist carrying DATA."
  (list :state 'ready :data data))

(cl-defun gascity-cockpit-test--ctx (&key status sessions mail events beads
                                          convoys escalations filters view
                                          run-beads)
  "Return a cockpit render context from canned payloads.
RUN-BEADS is the Runs view's composite read (run roots and graph beads)."
  (let ((ctx (gascity-dashboard--context
              (list :status (gascity-cockpit-test--load status)
                    :sessions (gascity-cockpit-test--load
                               (and sessions `((sessions . ,(vconcat sessions)))))
                    :mail (gascity-cockpit-test--load mail)
                    :events (gascity-cockpit-test--load (cons events 0))
                    :work (gascity-cockpit-test--load (list :beads beads))
                    :convoys (gascity-cockpit-test--load
                              `((convoys . ,(vconcat convoys))))
                    :escalations (gascity-cockpit-test--load (vconcat escalations))
                    :runs (gascity-cockpit-test--load
                           (and run-beads (list :beads run-beads))))
              filters (float-time))))
    (plist-put ctx :view view)))

(defun gascity-cockpit-test--kinds (items)
  "Return the (LEVEL KIND) pairs of Needs you ITEMS."
  (mapcar (lambda (i) (list (plist-get i :level) (plist-get i :kind))) items))

(defun gascity-cockpit-test--text (lines)
  "Return LINES (strings) as one plain string."
  (substring-no-properties (string-join lines "\n")))

;;; Needs you — one test per source (§7.1)

(defconst gascity-cockpit-test--long-agent-name
  "gascity.el/gc.implementation-review-synthesizer-1"
  "A rig-qualified agent name longer than 45 columns (AC-5).")

(cl-defun gascity-cockpit-test--stalled-context (&key name sessions beads)
  "Return a cockpit context carrying one stalled status agent NAME.
NAME defaults to `gascity-cockpit-test--long-agent-name'; SESSIONS and
BEADS are the canned payloads its hook join reads."
  (let ((name (or name gascity-cockpit-test--long-agent-name)))
    (gascity-cockpit-test--ctx
     :status `((agents . [((qualified_name . ,name) (running . t))]))
     :sessions sessions
     :beads beads)))

(defun gascity-cockpit-test--help-echos (line)
  "Return the distinct `help-echo' values carried by LINE."
  (let (out)
    (dotimes (i (length line))
      (let ((echo (get-text-property i 'help-echo line)))
        (when echo (push echo out))))
    (delete-dups (nreverse out))))

(ert-deftest gascity-test-cockpit-needs-you-stalled-agent ()
  "■ agent: gc status says running, no live session backs it."
  (let* ((status '((agents . [((qualified_name . "beads.el/worker")
                               (running . t))])))
         (items (gascity-dashboard--needs-you
                 (gascity-cockpit-test--ctx :status status))))
    (should (equal (gascity-cockpit-test--kinds items) '((fail "agent"))))
    (should (string-match-p "beads.el/worker" (plist-get (car items) :text)))
    (should (gascity-agent-p (plist-get (plist-get (car items) :props)
                                        'gascity-agent)))))

;;; Stalled-agent stall age, lease and heartbeat (REQ-005, AC-5)

(ert-deftest gascity-test-cockpit-stalled-agent-keeps-reason-and-age ()
  "AC-5(a): a stalled agent with a 45+ column qualified name keeps the
whole reason in its Needs-you row and carries a stall age.
The agent is `gc status' running with no live session; its in-progress
bead names a dead session id, so the widened hook join (plan section 4,
plan-review F2) is what supplies the age."
  (let* ((name gascity-cockpit-test--long-agent-name)
         (sessions (list `((id . "ec-wisp-0ijca4") (agent_name . ,name)
                           (state . "closed"))))
         (bead `((id . "ga-stall") (status . "in_progress")
                 (title . "Review the cockpit batch")
                 (assignee . "ec-wisp-0ijca4")
                 (started_at . ,(gascity-cockpit-test--ts 1800))))
         (ctx (gascity-cockpit-test--stalled-context
               :name name :sessions sessions :beads (list bead)))
         (agents (plist-get ctx :agents)))
    (should (= 1 (length agents)))
    (let ((agent (car agents)))
      (should (eq (plist-get agent :state) 'stalled))
      (should (equal (plist-get agent :bead) "ga-stall"))
      (should (equal (alist-get 'id (plist-get agent :bead-data)) "ga-stall")))
    (let* ((items (gascity-dashboard--needs-you ctx))
           (item (seq-find (lambda (i) (equal (plist-get i :kind) "agent"))
                           items)))
      (should item)
      (should (string-match-p "running, no live session" (plist-get item :text)))
      (should (string-match-p "30m" (plist-get item :text)))
      ;; Rig-qualified: the qualified name carries the rig, so no right cell.
      (should-not (plist-get item :right)))
    (let ((text (gascity-cockpit-test--text
                 (let ((gascity-dashboard--view nil))
                   (gascity-dashboard--agents-lines ctx)))))
      (should (string-match-p "stalled +30m" text)))))

(ert-deftest gascity-test-cockpit-stalled-agent-drawer-stall-lease-heartbeat ()
  "AC-5(b): the stalled agent's drawer carries the stall duration and its
source, plus the lease and heartbeat the hooked bead carries."
  (let* ((name gascity-cockpit-test--long-agent-name)
         (started (gascity-cockpit-test--ts 1800))
         (lease (gascity-cockpit-test--ts -360))
         (heartbeat (gascity-cockpit-test--ts 120))
         (bead `((id . "ga-stall") (status . "in_progress")
                 (title . "Review the cockpit batch")
                 (assignee . ,name)
                 (started_at . ,started)
                 (lease_expires_at . ,lease)
                 (heartbeat_at . ,heartbeat)))
         (ctx (gascity-cockpit-test--stalled-context :name name
                                                     :beads (list bead)))
         (agent (car (plist-get ctx :agents)))
         (lines (gascity-dashboard--agent-drawer agent))
         (text (gascity-cockpit-test--text lines)))
    (should (eq (plist-get agent :state) 'stalled))
    (should (string-match-p "stalled +30m (since 30m, claimed)" text))
    (should (string-match-p "lease +expires in 5m" text))
    (should (string-match-p "heartbeat 2m ago" text))
    ;; The ISO timestamp rides in help-echo on the stalled line.
    (let ((line (seq-find (lambda (l) (string-match-p "stalled +30m" l)) lines)))
      (should (member started (gascity-cockpit-test--help-echos line))))))

(ert-deftest gascity-test-cockpit-stalled-agent-all-unknown-renders-unknown ()
  "AC-5(c): with nothing but gc's 1970 placeholders, every stall value
renders `unknown', never `0s' or an epoch date."
  (let* ((name "gascity.el/gc.orphan-worker")
         (epoch "1970-01-01T00:00:00Z")
         (bead `((id . "ga-epoch") (status . "in_progress")
                 (assignee . ,name)
                 (started_at . ,epoch) (updated_at . ,epoch)
                 (created_at . ,epoch)))
         (ctx (gascity-cockpit-test--stalled-context :name name
                                                     :beads (list bead)))
         (agent (car (plist-get ctx :agents)))
         (item (seq-find (lambda (i) (equal (plist-get i :kind) "agent"))
                         (gascity-dashboard--needs-you ctx)))
         (text (gascity-cockpit-test--text
                (gascity-dashboard--agent-drawer agent))))
    (should (= 1 (length (plist-get ctx :agents))))
    (should (eq (plist-get agent :state) 'stalled))
    (should (string-match-p "unknown" (plist-get item :text)))
    (should-not (string-match-p "0s" (plist-get item :text)))
    ;; The rendered rows keep the whole token: the Needs-you cell grows for
    ;; `unknown' rather than truncating the age to `unkn…'.
    (let ((rendered (gascity-cockpit-test--text
                     (let ((gascity-dashboard--view nil))
                       (append (gascity-dashboard--needs-you-lines ctx)
                               (gascity-dashboard--agents-lines ctx))))))
      (should (string-match-p "running, no live session  unknown" rendered))
      (should-not (string-match-p "unkn…" rendered))
      (should-not (string-match-p "1970" rendered)))
    (should (string-match-p "stalled +unknown" text))
    (should (string-match-p "stalled +unknown (since unknown, unknown)" text))
    (should-not (string-match-p "1970" text))))

(ert-deftest gascity-test-cockpit-stalled-agent-renders-under-78-columns ()
  "AC-5(d): the Needs-you item and the Agents row stay within 78 columns
even for a 45+ column qualified name."
  (let* ((name gascity-cockpit-test--long-agent-name)
         (bead `((id . "ga-stall") (status . "in_progress")
                 (title . "Review the cockpit batch")
                 (assignee . ,name)
                 (started_at . ,(gascity-cockpit-test--ts 1800))))
         (ctx (gascity-cockpit-test--stalled-context :name name
                                                     :beads (list bead)))
         (lines (let ((gascity-dashboard--view nil))
                  (append (gascity-dashboard--needs-you-lines ctx)
                          (gascity-dashboard--agents-lines ctx)))))
    (should (> (length name) 45))
    (should (seq-some (lambda (l) (string-match-p "running, no live session" l))
                      lines))
    (dolist (line lines)
      (should (<= (string-width line) gascity-dashboard--width)))))

(ert-deftest gascity-test-cockpit-stalled-agent-joins-routed-to-pool ()
  "The weakest join step hooks a bead routed to the agent's pool slot.
With two slots, the first one already holding a bead, the routed bead
goes to the free slot."
  (let* ((one "gascity.el/gc.review-synthesizer-1")
         (two "gascity.el/gc.review-synthesizer-2")
         (status `((agents . [((qualified_name . ,one) (running . t))
                              ((qualified_name . ,two) (running . t))])))
         (own `((id . "ga-own") (status . "in_progress") (assignee . ,one)))
         (routed `((id . "ga-routed") (status . "in_progress")
                   (metadata . ((gc.routed_to . "gascity.el/gc.review-synthesizer")))))
         (agents (gascity-dashboard--agents status nil (list own routed)
                                            nil (float-time))))
    (should (equal (mapcar (lambda (a) (plist-get a :bead)) agents)
                   '("ga-own" "ga-routed")))
    (should (seq-every-p (lambda (a) (eq (plist-get a :state) 'stalled)) agents))))

(ert-deftest gascity-test-cockpit-needs-you-session-timeout ()
  "■ session: a cold-start timeout not followed by a wake of that session.
The real event carries no session_id, only the tmux name as subject;
the id is its trailing `ec-…' handle."
  (let* ((events (gascity-cockpit-test--jsonl
                  "emacs-city.events-24h-signal-sample.jsonl"))
         (timeouts (seq-filter (lambda (e) (equal (alist-get 'type e)
                                                  "session.cold_start_timeout"))
                               events))
         (items (gascity-dashboard--needs-you
                 (gascity-cockpit-test--ctx :events timeouts))))
    (should (= (length items) (length timeouts)))
    (should (seq-every-p (lambda (i) (equal (plist-get i :kind) "session")) items))
    ;; A later wake of the same session clears it.
    (let* ((one (car timeouts))
           (woke `((type . "session.woke") (session_id . "ec-r3bc")
                   (ts . "2026-09-24T19:59:00+02:00") (seq . 1)))
           (items (gascity-dashboard--needs-you
                   (gascity-cockpit-test--ctx :events (list one woke)))))
      (should (equal (alist-get 'subject one)
                     "gc__design-implementation-reviewer-ec-r3bc"))
      (should-not items))))

(ert-deftest gascity-test-cockpit-needs-you-idle-run ()
  "■ run idle: root in progress, no step touched within the threshold."
  (let* ((root `((id . "be-52m5") (status . "in_progress") (title . "build-basic")
                 (updated_at . ,(gascity-cockpit-test--ts 7200))
                 (metadata . ((gc.kind . "workflow") (gc.formula_name . "build-basic")))
                 (gascity-rig . "beads.el")))
         (step `((id . "be-bcb5") (status . "in_progress")
                 (updated_at . ,(gascity-cockpit-test--ts 2520))
                 (metadata . ((gc.root_bead_id . "be-52m5")))))
         (items (gascity-dashboard--needs-you
                 (gascity-cockpit-test--ctx :beads (list root step)))))
    (should (equal (gascity-cockpit-test--kinds items) '((fail "run"))))
    (should (string-match-p "be-52m5 build-basic  idle 42m"
                            (plist-get (car items) :text)))
    ;; The Runs read in hand changes nothing for a run with no drain.
    (require 'gascity-runs)
    (should (equal (gascity-cockpit-test--idle-runs (list root step) (list root step))
                   '("be-52m5")))
    ;; Fresh step progress: not idle.
    (setf (alist-get 'updated_at step) (gascity-cockpit-test--ts 60))
    (should-not (gascity-dashboard--needs-you
                 (gascity-cockpit-test--ctx :beads (list root step))))))

(ert-deftest gascity-test-cockpit-needs-you-idle-run-live-worker-not-idle ()
  "ec-elkm5.3: a run whose step beads look stale is not idle while its
worker session is live.  The idle check joins the live `session list'
row instead of trusting the step bead's `updated_at' alone; the Runs
read's graph carries the worker step the work read dropped."
  (let* ((root `((id . "bs-1h871x") (status . "in_progress")
                 (title . "build-basic")
                 (updated_at . ,(gascity-cockpit-test--ts 7200))
                 (metadata . ((gc.kind . "workflow")
                              (gc.formula_name . "build-basic")))
                 (gascity-rig . "burningswell-cl")))
         (step `((id . "bs-step") (status . "in_progress")
                 (assignee . "ec-busy")
                 (updated_at . ,(gascity-cockpit-test--ts 7200))
                 (metadata . ((gc.root_bead_id . "bs-1h871x")))
                 (gascity-rig . "burningswell-cl")))
         (sessions (list `((id . "ec-busy")
                           (agent_name . "burningswell-cl/gc.worker-1")
                           (state . "active")
                           (last_active . ,(gascity-cockpit-test--ts 5))
                           (session_name . "gc__worker-ec-busy"))))
         (ctx (gascity-cockpit-test--ctx :beads (list root step)
                                         :sessions sessions)))
    ;; Without the live session the same run is idle (the control).
    (should (equal (gascity-cockpit-test--idle-runs (list root step))
                   '("bs-1h871x")))
    ;; The live worker keeps it out of Needs you.
    (should-not (gascity-dashboard--needs-you ctx))
    ;; The worker step may live only in the Runs read's graph.
    (let ((ctx (gascity-cockpit-test--ctx :beads (list root)
                                          :sessions sessions
                                          :run-beads (list root step))))
      (should-not (gascity-dashboard--needs-you ctx)))))

(ert-deftest gascity-test-cockpit-needs-you-idle-run-drawer ()
  "ec-elkm5.4: the idle-run drawer names the reason, the last activity
and the worker liveness, then the next action -- the failed-run drawer
standard (ga-shl0s) rather than repeating the row."
  (let* ((root `((id . "be-52m5") (status . "in_progress")
                 (title . "build-basic")
                 (updated_at . ,(gascity-cockpit-test--ts 7200))
                 (metadata . ((gc.kind . "workflow")
                              (gc.formula_name . "build-basic")))
                 (gascity-rig . "beads.el")))
         (step `((id . "be-bcb5") (status . "in_progress")
                 (assignee . "gl-wisp-gone")
                 (updated_at . ,(gascity-cockpit-test--ts 2520))
                 (metadata . ((gc.root_bead_id . "be-52m5")))
                 (gascity-rig . "beads.el")))
         (item (seq-find (lambda (i) (equal (plist-get i :id) "run:be-52m5"))
                         (gascity-dashboard--needs-you
                          (gascity-cockpit-test--ctx :beads (list root step)))))
         (drawer (and item (gascity-dashboard--needs-you-drawer item)))
         (text (and drawer (gascity-cockpit-test--text drawer))))
    (should item)
    (should (plist-get item :drawer))
    (should (string-match-p "run      be-52m5  build-basic" text))
    (should (string-match-p "idle     42m" text))
    (should (string-match-p "last     step be-bcb5 updated 42m ago" text))
    (should (string-match-p
             "reason   no step or live worker activity within 30m" text))
    (should (string-match-p "worker   gl-wisp-gone  no live session" text))
    (should (string-match-p "RET run detail  b root bead" text))
    ;; Never the old `run  <row text>' fallback.
    (should-not (member (format "run  %s" (plist-get item :text))
                        (mapcar #'substring-no-properties drawer)))
    (dolist (line drawer)
      (should (<= (string-width (substring-no-properties line))
                  gascity-dashboard--drawer-width)))
    (should-not (string-match-p "1970" text))))

;; A drain step stays open while its member runs work outside the
;; parent's graph (burningswell's bs-8jif: `implement' bs-q2el drains
;; into bs-0c3f, whose worker step moves).
(defun gascity-cockpit-test--drain-run (member-step-age)
  "Return (PARENT . BEADS): a run draining into one member run.
The member's in-progress step was updated MEMBER-STEP-AGE seconds ago;
everything else two hours ago."
  (let* ((old (gascity-cockpit-test--ts 7200))
         (parent `((id . "bs-8jif") (status . "in_progress") (updated_at . ,old)
                   (metadata . ((gc.kind . "workflow") (gc.formula_name . "build-basic")))))
         (drain `((id . "bs-q2el") (status . "open") (updated_at . ,old)
                  (metadata . ((gc.kind . "drain") (gc.root_bead_id . "bs-8jif")
                               (gc.step_ref . "build-basic.implement")))))
         (member `((id . "bs-0c3f") (status . "in_progress") (updated_at . ,old)
                   (metadata . ((gc.kind . "workflow") (gc.formula_name . "do-work")
                                (gc.drain_control_id . "bs-q2el")))))
         (step `((id . "bs-9z5v") (status . "in_progress")
                 (updated_at . ,(gascity-cockpit-test--ts member-step-age))
                 (metadata . ((gc.root_bead_id . "bs-0c3f")
                              (gc.step_ref . "do-work.implement"))))))
    (cons parent (list parent drain member step))))

(defun gascity-cockpit-test--idle-runs (beads &optional run-beads sessions)
  "Return the ids of the runs Needs you flags idle over work BEADS."
  (setq gascity-runs--index-cache (cons nil nil))
  (let ((ctx (gascity-cockpit-test--ctx :beads beads :sessions sessions)))
    (when run-beads (setq ctx (plist-put ctx :run-beads run-beads)))
    (delq nil (mapcar (lambda (i) (and (equal (plist-get i :kind) "run")
                                       (car (split-string (plist-get i :text)))))
                      (gascity-dashboard--needs-you ctx)))))

(ert-deftest gascity-test-cockpit-needs-you-drain-parent-not-idle ()
  "A run whose open drain step has an active member run is not idle."
  (require 'gascity-runs)
  (let ((beads (cdr (gascity-cockpit-test--drain-run 60))))
    (should-not (gascity-cockpit-test--idle-runs beads beads))))

(ert-deftest gascity-test-cockpit-needs-you-drain-parent-idle-when-members-quiet ()
  "With every member quiet past the threshold the drain parent is idle
\(and so is the member run itself)."
  (require 'gascity-runs)
  (let ((beads (cdr (gascity-cockpit-test--drain-run 3600))))
    (should (equal (sort (gascity-cockpit-test--idle-runs beads beads) #'string<)
                   '("bs-0c3f" "bs-8jif")))))

(ert-deftest gascity-test-cockpit-needs-you-drain-member-live-worker-not-idle ()
  "A live member worker keeps the drain parent out of the idle section.
The parent's own step beads are quiet; the live session is on the
member run's step, which `gascity-runs-last-activity' already counts as
parent activity, so the idle rule must agree (ec-elkm5.3)."
  (require 'gascity-runs)
  (let* ((beads (cdr (gascity-cockpit-test--drain-run 7200)))
         (sessions (list `((id . "ec-member")
                           (agent_name . "burningswell-cl/gc.worker-2")
                           (state . "active")
                           (session_name . "gc__worker-ec-member")))))
    ;; `setf (alist-get …)' on a missing key rebinds STEP; mutate the
    ;; run's last bead in place instead.
    (push (cons 'assignee "ec-member") (car (last beads)))
    (should-not (gascity-cockpit-test--idle-runs beads beads sessions))))

(ert-deftest gascity-test-cockpit-needs-you-drain-parent-waits-for-runs-read ()
  "Before the Runs read lands a draining run is not judged: on its own
steps alone it would read idle while its members work."
  (let ((beads (cdr (gascity-cockpit-test--drain-run 60))))
    (should-not (member "bs-8jif" (gascity-cockpit-test--idle-runs beads)))))

(ert-deftest gascity-test-cockpit-needs-you-failed-run-runs-window ()
  "ec-elkm5.2: a failed run inside the Runs view's failed window (24h)
is in Needs you too, even when its close event is outside the cockpit's
2h events read; the event copy is the same row, never a second one."
  (require 'gascity-runs)
  (let* ((closed (gascity-cockpit-test--ts (* 18 3600)))
         (root `((id . "bs-1h871x") (status . "closed")
                 (closed_at . ,closed)
                 (metadata . ((gc.kind . "workflow") (gc.outcome . "fail")
                              (gc.formula_name . "build-basic")
                              (gc.failure_class . "control_dispatch_error")))
                 (gascity-rig . "burningswell-cl")))
         (ctx (gascity-cockpit-test--ctx :run-beads (list root)))
         (items (gascity-dashboard--needs-you ctx)))
    (should (equal (gascity-cockpit-test--kinds items) '((fail "run"))))
    (should (string-match-p "bs-1h871x build-basic  failed"
                            (plist-get (car items) :text)))
    (should (equal (plist-get (car items) :id) "failed:bs-1h871x"))
    ;; The class is in the right cell; the run rig is still the fallback.
    (should (string-match-p "control_dispatch" (plist-get (car items) :right)))
    ;; The event read (2h) carrying the same bead is the same item.
    (let* ((event `((type . "bead.closed") (seq . 9) (ts . ,closed)
                    (payload . ((bead . ,root)))))
           (items (gascity-dashboard--needs-you
                   (gascity-cockpit-test--ctx :events (list event)
                                              :run-beads (list root)))))
      (should (= 1 (length items)))
      (should (equal (plist-get (car items) :id) "failed:bs-1h871x")))))

(ert-deftest gascity-test-cockpit-needs-you-failed-run-outside-runs-window ()
  "A failed run older than the Runs failed window stays out of Needs you.
Needs you reads the same window as the Runs view (`gascity-runs-failed-window')."
  (require 'gascity-runs)
  (let* ((root `((id . "bs-old") (status . "closed")
                 (closed_at . ,(gascity-cockpit-test--ts (* 30 3600)))
                 (metadata . ((gc.kind . "workflow") (gc.outcome . "fail")
                              (gc.formula_name . "build-basic")))
                 (gascity-rig . "burningswell-cl"))))
    (should-not (gascity-dashboard--needs-you
                 (gascity-cockpit-test--ctx :run-beads (list root))))))

(ert-deftest gascity-test-cockpit-needs-you-failed-run ()
  "■ run failed: a workflow root closed with gc.outcome fail in the window."
  (let* ((event `((type . "bead.closed") (seq . 9) (ts . "2026-09-24T22:17:42+02:00")
                  (payload . ((bead . ((id . "be-j2b") (status . "closed")
                                       (metadata . ((gc.kind . "workflow")
                                                    (gc.outcome . "fail")
                                                    (gc.formula_name . "build-basic")))))))))
         (items (gascity-dashboard--needs-you
                 (gascity-cockpit-test--ctx :events (list event event)))))
    (should (equal (gascity-cockpit-test--kinds items) '((fail "run"))))
    (should (string-match-p "be-j2b build-basic  failed" (plist-get (car items) :text)))))

;;; Needs you — failed-run drawer and row budget (REQ-001)

(cl-defun gascity-cockpit-test--failed-run (&key (id "hw-y10")
                                                 (formula "gstack-work")
                                                 (class "control_dispatch_error")
                                                 (reason "environment repair required"))
  "Return a failed run closed in the event window.
A plist (:id :formula :class :reason :root :step :event): ROOT is the
closed root bead, STEP its failed top-level step bead (class, step ref
and REASON) and EVENT the `bead.closed' event carrying ROOT.  CLASS and
REASON may be nil to model a failure that names neither."
  (let* ((root-meta (append `((gc.kind . "workflow")
                              (gc.outcome . "fail")
                              (gc.formula_name . ,formula))
                            (and class `((gc.failure_class . ,class)))))
         (step-meta (append `((gc.root_bead_id . ,id)
                              (gc.step_ref . ,(concat formula ".review"))
                              (gc.outcome . "fail"))
                            (and class `((gc.failure_class . ,class)))
                            (and reason `((gc.failure_reason . ,reason)))))
         (root `((id . ,id) (status . "closed")
                 (closed_at . "2026-09-24T22:17:42+02:00")
                 (metadata . ,root-meta)))
         (step `((id . ,(concat id "-review")) (status . "closed")
                 (metadata . ,step-meta))))
    (list :id id :formula formula :class class :reason reason
          :root root :step step
          :event `((type . "bead.closed") (seq . 9)
                   (ts . "2026-09-24T22:17:42+02:00")
                   (payload . ((bead . ,root)))))))

(defun gascity-cockpit-test--needs-you-failed-item (ctx)
  "Return the failed-run Needs you item of CTX, or nil."
  (seq-find (lambda (i) (equal (plist-get i :kind) "run"))
            (gascity-dashboard--needs-you ctx)))

(defun gascity-cockpit-test--rendered-row (ctx id)
  "Return the single Needs you row of CTX that names ID."
  (seq-find (lambda (line)
              (string-match-p (regexp-quote id) (substring-no-properties line)))
            (gascity-dashboard--needs-you-lines ctx)))

(ert-deftest gascity-test-cockpit-needs-you-failed-run-drawer ()
  "A failed run's drawer names class, failed step and the first reason
line, keeps the full multi-line reason in help-echo, and hints RET/b.
The row's right column carries the class (REQ-001, AC-1)."
  (require 'gascity-runs)
  (let* ((run (gascity-cockpit-test--failed-run
               :reason (concat "environment repair required\n"
                               "rig still has no git remote")))
         (ctx (gascity-cockpit-test--ctx
               :events (list (plist-get run :event))
               :run-beads (list (plist-get run :root) (plist-get run :step))))
         (item (gascity-cockpit-test--needs-you-failed-item ctx))
         (drawer (and item (gascity-dashboard--needs-you-drawer item)))
         (text (and drawer (gascity-cockpit-test--text drawer)))
         (reason-line (and drawer
                           (seq-find (lambda (line)
                                       (string-prefix-p "reason" (substring-no-properties line)))
                                     drawer))))
    (should item)
    ;; The right cell is the class, cut to 20 columns with the full class
    ;; in help-echo (Decisions 3).
    (should (equal (get-text-property 0 'help-echo (plist-get item :right))
                   "control_dispatch_error"))
    (should (string-prefix-p "control_dispatch_" (plist-get item :right)))
    (should (string-match-p (regexp-quote (plist-get run :id)) text))
    (should (string-match-p "run      hw-y10  gstack-work" text))
    (should (string-match-p "class    control_dispatch_error" text))
    (should (string-match-p "step     gstack-work.review" text))
    (should (string-match-p "reason   environment repair required" text))
    ;; Only the first line is drawn; the whole reason rides in help-echo
    ;; on the value, which one drawer-value boundary bounds (review R3).
    (should-not (string-match-p "no git remote" text))
    (should (equal (get-text-property
                    (string-match "environment repair required" reason-line)
                    'help-echo reason-line)
                   (plist-get run :reason)))
    (should (string-match-p "RET run detail" text))
    (should (string-match-p "b root bead" text))))

(ert-deftest gascity-test-cockpit-needs-you-failed-run-row-budget ()
  "The rendered failed-run row never exceeds the 78-column cockpit.
The class is truncated to 20 columns (full text in help-echo) and the
left cell gives back exactly what the right cell takes (REQ-001, AC-1)."
  (require 'gascity-runs)
  (let* ((run (gascity-cockpit-test--failed-run))
         (ctx (gascity-cockpit-test--ctx
               :events (list (plist-get run :event))
               :run-beads (list (plist-get run :root) (plist-get run :step))))
         (item (gascity-cockpit-test--needs-you-failed-item ctx))
         (row (gascity-cockpit-test--rendered-row ctx "hw-y10")))
    (should row)
    (should (<= (string-width (substring-no-properties row)) 78))
    ;; The rendered row itself, not only the plist, carries the class.
    (should (string-match-p "control_dispatch"
                            (substring-no-properties row)))
    (should (equal (get-text-property 0 'help-echo (plist-get item :right))
                   "control_dispatch_error"))
    ;; A long rig (no class) is the fallback right cell, budgeted the same.
    (let* ((plain (gascity-cockpit-test--failed-run :class nil))
           (ctx (gascity-cockpit-test--ctx :events (list (plist-get plain :event))))
           (ctx (plist-put ctx :rig-prefixes
                           '(("hello-world-gstack-verylongrig" . "hw"))))
           (item (gascity-cockpit-test--needs-you-failed-item ctx))
           (row (gascity-cockpit-test--rendered-row ctx "hw-y10")))
      (should row)
      (should (<= (string-width (substring-no-properties row)) 78))
      (should (equal (get-text-property 0 'help-echo (plist-get item :right))
                     "hello-world-gstack-verylongrig")))))

(ert-deftest gascity-test-cockpit-needs-you-failed-run-event-fallback ()
  "Without the Runs read the event bead still names class, step, reason."
  (let* ((reason "environment repair required\nsecond line detail")
         (event `((type . "bead.closed") (seq . 9)
                  (ts . "2026-09-24T22:17:42+02:00")
                  (payload . ((bead . ((id . "hw-y11") (status . "closed")
                                       (metadata . ((gc.kind . "workflow")
                                                    (gc.outcome . "fail")
                                                    (gc.formula_name . "gstack-work")
                                                    (gc.failure_class . "control_dispatch_error")
                                                    (gc.failure_reason . ,reason)
                                                    (gc.step_ref . "gstack-work.review")))))))))
         (item (gascity-cockpit-test--needs-you-failed-item
                (gascity-cockpit-test--ctx :events (list event))))
         (drawer (and item (gascity-dashboard--needs-you-drawer item)))
         (text (and drawer (gascity-cockpit-test--text drawer)))
         (reason-line (and drawer
                           (seq-find (lambda (line)
                                       (string-prefix-p "reason" (substring-no-properties line)))
                                     drawer))))
    (should item)
    (should (equal (get-text-property 0 'help-echo (plist-get item :right))
                   "control_dispatch_error"))
    (should (string-match-p "class    control_dispatch_error" text))
    (should (string-match-p "step     gstack-work.review" text))
    (should (string-match-p "reason   environment repair required" text))
    (should (equal (get-text-property
                    (string-match "environment repair required" reason-line)
                    'help-echo reason-line)
                   reason))
    (should (string-match-p "RET run detail" text))
    (should (string-match-p "b root bead" text))))

(ert-deftest gascity-test-cockpit-needs-you-failed-run-close-reason ()
  "A bead with no gc.failure_reason falls back to its close_reason."
  (let* ((event `((type . "bead.closed") (seq . 9)
                  (ts . "2026-09-24T22:17:42+02:00")
                  (payload . ((bead . ((id . "hw-y12") (status . "closed")
                                       (close_reason . "environment repair required")
                                       (metadata . ((gc.kind . "workflow")
                                                    (gc.outcome . "fail")
                                                    (gc.formula_name . "gstack-work")))))))))
         (drawer (gascity-dashboard--needs-you-drawer
                  (gascity-cockpit-test--needs-you-failed-item
                   (gascity-cockpit-test--ctx :events (list event))))))
    (should (seq-some (lambda (line)
                        (string-match-p "reason   environment repair required"
                                        (substring-no-properties line)))
                      drawer))))

(ert-deftest gascity-test-cockpit-needs-you-failed-run-close-reason-metadata ()
  "A bead whose reason is only in `metadata.close_reason' -- the shape a
real `gc events' payload bead carries -- still draws the reason line.
The top-level `gc bd list' shape is the fallback (REQ-001, review R2)."
  (dolist (shape '(metadata top-level))
    (let* ((reason "environment repair required: no git remote")
           (bead (append `((id . "hw-y13") (status . "closed"))
                         (if (eq shape 'metadata)
                             `((metadata . ((gc.kind . "workflow")
                                            (gc.outcome . "fail")
                                            (gc.formula_name . "gstack-work")
                                            (close_reason . ,reason))))
                           `((close_reason . ,reason)
                             (metadata . ((gc.kind . "workflow")
                                          (gc.outcome . "fail")
                                          (gc.formula_name . "gstack-work")))))))
           (event `((type . "bead.closed") (seq . 9)
                    (ts . "2026-09-24T22:17:42+02:00")
                    (payload . ((bead . ,bead)))))
           (drawer (gascity-dashboard--needs-you-drawer
                    (gascity-cockpit-test--needs-you-failed-item
                     (gascity-cockpit-test--ctx :events (list event))))))
      (should (seq-some (lambda (line)
                          (string-match-p (concat "reason   " (regexp-quote reason))
                                          (substring-no-properties line)))
                        drawer)))))

(ert-deftest gascity-test-cockpit-needs-you-failed-run-minimal-drawer ()
  "A failed event naming no class or reason still draws the run and the
hint line, never the old `run  <row text>' fallback (REQ-001, AC-1)."
  (let* ((run (gascity-cockpit-test--failed-run :class nil :reason nil))
         (ctx (gascity-cockpit-test--ctx :events (list (plist-get run :event))))
         (item (gascity-cockpit-test--needs-you-failed-item ctx))
         (drawer (and item (gascity-dashboard--needs-you-drawer item))))
    (should item)
    (should (= (length drawer) 2))
    (should (string-match-p "run      hw-y10  gstack-work"
                            (substring-no-properties (car drawer))))
    (should (string-match-p "RET run detail  b root bead"
                            (substring-no-properties (cadr drawer))))
    ;; Never the old `run  <row text>' fallback.
    (should-not (member (format "run  %s" (plist-get item :text))
                        (mapcar #'substring-no-properties drawer)))))

(ert-deftest gascity-test-cockpit-needs-you-active-run-failed-step ()
  "■ run: an active run whose ladder has a failed step is a Needs-you
fail item naming the run, the failed step ref and gc.failure_class
(ga-g092a).  The Runs read carries the closed failed step the work read
does not."
  (require 'gascity-runs)
  (let* ((root `((id . "bs-8jif") (status . "in_progress")
                 (metadata . ((gc.kind . "workflow") (gc.formula_name . "build-basic")))
                 (gascity-rig . "burningswell-cl")))
         (drain `((id . "bs-q2el") (status . "closed")
                  (metadata . ((gc.kind . "drain") (gc.root_bead_id . "bs-8jif")
                               (gc.step_ref . "build-basic.implement")
                               (gc.outcome . "fail")))
                  (gascity-rig . "burningswell-cl")))
         (member `((id . "bs-0c3f") (status . "closed")
                   (metadata . ((gc.kind . "workflow") (gc.formula_name . "do-work")
                                (gc.drain_control_id . "bs-q2el")
                                (gc.outcome . "fail")))
                   (gascity-rig . "burningswell-cl")))
         (failed `((id . "bs-fail") (status . "closed")
                   (metadata . ((gc.root_bead_id . "bs-0c3f")
                                (gc.step_ref . "do-work.prepare-worktree")
                                (gc.outcome . "fail")
                                (gc.failure_class . "environment_missing_origin")
                                (gc.failure_reason . "rig checkout has no git remote")))
                   (gascity-rig . "burningswell-cl")))
         (items (gascity-dashboard--needs-you
                 (gascity-cockpit-test--ctx
                  :beads (list root drain)
                  :run-beads (list root drain member failed))))
         (item (seq-find (lambda (i) (equal (plist-get i :id)
                                            "failed-step:bs-8jif"))
                         items)))
    (should item)
    (should (eq (plist-get item :level) 'fail))
    (should (equal (plist-get item :kind) "run"))
    (should (string-match-p "bs-8jif" (plist-get item :text)))
    (should (string-match-p "build-basic.implement" (plist-get item :text)))
    (should (equal (plist-get item :right) "environment_missing_origin"))
    (should (equal (plist-get (plist-get item :props) 'gascity-bead) "bs-8jif"))
    (should (equal (plist-get (plist-get item :props) 'gascity-run-rig)
                   "burningswell-cl"))
    ;; The drawer names the class and the reason the row has no room for.
    (let ((drawer (gascity-dashboard--needs-you-drawer item)))
      (should (seq-some (lambda (l) (string-match-p "environment_missing_origin" l))
                        drawer))
      (should (seq-some (lambda (l) (string-match-p "no git remote" l)) drawer)))))

(ert-deftest gascity-test-cockpit-needs-you-dead-assignee ()
  "▲ bead: bead.dead_assignee_reopened, one row per bead."
  (let* ((events (seq-filter (lambda (e) (equal (alist-get 'type e)
                                                "bead.dead_assignee_reopened"))
                             (gascity-cockpit-test--jsonl
                              "emacs-city.events-24h-signal-sample.jsonl")))
         (ids (delete-dups (mapcar (lambda (e) (alist-get 'bead_id (alist-get 'payload e)))
                                   events)))
         (items (gascity-dashboard--needs-you
                 (gascity-cockpit-test--ctx :events events))))
    (should (= (length items) (length ids)))
    (should (seq-every-p (lambda (i) (eq (plist-get i :level) 'watch)) items))))

(ert-deftest gascity-test-cockpit-needs-you-stale-work-assignee ()
  "■ work: an in-progress bead whose assignee session is gone.
The row names the bead, assignee, age since claim and lease; its right
column names the run and its drawer the step title (ga-o7vtw)."
  (let* ((bead `((id . "hwg-6ga") (status . "in_progress")
                 (title . "Prepare gstack release readiness")
                 (assignee . "gl-wisp-t5uh")
                 (started_at . ,(gascity-cockpit-test--ts 2640))
                 (lease_expires_at . ,(gascity-cockpit-test--ts -180))
                 (metadata . ((gc.root_bead_id . "hwg-onb")))
                 (gascity-rig . "hello-world-gstack")))
         (items (gascity-dashboard--needs-you
                 (gascity-cockpit-test--ctx :beads (list bead)))))
    (should (equal (gascity-cockpit-test--kinds items) '((fail "work"))))
    (let ((item (car items)))
      (should (string-match-p "^hwg-6ga  gl-wisp-t5uh gone  age 44m  lease in 2m"
                              (plist-get item :text)))
      (should (equal (plist-get item :right) "hwg-onb"))
      (should (equal (plist-get (plist-get item :props) 'gascity-bead) "hwg-6ga"))
      (should (string-match-p "^Prepare gstack release readiness$"
                              (car (funcall (plist-get item :drawer))))))))

(ert-deftest gascity-test-cockpit-needs-you-stale-work-lease ()
  "■ work: a lapsed lease flags a holder that cannot show activity after
its deadline (here a live session last active before the lease lapsed);
 a live holder with a live lease is not flagged."
  (let* ((sessions (list `((id . "ec-live1") (agent_name . "gascity.el/w")
                           (state . "active")
                           (last_active . ,(gascity-cockpit-test--ts 900))
                           (session_name . "gc__w-ec-live1"))))
         (bead `((id . "ga-lease") (status . "in_progress") (title . "step")
                 (assignee . "ec-live1")
                 (started_at . ,(gascity-cockpit-test--ts 600))
                 (lease_expires_at . ,(gascity-cockpit-test--ts 300))))
         (items (gascity-dashboard--needs-you
                 (gascity-cockpit-test--ctx :beads (list bead) :sessions sessions))))
    (should (equal (gascity-cockpit-test--kinds items) '((fail "work"))))
    (should (string-match-p "^ga-lease  ec-live1  age 10m  lease lapsed 5m$"
                            (plist-get (car items) :text)))
    ;; The same bead with a live lease and a live holder needs nothing.
    (setf (alist-get 'lease_expires_at bead)
          (gascity-cockpit-test--ts -600))
    (should-not (gascity-dashboard--needs-you
                 (gascity-cockpit-test--ctx :beads (list bead) :sessions sessions)))))

(ert-deftest gascity-test-cockpit-needs-you-stale-work-live-holder-not-flagged ()
  "A live session active after the bead's lease deadline is not stale.
`gc bd heartbeat' is what renews a claim lease and pi workers do not
call it, so an actively working claim's lease lapses while it works;
flagging that would put every running worker in Needs you (seen live in
the emacs-city acceptance pass, ga-o7vtw)."
  (let* ((sessions (list `((id . "ec-busy")
                           (agent_name . "gascity.el/gc.implementation-worker")
                           (state . "active")
                           (last_active . ,(gascity-cockpit-test--ts 5))
                           (session_name . "gc__implementation-worker-ec-busy"))))
         (bead `((id . "ga-busy") (status . "in_progress")
                 (assignee . "ec-busy")
                 (started_at . ,(gascity-cockpit-test--ts 600))
                 (lease_expires_at . ,(gascity-cockpit-test--ts 300))))
         (items (gascity-dashboard--needs-you
                 (gascity-cockpit-test--ctx :beads (list bead) :sessions sessions))))
    (should-not items)
    ;; The Work row still shows the holder and its age (and the lease is
    ;; visible in the bead drawer).
    (let ((text (gascity-cockpit-test--text
                 (gascity-dashboard--work-lines
                  (gascity-cockpit-test--ctx :beads (list bead) :sessions sessions)))))
      (should (string-match-p "ga-busy +ec-busy +10m" text)))))

(ert-deftest gascity-test-cockpit-needs-you-stale-work-joins-session-id ()
  "A bead claimed with a supervisor session id (`ec-wisp-…', not the
`<role>-<handle>' form) joins the live session on its id: a running
worker is no dead assignee."
  (let* ((sessions (list `((id . "ec-wisp-qcz1lk")
                           (agent_name . "gascity.el/gc.implementation-worker-2")
                           (state . "active")
                           (session_name . "gc__implementation-worker-ec-wisp-qcz1lk"))))
         (bead `((id . "ga-o7vtw") (status . "in_progress")
                 (assignee . "ec-wisp-qcz1lk")
                 (started_at . ,(gascity-cockpit-test--ts 60))
                 (lease_expires_at . ,(gascity-cockpit-test--ts -240))))
         (items (gascity-dashboard--needs-you
                 (gascity-cockpit-test--ctx :beads (list bead) :sessions sessions))))
    (should-not items)))

(ert-deftest gascity-test-cockpit-needs-you-stale-work-skips-noise ()
  "Wisps and session beads in progress are never stale work."
  (let* ((beads (list `((id . "ec-wisp-abcd") (status . "in_progress")
                        (assignee . "gl-wisp-gone")
                        (started_at . ,(gascity-cockpit-test--ts 600)))
                      `((id . "ec-aaaa") (status . "in_progress")
                        (issue_type . "session")
                        (assignee . "gl-wisp-gone")
                        (started_at . ,(gascity-cockpit-test--ts 600)))))
         (items (gascity-dashboard--needs-you
                 (gascity-cockpit-test--ctx :beads beads))))
    (should-not items)))

(ert-deftest gascity-test-cockpit-needs-you-stale-work-render-is-pure ()
  "Stale-work detection and the Work rows reuse the render payloads.
No gc read, sync or async, runs while they compute (ga-o7vtw)."
  (let* ((bead `((id . "ga-stale") (status . "in_progress")
                 (assignee . "gl-wisp-gone")
                 (started_at . ,(gascity-cockpit-test--ts 600))))
         (ctx (gascity-cockpit-test--ctx :beads (list bead)))
         (boom (lambda (&rest args) (error "gc read at render: %S" args))))
    (let ((gascity-dashboard--view nil))
      (cl-letf (((symbol-function 'gascity-reader-read) boom)
                ((symbol-function 'gascity-reader-read-async) boom)
                ((symbol-function 'gascity-reader-run) boom)
                ((symbol-function 'gascity-store-fetch) boom)
                ((symbol-function 'process-file) boom)
                ((symbol-function 'call-process) boom))
        (should (= 1 (length (gascity-dashboard--needs-you ctx))))
        (should (string-match-p "ga-stale"
                                (gascity-cockpit-test--text
                                 (gascity-dashboard--work-lines ctx))))))))

(ert-deftest gascity-test-cockpit-work-lists-in-progress ()
  "Work lists the oldest in-progress rows, with assignee and age, ahead
of the ready beads (ga-o7vtw)."
  (let* ((old `((id . "hwg-old") (status . "in_progress") (priority . 2)
                (title . "Old step") (assignee . "gl-wisp-old")
                (started_at . ,(gascity-cockpit-test--ts 7200))
                (gascity-rig . "hello-world-gstack")))
         (new `((id . "hwg-new") (status . "in_progress") (priority . 2)
                (title . "New step") (assignee . "gl-wisp-new")
                (started_at . ,(gascity-cockpit-test--ts 600))
                (gascity-rig . "hello-world-gstack")))
         (ready '((id . "hwg-rdy") (status . "open") (priority . 2)
                  (title . "Ready one") (gascity-rig . "hello-world-gstack")))
         (lines (gascity-dashboard--work-lines
                 (gascity-cockpit-test--ctx :beads (list new old ready))))
         (text (gascity-cockpit-test--text lines)))
    (should (string-prefix-p "Work  1 ready · 2 in progress" (car lines)))
    (let ((old-pos (string-match "hwg-old" text))
          (new-pos (string-match "hwg-new" text)))
      (should old-pos)
      (should new-pos)
      (should (< old-pos new-pos)))
    (should (string-match-p "hwg-old +gl-wisp-old gone +2h +Old step" text))
    (should (string-match-p "hwg-new +gl-wisp-new gone +10m +New step" text))
    (should (string-match-p "hwg-rdy +P2 +Ready one" text))))

(ert-deftest gascity-test-cockpit-work-convoys-pending-not-zero ()
  "The Work summary never claims `0 convoys' before the convoy read lands.
While the convoys load is pending (or failed) with no snapshot the count
renders as the em-dash placeholder; a settled load shows the real open
count (ga-i3hma)."
  (let* ((beads '(((id . "ga-rdy") (status . "open") (priority . 2)
                   (title . "Ready one"))))
         (pending (gascity-cockpit-test--ctx :beads beads)))
    ;; Override the helper's settled empty convoys load with a pending one.
    (setf (plist-get (plist-get pending :loads) :convoys) (list :state 'pending))
    (let ((header (car (gascity-dashboard--work-lines pending))))
      (should (string-prefix-p "Work  1 ready" header))
      (should (string-match-p "— convoys" header))
      (should-not (string-match-p "0 convoys" header)))
    ;; A failed read with no snapshot is not a zero claim either.
    (setf (plist-get (plist-get pending :loads) :convoys)
          (list :state 'error :error "boom"))
    (let ((header (car (gascity-dashboard--work-lines pending))))
      (should (string-match-p "— convoys" header))
      (should-not (string-match-p "0 convoys" header)))
    ;; Once a snapshot exists the real count (closed excluded) shows.
    (let ((settled (gascity-cockpit-test--ctx
                    :beads beads
                    :convoys '(((id . "cv-1") (status . "open"))
                               ((id . "cv-2") (status . "open"))
                               ((id . "cv-3") (status . "closed"))))))
      (should (string-match-p "2 convoys"
                              (car (gascity-dashboard--work-lines settled)))))))

(ert-deftest gascity-test-cockpit-needs-you-escalated ()
  "▲ bead: labelled gc:escalation (label-regex read) or hold:* (work read)."
  (let* ((esc '((id . "ec-e1") (status . "open") (title . "help")
                (labels . ["gc:escalation"])))
         (hold '((id . "ga-h1") (status . "open") (title . "wait")
                 (labels . ["hold:review"]) (gascity-rig . "gascity.el")))
         (items (gascity-dashboard--needs-you
                 (gascity-cockpit-test--ctx :escalations (list esc) :beads (list hold)))))
    (should (equal (gascity-cockpit-test--kinds items) '((watch "bead") (watch "bead"))))
    (should (string-match-p "escalated" (plist-get (nth 0 items) :text)))
    (should (string-match-p "hold:review" (plist-get (nth 1 items) :text)))))

(ert-deftest gascity-test-cockpit-needs-you-mail-and-store ()
  "▲ mail: one aggregate unread row; ▲ store: warning or partial_errors."
  (let* ((mail (gascity-cockpit-test--json "emacs-city.mail-count.json"))
         (status '((summary . ((store_health . ((warning . t)
                                                 (ratio_mb_per_row . 2.5)))))))
         (items (gascity-dashboard--needs-you
                 (gascity-cockpit-test--ctx :mail mail :status status))))
    (should (equal (gascity-cockpit-test--kinds items)
                   '((watch "mail") (watch "store"))))
    (should (string-match-p "^5 unread" (plist-get (car items) :text))))
  (let ((items (gascity-dashboard--needs-you
                (gascity-cockpit-test--ctx
                 :status '((partial_errors . ["counting retained bead rows: list timed out"]))))))
    (should (string-match-p "list timed out" (plist-get (car items) :text)))))

(ert-deftest gascity-test-cockpit-store-partial-single-label ()
  "A store-health partial keeps one label: gc's, not the view's too (ga-jqt9q.1)."
  (let* ((items (gascity-dashboard--needs-you
                 (gascity-cockpit-test--ctx
                  :status '((partial_errors
                             . ["store health: counting retained bead rows: list timed out"])))))
         (text (plist-get (car items) :text)))
    (should (string-match-p "list timed out" text))
    (should-not (string-match-p "store health: store health:" text))
    (should-not (string-match-p "health: store health:" text))))

(ert-deftest gascity-test-cockpit-store-health-message-dedupes ()
  "The partial helper strips gc's lead label, leaving unlabelled text alone."
  (should (equal (gascity-dashboard--store-health-message
                  "store health: counting retained bead rows")
                 "counting retained bead rows"))
  (should (equal (gascity-dashboard--store-health-message
                  "counting retained bead rows")
                 "counting retained bead rows")))

(ert-deftest gascity-test-cockpit-needs-you-order ()
  "■ items precede ▲ items whatever order the sources yield them."
  (let* ((status '((agents . [((qualified_name . "w") (running . t))])))
         (items (gascity-dashboard--needs-you
                 (gascity-cockpit-test--ctx
                  :status status
                  :mail '((unread . 3))
                  :escalations '(((id . "ec-e") (status . "open")
                                  (labels . ["gc:escalation"])))))))
    (should (equal (mapcar (lambda (i) (plist-get i :level)) items)
                   '(fail watch watch)))))

;;; Noise, caps, ladder

(ert-deftest gascity-test-cockpit-noise-classes ()
  "Nudges, order churn, messages, wisps, sessions and convoys are noise."
  (should (eq (gascity-event-noise '((labels . ["nudge:x"]))) 'nudge))
  (should (eq (gascity-event-noise '((title . "nudge:nudge-1"))) 'nudge))
  (should (eq (gascity-event-noise '((labels . ["order-tracking"]))) 'order))
  (should (eq (gascity-event-noise '((labels . ["order-run:sweep"]))) 'order))
  (should (eq (gascity-event-noise '((issue_type . "message"))) 'message))
  (should (eq (gascity-event-noise '((id . "ec-wisp-3kvmdi"))) 'wisp))
  (should (eq (gascity-event-noise '((issue_type . "session"))) 'session))
  (should (eq (gascity-event-noise '((issue_type . "convoy"))) 'convoy))
  (should-not (gascity-event-noise '((id . "be-3z6o") (issue_type . "task")))))

(ert-deftest gascity-test-cockpit-work-hidden-counts ()
  "Work hides noise with a named tally; a show filter brings it back (D4)."
  (let* ((beads (append
                 (cl-loop for i below 3 collect
                          `((id . ,(format "ec-wisp-n%d" i)) (status . "open")
                            (labels . ["nudge:x"])))
                 (list '((id . "ec-wisp-o") (status . "open")
                         (labels . ["order-tracking"]))
                       '((id . "ec-grfr") (status . "open") (issue_type . "session"))
                       '((id . "ga-1") (status . "open") (priority . 2) (title . "real")))))
         (ctx (gascity-cockpit-test--ctx :beads beads))
         (work (gascity-dashboard--work ctx)))
    (should (= (length (plist-get work :ready)) 1))
    (should (equal (substring-no-properties
                    (gascity-dashboard--hidden-label (plist-get work :hidden)))
                   "(3 nudge · 1 order · 1 session hidden)"))
    (let ((shown (gascity-dashboard--work
                  (gascity-cockpit-test--ctx :beads beads :filters '(:nudges t)))))
      (should (= (length (plist-get shown :ready)) 4)))))

(ert-deftest gascity-test-cockpit-section-cap ()
  "No section shows more than five rows; the rest is one `… N more' line."
  (let* ((beads (cl-loop for i below 12 collect
                         `((id . ,(format "ga-%02d" i)) (status . "open")
                           (priority . 2) (title . ,(format "bead %d" i)))))
         (lines (gascity-dashboard--work-lines
                 (gascity-cockpit-test--ctx :beads beads)))
         (text (gascity-cockpit-test--text lines)))
    (should (= (length lines) 7))       ; header + 5 rows + more
    (should (string-match-p "… 7 more +\\+ more  j b beads" text))
    (should (string-prefix-p "Work  12 ready" (car lines)))))

(ert-deftest gascity-test-cockpit-ladder-from-real-run ()
  "The ladder of build-basic be-52m5 is its ten top-level steps, in order."
  (let* ((beads (append (gascity-cockpit-test--json
                         "emacs-city.bd-list-all-beads.el-runs.json")
                        nil))
         (root (seq-find (lambda (b) (equal (alist-get 'id b) "be-52m5")) beads))
         (graph (seq-filter (lambda (b) (equal (gascity-dashboard--root-of b) "be-52m5"))
                            beads))
         (ladder (gascity-dashboard--ladder root graph)))
    (should (equal (mapcar (lambda (s) (plist-get s :name)) ladder)
                   '("prepare" "requirements" "plan" "plan-review" "decompose"
                     "implement" "summarize-implementation" "review"
                     "finalize" "publish")))
    (should (equal (cdr (gascity-dashboard--ladder-label ladder)) "10/10"))))

(ert-deftest gascity-test-cockpit-activity-folds-churn ()
  "Order firings fold into one ×N row per 15 minutes; signal never folds."
  (let* ((events (gascity-cockpit-test--jsonl "emacs-city.events-2h.jsonl"))
         (model (gascity-event-fold events nil))
         (orders (seq-count (lambda (e) (string-prefix-p "order." (alist-get 'type e)))
                            events)))
    (should (> (cdr model) orders))    ; orders + wisp lifecycle folded
    (should (seq-every-p (lambda (row) (eq (car row) 'churn)) (car model)))
    (should (< (length (car model)) 20))
    (let ((signal '((type . "session.cold_start_timeout") (seq . 1)
                    (ts . "2026-09-25T13:03:00Z") (subject . "x"))))
      (should (eq (car (car (car (gascity-event-fold (list signal) nil))))
                  'event)))
    ;; Unfold shows every event as its own row.
    (should (= (length (car (gascity-event-fold events '(:unfold t))))
               (length events)))))

;;; Keys (§5, §6.2)

(defconst gascity-cockpit-test--view-maps
  '(gascity-dashboard-mode-map gascity-rig-dashboard-mode-map
    gascity-session-detail-mode-map gascity-run-mode-map
    gascity-rig-list-mode-map gascity-session-list-mode-map
    gascity-convoy-list-mode-map gascity-mail-inbox-mode-map
    gascity-order-list-mode-map gascity-dolt-list-mode-map)
  "Every gascity view keymap.")

(ert-deftest gascity-test-cockpit-global-keys-agree ()
  "The §5.1 keys mean the same thing in every view (no collision)."
  (dolist (sym gascity-cockpit-test--view-maps)
    (let ((map (symbol-value sym)))
      (should (eq (keymap-lookup map "?") 'gascity-dispatch))
      (should (eq (keymap-lookup map "j a") 'gascity-jump-agents))
      (should (eq (keymap-lookup map "j j") 'gascity-jump-cockpit))
      (should (eq (keymap-lookup map "TAB") 'gascity-thing-forward))
      (should (eq (keymap-lookup map "<tab>") 'gascity-thing-forward))
      (should (eq (keymap-lookup map "<backtab>") 'gascity-thing-backward))
      (should (eq (keymap-lookup map "S") 'gascity-sling-dispatch))
      (should (keymap-lookup map "g"))
      (should (memq (keymap-lookup map "SPC")
                    '(gascity-thing-toggle gascity-tabulated-detail-toggle)))
      (should (eq (keymap-lookup map "DEL") 'undefined)))))

(defun gascity-cockpit-test--dispatch-suffixes ()
  "Return the (KEY . COMMAND) suffixes of the `?' dispatch."
  (let (out)
    (cl-labels ((walk (node)
                  (cond ((vectorp node) (mapc #'walk node))
                        ((and (consp node) (keywordp (car-safe (cdr-safe node))))
                         nil)
                        ((consp node) (mapc #'walk node))
                        ((and (fboundp 'transient-suffix--eieio-childp)
                              (cl-typep node 'transient-suffix))
                         (push (cons (oref node key) (oref node command)) out)))))
      (walk (get 'gascity-dispatch 'transient--layout)))
    out))

(ert-deftest gascity-test-cockpit-dispatch-keys-match-views ()
  "Every `?' suffix sits under the key it has in the cockpit, uniquely."
  (let ((keys '("j j" "j a" "j r" "j b" "j m" "j e" "j h" "j c" "j o" "j v" "j d"
                "j g" "M" "s" "w" "K" "D" "R" "U" "t" "S" "c" "m" "L" "C" "O"
                "W" "g" "/")))
    (dolist (key keys)
      (let* ((suffix (transient-get-suffix 'gascity-dispatch key))
             (cmd (plist-get (cdr suffix) :command))
             (view (keymap-lookup gascity-dashboard-mode-map key)))
        (should cmd)
        (pcase key
          ("g" (should (eq view 'gascity-dashboard-refresh)))
          ("/" (should (eq view 'gascity-dashboard-filter)))
          (_ (should (eq cmd view))))))
    ;; Unique within the transient.
    (should (= (length keys) (length (delete-dups (copy-sequence keys)))))
    ;; A key the dispatch does not list is not silently rebound there.
    (should-error (transient-get-suffix 'gascity-dispatch "n"))))

(ert-deftest gascity-test-cockpit-filter-letters ()
  "The cockpit `/' menu uses the §5.5/§7.2 letters, `x' resets."
  (dolist (key '("-w" "-n" "-o" "-m" "-r" "-W" "-c" "x"))
    (should (transient-get-suffix 'gascity-dashboard-filter key))))

;;; Mounted cockpit: movement, toggles, drawers (§5.4)

(defun gascity-cockpit-test--scenario-read (args callback &optional _errback &rest _)
  "Canned `gascity-reader-read-async' for a busy emacs-city scenario."
  (funcall
   callback
   (pcase args
     (`("status") (gascity-cockpit-test--json "emacs-city.status.json"))
     (`("session" "list") (gascity-cockpit-test--json "emacs-city.session-list.json"))
     (`("mail" "count") (gascity-cockpit-test--json "emacs-city.mail-count.json"))
     (`("events" . ,_)
      (cons (append (gascity-cockpit-test--jsonl "emacs-city.events-2h.jsonl")
                    (seq-take (gascity-cockpit-test--jsonl
                               "emacs-city.events-24h-signal-sample.jsonl")
                              30))
            0))
     (`("convoy" "list") (gascity-cockpit-test--json "emacs-city.convoy-list.json"))
     (`("rig" "list") (gascity-cockpit-test--json "emacs-city.rig-list.json"))
     (`("bd" "list" "--label-regex" . ,_) [])
     (`("bd" "list" "--all" . ,_) [])
     (`("bd" "list" "--status" ,_ "-n" "0" "--rig" ,rig)
      (gascity-cockpit-test--json
       (format "emacs-city.bd-list-open-inprogress-%s.json" rig)))
     (`("bd" "list" "--status" . ,_)
      (gascity-cockpit-test--json "emacs-city.bd-list-open-inprogress.json"))
     (_ (error "Unexpected read %S" args))))
  nil)

(defmacro gascity-cockpit-test--with-cockpit (&rest body)
  "Mount the cockpit on canned payloads and run BODY in its buffer."
  (declare (indent 0))
  `(let ((vui-render-delay nil)
         (gascity-dashboard-filters nil)
         (buf (get-buffer-create "*gascity-cockpit-test*")))
     (cl-letf (((symbol-function 'gascity-reader-read-async)
                #'gascity-cockpit-test--scenario-read)
               ((symbol-function 'gascity-rigs-cached) (lambda (&rest _) nil))
               ((symbol-function 'gascity-rigs-remember) (lambda (r &rest _) r)))
       (unwind-protect
           (save-window-excursion
             (with-current-buffer buf (gascity-dashboard-mode))
             (vui-mount (vui-component 'gascity-dashboard-app :initial-filters nil)
                        (buffer-name buf))
             (with-current-buffer buf ,@body))
         (kill-buffer buf)))))

(defun gascity-cockpit-test--line-at-thing ()
  "Return the text of the line at point."
  (buffer-substring-no-properties (line-beginning-position) (line-end-position)))

(ert-deftest gascity-test-cockpit-renders-sections-in-order ()
  "The mounted cockpit renders the six sections, in order, under 80 lines."
  (gascity-cockpit-test--with-cockpit
    (let ((text (buffer-string)))
      (should (< (count-lines (point-min) (point-max)) 80))
      (let ((pos (mapcar (lambda (title)
                           (string-match (concat "^" title "\\b") text))
                         '("Needs you" "Moving" "Agents" "Work" "Activity" "Rigs"))))
        (should (seq-every-p #'numberp pos))
        (should (equal pos (sort (copy-sequence pos) #'<))))
      (should (string-match-p "^emacs-city  ~/emacs-city\\|^emacs-city  /home" text))
      ;; No apology line mentions a missing gc surface.
      (should-not (string-match-p "no JSON\\|not exposed\\|json_unsupported\\|(mode —)\\|api —"
                                  text)))))

(ert-deftest gascity-test-cockpit-tab-visits-things-in-order ()
  "TAB visits exactly the things (headers, rows, folds, more lines) in order,
wrapping at the end; decoration is skipped."
  (gascity-cockpit-test--with-cockpit
    (let ((starts (beads-thing-starts))
          (visited nil))
      (should (> (length starts) 8))
      (goto-char (point-min))
      (dotimes (_ (length starts))
        (gascity-thing-forward 1)
        (push (point) visited))
      (should (equal (nreverse visited) starts))
      ;; One more TAB wraps to the first thing.
      (gascity-thing-forward 1)
      (should (= (point) (car starts)))
      ;; Top lines and blank lines are not things.
      (should-not (get-text-property (point-min) 'beads-thing))
      ;; Every section header is a thing, in order.
      (should (equal (seq-keep (lambda (p)
                                 (let ((th (get-text-property p 'beads-thing)))
                                   (and (eq (plist-get th :kind) 'section)
                                        (plist-get th :id))))
                               starts)
                     '("needs-you" "moving" "agents" "work" "activity" "rigs")))
      ;; S-TAB from the first thing wraps to the last.
      (goto-char (car starts))
      (gascity-thing-backward 1)
      (should (= (point) (car (last starts)))))))

(ert-deftest gascity-test-cockpit-spc-toggles-each-kind ()
  "SPC folds a section, expands a fold row, opens a drawer; state survives g."
  (gascity-cockpit-test--with-cockpit
    ;; Section header: fold.
    (goto-char (point-min))
    (re-search-forward "^Rigs")
    (beginning-of-line)
    (gascity-thing-toggle)
    (should (string-match-p "^▸ Rigs" (buffer-string)))
    (should-not (string-match-p "~/workspace/beads.el" (buffer-string)))
    ;; Refresh keeps the fold.
    (gascity-dashboard-refresh)
    (should (string-match-p "^▸ Rigs" (buffer-string)))
    ;; Fold row: ▸ stopped expands in place.
    (goto-char (point-min))
    (re-search-forward "▸ stopped")
    (gascity-thing-toggle)
    (should (string-match-p "▾ stopped" (buffer-string)))
    (should (string-match-p "^  ○ bd.dog-1 " (buffer-string)))
    ;; Row: an agent's drawer opens beneath it.
    (goto-char (point-min))
    (re-search-forward "^  ○ mayor")
    (gascity-thing-toggle)
    (forward-line 1)
    (should (string-match-p "│ session ec-grfr" (gascity-cockpit-test--line-at-thing)))
    (gascity-dashboard-refresh)
    (should (string-match-p "│ session ec-grfr" (buffer-string)))
    ;; SPC again closes it.
    (goto-char (point-min))
    (re-search-forward "^  ○ mayor")
    (gascity-thing-toggle)
    (should-not (string-match-p "│ session ec-grfr" (buffer-string)))
    ;; A churn fold expands into its events.
    (goto-char (point-min))
    (re-search-forward "×[0-9]+ +order.fired/completed")
    (let ((before (count-lines (point-min) (point-max))))
      (gascity-thing-toggle)
      (should (> (count-lines (point-min) (point-max)) before)))))

(ert-deftest gascity-test-cockpit-ret-never-folds ()
  "RET on a section header opens its view instead of folding it."
  (gascity-cockpit-test--with-cockpit
    (let (opened)
      (cl-letf (((symbol-function 'gascity-jump-agents)
                 (lambda () (interactive) (setq opened 'agents))))
        (goto-char (point-min))
        (re-search-forward "^Agents")
        (gascity-dashboard-activate)
        (should (eq opened 'agents))
        (should-not (string-match-p "^▸ Agents" (buffer-string)))))))

(ert-deftest gascity-test-cockpit-filter-rerenders-and-remembers ()
  "A `/' change applies at once and is remembered for the city."
  (gascity-cockpit-test--with-cockpit
    (should (string-match-p "(2 session hidden)" (buffer-string)))
    (gascity-filter-set :unfold t)
    (should (plist-get (gascity-dashboard--filters) :unfold))
    (should (plist-get (alist-get (gascity-dashboard--city-key)
                                  gascity-dashboard-filters nil nil #'equal)
                       :unfold))
    (should-not (string-match-p "churn folded" (buffer-string)))
    (funcall gascity-filter-reset-function)
    (should-not (gascity-dashboard--filters))))

;;; Movement in the other views (§5.4)

(ert-deftest gascity-test-vui-views-stamp-things-and-fold ()
  "A vui view without its own stamps gets things from its row identities;
SPC on a header folds that section, and the fold is re-applied."
  (gascity-test-with-temp-view
    (gascity-section-mode)
    (let ((inhibit-read-only t))
      (insert (propertize "Agents  1 running" 'gascity-section t) "\n"
              "  " (propertize "● rig/a" 'gascity-bead "ga-1") "\n"
              "\n"
              (propertize "Ready  none" 'gascity-section t) "\n"))
    (goto-char (point-min))              ; on the first thing already
    (gascity-thing-forward 1)
    (should (looking-at "● rig/a"))
    (gascity-thing-forward 1)
    (should (looking-at "Ready"))
    (gascity-thing-forward 1)            ; wraps
    (should (looking-at "Agents"))
    (gascity-thing-toggle)
    (should (invisible-p (save-excursion (forward-line 1) (point))))
    (gascity-section--apply-folds)       ; as after a re-render
    (should (invisible-p (save-excursion (forward-line 1) (point))))
    (gascity-thing-toggle)
    (should-not (invisible-p (save-excursion (forward-line 1) (point))))))

(ert-deftest gascity-test-tabulated-detail-window ()
  "SPC shows the row's detail in a side window; `q' closes it first."
  (let ((buf (get-buffer-create "*gascity-detail-test*")))
    (unwind-protect
        (save-window-excursion
          (delete-other-windows)
          (switch-to-buffer buf)
          (cl-letf (((symbol-function 'gascity-convoy-list-refresh) #'ignore))
            (gascity-convoy-list-mode))
          (setq tabulated-list-entries
                (list (list '((id . "ga-1ekj") (title . "sling-ga-rs12"))
                            (vector "ga-1ekj" "sling-ga-rs12" "open" "1/1"))))
          (tabulated-list-print)
          (goto-char (point-min))
          (gascity-tabulated-detail-toggle)
          (let ((win (gascity-tabulated--detail-window)))
            (should (window-live-p win))
            (should (string-match-p "ga-1ekj"
                                    (with-current-buffer (window-buffer win)
                                      (buffer-string))))
            (should (eq (selected-window) (get-buffer-window buf))))
          (gascity-tabulated-quit)
          (should-not (gascity-tabulated--detail-window))
          (should (eq (window-buffer) buf)))
      (kill-buffer buf)
      (when (get-buffer "*gascity-detail*") (kill-buffer "*gascity-detail*")))))

(ert-deftest gascity-test-rig-dashboard-keys ()
  "The rig dashboard gains `l' (git log) and keeps the agent keys (§7.13)."
  (should (eq (keymap-lookup gascity-rig-dashboard-mode-map "l")
              #'gascity-rig-dashboard-log))
  (should (eq (keymap-lookup gascity-dashboard-mode-map "l")
              #'gascity-dashboard-rig-log)))

(ert-deftest gascity-test-cockpit-jump-needs-a-command ()
  "A jump target must be a command: `j m' opens the `gascity-mail' inbox
\(the mail class is `gascity-mail-message', so the name is free)."
  (should (commandp 'gascity-mail))
  (let (called)
    (cl-letf (((symbol-function 'gascity-mail)
               (lambda () (interactive) (setq called 'inbox))))
      (gascity-jump-mail)
      (should (eq called 'inbox))))
  (let ((msg nil))
    (cl-letf (((symbol-function 'message)
               (lambda (fmt &rest args) (setq msg (apply #'format fmt args)))))
      (gascity-jump--call '(gascity-no-such-view) "Health")
      (should (equal msg "The Health view is not available yet")))))

(ert-deftest gascity-test-cockpit-moving-run-with-worker ()
  "Moving shows an active run's ladder, active step and progress, with its
live worker nested once (a looping step and its iteration share a worker)."
  (let* ((graph (mapcar
                 (lambda (b)
                   (let ((ref (alist-get 'gc.step_ref (alist-get 'metadata b))))
                     (cond ((equal ref "build-basic.prepare")
                            (cons '(status . "closed") b))
                           ((member ref '("build-basic.requirements"
                                          "requirements.iteration.1"))
                            (append `((status . "in_progress")
                                      (assignee . "gc__requirements-planner-ec-fl8o")
                                      (updated_at . ,(gascity-cockpit-test--ts 180)))
                                    b))
                           (t (cons '(status . "open") b)))))
                 (seq-filter (lambda (b) (equal (gascity-dashboard--root-of b) "be-52m5"))
                             (append (gascity-cockpit-test--json
                                      "emacs-city.bd-list-all-beads.el-runs.json")
                                     nil))))
         (root `((id . "be-52m5") (status . "in_progress") (title . "build-basic")
                 (created_at . ,(gascity-cockpit-test--ts 7200))
                 (updated_at . ,(gascity-cockpit-test--ts 100))
                 (metadata . ((gc.kind . "workflow") (gc.formula_name . "build-basic")))
                 (gascity-rig . "beads.el")))
         (beads (cons root (seq-filter (lambda (b) (equal (alist-get 'status b)
                                                          "in_progress"))
                                       graph)))
         (sessions (list `((id . "ec-fl8o")
                           (agent_name . "beads.el/gc.requirements-planner-1")
                           (state . "active")
                           (session_name . "gc__requirements-planner-ec-fl8o")
                           (last_active . ,(gascity-cockpit-test--ts 180)))))
         (ctx (plist-put (gascity-cockpit-test--ctx :beads beads :sessions sessions)
                         :run-beads (cons root graph)))
         (text (gascity-cockpit-test--text
                (let ((gascity-dashboard--view nil))
                  (gascity-dashboard--moving-lines ctx)))))
    (should (string-match-p "^Moving  1 run · 1 worker" text))
    (should (string-match-p
             "⬣ be-52m5 +build-basic +◆⬣········ +requirements +1/10 +running ~2h +beads.el"
             text))
    (should (string-match-p "└ ● requirements-planner-1 +be-bcb5 +Generate requirements"
                            text))
    (should (= 1 (cl-count ?└ text)))))

(ert-deftest gascity-test-cockpit-moving-ladder-matches-runs-view ()
  "Moving shows the same ladder, label and count as the Runs view for one
run, from the same payload: closed steps count (burningswell showed
`0/5' in the cockpit for `5/10' in Runs — the cockpit's graph lacked
the closed steps)."
  (require 'gascity-runs)
  (let* ((graph (mapcar
                 (lambda (b)
                   (let ((ref (alist-get 'gc.step_ref (alist-get 'metadata b))))
                     (cond ((member ref '("build-basic.prepare" "build-basic.requirements"
                                          "requirements.iteration.1" "build-basic.plan"
                                          "plan.iteration.1"))
                            (cons '(status . "closed") b))
                           ((member ref '("build-basic.plan-review"))
                            (append `((status . "in_progress")
                                      (updated_at . ,(gascity-cockpit-test--ts 60)))
                                    b))
                           (t (cons '(status . "open") b)))))
                 (seq-filter (lambda (b) (equal (gascity-dashboard--root-of b) "be-52m5"))
                             (append (gascity-cockpit-test--json
                                      "emacs-city.bd-list-all-beads.el-runs.json")
                                     nil))))
         (root `((id . "be-52m5") (status . "in_progress") (title . "build-basic")
                 (created_at . ,(gascity-cockpit-test--ts 7200))
                 (updated_at . ,(gascity-cockpit-test--ts 60))
                 (metadata . ((gc.kind . "workflow") (gc.formula_name . "build-basic")))
                 (gascity-rig . "beads.el")))
         ;; The work read: open and in-progress beads only.
         (work (cons root (seq-remove (lambda (b) (equal (alist-get 'status b) "closed"))
                                      graph)))
         ;; The Runs entry: every run bead, closed steps included.
         (run-beads (cons root graph))
         (index (gascity-runs-index run-beads))
         (summary (gascity-runs-summary index root))
         (ladder (substring-no-properties
                  (gascity-dashboard--ladder-string (plist-get summary :ladder))))
         (label (gascity-dashboard--ladder-label (plist-get summary :ladder)))
         (ctx (plist-put (gascity-cockpit-test--ctx :beads work) :run-beads run-beads))
         (text (gascity-cockpit-test--text
                (let ((gascity-dashboard--view nil))
                  (gascity-dashboard--moving-lines ctx)))))
    (should (equal (cdr label) "3/10"))
    (should (string-prefix-p "◆◆◆⬣" ladder))
    (should (string-match-p (concat "⬣ be-52m5 +build-basic +" (regexp-quote ladder)
                                    " +" (regexp-quote (car label))
                                    " +" (regexp-quote (cdr label)))
                            text))))

(ert-deftest gascity-test-cockpit-moving-ladder-pending-until-runs-read ()
  "Before the Runs entry lands the ladder reads `…', never a partial one."
  (let* ((root `((id . "be-52m5") (status . "in_progress") (title . "build-basic")
                 (created_at . ,(gascity-cockpit-test--ts 7200))
                 (metadata . ((gc.kind . "workflow") (gc.formula_name . "build-basic")))))
         (ctx (gascity-cockpit-test--ctx :beads (list root)))
         (text (gascity-cockpit-test--text
                (let ((gascity-dashboard--view nil))
                  (gascity-dashboard--moving-lines ctx)))))
    (should (string-match-p "⬣ be-52m5 +build-basic +… " text))
    (should-not (string-match-p "0/" text))))

;; An in-progress bead with no assignee outside any run
;; (burningswell's bs-bidj.1): it stays in Moving, labelled.
(ert-deftest gascity-test-cockpit-moving-unassigned-bead ()
  "An in-progress bead nobody holds reads `unassigned', never a blank
name, and is no worker."
  (let* ((bead `((id . "bs-bidj.1") (status . "in_progress") (issue_type . "task")
                 (title . "OIDC 1a: Hydra infrastructure")
                 (updated_at . ,(gascity-cockpit-test--ts 3600))))
         (ctx (gascity-cockpit-test--ctx :beads (list bead)))
         (text (gascity-cockpit-test--text
                (let ((gascity-dashboard--view nil))
                  (gascity-dashboard--moving-lines ctx)))))
    (should (string-match-p "^Moving  0 runs · 0 workers" text))
    (should (string-match-p "^  ○ unassigned +bs-bidj.1 +OIDC 1a" text))))

;;; QA cockpit pass: #6, #7, #10

(ert-deftest gascity-test-cockpit-needs-you-groups-pool-restarts ()
  "Repeated cold starts of one pool are one row, labelled by the agent
or pool (not the tmux prefix), ×N with the latest age; RET opens the
agent when one matches, else the Agents view (QA #6)."
  (let* ((ev (lambda (id secs)
               `((type . "session.cold_start_timeout") (seq . ,secs)
                 (subject . ,(concat "bd__dog-" id))
                 (ts . ,(gascity-cockpit-test--ts secs)))))
         (events (list (funcall ev "ec-a1" 600) (funcall ev "ec-a2" 300)
                       (funcall ev "ec-a3" 60)
                       `((type . "session.cold_start_timeout") (seq . 9)
                         (subject . "gc__solo-worker-ec-b1")
                         (ts . ,(gascity-cockpit-test--ts 30)))))
         (status '((agents . [((qualified_name . "bd.dog-1"))
                              ((qualified_name . "bd.dog-2"))
                              ((qualified_name . "beads.el/gc.solo-worker"))])))
         (items (gascity-dashboard--needs-you
                 (gascity-cockpit-test--ctx :events events :status status))))
    (should (= (length items) 2))
    (let ((pool (seq-find (lambda (i) (string-match-p "bd\\.dog" (plist-get i :text)))
                          items))
          (solo (seq-find (lambda (i) (string-match-p "solo" (plist-get i :text)))
                          items)))
      (should (equal (plist-get pool :text) "bd.dog  cold start timeout ×3"))
      (should (equal (plist-get pool :right) "ec-a3"))
      (should (eq (plist-get (plist-get pool :props) 'gascity-dashboard-target)
                  #'gascity-jump-agents))
      (should (equal (plist-get solo :text)
                     "beads.el/gc.solo-worker  cold start timeout"))
      (let ((target (plist-get (plist-get solo :props) 'gascity-dashboard-target))
            opened)
        (should (commandp target))
        (cl-letf (((symbol-function 'gascity-polecat-detail)
                   (lambda (agent) (setq opened (gascity-agent-name agent)))))
          (call-interactively target))
        (should (equal opened "beads.el/gc.solo-worker"))))))

(ert-deftest gascity-test-cockpit-top-line-agrees-with-agents ()
  "The top line counts running agents as the Agents section does (idle is
not running) and shows ▲ when gc reports degraded (QA #7)."
  (let* ((status '((city_name . "c")
                   (health . ((degraded . t) (signals . ["no_agents_running"])))
                   (agents . [((qualified_name . "a")) ((qualified_name . "b"))])))
         (sessions (list `((id . "c-1") (agent_name . "a") (state . "active")
                           (last_active . ,(gascity-cockpit-test--ts 99999)))))
         (ctx (gascity-cockpit-test--ctx :status status :sessions sessions))
         (line (substring-no-properties (gascity-dashboard--summary-line ctx))))
    (should (string-match-p "agents 0/2 ▲" line))
    (should (string-match-p "1 idle" (gascity-cockpit-test--text
                                      (let ((gascity-dashboard--view nil))
                                        (gascity-dashboard--agents-lines ctx)))))))

(ert-deftest gascity-test-cockpit-dispatch-costs-and-live ()
  "The `?' dispatch lists `j $' and shows the live state in its header (QA #10)."
  (should (eq (plist-get (cdr (transient-get-suffix 'gascity-dispatch "j $")) :command)
              'gascity-jump-costs))
  (cl-letf (((symbol-function 'gascity-context-city-root-cached)
             (lambda (&rest _) "/home/u/city/"))
            ((symbol-function 'gascity-context-city-root)
             (lambda (&rest _) (error "Sync walk from the dispatch header")))
            ((symbol-function 'gascity-live-header-string)
             (lambda (&rest _) "● live")))
    (let ((title (substring-no-properties (gascity-dispatch--title))))
      (should (string-match-p "Gas City  city  .*● live" title)))))

(ert-deftest gascity-test-dashboard-remembers-full-rig-list ()
  "The cockpit seeds the rig memo from the full `gc rig list' when it
has landed — it carries the HQ rig `gc status' omits — and falls back
to the status rows only while the rig-list read is in flight (WI-11
finding F4)."
  (let (seen)
    (cl-letf (((symbol-function 'gascity-rigs-remember)
               (lambda (rigs &rest _) (setq seen rigs) rigs)))
      (gascity-dashboard--remember-rigs
       (vector '((name . "emacs-city") (prefix . "ec") (hq . t))
               '((name . "gascity.el") (prefix . "ga")))
       (vector '((name . "gascity.el") (prefix . "ga"))))
      (should (equal (mapcar #'gascity-rig-name seen) '("emacs-city" "gascity.el")))
      ;; Cold rig list: the status rows seed the memo as before.
      (setq seen nil)
      (gascity-dashboard--remember-rigs
       nil (vector '((name . "gascity.el") (prefix . "ga"))))
      (should (equal (mapcar #'gascity-rig-name seen) '("gascity.el"))))))

(ert-deftest gascity-test-cockpit-rigs-context-prefers-rig-list ()
  "The Rigs context prefers `gc rig list', which carries the HQ city rig
`gc status' omits, so the section agrees with `gascity-rig-list'
\(ga-jqt9q.4)."
  (let* ((status (gascity-cockpit-test--json "emacs-city.status.json"))
         (rig-list (gascity-cockpit-test--json "emacs-city.rig-list.json"))
         (ctx (gascity-dashboard--context
               (list :status (gascity-cockpit-test--load status)
                     :rigs (gascity-cockpit-test--load rig-list))
               nil (float-time))))
    (should (equal (mapcar (lambda (r) (alist-get 'name r)) (plist-get ctx :rigs))
                   '("emacs-city" "beads.el" "gascity.el")))
    ;; The HQ prefix joins the prefix map too, for id routing.
    (should (equal (cdr (assoc "emacs-city" (plist-get ctx :rig-prefixes))) "ec"))))

(ert-deftest gascity-test-cockpit-rigs-context-falls-back-to-status ()
  "Without a rig-list load the Rigs context falls back to `gc status'."
  (let* ((status (gascity-cockpit-test--json "emacs-city.status.json"))
         (ctx (gascity-dashboard--context
               (list :status (gascity-cockpit-test--load status))
               nil (float-time))))
    (should (equal (mapcar (lambda (r) (alist-get 'name r)) (plist-get ctx :rigs))
                   '("beads.el" "gascity.el")))))

(ert-deftest gascity-test-cockpit-rigs-section-includes-hq ()
  "The Rigs section lists the HQ city rig; its count matches its rows."
  (gascity-cockpit-test--with-cockpit
    (let ((text (buffer-string)))
      (should (string-match-p "^Rigs  3" text))
      (should (string-match-p "  emacs-city +ec " text))
      (should (string-match-p "  beads.el +be " text))
      (should (string-match-p "  gascity.el +ga " text)))))

(ert-deftest gascity-test-cockpit-rigs-hq-row-counts-city-agents ()
  "The HQ row counts city-scope agents and is marked `(HQ)' (ga-4mvlw.2).
City-level agents (the mayor, pool slots, city dispatchers) carry no
`:rig', so matching the HQ row by name always read 0/0 even though the
top line counted them.  The HQ row matches the rig-less agents instead;
per-rig rows keep counting only their own agents."
  (let* ((status '((city_name . "emacs-city")
                   (agents . [((qualified_name . "bd.dog-1") (running . t))
                              ((qualified_name . "mayor") (running . t))
                              ((qualified_name . "beads.el/worker") (running . t))])))
         (ctx (gascity-cockpit-test--ctx :status status)))
    (plist-put ctx :rigs
               (list '((name . "emacs-city") (prefix . "ec") (hq . t)
                       (path . "/home/roman/emacs-city"))
                     '((name . "beads.el") (prefix . "be")
                       (path . "/home/roman/workspace/beads.el"))))
    (let* ((lines (gascity-dashboard--rigs-lines ctx))
           (hq (seq-find (lambda (l) (string-match-p "emacs-city" l)) lines))
           (be (seq-find (lambda (l) (string-match-p "beads\\.el" l)) lines)))
      (should hq)
      (should be)
      ;; HQ: the two rig-less agents, marked as the city HQ.
      (should (string-match-p "2/2 agents" hq))
      (should (string-match-p "(HQ)" hq))
      ;; Per-rig rows are untouched: only their own agents, no HQ mark.
      (should (string-match-p "1/1 agents" be))
      (should-not (string-match-p "(HQ)" be)))))

;;; Agents section cap and order (ga-boawq)

(defun gascity-cockpit-test--agent (name state &optional ago)
  "Return an agent plist NAME in STATE, last active AGO seconds ago.
The name doubles as the row's `:object', so a rendered row is findable
by its `gascity-agent' text property."
  (list :name name :state state :provider "pi" :object name
        :active (and ago (gascity-cockpit-test--ts ago))))

(defun gascity-cockpit-test--agents-lines (agents &optional view)
  "Return the rendered Agents section lines for AGENTS under VIEW."
  (let ((gascity-dashboard--view view))
    (gascity-dashboard--agents-lines
     (list :agents agents :now (float-time) :view view))))

(defun gascity-cockpit-test--agent-rows (lines)
  "Return the agent names of the item rows in LINES, in render order."
  (delq nil (mapcar (lambda (line)
                      (and (> (length line) 0)
                           (get-text-property 0 'gascity-agent line)))
                    lines)))

(defun gascity-cockpit-test--agents (specs)
  "Return agent plists from SPECS, a list of (NAME STATE AGO)."
  (mapcar (lambda (spec)
            (apply #'gascity-cockpit-test--agent spec))
          specs))

(ert-deftest gascity-test-cockpit-agents-eight-running-fit-without-more ()
  "Eight running agents are all shown, with no `… more' line (ga-boawq)."
  (let* ((agents (gascity-cockpit-test--agents
                  (cl-loop for i below 8
                           collect (list (format "rig/run-%d" i) 'running (* 10 i)))))
         (lines (gascity-cockpit-test--agents-lines agents))
         (text (gascity-cockpit-test--text lines)))
    (should (= 8 (length (gascity-cockpit-test--agent-rows lines))))
    (should-not (string-match-p "… [0-9]+ more" text))
    (dolist (agent agents)
      (should (string-match-p (regexp-quote (plist-get agent :name)) text)))))

(ert-deftest gascity-test-cockpit-agents-cap-at-eight-running-first ()
  "Ten agents show exactly eight rows, every running agent before the
rest, and one `… 2 more' line (ga-boawq)."
  (let* ((agents (gascity-cockpit-test--agents
                  (append (cl-loop for i below 8
                                   collect (list (format "rig/run-%d" i)
                                                 'running (* 10 i)))
                          (list '("rig/idle-0" idle 5)
                                '("rig/idle-1" idle 6)))))
         (lines (gascity-cockpit-test--agents-lines agents))
         (rows (gascity-cockpit-test--agent-rows lines))
         (text (gascity-cockpit-test--text lines)))
    (should (= 8 (length rows)))
    (should (equal (seq-take rows 8)
                   (cl-loop for i below 8 collect (format "rig/run-%d" i))))
    (should-not (string-match-p "rig/idle-" (gascity-cockpit-test--text rows)))
    (should (string-match-p "… 2 more" text))))

(ert-deftest gascity-test-cockpit-agents-running-first-over-attention-states ()
  "Running agents sort ahead of stalled/unknown in the cockpit section;
the shared order (Agents view, rig dashboard) still puts attention first.
Six running + three unknown + one idle shows the six running and two
unknown rows (ga-boawq)."
  (let* ((agents (gascity-cockpit-test--agents
                  (append (cl-loop for i below 6
                                   collect (list (format "rig/run-%d" i)
                                                 'running (* 10 i)))
                          (cl-loop for i below 3
                                   collect (list (format "rig/unk-%d" i)
                                                 'unknown 0))
                          (list '("rig/idle-0" idle 1)))))
         (lines (gascity-cockpit-test--agents-lines agents))
         (rows (gascity-cockpit-test--agent-rows lines))
         (text (gascity-cockpit-test--text lines)))
    (should (= 8 (length rows)))
    (should (equal (seq-take rows 6)
                   (cl-loop for i below 6 collect (format "rig/run-%d" i))))
    (should (= 2 (seq-count (lambda (name) (string-prefix-p "rig/unk-" name)) rows)))
    (should-not (member "rig/idle-0" rows))
    (should (string-match-p "… 2 more" text))
    ;; The summary line is unchanged: one state truth.
    (should (string-prefix-p "Agents  6 running · 1 idle · 3 unknown" text))
    ;; The shared order is untouched: attention first.
    (let ((stalled (gascity-cockpit-test--agent "rig/stalled" 'stalled 100))
          (running (gascity-cockpit-test--agent "rig/running" 'running 1000)))
      (should (gascity-status--agent-order stalled running))
      (should-not (gascity-status--agent-order running stalled))
      (should (gascity-status--agent-order running stalled t))
      (should-not (gascity-status--agent-order stalled running t)))))

(ert-deftest gascity-test-cockpit-agents-running-by-recent-activity ()
  "Running agents sort by most recent activity, ahead of an idle agent
that was active more recently (ga-boawq)."
  (let* ((agents (gascity-cockpit-test--agents
                  '(("rig/old" running 1000)
                    ("rig/new" running 10)
                    ("rig/mid" running 100)
                    ("rig/idle" idle 1))))
         (rows (gascity-cockpit-test--agent-rows
                (gascity-cockpit-test--agents-lines agents))))
    (should (equal rows '("rig/new" "rig/mid" "rig/old" "rig/idle")))))

(ert-deftest gascity-test-cockpit-agents-stopped-fold-counts-one-row ()
  "The `▸ stopped' fold counts as one of the eight rows and unfolds to
render every asleep agent (ga-boawq)."
  (let* ((agents (gascity-cockpit-test--agents
                  (append (cl-loop for i below 8
                                   collect (list (format "rig/run-%d" i)
                                                 'running (* 10 i)))
                          (list '("rig/still-0" stopped 100)
                                '("rig/still-1" suspended 200)))))
         (closed (gascity-cockpit-test--agents-lines agents))
         (closed-rows (gascity-cockpit-test--agent-rows closed))
         (open (gascity-cockpit-test--agents-lines
                agents '(:expanded ("fold:stopped"))))
         (open-rows (gascity-cockpit-test--agent-rows open)))
    (should (= 7 (length closed-rows)))
    (should-not (member "rig/still-0" closed-rows))
    (should (string-match-p "▸ stopped" (gascity-cockpit-test--text closed)))
    (should (= 9 (length open-rows)))
    (should (equal (seq-take open-rows 7)
                   (cl-loop for i below 7 collect (format "rig/run-%d" i))))
    (should (member "rig/still-0" open-rows))
    (should (member "rig/still-1" open-rows))
    (should (string-match-p "▾ stopped" (gascity-cockpit-test--text open)))))

(ert-deftest gascity-test-cockpit-agents-extra-adds-and-more-routes ()
  "The Agents expansion adds rows to the eight, and the more row still
routes to the Agents view (ga-boawq)."
  (let* ((agents (gascity-cockpit-test--agents
                  (cl-loop for i below 10
                           collect (list (format "rig/run-%d" i)
                                         'running (* 10 i)))))
         (plain (gascity-cockpit-test--agents-lines agents))
         (extra (gascity-cockpit-test--agents-lines agents
                                                    '(:extra (("agents" . 2)))))
         (more (seq-find (lambda (line) (string-match-p "… [0-9]+ more" line))
                         plain)))
    (should (= 8 (length (gascity-cockpit-test--agent-rows plain))))
    (should (= 10 (length (gascity-cockpit-test--agent-rows extra))))
    (should-not (string-match-p "… [0-9]+ more"
                               (gascity-cockpit-test--text extra)))
    (should more)
    (should (eq (get-text-property 0 'gascity-dashboard-target more)
                #'gascity-jump-agents))))

(provide 'gascity-cockpit-test)
;;; gascity-cockpit-test.el ends here
