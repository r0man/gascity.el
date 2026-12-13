;;; gascity-store-test.el --- ERT for the payload store and scheduler -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; This file is part of gascity.el.

;;; Commentary:

;; dashboard-v3 §8.4: the scheduler suite (dedup, per-host cap, TTL,
;; deadline, offline pause/resume, priority), the store's vui hook, the
;; async action lane, remote code paths through the TRAMP mock method,
;; the render guard, and the D9 non-blocking guard over every
;; input-free action verb.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'gascity)
(require 'gascity-test-helpers)
;; The zero-spawn guard below renders a run detail, so it uses the Runs
;; fixtures and mounting helper.
(require 'gascity-runs-test)

(defconst gascity-test-store--remote "/mock::/tmp/store-city/"
  "A remote-looking city directory; no connection is ever made to it.")

(defmacro gascity-test-store--remote-host (&rest body)
  "Run BODY with the mock method known and remote completions synchronous.
The fake remote host is marked primed, so dispatch is synchronous too."
  (declare (indent 0) (debug t))
  `(progn
     (gascity-test-ensure-mock-method)
     (let ((gascity-store-synchronous-delivery t)
           (tramp-verbose 0))
       (setf (gascity-store--host-primed
              (gascity-store--host (file-remote-p gascity-test-store--remote)))
             t)
       ,@body)))

(defun gascity-test-store--live-procs ()
  "Return the live processes gascity started (reads, prewarm, streams)."
  (seq-filter (lambda (p) (and (process-live-p p)
                               (string-prefix-p "gascity" (process-name p))))
              (process-list)))

(defun gascity-test-store--wait (pred &optional seconds)
  "Run timers and process output until PRED is non-nil or SECONDS (2) pass."
  (let ((deadline (+ (float-time) (or seconds 2))))
    (while (and (not (funcall pred)) (< (float-time) deadline))
      (accept-process-output nil 0.02))
    (funcall pred)))

;;; Payloads, dedup, TTL

(ert-deftest gascity-test-store-dedup-joins-inflight ()
  "Two requests for one argv spawn one read and both get its payload."
  (gascity-test-with-store-stubs reads _actions
    (let ((default-directory "/tmp/city/") got)
      (gascity-store-fetch '("status") (lambda (d) (push (list 1 d) got)))
      (gascity-store-fetch '("status" "--json") (lambda (d) (push (list 2 d) got)))
      (should (= (length reads) 1))
      (should (equal (car (car reads)) '("status")))
      (funcall (nth 1 (car reads)) '((ok . t)))
      (should (equal (sort (mapcar #'car got) #'<) '(1 2)))
      (should (equal (cadr (car got)) '((ok . t)))))))

(ert-deftest gascity-test-store-ttl-serves-cache-then-rereads ()
  "A fresh entry answers without a read; past its TTL it is re-read.
The `manual' TTL (doctor) never expires; FORCE always re-reads."
  (gascity-test-with-store-stubs reads _actions
    (let ((default-directory "/tmp/city/") got)
      (gascity-store-fetch '("status") #'ignore)
      (funcall (nth 1 (car reads)) 'v1)
      (gascity-store-fetch '("status") (lambda (d) (push d got)))
      (should (= (length reads) 1))
      (should (equal got '(v1)))
      ;; Age the payload past the status TTL (5s).
      (setf (gascity-store-entry-fetched-at
             (gascity-store--entry "/tmp/city/" '("status")))
            (- (float-time) 60))
      (gascity-store-fetch '("status") (lambda (d) (push d got)))
      (should (= (length reads) 2))
      (funcall (nth 1 (car reads)) 'v2)
      (should (equal (car got) 'v2))
      ;; doctor: manual TTL.
      (gascity-store-fetch '("doctor") #'ignore)
      (funcall (nth 1 (car reads)) 'd1)
      (setf (gascity-store-entry-fetched-at
             (gascity-store--entry "/tmp/city/" '("doctor")))
            (- (float-time) 3600))
      (gascity-store-fetch '("doctor") #'ignore)
      (should (= (length reads) 3))
      (gascity-store-fetch '("doctor") #'ignore nil :force t)
      (should (= (length reads) 4)))))

(ert-deftest gascity-test-store-keeps-last-good-data-on-error ()
  "A failed refresh keeps the payload: status stays `ready' with :error."
  (gascity-test-with-store-stubs reads _actions
    (let ((default-directory "/tmp/city/") err)
      (gascity-store-fetch '("convoy" "list") #'ignore)
      (funcall (nth 1 (car reads)) 'good)
      (gascity-store-fetch '("convoy" "list") #'ignore (lambda (m) (setq err m))
                           :force t)
      (should (plist-get (gascity-store-get '("convoy" "list")) :pending))
      (funcall (nth 2 (car reads)) "boom")
      (should (equal err "boom"))
      (let ((snap (gascity-store-get '("convoy" "list"))))
        (should (eq (plist-get snap :status) 'ready))
        (should (eq (plist-get snap :data) 'good))
        (should (equal (plist-get snap :error) "boom"))
        (should-not (plist-get snap :pending))))))

(defconst gascity-test-store--good-status
  '((ok . t) (partial . nil)
    (agents . [((qualified_name . "demo-rig/core.control-dispatcher")
                (running . :json-false))]))
  "A fully observed `gc status' payload (no partial probe).")

(defconst gascity-test-store--partial-status
  '((ok . t) (partial . t)
    (partial_errors . ["runtime status probe incomplete"])
    (agents . [((qualified_name . "demo-rig/core.control-dispatcher")
                (running . :json-false))]))
  "The same city with a timed-out liveness probe: `partial' is set.")

(ert-deftest gascity-test-store-partial-status-keeps-last-good-roster ()
  "ga-0onhi: a partial `gc status' refresh must not replace a good roster.
A timed-out liveness probe marks the whole payload partial, which the
shared classifier reads as `unknown' for every agent it did not observe.
Letting that payload replace a settled one makes the roster flip to
`unknown' in whichever view refreshes next while another view still
renders `stopped' - the QA saw exactly that (cockpit/Agents `stopped',
rig dashboard `unknown', same idle agent).  The store keeps the last
fully observed roster and answers callers and subscribers with it, so
every view agrees through a flaky probe.  A cold store has no better
payload, so it takes the partial one (ec-elkm5.9)."
  (let ((gascity-store-degraded-grace 30))
    (gascity-test-with-store-stubs reads _actions
      (let ((default-directory "/tmp/city/") seen got)
        (gascity-store-subscribe '("status")
                                 (lambda (snap) (push (plist-get snap :data) seen)))
        (gascity-store-fetch '("status") (lambda (d) (push d got)))
        (funcall (nth 1 (car reads)) gascity-test-store--good-status)
        ;; Past the status TTL: the next request reads again.
        (setf (gascity-store-entry-fetched-at
               (gascity-store--entry "/tmp/city/" '("status")))
              (- (float-time) 60))
        (gascity-store-fetch '("status") (lambda (d) (push d got)))
        (funcall (nth 1 (car reads)) gascity-test-store--partial-status)
        ;; The store, the caller and the subscriber all keep the roster.
        (should (equal (gascity-store-entry-data
                        (gascity-store--entry "/tmp/city/" '("status")))
                       gascity-test-store--good-status))
        (should (equal (car got) gascity-test-store--good-status))
        (should (equal (car seen) gascity-test-store--good-status))
        (should (eq (plist-get (gascity-store-get '("status")) :status) 'ready))
        ;; Other kinds are not status: a partial-looking payload lands.
        (gascity-store-fetch '("convoy" "list") #'ignore)
        (funcall (nth 1 (car reads)) '((partial . t)))
        (should (equal (gascity-store-entry-data
                        (gascity-store--entry "/tmp/city/" '("convoy" "list")))
                       '((partial . t))))
        ;; A cold store has nothing better to show: take the partial one.
        (gascity-store-clear)
        (setq seen nil got nil)
        (gascity-store-fetch '("status") (lambda (d) (push d got)))
        (funcall (nth 1 (car reads)) gascity-test-store--partial-status)
        (should (equal (car got) gascity-test-store--partial-status))))))

(ert-deftest gascity-test-store-partial-status-accepted-after-grace ()
  "A partial status refreshes replace the roster once the grace window ends.
Holding the last good roster forever would freeze the UI at the last
observed state if the probe never answers again, so the degraded
payload is adopted after `gascity-store-degraded-grace' seconds."
  (let ((gascity-store-degraded-grace 30))
    (gascity-test-with-store-stubs reads _actions
      (let ((default-directory "/tmp/city/") got)
        (gascity-store-fetch '("status") #'ignore)
        (funcall (nth 1 (car reads)) gascity-test-store--good-status)
        (let ((entry (gascity-store--entry "/tmp/city/" '("status"))))
          (setf (gascity-store-entry-fetched-at entry) (- (float-time) 60))
          (gascity-store-fetch '("status") (lambda (d) (push d got)))
          (funcall (nth 1 (car reads)) gascity-test-store--partial-status)
          ;; Held through the grace window...
          (should (equal (gascity-store-entry-data entry)
                         gascity-test-store--good-status))
          ;; ...then the probe that still does not answer is the truth.
          (setf (gascity-store-entry-degraded-since entry) (- (float-time) 31)
                (gascity-store-entry-fetched-at entry) (- (float-time) 60))
          (gascity-store-fetch '("status") (lambda (d) (push d got)))
          (funcall (nth 1 (car reads)) gascity-test-store--partial-status)
          (should (equal (gascity-store-entry-data entry)
                         gascity-test-store--partial-status))
          (should (equal (car got) gascity-test-store--partial-status)))))))

(ert-deftest gascity-test-store-invalidate-refetches-watched-entries ()
  "Invalidation re-reads entries with live subscribers; others go stale.
Routing by event type maps `session.' onto the session/status kinds."
  (gascity-test-with-store-stubs reads _actions
    (let ((default-directory "/tmp/city/") seen
          ;; A temp buffer is never visible: refetch it all the same.
          (gascity-store-refetch-hidden t))
      (with-temp-buffer
        (gascity-store-subscribe '("session" "list")
                                 (lambda (snap) (push (plist-get snap :data) seen)))
        (gascity-store-fetch '("session" "list") #'ignore)
        (gascity-store-fetch '("mail" "inbox") #'ignore)
        (funcall (nth 1 (nth 1 reads)) 's1)
        (funcall (nth 1 (nth 0 reads)) 'm1)
        (should (equal seen '(s1)))
        (setq reads nil)
        (should (= (gascity-store-invalidate-event "session.woke" "/tmp/city/") 1))
        (should (equal (mapcar #'car reads) '(("session" "list"))))
        (funcall (nth 1 (car reads)) 's2)
        (should (equal seen '(s2 s1)))
        ;; Unwatched: marked stale, re-read on its next request only.
        (should (= (gascity-store-invalidate :kind 'mail) 1))
        (should (null (cdr reads)))
        (should (plist-get (gascity-store-get '("mail" "inbox")) :stale))
        (gascity-store-fetch '("mail" "inbox") #'ignore)
        (should (equal (car (car reads)) '("mail" "inbox")))))))

(ert-deftest gascity-test-store-invalidation-spares-buried-views ()
  "An invalidation re-reads only entries a VISIBLE view shows; a buried
view's entries go stale and are re-read when it is displayed again."
  (gascity-test-with-store-stubs reads _actions
    (let ((default-directory "/tmp/city/")
          (shown nil)
          (buf (generate-new-buffer " *gascity-buried*")))
      (unwind-protect
          (cl-letf (((symbol-function 'get-buffer-window)
                     (lambda (b &rest _) (and shown (eq b buf) 'window))))
            (with-current-buffer buf
              (setq default-directory "/tmp/city/")
              (gascity-store-subscribe '("session" "list") #'ignore)
              (gascity-store-fetch '("session" "list") #'ignore))
            (funcall (nth 1 (car reads)) 's1)
            (setq reads nil)
            ;; Buried: stale only, nothing spawned.
            (gascity-store-invalidate-event "session.woke" "/tmp/city/")
            (should (null reads))
            (should (plist-get (gascity-store-get '("session" "list")) :stale))
            ;; Shown again: the stale entry is re-read (from a timer).
            (setq shown t)
            (cl-letf (((symbol-function 'window-list)
                       (lambda (&rest _) (list 'w)))
                      ((symbol-function 'window-buffer) (lambda (_w) buf)))
              (gascity-store--refresh-shown nil))
            (should (gascity-test-store--wait (lambda () reads)))
            (should (equal (car (car reads)) '("session" "list"))))
        (kill-buffer buf)))))

(ert-deftest gascity-test-store-batch-invalidation-foreground-first ()
  "A debounced batch invalidates the union of its kinds once; foreground
reads (mail) are requested before background ones (events, bd), and a
capped remote host dispatches them first; a read in flight when its
entry is invalidated is re-run once after it lands."
  (gascity-test-store--remote-host
    (gascity-test-with-store-stubs reads _actions
      (let ((default-directory gascity-test-store--remote)
            (gascity-remote-max-inflight 1)
            (gascity-store-refetch-hidden t))
        (with-current-buffer (get-buffer-create " *gascity-batch-view*")
          (setq default-directory gascity-test-store--remote)
          (dolist (args '(("order" "list") ("bd" "list") ("mail" "count")))
            (gascity-store-subscribe args #'ignore)
            (gascity-store-fetch args #'ignore)))
        ;; Drain the initial reads (one slot).
        (dotimes (_ 3) (funcall (nth 1 (car reads)) 'v0))
        (setq reads nil)
        (should (= 3 (gascity-store-invalidate-event
                      '("order.fired" "bead.created" "mail.sent")
                      gascity-test-store--remote)))
        ;; One slot: the mail read goes first, the heavy ones wait.
        (should (equal (mapcar #'car reads) '(("mail" "count"))))
        ;; Invalidated again while it runs: rerun once after it lands.
        (gascity-store-invalidate-event '("mail.read") gascity-test-store--remote)
        (should (= 1 (length reads)))
        (funcall (nth 1 (car reads)) 'v1)
        ;; The rerun is scheduled (queued ahead of the waiting heavy reads).
        (should (gascity-test-store--wait
                 (lambda () (plist-get (gascity-store-get '("mail" "count")) :pending))))
        ;; …and it is what the next free slot takes.
        (should (equal (car (gascity-store-entry-args
                             (gascity-store--job-entry
                              (gascity-store--pop
                               (gascity-store--host (file-remote-p gascity-test-store--remote))
                               'read))))
                       "mail"))
        (kill-buffer " *gascity-batch-view*")))))

(ert-deftest gascity-test-store-keys-are-canonical ()
  "Every spelling of a directory is one store entry: \"/mock::/c/\" (TRAMP's
default host left out) and \"/mock:HOST:/c/\" share dedup, snapshots and
invalidation."
  (gascity-test-ensure-mock-method)
  (gascity-test-with-store-stubs reads _actions
    (let* ((short "/mock::/tmp/store-canon/")
           (long (gascity-remote-canonical-dir short))
           (gascity-store-refetch-hidden t)
           (buf (get-buffer-create " *gascity-canon*")))
      (should-not (equal short long))
      (should (equal (gascity-remote-canonical-dir long) long))
      (unwind-protect
          (progn
            (with-current-buffer buf
              (setq default-directory short)
              (gascity-store-subscribe '("status") #'ignore))
            (let ((gascity-store-synchronous-delivery t)
                  (default-directory short))
              (setf (gascity-store--host-primed
                     (gascity-store--host (gascity-remote-prefix long)))
                    t)
              (gascity-store-fetch '("status") #'ignore)
              (let ((default-directory long))
                (gascity-store-fetch '("status") #'ignore))
              ;; One read for both spellings.
              (should (= 1 (length reads)))
              (funcall (nth 1 (car reads)) 'v)
              (should (eq (plist-get (gascity-store-get '("status") long) :data) 'v))
              ;; Invalidating under one spelling reaches the other's view.
              (setq reads nil)
              (should (= 1 (gascity-store-invalidate :dir long :kind 'status)))
              (should (= 1 (length reads)))))
        (kill-buffer buf)))))

(ert-deftest gascity-test-store-ssh-concurrent-reads-keep-their-stderr ()
  "Two ssh-transport reads in flight at once each keep their own stderr:
the fast one finishing does not take the slow one's stderr pipe with it
\(QA L-1: a shared \"gascity-gc-stderr\" buffer, killed by the first)."
  (let* ((default-directory "/ssh:u@example.invalid:/c/")
         (gascity-reader-city-args-function nil)
         (stderr-bufs (lambda ()
                        (seq-filter (lambda (buf) (string-match-p "gascity-gc-stderr"
                                                                  (buffer-name buf)))
                                    (buffer-list))))
         (before (funcall stderr-bufs))
         a b)
    (cl-letf (((symbol-function 'gascity-reader--ssh-command)
               (lambda (_exe args _env) (list "sh" "-c" (car args)))))
      (gascity-reader--spawn-ssh '("sleep 1; echo A-stderr-line >&2; exit 3") nil
                                 (lambda (r) (setq a r)))
      (gascity-reader--spawn-ssh '("echo B-out; echo B-err >&2") nil
                                 (lambda (r) (setq b r)))
      (should (gascity-test-store--wait (lambda () (and a b)) 10)))
    (should (equal (plist-get b :stderr) "B-err\n"))
    (should (eql (plist-get a :exit-code) 3))
    (should (equal (plist-get a :stderr) "A-stderr-line\n"))
    ;; Both pipes took their own buffers with them.
    (should (equal (funcall stderr-bufs) before))))

(ert-deftest gascity-test-store-ssh-pipe-leaves-no-stderr-buffer ()
  "A finished ssh-transport process leaves no `gascity-gc-stderr' buffer."
  (let ((default-directory "/ssh:u@example.invalid:/c/")
        (gascity-reader-city-args-function nil)
        (real (symbol-function 'make-process))
        (before (length (seq-filter (lambda (b) (string-prefix-p "gascity-gc-stderr"
                                                                   (buffer-name b)))
                                    (buffer-list))))
        done)
    (cl-letf (((symbol-function 'make-process)
               (lambda (&rest args)
                 (apply real (plist-put (copy-sequence args) :command
                                        (list "sh" "-c" "echo '{}'; echo x >&2"))))))
      (gascity-reader--spawn-ssh '("status") nil (lambda (r) (setq done r)))
      (should (gascity-test-store--wait (lambda () done) 5)))
    (should (= before (length (seq-filter (lambda (b) (string-prefix-p "gascity-gc-stderr"
                                                                          (buffer-name b)))
                                          (buffer-list)))))))

(ert-deftest gascity-test-store-stream-appends-event-feeds ()
  "Live events append to the store's `events' feeds (dedup by seq) and
notify their views; no prefix re-reads a feed."
  (gascity-test-with-store-stubs reads _actions
    (let ((default-directory "/tmp/city/") seen)
      (with-temp-buffer
        (gascity-store-subscribe '("events" "--since" "2h")
                                 (lambda (snap) (push (plist-get snap :data) seen))
                                 :lines t)
        (gascity-store-fetch '("events" "--since" "2h") #'ignore nil :lines t)
        (funcall (nth 1 (car reads)) '((((seq . 1) (type . "order.fired"))) . 0))
        (setq seen nil reads nil)
        (should (= 1 (gascity-store-append-events
                      "/tmp/city/" '(((seq . 1) (type . "order.fired"))
                                     ((seq . 2) (type . "mail.sent"))))))
        (should (equal (mapcar (lambda (e) (alist-get 'seq e))
                               (car (plist-get (gascity-store-get '("events" "--since" "2h"))
                                               :data)))
                       '(1 2)))
        (should (= 1 (length seen)))
        (should (plist-get (gascity-store-get '("events" "--since" "2h")) :updated-at))
        ;; Nothing new: nobody notified; no route re-reads the feed.
        (should (= 0 (gascity-store-append-events "/tmp/city/" '(((seq . 2))))))
        (should (= 0 (gascity-store-invalidate-event '("order.fired") "/tmp/city/")))
        (should (null reads))))))

(ert-deftest gascity-test-store-router-bead-classes ()
  "Bead events route by what the bead is: session bookkeeping to the
session reads, messages to mail, order-tracking wisps nowhere, work to
the bead lists."
  (let ((ev (lambda (type issue-type &optional labels)
              `((type . ,type)
                (payload . ((bead . ((issue_type . ,issue-type)
                                     (labels . ,(vconcat labels))))))))))
    (should (equal (gascity-live--bead-routes (funcall ev "bead.updated" "session"))
                   '("session.bead")))
    (should (equal (gascity-live--bead-routes (funcall ev "bead.created" "message"))
                   '("mail.bead")))
    (should (null (gascity-live--bead-routes
                   (funcall ev "bead.closed" "task" '("exec" "order-tracking")))))
    (should (equal (gascity-live--bead-routes (funcall ev "bead.closed" "task"))
                   '("bead.closed")))
    (should (memq 'session (gascity-store-event-kinds '("session.bead"))))
    (should-not (memq 'bd (gascity-store-event-kinds '("session.bead"))))))

;;; Scheduler: per-host cap, priority, deadline, offline

(ert-deftest gascity-test-store-remote-cap-and-fifo ()
  "A remote host runs at most `gascity-remote-max-inflight' reads; local is uncapped."
  (gascity-test-store--remote-host
    (gascity-test-with-store-stubs reads _actions
      (let ((default-directory gascity-test-store--remote)
            (gascity-remote-max-inflight 3))
        (dotimes (i 5)
          (gascity-store-fetch (list "bd" "list" (format "%d" i)) #'ignore))
        (should (= (length reads) 3))
        (should (equal (plist-get (gascity-store-host-status) :reads) 3))
        (should (equal (plist-get (gascity-store-host-status) :queued) 2))
        ;; Finishing one starts the next, in FIFO order.
        (funcall (nth 1 (car (last reads))) 'x)
        (should (= (length reads) 4))
        (should (equal (car (car reads)) '("bd" "list" "3")))
        ;; Local reads are never queued.
        (let ((default-directory "/tmp/city/"))
          (dotimes (i 6)
            (gascity-store-fetch (list "rig" (format "%d" i)) #'ignore)))
        (should (= (length reads) 10))))))

(ert-deftest gascity-test-store-visible-buffer-goes-first ()
  "A queued read requested from a visible buffer jumps the FIFO."
  (gascity-test-store--remote-host
    (gascity-test-with-store-stubs reads _actions
      (let ((default-directory gascity-test-store--remote)
            (gascity-remote-max-inflight 1)
            (hidden (generate-new-buffer " hidden"))
            (shown (generate-new-buffer " shown")))
        (unwind-protect
            (cl-letf (((symbol-function 'get-buffer-window)
                       (lambda (b &rest _) (and (eq b shown) 'window))))
              (with-current-buffer hidden
                (setq default-directory gascity-test-store--remote)
                (gascity-store-fetch '("status") #'ignore)
                (gascity-store-fetch '("mail" "count") #'ignore))
              (with-current-buffer shown
                (setq default-directory gascity-test-store--remote)
                (gascity-store-fetch '("session" "list") #'ignore))
              (should (= (length reads) 1))
              (funcall (nth 1 (car reads)) 'done)
              (should (equal (car (car reads)) '("session" "list"))))
          (kill-buffer hidden)
          (kill-buffer shown))))))

(ert-deftest gascity-test-store-deadline-kills-and-frees-slot ()
  "A read past `gascity-remote-async-timeout' is killed, flagged, and its slot freed."
  (gascity-test-store--remote-host
    (let* ((default-directory gascity-test-store--remote)
           (gascity-remote-max-inflight 1)
           (gascity-remote-async-timeout 0.1)
           (procs nil) (starts 0) err)
      (cl-letf (((symbol-function 'gascity-reader-read-async)
                 (lambda (_args callback &optional _errback &rest _)
                   (cl-incf starts)
                   (if (= starts 1)
                       ;; A local stand-in for the wedged remote gc.
                       (let* ((default-directory temporary-file-directory)
                              (p (make-process :name "gascity-test-sleep"
                                               :command '("sleep" "30")
                                               :noquery t)))
                         (push p procs) p)
                     (funcall callback 'second)
                     nil))))
        (gascity-store-fetch '("status") #'ignore (lambda (m) (setq err m)))
        (gascity-store-fetch '("session" "list") #'ignore)
        (should (= starts 1))
        (should (gascity-test-store--wait (lambda () err)))
        (should (string-match-p "timed out after 0.1s" err))
        (should-not (process-live-p (car procs)))
        (should (plist-get (gascity-store-get '("status")) :timed-out))
        ;; The freed slot ran the queued read.
        (should (= starts 2))
        (should (eq (plist-get (gascity-store-get '("session" "list")) :data)
                    'second))))))

(ert-deftest gascity-test-store-offline-pauses-and-recovers ()
  "A connection failure flips the host offline without erroring the read;
the read is re-queued, a backoff probe runs it again, and success
brings the host back online and answers the waiter."
  (gascity-test-store--remote-host
    (let* ((default-directory gascity-test-store--remote)
           (gascity-store-offline-backoff '(0.05))
           (up nil) (starts 0) got err states)
      (cl-letf (((symbol-function 'gascity-reader-read-async)
                 (lambda (_args callback &optional errback &rest _)
                   (cl-incf starts)
                   (if up (funcall callback 'fresh)
                     (funcall errback
                              "ssh: connect to host h port 22: Connection refused"))
                   nil)))
        (let ((gascity-store-host-state-functions
               (list (lambda (_h state _r) (push state states)))))
          (gascity-store-fetch '("status") (lambda (d) (setq got d))
                               (lambda (m) (setq err m)))
          (should (gascity-store-offline-p))
          (should (plist-get (gascity-store-get '("status")) :offline))
          (should-not err)
          ;; Paused: a second read queues, nothing spawns.
          (gascity-store-fetch '("mail" "count") #'ignore)
          (should (= starts 1))
          (setq up t)
          (should (gascity-test-store--wait (lambda () got)))
          (should (eq got 'fresh))
          (should-not (gascity-store-offline-p))
          (should (eq (plist-get (gascity-store-get '("mail" "count")) :data)
                      'fresh))
          (should (equal (reverse states) '(offline probing online))))))))

(ert-deftest gascity-test-store-local-errors-never-offline ()
  "A local read failure is a plain section error, never an offline host."
  (gascity-test-with-store-stubs reads _actions
    (let ((default-directory "/tmp/city/") err)
      (gascity-store-fetch '("status") #'ignore (lambda (m) (setq err m)))
      (funcall (nth 2 (car reads)) "Connection refused")
      (should (equal err "Connection refused"))
      (should-not (gascity-store-offline-p)))))

(ert-deftest gascity-test-store-first-remote-dispatch-is-deferred ()
  "The first read on an unprimed remote host starts from a timer, not inline.
Its synchronous first-contact resolution must not run inside the
command that opened the view (§8.5)."
  (gascity-test-ensure-mock-method)
  (gascity-test-with-store-stubs reads _actions
    (let ((default-directory gascity-test-store--remote)
          (tramp-verbose 0))
      (gascity-store-fetch '("status") #'ignore)
      (should (null reads))
      (should (gascity-test-store--wait (lambda () reads)))
      (should (equal (car (car reads)) '("status"))))))

;;; vui hook

(vui-defcomponent gascity-test-store--app ()
  "A one-read component for the hook tests."
  :state ((tick 0))
  :render
  (let ((res (gascity-store-use '("status") :tick tick)))
    (vui-text (format "%s:%S:%s" (plist-get res :status) (plist-get res :data)
                      (if (plist-get res :pending) "pending" "idle")))))

(ert-deftest gascity-test-store-use-renders-and-revalidates ()
  "The hook re-renders on arrival, keeps data while a refresh is pending,
and a refresh tick re-reads once even when the entry is fresh.
Store-driven re-renders land at the end of the turn (coalesced), so
the checks wait for them."
  (gascity-test-with-store-stubs reads _actions
    (let ((vui-render-delay nil)
          (default-directory "/tmp/city/"))
      (save-window-excursion
        (unwind-protect
            (progn
              (vui-mount (vui-component 'gascity-test-store--app) "*store-hook*")
              (with-current-buffer "*store-hook*"
                (should (gascity-test-store--wait
                         (lambda () (string-match-p "pending:nil:pending" (buffer-string)))))
                (funcall (nth 1 (car reads)) 'v1)
                (should (gascity-test-store--wait
                         (lambda () (string-match-p "ready:v1:idle" (buffer-string)))))
                ;; Refresh: bump the tick.
                (let ((state (vui-instance-state vui--root-instance)))
                  (setf (vui-instance-state vui--root-instance)
                        (plist-put state :tick 1))
                  (vui-flush-sync))
                (should (= (length reads) 2))
                (should (gascity-test-store--wait
                         (lambda () (string-match-p "ready:v1:pending" (buffer-string)))))
                (funcall (nth 1 (car reads)) 'v2)
                (should (gascity-test-store--wait
                         (lambda () (string-match-p "ready:v2:idle" (buffer-string)))))
                ;; Another requester's read of the same entry re-renders too.
                (gascity-store-fetch '("status") #'ignore nil :force t)
                (funcall (nth 1 (car reads)) 'v3)
                (should (gascity-test-store--wait
                         (lambda () (string-match-p "ready:v3:idle" (buffer-string)))))))
          (when (get-buffer "*store-hook*") (kill-buffer "*store-hook*")))))))

(ert-deftest gascity-test-store-use-coalesces-rerenders ()
  "Several entries of one view landing in one turn re-render it once, and
a notification that changes nothing visible re-renders nothing."
  (gascity-test-with-store-stubs reads _actions
    (let ((vui-render-delay nil)
          (default-directory "/tmp/city/")
          (renders 0))
      (save-window-excursion
        (unwind-protect
            (progn
              (vui-mount (vui-component 'gascity-test-store--app2) "*store-coalesce*")
              (with-current-buffer "*store-coalesce*"
                (should (gascity-test-store--wait (lambda () (= (length reads) 2))))
                (setq gascity-test-store--renders 0)
                (dolist (r reads) (funcall (nth 1 r) 'v))
                (should (gascity-test-store--wait
                         (lambda () (string-match-p "v v" (buffer-string)))))
                (should (= gascity-test-store--renders 1))
                ;; A stale mark alone: nothing visible changes.
                (setq gascity-test-store--renders 0)
                (gascity-store-invalidate :dir default-directory :refetch nil)
                (gascity-test-store--wait (lambda () nil) 0.1)
                (should (= gascity-test-store--renders 0))
                (ignore renders)))
          (when (get-buffer "*store-coalesce*") (kill-buffer "*store-coalesce*")))))))

(defvar gascity-test-store--renders 0 "Renders of `gascity-test-store--app2'.")

(vui-defcomponent gascity-test-store--app2 ()
  "A two-read component for the coalescing test."
  :render
  (let ((a (gascity-store-use '("status")))
        (b (gascity-store-use '("session" "list"))))
    (cl-incf gascity-test-store--renders)
    (vui-text (format "%S %S" (plist-get a :data) (plist-get b :data)))))

(ert-deftest gascity-test-store-render-dispatch-is-deferred ()
  "A read requested from a vui render starts from the scheduler timer,
never inside the render or mount (QA F8 hardening)."
  (gascity-test-with-store-stubs reads _actions
    (let ((vui-render-delay nil)
          (gascity-store-inline-render-dispatch nil)
          (default-directory "/tmp/city/"))
      (save-window-excursion
        (unwind-protect
            (progn
              (vui-mount (vui-component 'gascity-test-store--app) "*store-defer*")
              (should (null reads))
              (should (gascity-test-store--wait (lambda () reads)))
              (should (equal (car (car reads)) '("status"))))
          (when (get-buffer "*store-defer*") (kill-buffer "*store-defer*")))))))

;;; Actions

(ert-deftest gascity-test-store-action-serializes-per-target ()
  "Actions on one target run one at a time; the target is pending until
the last returns; another target runs concurrently."
  (gascity-test-with-store-stubs _reads actions
    (let ((default-directory "/tmp/city/") (msgs nil) pending-log)
      (cl-letf (((symbol-function 'message)
                 (lambda (fmt &rest args) (push (apply #'format fmt args) msgs))))
        (let ((gascity-store-pending-functions
               (list (lambda (target _dir p) (push (cons target p) pending-log)))))
          (gascity-store-action '("session" "suspend" "a") :target "a"
                                :label "Suspended a")
          (gascity-store-action '("session" "wake" "a") :target "a"
                                :label "Woke a")
          (gascity-store-action '("session" "wake" "b") :target "b")
          (should (equal (mapcar #'car actions)
                         '(("session" "wake" "b") ("session" "suspend" "a"))))
          (should (gascity-store-action-pending-p "a"))
          (should (equal (sort (gascity-store-pending-targets) #'string<)
                         '("a" "b")))
          (funcall (nth 1 (nth 1 actions))
                   (list :exit-code 0 :stdout "" :stderr ""))
          (should (equal (car msgs) "Suspended a"))
          (should (equal (car (car actions)) '("session" "wake" "a")))
          (should (gascity-store-action-pending-p "a"))
          (funcall (nth 1 (car actions)) (list :exit-code 0 :stdout "" :stderr ""))
          (should (equal (car msgs) "Woke a"))
          (should-not (gascity-store-action-pending-p "a"))
          (should (equal (assoc "a" pending-log) '("a"))))))))

(ert-deftest gascity-test-store-action-failure-echoes-and-logs ()
  "A failed action echoes its first stderr line and logs the whole stderr."
  (gascity-test-with-store-stubs _reads actions
    (let ((default-directory "/tmp/emacs-city/") msgs)
      (cl-letf (((symbol-function 'message)
                 (lambda (fmt &rest args) (push (apply #'format fmt args) msgs))))
        (gascity-store-action '("session" "kill" "x") :target "x")
        (funcall (nth 1 (car actions))
                 (list :exit-code 1 :stdout ""
                       :stderr "session x not found\nhint: gc session list\n"))
        (should (equal (car msgs) "gc session kill x failed: session x not found"))
        (with-current-buffer "*gascity-log: emacs-city*"
          (should (string-search "hint: gc session list" (buffer-string))))
        (kill-buffer "*gascity-log: emacs-city*")))))

(ert-deftest gascity-test-store-action-success-invalidates-routes ()
  "A completed session action re-reads the watched session reads."
  (gascity-test-with-store-stubs reads actions
    (let ((default-directory "/tmp/city/")
          (gascity-store-refetch-hidden t))
      (with-temp-buffer
        (gascity-store-subscribe '("session" "list") #'ignore)
        (gascity-store-fetch '("session" "list") #'ignore)
        (funcall (nth 1 (car reads)) 's1)
        (setq reads nil)
        (gascity-store-action '("session" "suspend" "a") :target "a" :echo nil)
        (funcall (nth 1 (car actions)) (list :exit-code 0 :stdout "" :stderr ""))
        (should (member '("session" "list") (mapcar #'car reads)))))))

(ert-deftest gascity-test-store-agent-action-invalidates-four-kinds ()
  "A completed `agent …' action re-reads session, status, agent and rig.
The config-level agent verbs emit no `session.' event of their own, so
the action route is what refreshes the Agents table, the cockpit, the
rig dashboards and the session list after `gc agent suspend' / `resume'
/ `add' (plan §8; REQ-010).  Unrelated kinds keep their payload."
  (gascity-test-with-store-stubs reads actions
    (let ((default-directory "/tmp/city/")
          (gascity-store-refetch-hidden t)
          (watched '(("status") ("agent" "list") ("session" "list")
                     ("rig" "list") ("mail" "inbox"))))
      (with-temp-buffer
        (dolist (args watched)
          (gascity-store-subscribe args #'ignore)
          (gascity-store-fetch args #'ignore))
        (dolist (r reads) (funcall (nth 1 r) 'payload))
        (setq reads nil)
        (gascity-store-action '("agent" "suspend" "r/a") :target "r/a"
                              :echo nil)
        (funcall (nth 1 (car actions)) (list :exit-code 0 :stdout "" :stderr ""))
        (should (equal (sort (mapcar #'car reads)
                             (lambda (a b)
                               (string< (format "%s" a) (format "%s" b))))
                       '(("agent" "list") ("rig" "list")
                         ("session" "list") ("status"))))
        (should-not (member '("mail" "inbox") (mapcar #'car reads)))))))

(ert-deftest gascity-test-store-agent-action-lane-contract ()
  "A new `agent …' class runs on the action lane and reports like the rest.
`gascity-command-act-async' parks the gc call (no synchronous spawn),
marks the target pending, echoes success and echoes/logs the first
stderr line on failure (REQ-010).  The classes arrive with the command
layer; a tree without them has nothing to pin here."
  (skip-unless (fboundp 'gascity-command-agent-suspend))
  (gascity-test-with-store-stubs _reads actions
    (let ((default-directory "/tmp/city/") msgs)
      (cl-letf (((symbol-function 'message)
                 (lambda (fmt &rest args) (push (apply #'format fmt args) msgs))))
        (gascity-command-act-async
         (gascity-command-agent-suspend :name "r/a"))
        (should (equal (mapcar #'car actions) '(("agent" "suspend" "r/a"))))
        (should (gascity-store-action-pending-p "r/a"))
        (funcall (nth 1 (car actions))
                 (list :exit-code 0 :stdout "" :stderr ""))
        (should-not (gascity-store-action-pending-p "r/a"))
        (should (string-match-p "r/a" (car msgs)))
        (setq msgs nil)
        (gascity-command-act-async
         (gascity-command-agent-resume :name "r/a"))
        (funcall (nth 1 (car actions))
                 (list :exit-code 1 :stdout ""
                       :stderr "agent r/a is not suspended\nhint: gc agent list\n"))
        (should (equal (car msgs)
                       "gc agent resume r/a failed: agent r/a is not suspended"))
        (with-current-buffer "*gascity-log: city*"
          (should (string-search "hint: gc agent list" (buffer-string)))
          (kill-buffer))))))

(ert-deftest gascity-test-store-action-invalidates-with-live-stream ()
  "With a live stream up, a completed action still re-reads the kinds it
touched: `gc session nudge' emits no event, and the Agents row stayed
stale (QA A1).  Only the event log is left to the stream."
  (gascity-test-with-store-stubs reads actions
    (let ((default-directory "/tmp/city/")
          (gascity-store-refetch-hidden t)
          (gascity-store-live-p-function (lambda (_dir) t)))
      (with-temp-buffer
        (dolist (args '(("session" "list") ("events" "--since" "2h")))
          (gascity-store-subscribe args #'ignore)
          (gascity-store-fetch args #'ignore))
        (dolist (r reads) (funcall (nth 1 r) 'payload))
        (setq reads nil)
        (gascity-store-action '("session" "nudge" "a" "hi") :target "a" :echo nil)
        (funcall (nth 1 (car actions)) (list :exit-code 0 :stdout "" :stderr ""))
        (should (member '("session" "list") (mapcar #'car reads)))
        (should-not (member '("events" "--since" "2h") (mapcar #'car reads)))))))

(ert-deftest gascity-test-store-action-lane-not-behind-reads ()
  "Actions have their own lane: a full read lane never delays them."
  (gascity-test-store--remote-host
    (gascity-test-with-store-stubs reads actions
      (let ((default-directory gascity-test-store--remote)
            (gascity-remote-max-inflight 1))
        (gascity-store-fetch '("status") #'ignore)
        (gascity-store-fetch '("session" "list") #'ignore)
        (should (= (length reads) 1))
        (gascity-store-action '("session" "suspend" "a") :target "a" :echo nil)
        (should (= (length actions) 1))))))

(ert-deftest gascity-test-store-formula-refresh-async-swaps-caches ()
  "The sling menu's `g' re-reads catalog and recipe through the store and
swaps each cache entry only when its read answers."
  (gascity-test-with-store-stubs reads _actions
    (let ((default-directory "/tmp/city/")
          (gascity-formula-catalog-cache nil)
          (gascity-formula-recipe-cache nil)
          done)
      (cl-letf (((symbol-function 'gascity-context-scope-key)
                 (lambda (&optional _) "/tmp/city/")))
        (push (cons "/tmp/city/" '(old)) gascity-formula-catalog-cache)
        (gascity-formula-refresh-async "do-work" (lambda () (setq done t)))
        (should (equal (sort (mapcar #'car reads)
                             (lambda (a b) (string< (format "%s" a) (format "%s" b))))
                       '(("formula" "catalog") ("formula" "list")
                         ("formula" "show" "do-work"))))
        ;; Nothing swapped yet: the menu keeps what it had.
        (should (equal (cdr (assoc "/tmp/city/" gascity-formula-catalog-cache))
                       '(old)))
        (dolist (r reads)
          (funcall (nth 1 r)
                   (pcase (car r)
                     ('("formula" "catalog") '((formulas . [((name . "do-work"))])))
                     ('("formula" "list") '((formulas . [((name . "do-work"))])))
                     (_ '((name . "do-work"))))))
        (should done)
        (should (equal (mapcar #'gascity-formula-catalog-entry-name
                               (cdr (assoc "/tmp/city/" gascity-formula-catalog-cache)))
                       '("do-work")))
        (should (gascity-formula-p
                 (cdr (assoc '("/tmp/city/" . "do-work")
                             gascity-formula-recipe-cache))))))))

;;; Remote code paths over the TRAMP mock method

(ert-deftest gascity-test-store-run-async-over-mock-tramp ()
  "`gascity-reader-run-async' splits stdout/stderr/exit over a real TRAMP
connection (the mock method), with no stderr pipe or remote temp file."
  (gascity-test-with-mock-remote
    (let ((gascity-executable "sh")
          (gascity-reader-city-args-function nil)
          result)
      (gascity-reader-run-async '("-c" "echo out; echo err >&2; exit 3")
                                (lambda (r) (setq result r)))
      (should (gascity-test-store--wait (lambda () result) 20))
      (should (eql (plist-get result :exit-code) 3))
      (should (equal (string-trim (plist-get result :stdout)) "out"))
      (should (equal (string-trim (plist-get result :stderr)) "err")))))

(ert-deftest gascity-test-store-read-and-action-over-mock-tramp ()
  "A store read and a failing store action both complete over the mock
method: the read's payload lands, the action logs its stderr."
  (gascity-test-with-mock-remote
    (let ((gascity-reader-city-args-function nil)
          (gascity-remote-async-timeout 20)
          data msgs)
      ;; The executable binding must outlive the call: the first
      ;; dispatch on a new remote host runs from a timer (§8.5).
      (let ((gascity-executable "echo"))
        (gascity-store-fetch '("{\"a\":1}") (lambda (d) (setq data d)))
        (should (gascity-test-store--wait (lambda () data) 20)))
      (should (equal data '((a . 1))))
      (cl-letf (((symbol-function 'message)
                 (lambda (fmt &rest args) (push (apply #'format fmt args) msgs))))
        (let ((gascity-executable "sh"))
          (gascity-store-action '("-c" "echo nope >&2; exit 1") :target "t")
          (should (gascity-test-store--wait
                   (lambda () (not (gascity-store-action-pending-p "t"))) 20))))
      (should (string-match-p "failed: nope" (car msgs)))
      (let ((log (get-buffer (gascity-store-log-buffer-name default-directory))))
        (should log)
        (kill-buffer log)))))

(ert-deftest gascity-test-store-native-json-shape ()
  "The native parser keeps the old decode shape: symbol-keyed alists,
vectors, null AND false as nil; leading and trailing chatter ignored."
  (should (equal (gascity-reader-parse-json
                  "Warning: banner\n{\"a\":null,\"b\":false,\"c\":[1,{\"d\":true}],\"e\":{}} tail")
                 '((a) (b) (c . [1 ((d . t))]) (e))))
  (should (equal (gascity-reader-parse-json "[]") []))
  (should-error (gascity-reader-parse-json "{\"a\":") :type 'gascity-json-parse-error)
  (should-error (gascity-reader-parse-json "") :type 'gascity-json-parse-error))

;;; ssh pipe transport

(ert-deftest gascity-test-store-ssh-command-round-trips-argv ()
  "The ssh transport's remote command survives one shell evaluation with
the argv intact (spaces, quotes), runs in the host-local directory with
the city env and PATH fragment, and the local argv carries BatchMode,
the ControlMaster options and the TRAMP user/port/host."
  (let* ((local (make-temp-file "gascity test dir " t))
         (default-directory (concat "/ssh:alice@example.org#2222:" local "/"))
         (gascity-remote-ssh-options '("-o" "ControlMaster=auto")))
    (unwind-protect
        (let ((beads-remote-search-path '("/opt/gc/bin" "~/.guix-home/profile/bin")))
          (let* ((argv (gascity-test-with-render-guard
                         ;; Built with no TRAMP I/O at all (R2, §8.5).
                         (gascity-reader--ssh-command
                        "printf" '("%s\n" "status" "a b'c" "$HOME")
                        '(("GC_CITY" . "/home/alice/my city/")))))
                 (cmd (car (last argv))))
            (should (equal (car argv) "ssh"))
            (should (member "BatchMode=yes" argv))
            (should (member "ControlMaster=auto" argv))
            ;; Pipe stdio hygiene (QA F8): stdin from /dev/null, no X11.
            (should (member "-n" argv))
            (should (member "ForwardX11=no" argv))
            (should (member "-T" argv))
            ;; The master shared with beads.el, never TRAMP's tramp.%C.
            (should (member (concat "ControlPath=" beads-remote-ssh-control-path)
                            argv))
            (should-not (cl-some (lambda (o) (string-match-p "tramp\\.%C" o))
                                 argv))
            (should (equal (cl-subseq argv (- (length argv) 7) (1- (length argv)))
                           '("-l" "alice" "-p" "2222" "example.org" "--")))
            (should (string-match-p "GC_CITY=" cmd))
            (should (string-match-p
                     "PATH=/opt/gc/bin:\"\\$HOME\"/.guix-home/profile/bin:\"\\$PATH\" exec printf"
                     cmd))
            ;; Evaluate the remote command locally, as the login shell would.
            (with-temp-buffer
              (should (eql 0 (call-process "/bin/sh" nil t nil "-c"
                                           (concat cmd))))
              (should (equal (split-string (buffer-string) "\n" t)
                             '("status" "a b'c" "$HOME"))))
            ;; It runs in the host-local directory.
            (with-temp-buffer
              (call-process "/bin/sh" nil t nil "-c"
                            (car (last (gascity-reader--ssh-command "pwd" nil nil))))
              (should (equal (string-trim (buffer-string)) local)))))
      (delete-directory local t))))

(ert-deftest gascity-test-store-ssh-transport-selection ()
  "ssh-family single-hop cities use the ssh pipe; other methods, multi-hop
names and `gascity-remote-transport' = tramp keep TRAMP's make-process."
  (let ((gascity-remote-transport 'ssh))
    (should (gascity-reader--ssh-pipe-p "/ssh:localhost:/home/roman/bright-lights/"))
    (should (gascity-reader--ssh-pipe-p "/scp:u@h:/c/"))
    (should-not (gascity-reader--ssh-pipe-p "/tmp/city/"))
    (gascity-test-ensure-mock-method)
    (should-not (gascity-reader--ssh-pipe-p "/mock::/tmp/"))
    (should-not (gascity-reader--ssh-pipe-p "/ssh:a|ssh:b:/c/")))
  (let ((gascity-remote-transport 'tramp))
    (should-not (gascity-reader--ssh-pipe-p "/ssh:localhost:/c/"))))

(ert-deftest gascity-test-store-ssh-read-async-is-a-local-process ()
  "Over the ssh transport an async read spawns a LOCAL process (no file
handler, no TRAMP), with no directory probe, and decodes stdout while
stderr stays separate; a failure reports the remote stderr."
  (let ((default-directory "/ssh:u@h:/c/")
        (gascity-reader-city-args-function nil)
        spawned data err)
    (cl-letf (((symbol-function 'gascity-reader--bounded-executable)
               (lambda () "/h/bin/gc"))
              ((symbol-function 'gascity-remote-path-assignment) #'ignore)
              ((symbol-function 'gascity-reader--async-dir-probe)
               (lambda () (error "probe must not run")))
              ((symbol-function 'gascity-reader--ssh-command)
               (lambda (_exe args _env)
                 (setq spawned args)
                 (list "/bin/sh" "-c"
                       (if (member "fail" args)
                           "echo 'gc: boom' >&2; exit 2"
                         "echo 'warn' >&2; echo '{\"ok\":true}'")))))
      (let ((p (gascity-reader-read-async '("status") (lambda (d) (setq data d))
                                          (lambda (m) (setq err m)))))
        (should (processp p))
        (should-not (process-get p 'remote-tty))
        (should (equal (process-get p 'tramp-vector) nil)))
      (should (gascity-test-store--wait (lambda () data) 5))
      (should (equal data '((ok . t))))
      (should (equal spawned '("status" "--json")))
      (gascity-reader-read-async '("fail") #'ignore (lambda (m) (setq err m)))
      (should (gascity-test-store--wait (lambda () err) 5))
      (should (string-match-p "gc: boom" err)))))

(defmacro gascity-test-store--with-fake-ssh (&rest body)
  "Run BODY with every local `ssh' spawn replaced by a local `sh' answering JSON.
The replacement keeps the rest of `make-process''s arguments, so the
pipe, sentinel and filters are the real ones."
  (declare (indent 0) (debug t))
  `(let ((real (symbol-function 'make-process)))
     (cl-letf (((symbol-function 'make-process)
                (lambda (&rest args)
                  (let ((cmd (plist-get args :command)))
                    (when (equal (car cmd) "ssh")
                      (setq args (plist-put (copy-sequence args) :command
                                            (list "sh" "-c" "echo '{\"ok\":true}'"))))
                    (apply real args)))))
       ,@body)))

(ert-deftest gascity-test-store-pump-host-key-does-no-tramp-io ()
  "Pumping a remote host — keyed by its host-only name \"/ssh:h:\" — does no
TRAMP I/O (P1 bug on f80fab1: `file-remote-p' on the key expanded its
empty localname, asking the host for its home directory inside the
scheduler timer).  With every I/O op on a TRAMP name signalling: the
pump over a queued read, the locked-p and transport predicates on the
host key, the store's host queries, and the Cities prefix all stay
pure — for the ssh transport and the TRAMP fallback alike."
  (dolist (transport '(ssh tramp))
    (gascity-store-clear)
    (gascity-test-with-store-stubs reads _actions
      (let ((default-directory "/ssh:guard@example.invalid:/home/guard/city/")
            (gascity-remote-transport transport)
            (key "/ssh:guard@example.invalid:"))
        (gascity-test-with-render-guard
         (gascity-test-store--with-fake-ssh
          (let ((host (gascity-store--host key))
                (gascity-remote--prewarming (make-hash-table :test 'equal)))
            ;; Unprimed: the first dispatch also starts the background
            ;; exec prewarm on the host key (ssh transport).
            (gascity-store-fetch '("status") #'ignore)
            (gascity-store--pump host t)
            (should (member '("status") (mapcar #'car reads)))
            (should-not (gascity-remote-connection-locked-p key))
            (should (eq (and (gascity-reader--ssh-pipe-p key) t) (eq transport 'ssh)))
            (should-not (gascity-store-offline-p key))
            (should (equal (gascity-remote-prefix key) key))
            (should (equal (gascity-cities--prefix key) key))
            (should (member key (gascity-store-hosts)))
            (accept-process-output nil 0.1)))
          (should (null gascity-test-render-guard-violations)))))))

(ert-deftest gascity-test-store-render-guard-flags-host-only-expansion ()
  "The render guard treats expanding a host-only TRAMP name as I/O."
  (gascity-test-ensure-mock-method)
  (gascity-test-with-render-guard
    (should-error (expand-file-name "/ssh:guard@example.invalid:")
                  :type 'gascity-test-render-guard-io)
    (should-error (file-remote-p "/ssh:guard@example.invalid:")
                  :type 'gascity-test-render-guard-io)
    (should (equal (gascity-remote-prefix "/ssh:guard@example.invalid:")
                   "/ssh:guard@example.invalid:"))))
(ert-deftest gascity-test-store-ssh-transport-never-touches-tramp ()
  "On the ssh transport nothing reached from a command, timer, render or
sentinel does TRAMP I/O for exec resolution (QA F8 follow-up): with
every I/O file operation on a TRAMP name signalling, a store read
driven through pump and spawn, the sync reader, command-line building,
executable lookup, the PATH fragment and the background prewarm all
work — and the guard records no violation."
  (let ((default-directory "/ssh:guard@example.invalid:/home/guard/city/")
        (gascity-remote-transport 'ssh)
        (gascity-reader-city-args-function nil)
        (beads-remote-search-path '("~/.guix-home/profile/bin"))
        (gascity-remote--prewarming (make-hash-table :test 'equal))
        data)
    (gascity-test-store--with-fake-ssh
      (gascity-test-with-render-guard
        ;; Store read: request → pump (first dispatch on the host, which
        ;; also kicks the prewarm) → spawn over ssh → sentinel → callback.
        (gascity-store-fetch '("status") (lambda (d) (setq data d)))
        (should (gascity-test-store--wait (lambda () data) 30))
        (should (equal data '((ok . t))))
        ;; The sync reader goes over ssh too.
        (should (equal (gascity-reader-read "status") '((ok . t))))
        ;; Exec resolution and PATH: memory only.
        (should (equal (gascity-remote-find-executable "tmux") "tmux"))
        (should (string-match-p "\"\\$HOME\"/" (gascity-remote-path-assignment)))
        (should (equal (car (gascity-command-line (gascity-command-rig-list)))
                       "gc"))
        ;; Every process the test started (the read, the prewarm) has
        ;; exited and its sentinel has run: nothing can still record a
        ;; violation after the check.  A condition, not a sleep.
        (should (gascity-test-store--wait
                 (lambda () (null (gascity-test-store--live-procs))) 30))
        (accept-process-output nil 0)
        (should (null gascity-test-render-guard-violations))))))

(ert-deftest gascity-test-store-prewarm-fills-the-exec-cache ()
  "The background prewarm stores each absolute `command -v' answer in the
per-connection cache; `gascity-remote-find-executable' then answers it."
  (let ((default-directory "/ssh:pw@example.invalid:/c/")
        (gascity-remote-transport 'ssh)
        (gascity-remote--prewarming (make-hash-table :test 'equal))
        (real (symbol-function 'make-process)))
    (unwind-protect
        (cl-letf (((symbol-function 'make-process)
                   (lambda (&rest args)
                     (apply real (plist-put (copy-sequence args) :command
                                            (list "printf" "gc /opt/bin/gc\\ntmux \\n"))))))
          (should (equal (gascity-remote-find-executable "gc") "gc"))
          (should (gascity-test-store--wait
                   (lambda () (equal (gascity-remote-find-executable "gc")
                                     "/opt/bin/gc"))
                   5))
          ;; No answer for tmux: still the bare name.
          (should (equal (gascity-remote-find-executable "tmux") "tmux")))
      (gascity-remote-forget-executables))))

(ert-deftest gascity-test-store-with-timeout-unwinds-a-tramp-wait ()
  "`gascity-remote-with-timeout' holds even when `with-timeout' is
suspended (as TRAMP does inside its connection wait): its timer deletes
the TRAMP connection process, the wait returns, and
`gascity-remote-sync-timeout' is signalled."
  (gascity-test-with-mock-remote
    (let* ((vec (tramp-dissect-file-name default-directory))
           (proc (let ((default-directory temporary-file-directory))
                   (make-process :name "gascity-test-fake-tramp"
                                 :command '("sleep" "30") :noquery t))))
      (unwind-protect
          (cl-letf (((symbol-function 'tramp-get-connection-process)
                     (lambda (v) (and (equal (tramp-file-name-host v)
                                             (tramp-file-name-host vec))
                                      proc)))
                    ((symbol-function 'gascity-remote-drain-connection) #'ignore))
            (should (eq (condition-case nil
                            (gascity-remote-with-timeout 0.2
                              ;; TRAMP's wait: with-timeout suspended, block
                              ;; on the connection process only.
                              (with-timeout-suspend)
                              (let ((n 200)) ; hard cap: 10s
                                (while (and (> n 0) (process-live-p proc))
                                  (accept-process-output proc 0.05 nil t)
                                  (setq n (1- n))))
                              (error "Process died"))
                          (gascity-remote-sync-timeout 'timed-out))
                        'timed-out))
            (should-not (process-live-p proc)))
        (when (process-live-p proc) (delete-process proc))))))

;;; Render guard (R2)

(ert-deftest gascity-test-store-render-guard-fixture ()
  "The guard refuses I/O on remote names and lets pure name ops through."
  (gascity-test-ensure-mock-method)
  (gascity-test-with-render-guard
    (should (equal (file-name-directory "/mock::/tmp/x/y") "/mock::/tmp/x/"))
    (should (string-prefix-p "/mock:" (file-remote-p "/mock::/tmp/x")))
    (should (string-suffix-p ":/tmp/x/y" (expand-file-name "y" "/mock::/tmp/x/")))
    (should-error (file-exists-p "/mock::/tmp/x") :type 'gascity-test-render-guard-io)
    (should-error (abbreviate-file-name "/mock::/tmp/x")
                  :type 'gascity-test-render-guard-io)
    (should (assq 'file-exists-p gascity-test-render-guard-violations))
    ;; Local names are untouched.
    (should (file-exists-p "/"))))

(ert-deftest gascity-test-store-hook-render-is-io-free-remotely ()
  "Mounting and re-rendering a store-backed component on a remote
`default-directory' does no file I/O (R2): scheduling, snapshots and
subscriber re-renders are pure."
  (gascity-test-store--remote-host
    (gascity-test-with-store-stubs reads _actions
      (let ((vui-render-delay nil)
            (default-directory gascity-test-store--remote))
        (save-window-excursion
          (unwind-protect
              (gascity-test-with-render-guard
                (vui-mount (vui-component 'gascity-test-store--app) "*store-guard*")
                (with-current-buffer "*store-guard*"
                  (funcall (nth 1 (car reads)) 'remote-data)
                  (should (string-match-p "ready:remote-data" (buffer-string))))
                (should (null gascity-test-render-guard-violations)))
            (when (get-buffer "*store-guard*") (kill-buffer "*store-guard*"))))))))

(ert-deftest gascity-test-store-prompts-never-block ()
  "Completion candidates come from memory and refresh in the background:
a cold prompt offers nothing (free entry), the next one the fresh list;
nothing runs gc synchronously (§8.5, QA F4)."
  (gascity-test-with-store-stubs reads _actions
    (let ((default-directory "/tmp/city/"))
      (cl-letf (((symbol-function 'gascity-reader-run)
                 (lambda (&rest _) (error "sync gc")))
                ((symbol-function 'gascity-context-rig-name)
                 (lambda (&rest _) (error "sync rig status"))))
        (should (null (gascity-action--session-names)))
        (should (member '("session" "list") (mapcar #'car reads)))
        (funcall (nth 1 (assoc '("session" "list") reads))
                 '((sessions . [((agent_name . "mayor"))])))
        (should (equal (gascity-action--session-names) '("mayor")))
        (clrhash gascity-context--rigs-cache)
        (should (null (gascity-action--rig-names)))
        (funcall (nth 1 (assoc '("rig" "list") reads))
                 '((rigs . [((name . "alpha") (path . "/r/a") (prefix . "al"))])))
        (should (equal (gascity-action--rig-names) '("alpha")))
        (should (null (gascity-context-rig-name-cached "/nowhere/")))))))

;;; Rendered flags: ◐ stale / timed out, offline header, pending `…'

(ert-deftest gascity-test-store-flags-section-stale-marks ()
  "A store snapshot that kept good data over a failed or timed-out refresh
marks its section `◐ stale' / `◐ timed out', the reason in help-echo."
  (let* ((stale (gascity-ui-effective-load
                 '(:status ready :data (x) :error "gc status failed: boom")
                 (list nil)))
         (late (gascity-ui-effective-load
                '(:status ready :data (x) :error "gc status timed out after 30s"
                          :timed-out t)
                (list nil)))
         (m1 (gascity-ui-stale-mark (list stale)))
         (m2 (gascity-ui-stale-mark (list stale late))))
    (should (string-match-p "◐ stale" m1))
    (should (equal (get-text-property 1 'help-echo m1) "gc status failed: boom"))
    (should (string-match-p "◐ timed out" m2))
    (should (string-search "timed out after 30s" (get-text-property 1 'help-echo m2)))
    (should (equal (gascity-ui-stale-mark
                    (list (gascity-ui-effective-load '(:status ready :data (x))
                                                     (list nil))))
                   ""))))

(ert-deftest gascity-test-store-flags-offline-header ()
  "The cockpit header shows `○ offline @host' while the store paused the host."
  (with-temp-buffer
    (setq default-directory "/ssh:farhost:/c/")
    (should-not (string-search "offline" (gascity-dashboard--header-line)))
    (gascity-store--set-state (gascity-store--host "/ssh:farhost:") 'offline
                              "ssh: Connection refused")
    (let ((line (gascity-dashboard--header-line)))
      (should (string-search "offline @farhost" line))
      (should (string-search "@farhost" line))
      (should (equal (get-text-property (string-search "offline" line)
                                        'help-echo line)
                     "ssh: Connection refused")))))

(ert-deftest gascity-test-store-flags-pending-rows ()
  "While an action on a target runs, its rows show `…' in the status slot:
the vui glyph helper and a tabulated list's status column, redrawn by
the pending hook; the mark goes when the action settles."
  (gascity-test-with-store-stubs _reads actions
    (let ((default-directory "/tmp/city/")
          (buf (get-buffer-create "*gascity-test-pending*")))
      (unwind-protect
          (progn
            (with-current-buffer buf
              (setq default-directory "/tmp/city/")
              (tabulated-list-mode)
              (setq tabulated-list-format [("Agent" 12 t) ("State" 8 t)])
              (tabulated-list-init-header)
              (gascity-tabulated--init-paged
               "Sessions" (list (list "rig/a" (vector "rig/a" "active"))
                                (list "rig/b" (vector "rig/b" "active")))))
            (should (equal (gascity-ui-pending-glyph "rig/a" "●") "●"))
            (gascity-store-action '("session" "suspend" "rig/a") :target "rig/a"
                                  :echo nil)
            (should (equal (substring-no-properties
                            (gascity-ui-pending-glyph "rig/a" "●"))
                           "…"))
            (with-current-buffer buf
              (should (equal (mapcar (lambda (e) (substring-no-properties
                                                  (aref (cadr e) 1)))
                                     tabulated-list-entries)
                             '("…" "active"))))
            (funcall (nth 1 (car actions)) (list :exit-code 0 :stdout "" :stderr ""))
            (with-current-buffer buf
              (should (equal (mapcar (lambda (e) (substring-no-properties
                                                  (aref (cadr e) 1)))
                                     tabulated-list-entries)
                             '("active" "active")))))
        (kill-buffer buf)))))

(ert-deftest gascity-test-store-jump-rig-cold-cache ()
  "`j g' on a cold rig memo offers only \"city\" (the cockpit) and starts
a background `gc rig list'; nothing runs gc synchronously."
  (gascity-test-with-store-stubs reads _actions
    (let ((default-directory "/tmp/city/") offered opened)
      (clrhash gascity-context--rigs-cache)
      (cl-letf (((symbol-function 'gascity-reader-run)
                 (lambda (&rest _) (error "sync gc")))
                ((symbol-function 'gascity-rig-at-point) #'ignore)
                ((symbol-function 'completing-read)
                 (lambda (_p coll &rest _) (setq offered coll) "city"))
                ((symbol-function 'gascity-dashboard)
                 (lambda (&rest _) (setq opened 'cockpit))))
        (gascity-jump-rig)
        (should (equal offered '("city")))
        (should (eq opened 'cockpit))
        (should (member '("rig" "list") (mapcar #'car reads)))))))

(ert-deftest gascity-test-store-views-leave-no-timer-behind ()
  "Views refresh from the live event stream, not timers: the session list
and the cockpit start no repeating timer, and killing them leaves none
\(a leaked one fired remote refreshes inside later tests' event loops)."
  (let ((before (copy-sequence timer-list))
        (list-buf (generate-new-buffer "*gascity-test-timer-list*"))
        (cockpit (generate-new-buffer "*gascity-test-timer-cockpit*")))
    (with-current-buffer list-buf (gascity-session-list-mode))
    (with-current-buffer cockpit (gascity-dashboard-mode))
    (kill-buffer list-buf)
    (kill-buffer cockpit)
    (should-not (seq-some (lambda (tm) (and (timer--repeat-delay tm)
                                            (not (memq tm before))))
                          timer-list))))

;;; D9 non-blocking guard

(defconst gascity-test-store--sync-exempt
  '(gascity-start gascity-stop)
  "Input-free verbs exempt from the non-blocking guard (§8.5 exceptions).
City start/stop keep their streaming `async-shell-command' buffer.")

(defconst gascity-test-store--warm-up-reads
  '(("rig" "list") ("agent" "list") ("session" "list"))
  "Async reads a verb's cached-completion peek may schedule (§8.5).
`gascity-store-peek' never blocks: on a cold entry it starts the read
on the read lane and answers nil.  The session/agent verbs' target and
template prompts peek the cached roster and session list (REQ-011), and
the bead-id map fills `gc rig list' the same way (REQ-006).  Those warm
reads are not the verb's own gc call; the synchronous gc boundary is
what the guard pins.")

(defconst gascity-test-store--agent-list
  '((agents . [((name . "a") (qualified_name . "r/a") (scope . "rig"))
               ((name . "dog") (qualified_name . "bd.dog") (scope . "city"))]))
  "A `gc agent list' payload for the prompts that complete over the roster.
`r/a' is rig-scoped (its `qualified_name' carries the slash), `dog' is
city-scoped (`qualified_name' is bead-prefixed) — the two normalization
shapes `gascity-action--configured-agent-names' has to answer.  The
at-point agent (`r/a') and the answered prompt (the first candidate)
both resolve to a configured name here.")

(defun gascity-test-store--answer-prompt (_prompt collection &optional
                                                  _predicate _require-match
                                                  _initial _hist default &rest _)
  "Answer a prompt the way a user accepting the offered choice would.
DEFAULT wins, else the first candidate of a list COLLECTION, else
\"answer\" (free entry).  A require-match prompt over a fixed choice —
`session submit's intent, the agent rosters — is therefore answered
with a value the command accepts, so the verb reaches the action lane
instead of refusing its own input."
  (or default
      (and (listp collection) (car collection))
      "answer"))

(defun gascity-test-store--call-verb (command)
  "Return a thunk running COMMAND as the user would: through its prompts.
The new session/agent verbs take their arguments from interactive input,
so the guard must invoke them through `call-interactively' rather than
as zero-argument functions."
  (lambda () (call-interactively command)))

(defun gascity-test-store--verbs ()
  "Return (NAME . THUNK) for every input-free action verb, prompts answered."
  (let ((mail (gascity-domain-decode 'gascity-mail-message
                                             '((id . "m-1") (from . "mayor")
                                               (subject . "hi")))))
    `((gascity-session-suspend . ,(lambda () (gascity-session-suspend "r/a")))
      (gascity-session-wake . ,(lambda () (gascity-session-wake "r/a")))
      (gascity-session-drain . ,(lambda () (gascity-session-drain "r/a")))
      (gascity-session-undrain . ,(lambda () (gascity-session-undrain "r/a")))
      (gascity-session-kill . ,(lambda () (gascity-session-kill "r/a")))
      (gascity-session-reset . ,(lambda () (gascity-session-reset "r/a")))
      (gascity-session-nudge . ,(lambda () (gascity-session-nudge "r/a" "hi")))
      (gascity-session-suspend-at-point . gascity-session-suspend-at-point)
      (gascity-session-wake-at-point . gascity-session-wake-at-point)
      (gascity-session-drain-at-point . gascity-session-drain-at-point)
      (gascity-session-undrain-at-point . gascity-session-undrain-at-point)
      (gascity-session-kill-at-point . gascity-session-kill-at-point)
      (gascity-session-reset-at-point . gascity-session-reset-at-point)
      (gascity-session-nudge-at-point . gascity-session-nudge-at-point)
      (gascity-session-peek . ,(lambda () (gascity-session-peek "r/a")))
      (gascity-rig-suspend . ,(lambda () (gascity-rig-suspend "rig1")))
      (gascity-rig-resume . ,(lambda () (gascity-rig-resume "rig1")))
      (gascity-rig-restart . ,(lambda () (gascity-rig-restart "rig1")))
      (gascity-rig-suspend-at-point . gascity-rig-suspend-at-point)
      (gascity-rig-resume-at-point . gascity-rig-resume-at-point)
      (gascity-rig-restart-at-point . gascity-rig-restart-at-point)
      (gascity-mail-read-at-point . gascity-mail-read-at-point)
      (gascity-mail-archive-at-point . gascity-mail-archive-at-point)
      (gascity-mail-mark-read-at-point . gascity-mail-mark-read-at-point)
      (gascity-mail-mark-unread-at-point . gascity-mail-mark-unread-at-point)
      (gascity-order-run . ,(lambda () (gascity-order-run "digest")))
      (gascity-order-run-at-point . gascity-order-run-at-point)
      (gascity-reload . ,(lambda () (gascity-reload)))
      (gascity-sling . ,(lambda () (gascity-sling "r/a" "task text")))
      (gascity-costs-refresh
       . ,(lambda () (with-temp-buffer (gascity-costs-mode) (gascity-costs-refresh))))
      (gascity-runs-agent-peek
       . ,(lambda ()
            (with-temp-buffer
              (insert (propertize "worker" 'gascity-agent
                                  (make-instance 'gascity-agent :name "r/a")))
              (goto-char (point-min))
              (gascity-runs-agent-peek))))
      (gascity-sling-formula--dispatch
       . ,(lambda ()
            (gascity-sling-formula--dispatch
             (gascity-domain-decode 'gascity-formula '((name . "do-work")))
             "r/a" nil nil)))
      (gascity-sling-dispatch-full-preview
       . ,(lambda ()
            (gascity-sling--full-preview
             (list :city "/tmp/city/" :formula nil
                   :target "r/a" :arg "task text")
             nil)))
      (gascity-sling-preview-launch
       . ,(lambda ()
            (with-current-buffer
                (gascity-view-get-buffer-create "*gc-sling: preview*")
              (gascity-sling-preview-mode)
              (setq gascity-sling-preview--data
                    (list :city "/tmp/city/"
                          :launch (lambda ()
                                    (let ((command (gascity-command-sling
                                                    :target "r/a"
                                                    :arg "task text")))
                                      (oset command json t)
                                      (gascity-command-act-async command)))))
              (cl-letf (((symbol-function 'quit-window) #'ignore))
                (gascity-sling-preview-launch)))))
      (gascity-mail-send
       . ,(lambda ()
            (gascity-mail-send "mayor" "subject")
            (with-current-buffer (get-buffer (gascity-remote-buffer-name
                                              "*gc-mail to mayor*" nil
                                              (gascity-context-scope-key)))
              (goto-char (point-max))
              (insert "body")
              (gascity-compose-finish))))
      (gascity-mail-reply-at-point
       . ,(lambda ()
            (cl-letf (((symbol-function 'gascity-mail-at-point) (lambda () mail)))
              (gascity-mail-reply-at-point)
              (with-current-buffer (get-buffer (gascity-remote-buffer-name
                                                "*gc-mail reply m-1*" nil
                                                (gascity-context-scope-key)))
                (goto-char (point-max))
                (insert "body")
                (gascity-compose-finish)))))
      ;; Session/agent porcelain (plan §8; REQ-010, REQ-011).  Each verb
      ;; joins the guard as soon as its command layer is loaded; a guard
      ;; entry for a not-yet-defined verb would fail on `void-function'
      ;; instead of on a blocking call, so the list is spliced
      ;; conditionally while the layer lands separately.
      ;; `gascity-session-attach' is deliberately absent: it drives the
      ;; terminal backend (an interactive, long-lived session, plan §3),
      ;; so it neither starts a gc action nor marks a target pending.
      ;; `gascity-session-logs' is a store READ, not an action verb.
      ,@(cl-loop for verb in '(gascity-session-new
                               gascity-session-submit
                               gascity-session-submit-at-point
                               gascity-agent-config-suspend
                               gascity-agent-config-resume
                               gascity-agent-config-suspend-at-point
                               gascity-agent-config-resume-at-point
                               gascity-agent-add)
                 when (fboundp verb)
                 collect (cons verb (gascity-test-store--call-verb verb)))
      ;; The redesign's `P' full preview (WI-7): an
      ;; input-free suffix that paints its buffer client-side and starts
      ;; the dry-run on the action lane.  It joins the guard when the
      ;; redesigned layout is loaded (`gascity-test-sling-redesign-p').
      ,@(when (and (fboundp 'gascity-sling-dispatch-preview)
                   (gascity-test-sling-redesign-p))
          `((gascity-sling-dispatch-preview
             . ,(lambda ()
                  (cl-letf (((symbol-function 'transient-args)
                             (lambda (_prefix) nil))
                            ((symbol-function 'transient-scope)
                             (lambda () (list :city "/tmp/city/" :formula nil
                                              :target "r/a" :work "task text")))
                            ((symbol-function 'gascity-view-get-buffer-create)
                             (lambda (&rest _)
                               (get-buffer-create " *gc-sling-preview*")))
                            ;; The re-setup renders the live menu, whose
                            ;; footer peeks the roster (TTL-gated reads
                            ;; covered by the footer tests) and leaves a
                            ;; transient active — the verb's own gc call
                            ;; is the dry run; the render is parked.
                            ((symbol-function 'transient-setup)
                             (lambda (&rest _))))
                    (call-interactively #'gascity-sling-dispatch-preview)))))))))

(ert-deftest gascity-test-store-non-blocking-guard ()
  "Every input-free action verb returns having only started a process (D9).
The synchronous gc path (`gascity-reader-run', `process-file',
`call-process') signals; prompts are answered; each verb must start
exactly its gc call on the async runner and return.  The §8.5
exceptions (city start/stop) are exempt by name."
  (let ((default-directory "/tmp/city/")
        (sync-calls nil))
    (cl-letf (((symbol-function 'gascity-reader-run)
               (lambda (args) (push args sync-calls)
                 (error "synchronous gc run: %S" args)))
              ((symbol-function 'process-file)
               (lambda (prog &rest _) (push prog sync-calls)
                 (error "process-file %s" prog)))
              ((symbol-function 'call-process)
               (lambda (prog &rest _) (push prog sync-calls)
                 (error "call-process %s" prog)))
              ((symbol-function 'yes-or-no-p) (lambda (&rest _) t))
              ((symbol-function 'y-or-n-p) (lambda (&rest _) t))
              ((symbol-function 'read-string) (lambda (&rest _) "answer"))
              ((symbol-function 'read-file-name) (lambda (&rest _) ""))
              ((symbol-function 'completing-read)
               #'gascity-test-store--answer-prompt)
              ;; Cached completion reads the store's last payload through
              ;; `gascity-store-peek'; answer the roster from a fixture so
              ;; the agent-config verbs resolve an at-point and a prompted
              ;; target, and let every other peek stay cold (nil, free
              ;; entry) exactly as it was before.
              ((symbol-function 'gascity-store-peek)
               (lambda (args &optional _dir)
                 (pcase args
                   (`("agent" "list") gascity-test-store--agent-list)
                   (_ nil))))
              ((symbol-function 'pop-to-buffer) (lambda (b &rest _) b))
              ((symbol-function 'gascity-action--session-at-point)
               (lambda () "r/a"))
              ((symbol-function 'gascity-agent-at-point)
               (lambda () (make-instance 'gascity-agent :name "r/a")))
              ((symbol-function 'gascity-action--rig-at-point) (lambda () "rig1"))
              ((symbol-function 'gascity-action--order-at-point) (lambda () "digest"))
              ((symbol-function 'gascity-mail--id-at-point) (lambda () "m-1"))
              ((symbol-function 'gascity-bead-at-point) (lambda () nil))
              ((symbol-function 'gascity-context-city-root)
               (lambda (&optional _) "/tmp/city/")))
      (dolist (verb (gascity-test-store--verbs))
        (unless (memq (car verb) gascity-test-store--sync-exempt)
          (gascity-store-clear)
          (gascity-test-with-store-stubs reads actions
            (let ((start (float-time)))
              (condition-case err
                  (funcall (cdr verb))
                (error (ert-fail (list (car verb) err))))
              (should (< (- (float-time) start) 1.0))
              (ert-info ((format "%s" (car verb)))
                (should (null sync-calls))
                ;; A verb that opens a view also starts the bead-id map's
                ;; asynchronous `gc rig list' fill (REQ-006) — on the read
                ;; lane, never synchronously — and a cold-store completion
                ;; peek starts the roster/session reads it offers to
                ;; prompt over (REQ-011).  Count only the verb's own reads.
                (let ((reads (seq-remove
                              (lambda (read)
                                (member (car read) gascity-test-store--warm-up-reads))
                              reads)))
                  ;; `r' also opens the thread: one read beside the
                  ;; mark-read (§7.9).
                  (should (= (length reads)
                             (if (eq (car verb) 'gascity-mail-read-at-point)
                                 1 0))))
                (should (= (length actions) 1))
                ;; Only started: nothing has answered, the target is
                ;; still pending.
                (should (gascity-store-pending-targets))))))))
    (dolist (b (buffer-list))
      (when (string-match-p
             "\\`\\*\\(gc-\\(mail\\|peek\\|sling\\)\\|gascity-mail-thread\\)"
             (buffer-name b))
        (kill-buffer b)))))

;;; Zero-spawn run-detail actions (run-view-v3 REQ-009, review R3)

(defun gascity-test-store--position-with (prop)
  "Return the first buffer position carrying a non-empty text property PROP."
  (save-excursion
    (goto-char (point-min))
    (let (found)
      (while (and (not found) (not (eobp)))
        (let ((value (get-text-property (point) prop)))
          (if (and value (not (and (stringp value) (string-empty-p value))))
              (setq found (point))
            (forward-char 1))))
      found)))

(ert-deftest gascity-test-run-detail-actions-are-io-free ()
  "The run detail's local verbs act with zero gc traffic.
With `gascity-reader-run', `-read' and `-run-async' armed and any store
fetch or process spawn counted, a rendered failed-run buffer answers
`w', `I', `!', `T', `o', `B' and `Y' without a run/bead read, gc action
or gc process (REQ-009; review R3 pins AC1's `no new gc read' beyond the
render guard).  Opening the inspector issues only its pre-existing
recent-events drawer read.  The two intended host actions, the browser
and the artifact visit, are stubbed and recorded."
  (gascity-test-with-fixture-home
    (gascity-runs-test--with-detail (gascity-runs-test--fixture-beads) "be-bn2"
      (let ((serve (symbol-function 'gascity-reader-read-async))
            (read-args nil)
            (spawns nil)
            (gascity-dashboard-url "http://127.0.0.1:9/"))
        (cl-letf (((symbol-function 'gascity-reader-read-async)
                   (lambda (&rest args)
                     (push (car args) read-args)
                     (apply serve args)))
                  ((symbol-function 'gascity-reader-run)
                   (lambda (args) (push (list 'sync-run args) spawns)
                     (error "synchronous gc run: %S" args)))
                  ((symbol-function 'gascity-reader-read)
                   (lambda (args) (push (list 'sync-read args) spawns)
                     (error "synchronous gc read: %S" args)))
                  ((symbol-function 'gascity-reader-run-async)
                   (lambda (&rest args) (push (list 'action args) spawns)
                     (error "async gc action: %S" args)))
                  ((symbol-function 'process-file)
                   (lambda (prog &rest _) (push (list 'process-file prog) spawns)
                     (error "process-file %s" prog)))
                  ((symbol-function 'call-process)
                   (lambda (prog &rest _) (push (list 'call-process prog) spawns)
                     (error "call-process %s" prog)))
                  ((symbol-function 'make-process)
                   (lambda (&rest _) (push (list 'make-process) spawns)
                     (error "make-process")))
                  ((symbol-function 'gascity-store-fetch)
                   (lambda (&rest args) (push (list 'fetch args) spawns) nil))
                  ((symbol-function 'browse-url)
                   (lambda (url &rest _) (push (list 'browse url) spawns)))
                  ((symbol-function 'find-file)
                   (lambda (path &rest _) (push (list 'find-file path) spawns)))
                  ((symbol-function 'file-exists-p) (lambda (&rest _) t))
                  ((symbol-function 'kill-new) #'ignore))
          ;; `B'/`Y' need the buffer's run and city, as the mode sets them.
          (setq gascity-run--current-run "be-bn2"
                gascity-run--city "emacs-city")
          (gascity-runs-test--expand-machinery)
          ;; `w': copy the step's bead id at point.
          (goto-char (point-min))
          (should (re-search-forward "^  ◆ prepare" nil t))
          (gascity-run-copy-id)
          ;; `I': the step inspector drawer (a re-render, not a re-read).
          (goto-char (point-min))
          (re-search-forward "^  ◆ prepare" nil t)
          (gascity-run-inspect)
          ;; `!': diagnose the run's failed step, expanding to it.
          (goto-char (point-min))
          (gascity-run-diagnose)
          ;; `T': the needs tree and back to the flat v2 layout.
          (gascity-run-toggle-tree)
          (gascity-run-toggle-tree)
          ;; `o': the first artifact line.
          (let ((at (gascity-test-store--position-with 'gascity-run-file)))
            (should at)
            (goto-char at)
            (gascity-run-open-artifact))
          ;; `B' and `Y': the configured web dashboard URL.
          (gascity-run-browse-url)
          (gascity-run-copy-url)
          ;; Opening the inspector loads its recent events: that is the v2
          ;; drawer read, and the only read any of the verbs issues.  No
          ;; run/bead list, session, convoy or attempt-history read.
          (should (= (length read-args) 1))
          (should (equal (car (car read-args)) "events"))
          ;; Exactly the two intended host actions, nothing from gc.
          (should (equal (mapcar #'car spawns) '(browse find-file)))
          (should (equal (nth 1 (assq 'browse spawns))
                         "http://127.0.0.1:9/city/emacs-city/runs/be-bn2")))))))

(provide 'gascity-store-test)
;;; gascity-store-test.el ends here
