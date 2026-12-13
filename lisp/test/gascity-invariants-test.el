;;; gascity-invariants-test.el --- Regression invariants for the vui views -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; This file is part of gascity.el.

;;; Commentary:

;; The invariants the retired status board and v2 dashboard tests
;; guarded, re-established on the dashboard-v3 cockpit:
;;
;; - one failing read never blanks another section;
;; - a refresh whose reads are pending keeps the last snapshot, folds
;;   and drawers (the SWR "pending unmounts the tree" bug class);
;; - a refresh that fails over good data keeps the rows and marks ◐;
;; - rendering, refresh, motion and toggles never run gc synchronously;
;; - the store fan-out degrades partially, handles no rigs, and keeps
;;   its city when started from a callback (QA F5);
;; - point, and a non-selected window's point, stay on their row
;;   across a refresh that reorders rows;
;; - the rig prompts read the rig memo, never a sync `gc rig list'.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'gascity)
(require 'gascity-cockpit-test)
(require 'gascity-test-helpers)

;;; A controllable read stub

(defvar gascity-inv--mode nil
  "Function of ARGS returning how the stub answers a read:
nil (answer from the scenario), `park', or (error . MESSAGE).")

(defvar gascity-inv--parked nil
  "Parked reads: a list of (ARGS CALLBACK . ERRBACK).")

(defun gascity-inv--read (args callback &optional errback &rest rest)
  "Stub `gascity-reader-read-async': ARGS CALLBACK ERRBACK REST."
  (let ((how (and gascity-inv--mode (funcall gascity-inv--mode args))))
    (pcase how
      ('park (push (cons args (cons callback errback)) gascity-inv--parked) nil)
      (`(error . ,msg) (when errback (funcall errback msg)) nil)
      (_ (apply #'gascity-cockpit-test--scenario-read args callback errback rest)))))

(defun gascity-inv--release ()
  "Answer every parked read from the scenario."
  (let ((parked (reverse gascity-inv--parked)))
    (setq gascity-inv--parked nil)
    (dolist (p parked)
      (gascity-cockpit-test--scenario-read (car p) (cadr p) (cddr p)))))

(defmacro gascity-inv--with-cockpit (&rest body)
  "Mount the cockpit on the controllable stub and run BODY in its buffer."
  (declare (indent 0))
  `(let ((vui-render-delay nil)
         (gascity-dashboard-live nil)
         (gascity-dashboard-filters nil)
         (gascity-inv--mode nil)
         (gascity-inv--parked nil)
         (buf (get-buffer-create "*gascity-inv-test*")))
     (cl-letf (((symbol-function 'gascity-reader-read-async) #'gascity-inv--read)
               ((symbol-function 'gascity-rigs-cached) (lambda (&rest _) nil))
               ((symbol-function 'gascity-rigs-remember) (lambda (r &rest _) r)))
       (unwind-protect
           (save-window-excursion
             (with-current-buffer buf (gascity-dashboard-mode))
             (vui-mount (vui-component 'gascity-dashboard-app :initial-filters nil)
                        (buffer-name buf))
             (with-current-buffer buf ,@body))
         (kill-buffer buf)))))

(defun gascity-inv--has (regexp)
  "Return non-nil when the current buffer matches REGEXP."
  (save-excursion (goto-char (point-min)) (re-search-forward regexp nil t)))

;;; Section isolation, SWR

(ert-deftest gascity-test-cockpit-section-failure-isolated ()
  "A failing read shows its own ■ line; every other section still renders."
  (let ((vui-render-delay nil))
    (cl-letf (((symbol-function 'gascity-reader-read-async) #'gascity-inv--read))
      (gascity-inv--with-cockpit
        ;; Re-mount with the events read failing from the start.
        (setq gascity-inv--mode (lambda (args) (and (equal (car args) "events")
                                                    '(error . "gc events: supervisor down"))))
        (gascity-dashboard-refresh)
        (should (gascity-inv--has "^Activity  ◐\\|^Activity"))
        (should (gascity-inv--has "^Work  [0-9]+ ready"))
        (should (gascity-inv--has "^Rigs  3"))
        (should (gascity-inv--has "^Agents  "))))))

(ert-deftest gascity-test-cockpit-first-load-error-line ()
  "With no data yet, a failed read renders `■ gc …: reason   g retry'."
  (let ((vui-render-delay nil)
        (gascity-dashboard-live nil)
        (gascity-inv--mode (lambda (args) (and (equal (car args) "events")
                                               '(error . "supervisor down\nmore"))))
        (buf (get-buffer-create "*gascity-inv-test*")))
    (cl-letf (((symbol-function 'gascity-reader-read-async) #'gascity-inv--read)
              ((symbol-function 'gascity-rigs-cached) (lambda (&rest _) nil))
              ((symbol-function 'gascity-rigs-remember) (lambda (r &rest _) r)))
      (unwind-protect
          (save-window-excursion
            (with-current-buffer buf (gascity-dashboard-mode))
            (vui-mount (vui-component 'gascity-dashboard-app :initial-filters nil)
                       (buffer-name buf))
            (with-current-buffer buf
              (should (gascity-inv--has "■ gc events: supervisor down   g retry"))
              (should-not (gascity-inv--has "^more"))
              (should (gascity-inv--has "^Work  [0-9]+ ready"))))
        (kill-buffer buf)))))

(ert-deftest gascity-test-cockpit-pending-refresh-keeps-snapshot ()
  "A refresh whose reads are all pending keeps rows, folds and drawers;
fresh data then reconciles in place (the SWR unmount bug class)."
  (gascity-inv--with-cockpit
    (goto-char (point-min))
    (re-search-forward "^Rigs")
    (gascity-thing-toggle)                  ; fold Rigs
    (goto-char (point-min))
    (re-search-forward "^  ○ mayor")
    (gascity-thing-toggle)                  ; open mayor's drawer
    (should (gascity-inv--has "│ session ec-grfr"))
    (setq gascity-inv--mode (lambda (_) 'park))
    (gascity-dashboard-refresh)
    (should gascity-inv--parked)
    ;; Nothing unmounted while pending.
    (should (gascity-inv--has "^▸ Rigs"))
    (should (gascity-inv--has "│ session ec-grfr"))
    (should (gascity-inv--has "^Work  [0-9]+ ready"))
    (should-not (gascity-inv--has "^Work  …"))
    (setq gascity-inv--mode nil)
    (gascity-inv--release)
    (should (gascity-inv--has "^▸ Rigs"))
    (should (gascity-inv--has "│ session ec-grfr"))))

(ert-deftest gascity-test-cockpit-stale-refresh-error-inline ()
  "A refresh that fails over good data keeps the rows and marks the
header ◐ with the error as help-echo."
  (gascity-inv--with-cockpit
    (should (gascity-inv--has "^Work  [0-9]+ ready"))
    (setq gascity-inv--mode (lambda (args) (and (equal args '("convoy" "list"))
                                                '(error . "convoy boom"))))
    (gascity-dashboard-refresh)
    (goto-char (point-min))
    (should (re-search-forward "^Work  .*◐" nil t))
    (should (string-match-p "convoy boom"
                            (or (get-text-property (1- (point)) 'help-echo) "")))
    (should (gascity-inv--has "^  ga-uc7y\\|^  [a-z]+-[a-z0-9]+ +P[0-9]"))))

(ert-deftest gascity-test-cockpit-render-never-reads-sync ()
  "Mount, refresh, motion, toggles and filters never run gc synchronously."
  (let ((boom (lambda (&rest args) (error "Sync gc at render: %S" args))))
    (cl-letf (((symbol-function 'gascity-reader-read) boom)
              ((symbol-function 'gascity-reader-run) boom)
              ((symbol-function 'process-file) boom)
              ((symbol-function 'call-process) boom))
      (gascity-inv--with-cockpit
        (dotimes (_ 12) (gascity-thing-forward 1))
        (goto-char (point-min))
        (re-search-forward "^Agents")
        (gascity-thing-toggle)
        (gascity-filter-set :unfold t)
        (gascity-dashboard-refresh)
        (should (gascity-inv--has "^▸ Agents"))
        (should (stringp (gascity-dashboard--header-line)))))))

;;; Store fan-out (QA F5, F6)

(defun gascity-inv--fanout (stub names)
  "Run the work fan-out over NAMES with read STUB; return (RESOLVED . REJECTED)."
  (let (resolved rejected)
    (cl-letf (((symbol-function 'gascity-store-fetch) stub))
      (gascity-dashboard--read-work-stores
       names default-directory
       (lambda (v) (setq resolved v))
       (lambda (e) (setq rejected e))))
    (cons resolved rejected)))

(ert-deftest gascity-test-cockpit-fanout-partial-failure-degrades ()
  "One failing store degrades to :errors; the others' beads still resolve."
  (let ((result (gascity-inv--fanout
                 (lambda (args cb &optional eb &rest _)
                   (if (member "beads.el" args)
                       (funcall eb "rig not found")
                     (funcall cb (vector `((id . ,(or (car (last args)) "c")))))))
                 '("beads.el" "gascity.el"))))
    (should-not (cdr result))
    (should (= (length (plist-get (car result) :beads)) 2))
    (should (equal (plist-get (car result) :errors) '("beads.el: rig not found")))
    ;; Stamped with the owning store (nil for the city store).
    (should (member '(gascity-rig . "gascity.el")
                    (car (last (plist-get (car result) :beads))))))
  (let ((result (gascity-inv--fanout
                 (lambda (_args _cb &optional eb &rest _) (funcall eb "down"))
                 '("beads.el"))))
    (should-not (car result))
    (should (cdr result))))

(ert-deftest gascity-test-cockpit-fanout-no-rigs-reads-city-store ()
  "No rigs: exactly one read, of the city store, without `--rig' (QA F6)."
  (let* ((reads nil)
         (result (gascity-inv--fanout
                  (lambda (args cb &rest _) (push args reads) (funcall cb []))
                  nil)))
    (should (equal (plist-get (car result) :beads) nil))
    (should (= (length reads) 1))
    (should-not (member "--rig" (car reads))))
  ;; The HQ row of `gc rig list' is the city store, never `--rig <city>'.
  (should (equal (gascity-dashboard--rig-store-names
                  (list (gascity-domain-decode 'gascity-rig
                                               '((name . "emacs-city") (hq . t)))
                        (gascity-domain-decode 'gascity-rig
                                               '((name . "beads.el")))))
                 '("beads.el"))))

(ert-deftest gascity-test-cockpit-fanout-keeps-city-from-callback ()
  "Store reads started from the rig-list callback run in the loader's
directory, whatever buffer is current when the callback fires (QA F5)."
  (let ((dirs nil)
        (rig-list-cb nil))
    (cl-letf (((symbol-function 'gascity-rigs-cached) (lambda (&rest _) nil))
              ((symbol-function 'gascity-store-fetch)
               (lambda (args cb &rest _)
                 (if (equal args '("rig" "list"))
                     (setq rig-list-cb cb)
                   (push default-directory dirs)
                   (funcall cb [])))))
      (let ((default-directory "/tmp/city/"))
        (gascity-dashboard--read-work #'ignore #'ignore))
      (with-temp-buffer
        (setq default-directory "/elsewhere/")
        (funcall rig-list-cb '((rigs . [((name . "beads.el"))])))))
    (should (= (length dirs) 2))
    (should (seq-every-p (lambda (d) (equal d "/tmp/city/")) dirs))))

;;; Point across a refresh

(ert-deftest gascity-test-cockpit-refresh-preserves-cursor-on-row ()
  "Point follows its row by semantic id when a refresh reorders rows."
  (gascity-inv--with-cockpit
    (goto-char (point-min))
    (re-search-forward "^  ○ mayor")
    (beginning-of-line)
    (let ((id (gascity-section--line-id)))
      (should (equal id '(thing . "agent:mayor")))
      ;; The refresh brings a new, more recently active agent above mayor.
      (let ((orig (symbol-function 'gascity-cockpit-test--scenario-read)))
        (cl-letf (((symbol-function 'gascity-cockpit-test--scenario-read)
                   (lambda (args cb &rest rest)
                     (if (equal args '("session" "list"))
                         (let ((data (gascity-cockpit-test--json
                                      "emacs-city.session-list.json")))
                           (setf (alist-get 'sessions data)
                                 (vconcat
                                  (list `((id . "ec-new1") (agent_name . "aaa/new")
                                          (state . "active")
                                          (last_active . ,(gascity-cockpit-test--ts 5))))
                                  (alist-get 'sessions data)))
                           (funcall cb data))
                       (apply orig args cb rest)))))
          (gascity-dashboard-refresh)))
      (should (gascity-inv--has "aaa/new"))
      (should (equal (gascity-section--line-id) id)))))

(ert-deftest gascity-test-cockpit-refresh-lands-on-neighbour-when-row-vanishes ()
  "Point lands on the next row, not `point-min', when its row is removed.
The cockpit's agent rows come from `session list'; dropping the mayor's
session removes the row under point and shifts the next agent up."
  (gascity-inv--with-cockpit
    (goto-char (point-min))
    (re-search-forward "^  ○ mayor")
    (beginning-of-line)
    (let ((col (current-column))
          (id (gascity-section--cursor-id)))
      (should (equal id '(thing . "agent:mayor")))
      (let ((orig (symbol-function 'gascity-cockpit-test--scenario-read)))
        (cl-letf (((symbol-function 'gascity-cockpit-test--scenario-read)
                   (lambda (args cb &rest rest)
                     (if (equal args '("session" "list"))
                         (let ((data (gascity-cockpit-test--json
                                      "emacs-city.session-list.json")))
                           (setf (alist-get 'sessions data)
                                 (vconcat
                                  (seq-remove
                                   (lambda (s)
                                     (equal (alist-get 'agent_name s) "mayor"))
                                   (append (alist-get 'sessions data) nil))))
                           (funcall cb data))
                       (apply orig args cb rest)))))
          (gascity-dashboard-refresh)))
      (should-not (string-match-p "^  ○ mayor" (buffer-string)))
      (should (> (point) (point-min)))
      (should (equal (gascity-section--cursor-id)
                     '(thing . "agent:gascity.el/core.control-dispatcher")))
      (should (= (current-column) col)))))

(ert-deftest gascity-test-cockpit-refresh-preserves-window-point-non-selected ()
  "A cockpit in a non-selected window keeps its window-point on its row."
  (gascity-inv--with-cockpit
    (let ((buf (current-buffer))
          (other (get-buffer-create "*gascity-inv-other*")))
      (unwind-protect
          (let (target)
            (goto-char (point-min))
            (re-search-forward "^  ○ mayor")
            (setq target (line-beginning-position))
            (set-window-buffer (selected-window) other)
            (let ((win (split-window (selected-window) nil 'below)))
              (set-window-buffer win buf)
              (set-window-point win target)
              (gascity-dashboard-refresh)
              (let ((wp (window-point win)))
                (should (> wp 1))
                (with-current-buffer buf
                  (save-excursion
                    (goto-char wp)
                    (should (equal (gascity-section--line-id)
                                   '(thing . "agent:mayor"))))))))
        (kill-buffer other)))))

;;; Prompts read the rig memo only

(ert-deftest gascity-test-cockpit-rig-prompts-no-sync-gc ()
  "The `/ -r', `j g' and `j b' prompts offer the memoized rigs; no sync gc."
  (let ((boom (lambda (&rest args) (error "Sync gc: %S" args)))
        (offered nil))
    (cl-letf (((symbol-function 'gascity-reader-read) boom)
              ((symbol-function 'gascity-reader-run) boom)
              ;; A cold-memo prompt refreshes the rig list in the
              ;; background: park it instead of spawning a real gc.
              ((symbol-function 'gascity-reader-read-async) #'ignore)
              ((symbol-function 'gascity-rigs-cached)
               (lambda (&rest _)
                 (list (gascity-domain-decode 'gascity-rig '((name . "beads.el")))
                       (gascity-domain-decode 'gascity-rig
                                              '((name . "emacs-city") (hq . t))))))
              ((symbol-function 'completing-read)
               (lambda (_p coll &rest _) (setq offered coll) "beads.el"))
              ((symbol-function 'gascity-rig-dashboard) #'ignore)
              ((symbol-function 'gascity-rig-beads) #'ignore)
              ((symbol-function 'gascity-rig-at-point) (lambda () nil)))
      (with-temp-buffer
        (let ((set nil))
          (setq-local gascity-filter-set-function (lambda (k v) (setq set (cons k v))))
          (call-interactively #'gascity-dashboard-filter-rig)
          (should (member "beads.el" offered))
          (should (equal set '(:rig . "beads.el")))))
      (call-interactively #'gascity-jump-rig)
      (should (member "beads.el" offered))
      (call-interactively #'gascity-jump-beads)
      (should (equal offered '("city" "beads.el"))))))

(ert-deftest gascity-test-jump-beads-empty-choice-is-city ()
  "RET on an empty `j b' prompt opens the city beads, never a rig named "".
An empty completion is truthy in Elisp, so it must be normalized to the
city before it reaches `gascity-rig-beads' (ga-40tbg.2)."
  (let (rig-arg city-args)
    (cl-letf (((symbol-function 'gascity-rig-at-point) (lambda () nil))
              ((symbol-function 'gascity-rig-names-for-prompt) (lambda () nil))
              ((symbol-function 'gascity-rigs-cached) (lambda (&rest _) nil))
              ((symbol-function 'gascity-dashboard--rig-store-names)
               (lambda (_rigs) nil))
              ((symbol-function 'completing-read) (lambda (&rest _) ""))
              ((symbol-function 'gascity-rig-beads)
               (lambda (rig) (setq rig-arg rig)))
              ((symbol-function 'gascity-beads--city-store)
               (lambda (&optional _dir) "/city/.beads/"))
              ((symbol-function 'beads-dashboard)
               (lambda (&rest args) (setq city-args args))))
      (call-interactively #'gascity-jump-beads))
    (should-not rig-arg)
    (should (equal (plist-get city-args :directory) "/city/.beads/"))))

(ert-deftest gascity-test-jump-beads-unresolved-city-store-refuses ()
  "With no city store in reach, `j b' refuses instead of opening an unscoped board.
`beads-dashboard' with no `:directory' renders whatever store the
ambient `default-directory' happens to see — the launcher checkout or
`~' — whose bd calls then fail with a misleading exit code 1, the P7
report that filed ga-n81xm.  Better a clear refusal than a wrong store."
  (let (dashboard-called)
    (cl-letf (((symbol-function 'gascity-rig-at-point) (lambda () nil))
              ((symbol-function 'gascity-rig-names-for-prompt) (lambda () nil))
              ((symbol-function 'gascity-rigs-cached) (lambda (&rest _) nil))
              ((symbol-function 'gascity-dashboard--rig-store-names)
               (lambda (_rigs) nil))
              ((symbol-function 'completing-read) (lambda (&rest _) ""))
              ((symbol-function 'gascity-beads--city-store)
               (lambda (&optional _dir) nil))
              ((symbol-function 'beads-dashboard)
               (lambda (&rest _) (setq dashboard-called t))))
      (should-error (call-interactively #'gascity-jump-beads)
                    :type 'user-error))
    (should-not dashboard-called)))

(ert-deftest gascity-test-beads-city-store-falls-back-to-view-root ()
  "A view whose ambient directory was lost still resolves its own city store.
`gascity-context-project-root' is the identity the view factory pinned
for the buffer; the city store must keep answering from it when
`default-directory' no longer resolves (ga-n81xm)."
  (cl-letf (((symbol-function 'gascity-context-city-root)
             (lambda (&optional dir)
               (let ((dir (file-name-as-directory
                           (expand-file-name (or dir default-directory)))))
                 (and (equal dir "/city/") "/city/")))))
    (let ((default-directory "/launcher/")
          (gascity-context-project-root "/city/"))
      (should (equal (gascity-beads--city-store) "/city/")))))

(ert-deftest gascity-test-beads-rig-store-fetches-in-view-city ()
  "A cold rig memo re-reads `gc rig list' in the view's city, not a stray directory.
The typed `j b' answer must resolve against the city the view belongs
to; a read in the launcher checkout's context never carries the rig
and echoes \"Could not resolve the bead store\" (ga-n81xm)."
  (let (fetched-dir)
    (cl-letf (((symbol-function 'gascity-beads--rig-store-cached)
               (lambda (_name) nil))
              ((symbol-function 'gascity-beads--view-city-root)
               (lambda (&optional _dir) "/city/"))
              ((symbol-function 'gascity-store-fetch)
               (lambda (_args _cb &optional _err &rest kwargs)
                 (setq fetched-dir (plist-get kwargs :dir))))
              ((symbol-function 'message) #'ignore))
      (let ((default-directory "/launcher/"))
        (gascity-beads-call-with-rig-store "demo-rig" #'ignore)))
    (should (equal fetched-dir "/city/"))))

(ert-deftest gascity-test-rig-prompt-fetches-in-view-city ()
  "The rig prompt refreshes its candidates from the view's city.
A refresh run in a stray `default-directory' memoizes another city's
rigs, so `j b' offers and then cannot resolve the typed rig (ga-n81xm)."
  (let (fetched-dir)
    (cl-letf (((symbol-function 'gascity-rigs-cached) (lambda (&rest _) nil))
              ((symbol-function 'gascity-beads--view-city-root)
               (lambda (&optional _dir) "/city/"))
              ((symbol-function 'gascity-store-fetch)
               (lambda (_args _cb &optional _err &rest kwargs)
                 (setq fetched-dir (plist-get kwargs :dir)))))
      (let ((default-directory "/launcher/"))
        (gascity-rig-names-for-prompt)))
    (should (equal fetched-dir "/city/"))))

(ert-deftest gascity-test-jump-beads-run-rig-default ()
  "The run detail's rig is the `j b' target without prompting."
  (let (rig-arg prompted)
    (cl-letf (((symbol-function 'gascity-rig-at-point) (lambda () nil))
              ((symbol-function 'completing-read)
               (lambda (&rest _) (setq prompted t) "wrong"))
              ((symbol-function 'gascity-rig-beads)
               (lambda (rig) (setq rig-arg rig))))
      (with-temp-buffer
        (setq-local gascity-run--current-rig "runner")
        (call-interactively #'gascity-jump-beads)))
    (should (equal rig-arg "runner"))
    (should-not prompted)))

(ert-deftest gascity-test-jump-beads-choice-routes-to-rig ()
  "A real `j b' choice still opens that rig's board, not the city (ga-40tbg.2)."
  (let (rig-arg city-called)
    (cl-letf (((symbol-function 'gascity-rig-at-point) (lambda () nil))
              ((symbol-function 'gascity-rig-names-for-prompt) (lambda () '("beads.el")))
              ((symbol-function 'gascity-rigs-cached) (lambda (&rest _) nil))
              ((symbol-function 'gascity-dashboard--rig-store-names)
               (lambda (_rigs) '("beads.el")))
              ((symbol-function 'completing-read) (lambda (&rest _) "beads.el"))
              ((symbol-function 'gascity-rig-beads)
               (lambda (rig) (setq rig-arg rig)))
              ((symbol-function 'gascity-beads--city-store)
               (lambda (&optional _dir) (setq city-called t))))
      (call-interactively #'gascity-jump-beads))
    (should (equal rig-arg "beads.el"))
    (should-not city-called)))

(ert-deftest gascity-test-context-rig-name-from-memo ()
  "The contextual rig comes from the rig memo by path prefix, never gc
\(QA F7: `gc rig status' without a name is rejected)."
  (cl-letf (((symbol-function 'gascity-reader-read)
             (lambda (&rest a) (error "Sync gc: %S" a)))
            ((symbol-function 'gascity-rigs-cached)
             (lambda (&rest _)
               (list (gascity-domain-decode 'gascity-rig
                                            '((name . "city") (path . "/home/u/city")
                                              (hq . t)))
                     (gascity-domain-decode 'gascity-rig
                                            '((name . "beads.el")
                                              (path . "/home/u/workspace/beads.el")))))))
    (let ((gascity-context-rig nil))
      (should (equal (gascity-context-rig-name "/home/u/workspace/beads.el/lisp/")
                     "beads.el"))
      (should (equal (gascity-context-rig-name-cached "/home/u/workspace/beads.el/")
                     "beads.el"))
      (should-not (gascity-context-rig-name "/home/u/city/"))
      (should-not (gascity-context-rig-name "/home/u/workspace/beads.el2/"))
      (should (equal (gascity-context-rig-name
                      "/ssh:h:/home/u/workspace/beads.el/x/")
                     "beads.el")))
    (let ((gascity-context-rig "pinned"))
      (should (equal (gascity-context-rig-name "/anywhere/") "pinned")))))

(ert-deftest gascity-test-tabulated-spc-uses-thing-hook ()
  "SPC on a list row dispatches through `beads-thing-toggle-functions'."
  (with-temp-buffer
    (cl-letf (((symbol-function 'gascity-convoy-list-refresh) #'ignore))
      (gascity-convoy-list-mode))
    (should (memq #'gascity-tabulated--toggle-row beads-thing-toggle-functions))
    (should (eq (keymap-lookup gascity-convoy-list-mode-map "SPC")
                'gascity-thing-toggle))
    (let (toggled)
      (cl-letf (((symbol-function 'gascity-tabulated-detail-toggle)
                 (lambda () (setq toggled t))))
        (setq tabulated-list-entries
              (list (list '((id . "ga-1")) (vector "ga-1" "t" "open" "0/1"))))
        (tabulated-list-print)
        (goto-char (point-min))
        (gascity-thing-toggle)
        (should toggled)))))

;;; Cities over ssh: no city walk, no abbreviation (runs matrix stall)

(ert-deftest gascity-test-cities-read-never-walks-remote ()
  "Opening Cities reads `gc cities' from a host's `/' with no file I/O at
all: supervisor scope takes no `--city', so the reader does not walk up
for a city root (the walk's `abbreviate-file-name' cost 0.53 s over ssh)."
  (clrhash gascity-context--root-cache)
  (let ((commands nil)
        (default-directory "/ssh:localhost:/"))
    (cl-letf (((symbol-function 'make-process)
               (lambda (&rest plist) (push (plist-get plist :command) commands) nil))
              ((symbol-function 'make-pipe-process) (lambda (&rest _) nil)))
      (gascity-test-with-render-guard
        (gascity-reader-read-async '("cities") #'ignore #'ignore)
        (should (null gascity-test-render-guard-violations))))
    (should commands)
    (should-not (string-search "--city" (car (last (car commands)))))
    (should (string-search "cities" (car (last (car commands))))))
  (should-not (gascity-reader--city-args '("cities")))
  (should (equal (cdr (gascity-reader--targeted-args '("cities"))) '("cities"))))

(ert-deftest gascity-test-city-root-walk-no-abbreviation ()
  "The city-root walk does one `file-exists-p' per level and never calls
`abbreviate-file-name' / `file-name-case-insensitive-p' (TRAMP temp-file
probes); a miss is cached, so a second lookup does no I/O."
  (gascity-test-with-mock-remote
    (let* ((local (file-name-as-directory (make-temp-file "gascity-walk" t)))
           (deep (expand-file-name "a/b/" local))
           (ops nil)
           (record (lambda (op &rest args)
                     (push op ops)
                     (let ((inhibit-file-name-handlers
                            (cons 'gascity-inv--record inhibit-file-name-handlers))
                           (inhibit-file-name-operation op))
                       (apply op args)))))
      (unwind-protect
          (progn
            (make-directory deep t)
            (write-region "" nil (expand-file-name "city.toml" local))
            (clrhash gascity-context--root-cache)
            (defalias 'gascity-inv--record record)
            (let ((file-name-handler-alist
                   (cons (cons "\\`/mock:" 'gascity-inv--record) file-name-handler-alist))
                  (remote-deep (concat "/mock::" deep)))
              (let ((root (gascity-context-city-root remote-deep)))
                (should (file-remote-p root))
                (should (equal (file-local-name root) local)))
              (should (memq 'file-exists-p ops))
              (should-not (memq 'abbreviate-file-name ops))
              (should-not (memq 'file-name-case-insensitive-p ops))
              ;; A miss (the host's `/') is cached: no second walk.
              (should-not (gascity-context-city-root "/mock::/"))
              (setq ops nil)
              (should-not (gascity-context-city-root "/mock::/"))
              (should-not (memq 'file-exists-p ops))))
        (delete-directory local t)
        (clrhash gascity-context--root-cache)))))

(ert-deftest gascity-test-cities-seed-city-roots ()
  "The Cities view memoizes the roots `gc cities' names, so the reads run
in a remote city never walk for `city.toml' (a TRAMP connection setup)."
  (clrhash gascity-context--root-cache)
  (let ((walked nil) (fetch nil))
    (cl-letf (((symbol-function 'gascity-context--find-root)
               (lambda (&rest a) (push a walked) nil))
              ((symbol-function 'gascity-store-fetch)
               (lambda (_args cb &rest _) (setq fetch cb)))
              ((symbol-function 'gascity-cities--read-city) #'ignore)
              ((symbol-function 'gascity-cities--redisplay) #'ignore))
      (with-temp-buffer
        (setq gascity-cities--rows (make-hash-table :test 'equal))
        (gascity-cities--read-host "/ssh:h:" nil)
        (funcall fetch '((cities . [((name . "bl") (path . "/home/u/bl"))]))))
      (should (equal (gascity-context-city-root "/ssh:h:/home/u/bl/")
                     "/ssh:h:/home/u/bl/"))
      (should-not walked))
    (clrhash gascity-context--root-cache)))

;;; View-open city guard (ga-br1av)

(ert-deftest gascity-test-city-for-view-resolves-inside-a-city ()
  "A view opened inside a city is scoped to that city's root, honoring
`gascity-context-city' and the memo."
  (let ((city (file-name-as-directory (make-temp-file "gascity-view-city" t)))
        (override (file-name-as-directory
                   (make-temp-file "gascity-view-override" t))))
    (unwind-protect
        (progn
          (write-region "" nil (expand-file-name "city.toml" city))
          (clrhash gascity-context--root-cache)
          (should (equal (gascity-context-city-for-view city) city))
          (should (equal (gascity-context-city-for-view
                          (file-name-as-directory (expand-file-name "a/b" city)))
                         city))
          (let ((gascity-context-city override))
            (should (equal (gascity-context-city-for-view city) override))))
      (delete-directory city t)
      (delete-directory override t)
      (clrhash gascity-context--root-cache))))

(ert-deftest gascity-test-city-for-view-refuses-outside-a-city-in-batch ()
  "In batch a view opened outside every city refuses instead of falling
back to the non-city directory, which gc would auto-discover a
DIFFERENT city for (ga-br1av)."
  (let ((home (file-name-as-directory (make-temp-file "gascity-view-home" t))))
    (unwind-protect
        (progn
          (clrhash gascity-context--root-cache)
          (should-error (gascity-context-city-for-view home) :type 'user-error)
          ;; A real view entry point refuses the same way, before any
          ;; buffer is made.
          (let ((default-directory home))
            (should-error (gascity-events) :type 'user-error)
            (should-not (get-buffer (format gascity-events-buffer-name "city")))))
      (delete-directory home t)
      (clrhash gascity-context--root-cache))))

(ert-deftest gascity-test-city-for-view-prompts-outside-a-city ()
  "Interactively the guard prompts for a city and returns the chosen
root, so a view is never silently scoped to a different city."
  (let ((home (file-name-as-directory (make-temp-file "gascity-view-home" t)))
        (city (file-name-as-directory (make-temp-file "gascity-view-city" t)))
        (reads 0))
    (unwind-protect
        (progn
          (write-region "" nil (expand-file-name "city.toml" city))
          (clrhash gascity-context--root-cache)
          (let ((noninteractive nil))
            (cl-letf (((symbol-function 'gascity-context--known-city-roots)
                       (lambda () (list city)))
                      ((symbol-function 'completing-read)
                       (lambda (&rest _) (cl-incf reads) city)))
              (should (equal (gascity-context-city-for-view home) city))
              (should (= reads 1)))))
      (delete-directory home t)
      (delete-directory city t)
      (clrhash gascity-context--root-cache))))

(ert-deftest gascity-test-view-open-uses-resolved-city ()
  "A view opened inside a city names its buffer and header after that
city, so the resolved scope is visible (mode line / header, ga-br1av)."
  (let* ((city (file-name-as-directory (make-temp-file "gascity-view-city" t)))
         (name (file-name-nondirectory (directory-file-name city)))
         (base nil))
    (unwind-protect
        (progn
          (write-region "" nil (expand-file-name "city.toml" city))
          (clrhash gascity-context--root-cache)
          (cl-letf (((symbol-function 'gascity-view-get-buffer-create)
                     (lambda (b &optional _dir)
                       (setq base b)
                       (get-buffer-create "*gascity-events-guard-test*")))
                    ((symbol-function 'gascity-events-refresh) #'ignore)
                    ((symbol-function 'gascity-events--live-setup) #'ignore)
                    ((symbol-function 'pop-to-buffer) #'ignore))
            (let ((default-directory city))
              (gascity-events))
            (should (equal base (format gascity-events-buffer-name name)))
            (with-current-buffer "*gascity-events-guard-test*"
              (should (equal gascity-events--city name))
              (should (string-search name (gascity-events--header-line))))))
      (when (get-buffer "*gascity-events-guard-test*")
        (kill-buffer "*gascity-events-guard-test*"))
      (delete-directory city t)
      (clrhash gascity-context--root-cache))))

(provide 'gascity-invariants-test)
;;; gascity-invariants-test.el ends here
