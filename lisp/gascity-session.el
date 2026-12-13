;;; gascity-session.el --- vui session/polecat detail -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; This file is part of gascity.el.

;;; Commentary:

;; The agent detail (dashboard-v3 §7.4), `i' on an agent anywhere: one
;; agent in a vui buffer, `*gascity-agent: NAME*'.
;;
;;   header      glyph, name, state and last activity; the session id and
;;               tmux name, pool template and provider, worktree, created
;;   Work        the beads in progress (⬣; gc's current one first, its run
;;               below), then the ones assigned but not started
;;   Run         the hooked bead's run: ladder, active step, progress
;;   Transcript  the last ten entries of `gc session logs --json --tail 10'
;;   Mail        the operator's mail from or to this agent
;;   History     the agent's recently closed beads
;;
;; Beads are gathered by assignee (the runtime session name and the
;; qualified name) and by worktree (`metadata.work_dir' — a polecat's
;; finished work is reassigned away from it), then merged.
;;
;; Every read goes through the store (`gascity-store-use'): deduplicated,
;; capped per host, bounded by its deadline, stale-while-revalidate.  `f'
;; opens the standalone log view and follows it (`gc session logs -f',
;; raw text, in `*gascity-log: TARGET*'; over TRAMP a local no-pty ssh
;; pipe, §8.3 R4); `v' peeks; the §5.3 agent keys act on the buffer's
;; agent anywhere.
;;
;; The log view itself (plan §5) has two display modes in the same
;; buffer and mode: a bounded JSON snapshot (`gascity-session-logs',
;; `g'), and the raw `-f' follower (`gascity-session-logs-follow-at-point',
;; `f').  The two share the buffer's target and generation counter.

;;; Code:

(require 'seq)
(require 'wid-edit)
(require 'vui)
(require 'gascity-custom)
(require 'gascity-context)            ; pin-directory (view keyed to its city)
(require 'gascity-domain)             ; typed agent (the detail view's subject)
(require 'gascity-reader)
(require 'gascity-store)              ; gascity-store-use (per-section loads)
(require 'gascity-section)
(require 'gascity-tabulated)         ; shared cell formatters
(require 'gascity-remote)
(require 'gascity-dashboard)          ; ladder, header helpers
(require 'gascity-event)              ; noise classes
(require 'gascity-ui)                ; relative times

;; Openers and agent actions live in sibling modules
;; loaded alongside this one; reference them by name.
(declare-function gascity-dired-at-point "gascity-section")
(declare-function gascity-tmux-at-point "gascity-section")
(declare-function gascity-bead-visit "gascity-section")
(declare-function gascity-run-show "gascity-run")
(declare-function gascity-session-nudge-at-point "gascity-action")
(declare-function gascity-session-suspend-at-point "gascity-action")
(declare-function gascity-session-kill-at-point "gascity-action")
(declare-function gascity-session-wake-at-point "gascity-action")
(declare-function gascity-session-drain-at-point "gascity-action")
(declare-function gascity-session-peek-at-point "gascity-action")
(declare-function gascity-action--read-session "gascity-action")
;; Write verbs (DESIGN-write-actions.md phase 1/2) bound in the keymap:
;; reset/undrain this agent, the bead-dispatch (`c') and sling (`S')
;; menus on the hook/history bead reference at point.
(declare-function gascity-session-reset-at-point "gascity-action")
(declare-function gascity-session-undrain-at-point "gascity-action")
(declare-function gascity-bead-dispatch "gascity-action")
(declare-function gascity-sling-dispatch "gascity-action")

;;; Buffer

(defun gascity-session-detail--buffer-name (name)
  "Return the base detail buffer name for agent NAME.
The `view-buffer' factory (`gascity-view-get-buffer-create') qualifies it
with the host for a remote city, so a local and a remote agent detail
of the same name coexist."
  (format "*gascity-agent: %s*" name))

;;; Data shaping (pure)

(defun gascity-session--find (sessions name)
  "Return the session alist in SESSIONS for agent NAME, or nil.
Matches NAME against the qualified `agent_name', the volatile `name',
and the `alias'."
  (seq-find (lambda (s)
              (member name (list (alist-get 'agent_name s)
                                 (alist-get 'name s)
                                 (alist-get 'alias s))))
            (append sessions nil)))

(defun gascity-session--assignee-keys (agent)
  "Return the distinct assignee strings AGENT's beads may be filed under.
AGENT is a `gascity-agent'.  A polecat's beads are assigned to its runtime
session name (`session-name'); a service agent's to its qualified name
\(`name').  Both are tried so the lookup works for either."
  (seq-uniq (seq-remove #'string-empty-p
                        (delq nil (list (gascity-agent-name agent)
                                        (gascity-agent-session-name agent))))))

(defun gascity-session--bead-args (key rig)
  "Return `gc bd list' args for the beads assigned to KEY, newest first.
Server-side `--assignee' (an exact match) is used rather than fetching a
broad window and filtering client-side: an agent's own beads are easily
buried under a town's many recently-closed order/molecule beads.  RIG,
when non-nil, scopes the query to that rig's bead store."
  (append (list "bd" "list" "--assignee" key)
          (and rig (list "--rig" rig))
          '("--status" "open,in_progress,blocked,deferred,closed"
            "--sort" "updated" "--reverse" "-n" "0")))

(defun gascity-session--worked-args (rig)
  "Return `gc bd list' args for recent beads carrying a `work_dir', newest first.
These are the candidates for an agent's handed-off history: a polecat's
finished beads are reassigned away from it, so they no longer match its
assignee, yet each still records the `metadata.work_dir' it was built in.
Server-side `--has-metadata-key work_dir' keeps the window to beads that
could match — orders, molecules and the like carry none — leaving the path
itself to be matched client-side by `gascity-session--worked-here-p'.  RIG,
when non-nil, scopes the query to that rig's bead store."
  (append (list "bd" "list" "--has-metadata-key" "work_dir")
          (and rig (list "--rig" rig))
          '("--status" "open,in_progress,blocked,deferred,closed"
            "--sort" "updated" "--reverse" "-n" "0")))

(defun gascity-session--worked-here-p (bead work-dir &optional shared)
  "Return non-nil when BEAD was built within WORK-DIR.
WORK-DIR is the agent's own worktree; a bead it worked records a
`metadata.work_dir' equal to it or nested under it (e.g. a polecat's
`…/<agent>/worktrees/<id>').  Both are compared as directories so a sibling
agent such as `…/<agent>-2' never matches.  A nil or empty path on either
side never matches.  SHARED non-nil means WORK-DIR is not the agent's
own (the city root, which the mayor and every city-scope agent share,
with the other agents' directories under `.gc/agents/'): nothing is
attributed by path then — the agent's beads come by assignee alone."
  (let ((bwd (alist-get 'work_dir (alist-get 'metadata bead))))
    (and (not shared)
         (stringp work-dir) (not (string-empty-p work-dir))
         (stringp bwd) (not (string-empty-p bwd))
         (string-prefix-p (file-name-as-directory work-dir)
                          (file-name-as-directory bwd)))))

(defun gascity-session--agent-bead-p (bead)
  "Return non-nil when BEAD is work, not gc bookkeeping.
Session, convoy, nudge, order, message and wisp beads are never an
agent's Work or History (the cockpit's Work hides them the same way)."
  (null (gascity-event-noise bead)))

(defun gascity-session--merge-beads (lists)
  "Concatenate bead LISTS, dropping later duplicates by id.
An agent filed under two assignee keys (qualified name and runtime
session name) cannot have the same bead under both, but de-duping keeps
the merge defensive."
  (let ((seen (make-hash-table :test 'equal))
        (out nil))
    (dolist (bead (apply #'append lists) (nreverse out))
      (let ((id (alist-get 'id bead)))
        (unless (gethash id seen)
          (puthash id t seen)
          (push bead out))))))

(defun gascity-session--combined-status (results)
  "Return one load status for the bead RESULTS (a list of async plists).
`pending' if any is still loading; `error' only if every one errored;
`ready' otherwise (a single key resolving is enough to show data)."
  (cond
   ((seq-some (lambda (r) (eq (plist-get r :status) 'pending)) results) 'pending)
   ((seq-every-p (lambda (r) (eq (plist-get r :status) 'error)) results) 'error)
   (t 'ready)))

(defun gascity-session--in-progress-p (bead)
  "Return non-nil when BEAD's status is in progress."
  (equal (gascity-tabulated--str (alist-get 'status bead)) "in_progress"))

(defun gascity-session--hook-beads (beads &optional current)
  "Return the in-progress BEADS — the work the agent is on now.
CURRENT, the bead id gc records on the session bead
\(`currently_processing_bead_id'), comes first when it is one of them;
gc's pointer can be stale, so it only orders, never adds a bead."
  (let ((hook (seq-filter #'gascity-session--in-progress-p beads)))
    (append (seq-filter (lambda (b) (equal (alist-get 'id b) current)) hook)
            (seq-remove (lambda (b) (equal (alist-get 'id b) current)) hook))))

(defun gascity-session--queued-beads (beads)
  "Return the BEADS assigned to the agent but not started.
Open, blocked or deferred: gc assigns a run's later steps to the worker
up front, so these are its queue, never what it works on now."
  (seq-filter (lambda (b) (member (alist-get 'status b) '("open" "blocked" "deferred")))
              beads))

(defun gascity-session--current-bead-id (session-bead)
  "Return the bead id gc says SESSION-BEAD's session is processing, or nil.
SESSION-BEAD is a `gc bd show SESSION-ID' payload (the session's own
bead); gc keeps `metadata.currently_processing_bead_id' there."
  (let* ((bead (car (gascity-section-beads session-bead)))
         (id (alist-get 'currently_processing_bead_id (alist-get 'metadata bead))))
    (and (stringp id) (not (string-empty-p id)) id)))

(defun gascity-session--history-beads (beads &optional limit)
  "Return the non-in-progress BEADS, newest first, capped at LIMIT."
  (let ((rest (seq-remove #'gascity-session--in-progress-p beads)))
    (if limit (seq-take rest limit) rest)))

;;; Reads — one named argv each, read through the store

(defun gascity-session--sessions-args ()
  "Return the `gc session list' argv of the agent detail."
  '("session" "list"))

(defun gascity-session--graph-args (root rig)
  "Return the argv reading every bead of run ROOT in store RIG."
  (append (list "bd" "list" "--all" "-n" "0" "--brief"
                "--metadata-field" (concat "gc.root_bead_id=" root))
          (and rig (list "--rig" rig))))

(defun gascity-session--logs-args (target)
  "Return the argv of session TARGET's last ten transcript entries."
  (list "session" "logs" target "--tail" "10"))

(defun gascity-session--mail-args ()
  "Return the argv of the operator's inbox (filtered to the agent)."
  '("mail" "inbox"))

;;; Data shaping (pure)

(defun gascity-session--target (agent session)
  "Return the session target of AGENT: its SESSION id, else its name."
  (or (and session (alist-get 'id session)) (gascity-agent-name agent)))

(defun gascity-session--graph-formula (graph)
  "Return the formula name of a run GRAPH (its beads' `gc.step_ref's).
The `workflow-finalize' node is `<formula>.workflow-finalize'; failing
that, the most common first segment of the two-segment step refs."
  (let ((refs (delq nil (mapcar (lambda (b) (alist-get 'gc.step_ref
                                                       (gascity-dashboard--meta b)))
                                graph))))
    (or (seq-some (lambda (r) (and (string-suffix-p ".workflow-finalize" r)
                                   (string-remove-suffix ".workflow-finalize" r)))
                  refs)
        (let ((counts (make-hash-table :test 'equal)) best)
          (dolist (r refs)
            (when (string-match "\\`\\([^.]+\\)\\.[^.]+\\'" r)
              (cl-incf (gethash (match-string 1 r) counts 0))))
          (maphash (lambda (k v) (when (or (null best) (> v (cdr best)))
                                   (setq best (cons k v))))
                   counts)
          (car best)))))

(defun gascity-session--entry-summary (entry)
  "Return (ROLE . SUMMARY) of a `gc session logs' transcript ENTRY."
  (let* ((type (alist-get 'type entry))
         (blocks (append (alist-get 'blocks entry) nil))
         (text (gascity-ui-first-line (alist-get 'text entry)))
         (block-text (seq-some (lambda (b) (and (equal (alist-get 'type b) "text")
                                                (gascity-ui-first-line
                                                 (alist-get 'text b))))
                               blocks))
         (tool (seq-find (lambda (b) (equal (alist-get 'type b) "tool_use")) blocks)))
    (cons (pcase type ("tool_result" "tool") ((pred stringp) type) (_ "?"))
          (or text block-text
              (and tool
                   (let ((input (alist-get 'input tool)))
                     (format "%s: %s" (or (alist-get 'name tool) "tool")
                             (or (and (listp input) (alist-get 'command input))
                                 (gascity-ui-first-line (format "%s" input))
                                 ""))))
              (and (equal type "tool_result") "result")
              (and (seq-find (lambda (b) (equal (alist-get 'type b) "thinking")) blocks)
                   "thinking…")
              ""))))

(defun gascity-session--operator-mail (inbox agent)
  "Return the INBOX messages from or to AGENT (a `gascity-agent'), newest first."
  (let* ((name (gascity-agent-name agent))
         (short (gascity-dashboard--short-agent name))
         (mine (lambda (who) (and (stringp who)
                                  (let ((w (string-remove-suffix "/" who)))
                                    (or (equal w name) (equal w short)
                                        (equal (gascity-dashboard--short-agent w)
                                               short)))))))
    (sort (seq-filter (lambda (m) (or (funcall mine (alist-get 'from m))
                                      (funcall mine (alist-get 'to m))))
                      (append (alist-get 'messages inbox) nil))
          (lambda (a b) (string> (or (alist-get 'created_at a) "")
                                 (or (alist-get 'created_at b) ""))))))

;;; Rendering (vnodes)

(defun gascity-session--header-vnode (agent session)
  "Return the §7.4 header of AGENT enriched by its live SESSION alist."
  (let* ((name (or (gascity-agent-name agent) "?"))
         (state (if session (or (alist-get 'state session) "active")
                  (if (gascity-agent-running agent) "running" "stopped")))
         (live (and session (equal state "active")))
         (active (and session (alist-get 'last_active session)))
         (row (lambda (label value &optional right)
                (and value (not (string-empty-p value))
                     (vui-text (gascity-ui-right-align
                                (concat "  " (propertize (gascity-ui-fit label 8)
                                                         'face 'gascity-dim)
                                        " " value)
                                (or right "") 78))))))
    (apply #'vui-vstack
           (delq nil
                 (list
                  (vui-text (gascity-ui-right-align
                             (concat (gascity-ui-glyph (if live 'ok 'idle)) " "
                                     (propertize name 'face 'gascity-header))
                             (propertize (concat state
                                                 (if active
                                                     (concat " · last active "
                                                             (gascity-ui-time active))
                                                   ""))
                                         'face 'gascity-dim)
                             78)
                            'gascity-section t)
                  (funcall row "session"
                           (cond (session
                                  (format "%s  %s" (or (alist-get 'id session) "")
                                          (or (alist-get 'session_name session) "")))
                                 ((gascity-agent-sessionless-p name)
                                  (propertize (gascity-agent-sessionless-hint name)
                                              'face 'gascity-dim)))
                           (and (gascity-agent-socket agent)
                                (propertize (concat "tmux " (gascity-agent-socket agent))
                                            'face 'gascity-dim)))
                  (funcall row "pool"
                           (and session (alist-get 'template session))
                           (and session (alist-get 'provider session)
                                (propertize (concat "provider "
                                                    (alist-get 'provider session))
                                            'face 'gascity-dim)))
                  (funcall row "workdir"
                           (gascity-ui-path (or (and session (alist-get 'work_dir session))
                                                (gascity-agent-work-dir agent)))
                           (and session (alist-get 'created_at session)
                                (propertize (concat "created "
                                                    (gascity-ui-ago
                                                     (alist-get 'created_at session)))
                                            'face 'gascity-dim))))))))

;; Kept for the section-header tests: the old state block is the header.
(defalias 'gascity-session--state-vnode #'gascity-session--header-vnode)

(defun gascity-session--bead-row (bead &optional glyph)
  "Return a row for BEAD (GLYPH first), stamped with its id for `RET'."
  (let ((id (gascity-tabulated--str (alist-get 'id bead)))
        (root (gascity-dashboard--root-of bead)))
    (vui-text (concat "  " (or glyph (gascity-ui-glyph 'pending)) " "
                      (gascity-ui-fit id 10) " "
                      (gascity-ui-fit (gascity-tabulated--str (alist-get 'title bead)) 34)
                      " " (gascity-ui-fit (gascity-tabulated--str (alist-get 'status bead)) 12)
                      (if root (propertize (concat " run " root) 'face 'gascity-dim) "")
                      " " (gascity-ui-time (alist-get 'updated_at bead)))
              'gascity-bead id)))

(defun gascity-session--beads-section (title beads status empty-msg)
  "Return the section TITLE listing BEADS at load STATUS.
STATUS is `pending', `error' or `ready'; EMPTY-MSG is kept for callers
of the old signature (an empty section reads `none', §6.1)."
  (ignore empty-msg)
  (gascity-ui-section
   (downcase title) title
   (pcase status
     ('pending (list :state 'pending))
     ('error (list :state 'error :error "bd list failed"))
     (_ (list :state 'ready :data beads)))
   nil
   (lambda (rows) (mapcar #'gascity-session--bead-row rows))))

(defun gascity-session--work-vnode (hook others status)
  "Return the Work section: HOOK beads (⬣, in progress) then OTHERS.
OTHERS are assigned but not started (`gascity-session--queued-beads'):
their status reads `not started', so a run's pre-assigned later step
never reads as the current work.  STATUS is the load state of the reads
behind them."
  (gascity-ui-section
   "work" "Work"
   (pcase status
     ('pending (list :state 'pending))
     ('error (list :state 'error :error "bd list failed"))
     (_ (list :state 'ready :data (append hook others))))
   nil
   (lambda (_)
     (append (mapcar (lambda (b) (gascity-session--bead-row b (gascity-ui-glyph 'active)))
                     hook)
             (mapcar (lambda (b)
                       (gascity-session--bead-row
                        (if (equal (alist-get 'status b) "open")
                            (cons '(status . "not started") b)
                          b)))
                     others)))
   (lambda (_)
     (let ((parts (delq nil (list (and hook (format "%d in progress" (length hook)))
                                  (and others (format "%d not started"
                                                      (length others)))))))
       (if parts (string-join parts " · ") 0)))))

(defun gascity-session--run-vnode (root rig graph-load)
  "Return the Run section of run ROOT in RIG from GRAPH-LOAD, or nil."
  (when root
    (gascity-ui-section
     "run" "Run" graph-load nil
     (lambda (graph)
       (let* ((graph (gascity-section-beads graph))
              (formula (gascity-session--graph-formula graph))
              (ladder (gascity-dashboard--ladder
                       `((metadata . ((gc.formula_name . ,formula)))) graph))
              (label (gascity-dashboard--ladder-label ladder)))
         (list (vui-text (gascity-ui-right-align
                          (concat "  " (gascity-ui-glyph 'active) " "
                                  (gascity-ui-fit root 10) " "
                                  (gascity-ui-fit (or formula "") 14) " "
                                  (gascity-dashboard--ladder-string ladder) "  "
                                  (gascity-ui-fit (car label) 16) " " (cdr label))
                          (propertize "RET" 'face 'gascity-dim) 78)
                         'gascity-bead root
                         'gascity-run-rig (or rig "")))))
     (lambda (graph) (if (gascity-section-beads graph) 1 0)))))

(defun gascity-session--transcript-vnode (load)
  "Return the Transcript section from the `gc session logs' LOAD."
  (progn
    (gascity-ui-section
     "transcript" "Transcript" load nil
     (lambda (data)
       (mapcar (lambda (entry)
                 (let ((s (gascity-session--entry-summary entry)))
                   (vui-text (concat "  " (gascity-ui-clock (alist-get 'timestamp entry))
                                     "  " (gascity-ui-fit (car s) 10) " "
                                     (gascity-ui-truncate (cdr s) 56)))))
               (reverse (append (alist-get 'entries data) nil))))
     (lambda (data) (and (alist-get 'entries data)
                         (format "last %d · f follow  a v peek"
                                 (length (alist-get 'entries data))))))))

(defun gascity-session--mail-vnode (load agent)
  "Return the Mail section: the operator's mail from or to AGENT, from LOAD."
  (gascity-ui-section
   "mail" "Mail with operator"
   (if (memq (plist-get load :state) '(ready stale))
       (plist-put (copy-sequence load) :data
                  (gascity-session--operator-mail (plist-get load :data) agent))
     load)
   nil
   (lambda (messages)
     (mapcar (lambda (m)
               (vui-text (concat "  " (if (alist-get 'read m) " "
                                        (gascity-ui-glyph 'watch))
                                 " " (gascity-ui-fit (gascity-ui-time
                                                      (alist-get 'created_at m))
                                                     5)
                                 " " (gascity-ui-fit (or (alist-get 'subject m) "") 40)
                                 (propertize (concat " from " (or (alist-get 'from m) "?"))
                                             'face 'gascity-dim))))
             (seq-take messages 5)))))

;;; Component

(vui-defcomponent gascity-session-detail-app (agent)
  "The agent detail of AGENT (a `gascity-agent'), dashboard-v3 §7.4.
Every read goes through the store (`gascity-store-use'): deduplicated,
capped per host, bounded by its deadline, stale-while-revalidate."
  :state ((refresh-tick 0))
  :render
  ;; All store hooks run unconditionally, in order, every render.
  (let* ((name (gascity-agent-name agent))
         (rig (gascity-agent-rig agent))
         (keys (gascity-session--assignee-keys agent))
         (key0 (nth 0 keys))
         (key1 (nth 1 keys))
         (work-dir (gascity-agent-work-dir agent))
         (sessions (gascity-ui-store-load
                    (gascity-store-use (gascity-session--sessions-args)
                                       :tick refresh-tick)))
         (session (gascity-session--find
                   (alist-get 'sessions (plist-get sessions :data)) name))
         (target (gascity-session--target agent session))
         (beads0-res (gascity-store-use (and key0 (gascity-session--bead-args key0 rig))
                                        :tick refresh-tick :default []))
         (beads1-res (gascity-store-use (and key1 (gascity-session--bead-args key1 rig))
                                        :tick refresh-tick :default []))
         (beads2-res (gascity-store-use (and (stringp work-dir)
                                             (not (string-empty-p work-dir))
                                             (gascity-session--worked-args rig))
                                        :tick refresh-tick :default []))
         (beads-status (gascity-session--combined-status
                        (list beads0-res beads1-res beads2-res)))
         ;; The city root is shared (the mayor's work_dir): no path match.
         (shared (let ((root (gascity-context-city-root-cached)))
                   (and root (stringp work-dir)
                        (equal (file-name-as-directory work-dir)
                               (file-name-as-directory (file-local-name root))))))
         (agent-beads (seq-filter
                       #'gascity-session--agent-bead-p
                       (gascity-session--merge-beads
                       (list (and (eq (plist-get beads0-res :status) 'ready)
                                  (gascity-section-beads (plist-get beads0-res :data)))
                             (and (eq (plist-get beads1-res :status) 'ready)
                                  (gascity-section-beads (plist-get beads1-res :data)))
                             (and (eq (plist-get beads2-res :status) 'ready)
                                  (seq-filter
                                   (lambda (b) (gascity-session--worked-here-p
                                                b work-dir shared))
                                   (gascity-section-beads
                                    (plist-get beads2-res :data))))))))
         ;; The session's own bead names the bead gc is processing.
         (session-bead (gascity-ui-store-load
                        (gascity-store-use (and (alist-get 'id session)
                                                (list "bd" "show" (alist-get 'id session)))
                                           :tick refresh-tick)))
         (hook (gascity-session--hook-beads
                agent-beads
                (gascity-session--current-bead-id (plist-get session-bead :data))))
         (others (gascity-session--queued-beads agent-beads))
         (history (seq-take (seq-filter (lambda (b) (equal (alist-get 'status b) "closed"))
                                        agent-beads)
                            5))
         (root (seq-some #'gascity-dashboard--root-of hook))
         (graph (gascity-ui-store-load
                 (gascity-store-use (and root (gascity-session--graph-args root rig))
                                    :tick refresh-tick)))
         (logs (gascity-ui-store-load
                (gascity-store-use (gascity-session--logs-args target)
                                   :tick refresh-tick)))
         (mail (gascity-ui-store-load
                (gascity-store-use (gascity-session--mail-args) :tick refresh-tick))))
    (apply #'vui-vstack
           :spacing 1
           (delq nil
                 (list
                  (gascity-session--header-vnode agent session)
                  (gascity-session--work-vnode hook others beads-status)
                  (gascity-session--run-vnode root rig graph)
                  (gascity-session--transcript-vnode logs)
                  (gascity-session--mail-vnode mail agent)
                  (gascity-session--beads-section "History" history beads-status
                                                  "no recent beads"))))))

;;; Commands

(defun gascity-session-detail-activate ()
  "Act on the thing at point: a run opens run detail, a bead beads.el.
Anywhere else RET attaches the agent's terminal (§5.3)."
  (interactive)
  (let ((run-rig (get-text-property (point) 'gascity-run-rig))
        (bead (gascity-bead-at-point)))
    (cond
     (run-rig (gascity-run-show bead nil (and (not (string-empty-p run-rig)) run-rig)))
     (bead (gascity-bead-visit))
     ((widget-at (point)) (widget-button-press (point)))
     (gascity-section--agent (gascity-agent-attach-tmux gascity-section--agent))
     (t (user-error "Nothing to act on here")))))

(defun gascity-polecat-detail-refresh ()
  "Reload the agent detail, preserving point."
  (interactive)
  (unless (gascity-section-refresh-instance (current-buffer))
    (user-error "No agent detail to refresh here")))

;;;###autoload
(defun gascity-polecat-detail (agent)
  "Show the detail view for AGENT, a `gascity-agent' with at least a name.
AGENT is the action object carried by an agent row in any view."
  (let* ((name (or (gascity-agent-name agent) (user-error "Agent has no name")))
         (buf (gascity-view-get-buffer-create
               (gascity-session-detail--buffer-name name)
               (gascity-context-city-for-view))))
    (with-current-buffer buf
      (unless (derived-mode-p 'gascity-session-detail-mode)
        (gascity-session-detail-mode))
      ;; Set before the mount: the header line and the keys read it.
      (setq-local gascity-section--agent agent))
    (unless (gascity-section-refresh-instance buf)
      ;; vui-mount switch-to-buffers internally; display once, below.
      (save-window-excursion
        (vui-mount (vui-component 'gascity-session-detail-app :agent agent)
                   (buffer-name buf))))
    (with-current-buffer buf
      (setq-local gascity-section--agent agent))
    (pop-to-buffer buf)))

;;;###autoload
(defun gascity-polecat-detail-at-point ()
  "Open the detail view for the session/agent at point."
  (interactive)
  (let ((agent (gascity-agent-at-point)))
    (unless agent (user-error "No session/agent at point"))
    (gascity-polecat-detail agent)))

;;; Log view: snapshot and follow (`g', `f', `q', plan §5, §7.4, §8.3 R4)

(defcustom gascity-session-logs-tail 50
  "Default number of entries in a `gascity-session-logs' snapshot."
  :type 'integer
  :group 'gascity)

(defvar-local gascity-session--log-process nil
  "The `gc session logs -f' follower feeding this log buffer.")

(defvar-local gascity-session--log-spawn nil
  "Function of no arguments that (re)starts this log buffer's follower.")

(defvar-local gascity-session--logs-target nil
  "Session target whose log this buffer shows.")

(defvar-local gascity-session--logs-tail nil
  "Tail count of this buffer's snapshot; nil until a snapshot is read.")

(defvar-local gascity-session--logs-generation 0
  "Counter bumping on every snapshot or follow request.
A late snapshot callback only renders while the counter still matches,
so it cannot overwrite a follow started in the meantime.")

(define-derived-mode gascity-log-mode special-mode "GC-Log"
  "Major mode for a session log: snapshot or followed raw text.
`g' stops any follower and re-reads the bounded snapshot, `f' toggles
the raw `gc session logs -f' follower, and `q' kills the buffer after
stopping the follower (`kill-buffer-hook' calls
`gascity-session--log-teardown')."
  :group 'gascity
  (setq truncate-lines nil)
  (add-hook 'kill-buffer-hook #'gascity-session--log-teardown nil t))

(keymap-set gascity-log-mode-map "q" #'kill-current-buffer)
(keymap-set gascity-log-mode-map "g" #'gascity-session-logs-snapshot)
(keymap-set gascity-log-mode-map "f" #'gascity-session-logs-toggle-follow)

(defun gascity-session--log-teardown ()
  "Stop this buffer's log follower and forget its process."
  (when (process-live-p gascity-session--log-process)
    (delete-process gascity-session--log-process))
  (setq gascity-session--log-process nil))

(defun gascity-session--log-argv (target dir)
  "Return the local argv following TARGET's log from a view in DIR.
Locally gc itself; for a remote DIR a no-pty ssh pipe under the host
watcher (`gascity-remote-ssh-stream-argv', §8.3 R4): no TRAMP channel,
no round trip, and killing the local process stops gc on the host.
`--city' and the env-city overrides as for any read."
  (let* ((default-directory dir)
         (sub (list "session" "logs" target "-f"))
         (city-env (gascity-reader--city-env-overrides sub))
         (args (if city-env sub (append (gascity-reader--city-args) sub)))
         (executable (with-connection-local-variables gascity-executable)))
    (cond ((gascity-reader--ssh-pipe-p dir)
           ;; The host watcher stops gc when `q' kills the local ssh.
           (gascity-remote-ssh-stream-argv dir executable args
                                           :cd t :env city-env))
          ((file-remote-p dir)
           (user-error "Log follow needs an ssh-based remote city"))
          (t (cons executable args)))))

(defun gascity-session--log-filter (proc chunk)
  "Append CHUNK from PROC to its log buffer, following the end."
  (let ((buf (process-buffer proc)))
    (when (buffer-live-p buf)
      (with-current-buffer buf
        (let* ((inhibit-read-only t)
               (windows (seq-filter (lambda (w) (= (window-point w) (point-max)))
                                    (get-buffer-window-list buf nil t)))
               (at-end (= (point) (point-max))))
          (save-excursion
            (goto-char (point-max))
            (insert (string-replace "\r" "" chunk)))
          (when at-end (goto-char (point-max)))
          (dolist (w windows) (set-window-point w (point-max))))))))

(defun gascity-session--log-sentinel (proc event)
  "Note in PROC's buffer that the follower ended with EVENT.
The last stderr line, if any, rides along in the note, and the hidden
stderr buffer goes with the process (it used to outlive every view)."
  (when (memq (process-status proc) '(exit signal))
    ;; The stderr pipe can deliver its last output after this sentinel
    ;; runs: drain it first (local pipe; bounded).
    (when-let* ((err-buf (process-get proc 'gascity-stderr))
                ((buffer-live-p err-buf))
                (pipe (get-buffer-process err-buf)))
      (let ((n 20))
        (while (and (> n 0) (process-live-p pipe)
                    (accept-process-output pipe 0.01 nil t))
          (setq n (1- n)))))
    (let* ((buf (process-buffer proc))
           (err-buf (process-get proc 'gascity-stderr))
           (err (and (buffer-live-p err-buf)
                     (gascity-ui-first-line
                      (with-current-buffer err-buf
                        (let ((lines (split-string (buffer-string) "\n" t "[ \t]+")))
                          (car (last lines))))))))
      (when (buffer-live-p err-buf)
        (let ((p (get-buffer-process err-buf)))
          (when (process-live-p p) (delete-process p)))
        (kill-buffer err-buf))
      (when (buffer-live-p buf)
        (with-current-buffer buf
          (let ((inhibit-read-only t))
            (save-excursion
              (goto-char (point-max))
              (insert (propertize (format "\n[follow ended: %s%s]\n" (string-trim event)
                                          (if err (concat " — " err) ""))
                                  'face 'gascity-dim)))))))))

(defun gascity-session--logs-target-at-point ()
  "Return the session target of the agent at point, or nil.
The live session id wins over the qualified agent name, as in
`gascity-session--log-argv'."
  (when-let* ((agent (gascity-agent-at-point)))
    (or (gascity-agent-session-name agent) (gascity-agent-name agent))))

(defun gascity-session--logs-buffer (target)
  "Return the `*gascity-log: TARGET*' view buffer, in `gascity-log-mode'."
  (let ((buf (gascity-view-get-buffer-create (format "*gascity-log: %s*" target))))
    (with-current-buffer buf
      (unless (derived-mode-p 'gascity-log-mode) (gascity-log-mode)))
    buf))

(defun gascity-session--logs-render (buffer data generation)
  "Render snapshot DATA in BUFFER, unless GENERATION was superseded.
An entry line is the same timestamp/role/summary shape the detail's
Transcript section uses, oldest first (the order `gc' returns)."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (when (and (derived-mode-p 'gascity-log-mode)
                 (eql generation gascity-session--logs-generation))
        (let ((inhibit-read-only t)
              (entries (append (alist-get 'entries data) nil)))
          (erase-buffer)
          (if (null entries)
              (insert (propertize "(no log entries)\n" 'face 'gascity-dim))
            (dolist (entry entries)
              (let ((summary (gascity-session--entry-summary entry)))
                (insert "  " (gascity-ui-clock (alist-get 'timestamp entry))
                        "  " (gascity-ui-fit (car summary) 10) " "
                        (gascity-ui-truncate (cdr summary) 70) "\n"))))
          (goto-char (point-min)))))))

(defun gascity-session--logs-render-error (buffer err generation target dir)
  "Show the snapshot failure ERR in BUFFER, unless GENERATION was superseded.
The first stderr line goes in the buffer; the whole failure is appended
to DIR's log buffer (`gascity-store-log')."
  (gascity-store-log dir "gc session logs %s failed:\n%s" target
                     (or (and err (format "%s" err)) "failed"))
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (when (and (derived-mode-p 'gascity-log-mode)
                 (eql generation gascity-session--logs-generation))
        (let ((inhibit-read-only t))
          (erase-buffer)
          (insert (propertize
                   (format "Log of %s failed: %s   g retry\n" target
                           (or (gascity-ui-first-line (and err (format "%s" err)))
                               "failed"))
                   'face 'gascity-dim))
          (goto-char (point-min)))))))

(defun gascity-session--logs-snapshot (target tail)
  "Read TARGET's last TAIL entries and render them in this buffer.
The read goes through the store; a pending read leaves a placeholder,
a failure replaces it with the first stderr line.  The request bumps
`gascity-session--logs-generation', so a late callback is dropped when
a follow starts first."
  (let ((generation (setq gascity-session--logs-generation
                          (1+ gascity-session--logs-generation)))
        (buffer (current-buffer))
        (dir default-directory)
        (args (list "session" "logs" target "--tail" (number-to-string tail))))
    (let ((inhibit-read-only t))
      (erase-buffer)
      (insert (propertize (format "Loading the last %d entries of %s…\n"
                                  tail target)
                          'face 'gascity-dim)))
    (gascity-store-fetch
     args
     (lambda (data) (gascity-session--logs-render buffer data generation))
     (lambda (err)
       (gascity-session--logs-render-error buffer err generation target dir))
     :force t :buffer buffer)))

(defun gascity-session--logs-start-follow (argv)
  "Start the raw follower built from ARGV in this log buffer.
The buffer is cleared first and the follower streams into it.  When a
live follower already feeds the buffer, it is left alone.  Bumping
`gascity-session--logs-generation' keeps a snapshot still in flight
from overwriting the stream."
  (unless (process-live-p gascity-session--log-process)
    (setq gascity-session--logs-generation
          (1+ gascity-session--logs-generation))
    (let ((buffer (current-buffer))
          (target gascity-session--logs-target)
          (dir default-directory))
      (setq gascity-session--log-spawn
            (lambda ()
              (let ((inhibit-read-only t)) (erase-buffer))
              (setq gascity-session--log-process
                    ;; A local process always: remote cities go through ssh.
                    (let* ((default-directory (if (file-remote-p dir) "~/" dir))
                           (err-buf (get-buffer-create
                                     (format " *gascity-log-stderr: %s*" target)))
                           (proc (make-process :name (format "gascity-log %s" target)
                                               :buffer buffer
                                               :command argv
                                               :connection-type 'pipe
                                               :noquery t
                                               :stderr err-buf
                                               :filter #'gascity-session--log-filter
                                               :sentinel #'gascity-session--log-sentinel)))
                      (when (processp proc)
                        (process-put proc 'gascity-stderr err-buf))
                      proc))))
      (funcall gascity-session--log-spawn))))

(defun gascity-session-logs (target tail)
  "Show the last TAIL entries of session TARGET's log in `gascity-log-mode'.
With a prefix argument, read TAIL; otherwise use
`gascity-session-logs-tail'.  The snapshot is read through the store:
an unqualified `M-x gascity-session-logs' prompts for the target,
defaulting to the session/agent at point."
  (interactive
   (list (gascity-action--read-session
          "Session logs: " (gascity-session--logs-target-at-point))
         (if current-prefix-arg
             (read-number "Entries: " gascity-session-logs-tail)
           gascity-session-logs-tail)))
  (setq target (string-trim target)
        tail (max 1 (or tail gascity-session-logs-tail)))
  (when (string-empty-p target) (user-error "No session target"))
  (let ((buf (gascity-session--logs-buffer target)))
    (with-current-buffer buf
      (setq gascity-session--logs-target target
            gascity-session--logs-tail tail)
      (gascity-session--log-teardown)
      (gascity-session--logs-snapshot target tail))
    (pop-to-buffer buf)))

(defun gascity-session-logs-snapshot ()
  "Stop any follower and re-read the bounded snapshot (`g').
The deliberate behavior change from the old `g' (which restarted an
ended follower): the snapshot is the log view's default mode, and `f'
starts the follower again."
  (interactive)
  (unless gascity-session--logs-target
    (user-error "No session log here"))
  (gascity-session--log-teardown)
  (gascity-session--logs-snapshot
   gascity-session--logs-target
   (or gascity-session--logs-tail gascity-session-logs-tail)))

(defun gascity-session-logs-toggle-follow ()
  "Stop the follower, or clear the buffer and start it (`f').
Also sets the target when the buffer came from a snapshot."
  (interactive)
  (unless gascity-session--logs-target
    (user-error "No session log here"))
  (if (process-live-p gascity-session--log-process)
      (progn
        (gascity-session--log-teardown)
        (message "Stopped following %s" gascity-session--logs-target))
    (let ((argv (gascity-session--log-argv gascity-session--logs-target
                                           default-directory)))
      (gascity-session--logs-start-follow argv)
      (message "Following %s" gascity-session--logs-target))))

(defun gascity-session-logs-follow-at-point ()
  "Open this buffer's session/agent log and follow it (`gc session logs -f').
The follower writes raw text into `*gascity-log: TARGET*': locally gc
itself, for an ssh-family remote city a local no-pty ssh pipe (§8.3
R4).  Other remote methods signal a clear error.  `f' toggles the
follower in the log buffer, `g' returns to the snapshot."
  (interactive)
  (let* ((agent (or (gascity-agent-at-point) (user-error "No session/agent at point")))
         (target (or (gascity-agent-session-name agent) (gascity-agent-name agent)))
         ;; Resolve before opening the buffer: a non-ssh remote fails cleanly.
         (argv (gascity-session--log-argv target default-directory))
         (buf (gascity-session--logs-buffer target)))
    (with-current-buffer buf
      (setq gascity-session--logs-target target)
      (gascity-session--logs-start-follow argv))
    (pop-to-buffer buf)))

(defun gascity-session-follow-log ()
  "Follow the log of this buffer's agent (`f').
The historical name for `gascity-session-logs-follow-at-point'; kept
so the documented verb and `M-x' continue to resolve."
  (interactive)
  (gascity-session-logs-follow-at-point))

;;; Mode

(defvar-keymap gascity-session-detail-mode-map
  :doc "Keymap for `gascity-session-detail-mode'.

The detail also shows bead references, so its agent verbs live under
the inherited `a' prefix (F1), never on the bare beads.el keys."
  :parent gascity-section-mode-map
  "g"   #'gascity-polecat-detail-refresh
  "RET" #'gascity-session-detail-activate
  "f"   #'gascity-session-logs-follow-at-point
  "c"   #'gascity-bead-dispatch
  "S"   #'gascity-sling-dispatch)

(define-derived-mode gascity-session-detail-mode gascity-section-mode "GC-Agent"
  "Major mode for the agent detail (dashboard-v3 §7.4).

\\{gascity-session-detail-mode-map}"
  :interactive nil
  :group 'gascity
  (setq truncate-lines t)
  (setq-local header-line-format
              '(:eval (gascity-ui-header-line
                       (propertize (or (and gascity-section--agent
                                            (gascity-agent-name gascity-section--agent))
                                       "Agent")
                                   'face 'gascity-header)
                       nil "f follow  a v peek  ? help  j jump  g refresh"))))

(provide 'gascity-session)
;;; gascity-session.el ends here
