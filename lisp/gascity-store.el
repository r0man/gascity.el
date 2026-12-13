;;; gascity-store.el --- Per-city payload store and per-host scheduler -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; This file is part of gascity.el.

;;; Commentary:

;; The read cache and process scheduler every gascity view reads
;; through (dashboard-v3 §8.3 R3/R5/R7, §8.5).  Before it, each view
;; section spawned its own `gc' read; over TRAMP that meant many
;; concurrent channel setups and reads that could run forever.  The
;; store owns three things:
;;
;; - Payloads.  One entry per (DIRECTORY . ARGV) — the directory a
;;   read runs in (a view's pinned city root, or a rig repo) and the
;;   gc argv without `--json'.  Every view of a city shares the one
;;   `gc status' entry.  An entry keeps its LAST GOOD payload forever:
;;   a pending refetch, a failure or a timeout only adds flags, so
;;   consumers render stale-while-revalidate and never unmount.
;;   A second request for an entry with a read in flight joins it
;;   (in-flight dedup).  Freshness is a TTL per read kind
;;   (`gascity-store-ttl-alist'); the kind is the argv's first token
;;   (`status', `bd', `session', …).
;;   An answer that is not a failure but is degraded evidence (the
;;   domain's `gascity-store-payload-degraded-p': a `gc status' with a
;;   timed-out liveness probe) does not replace a non-degraded payload
;;   until `gascity-store-degraded-grace' elapses, so one flaky probe
;;   cannot flip a settled roster to `unknown' (ga-0onhi).
;;
;; - Scheduling.  Jobs run per host (the TRAMP prefix, \"\" for local)
;;   in two lanes — reads and actions — each capped at
;;   `gascity-remote-max-inflight' concurrent processes on a remote
;;   host (local is unlimited).  A queue is FIFO, except that a job
;;   whose requesting buffer is visible goes first.  Every job has a
;;   deadline (`gascity-remote-async-timeout'): on expiry the process
;;   is killed, the entry keeps its data flagged `:timed-out' and the
;;   slot is freed.  A connection-level failure flips the whole host
;;   `offline': its queues pause, the failed reads are re-queued (no
;;   per-section error storm) and one probe is retried with backoff
;;   (`gascity-store-offline-backoff').  The first dispatch on a
;;   remote host runs from a timer, so the view shows `…' before the
;;   synchronous first-contact resolution of gc on that host (§8.5).
;;
;; - Actions (D9).  `gascity-store-action' starts a mutating gc call
;;   in the action lane and returns at once.  Calls on the same target
;;   are serialized; the target is `pending' until its last call
;;   returns (`gascity-store-action-pending-p', for views that render
;;   `…').  Success echoes a label, failure echoes the first stderr
;;   line and appends the whole stderr to `*gascity-log: CITY*'.  No
;;   callback ever signals or prompts, and a completed action
;;   invalidates the read kinds it touches (§8.2 routing table) unless
;;   a live event stream covers the city.
;;
;; Consumers:
;;
;; - vui components call `gascity-store-use' in place of
;;   `vui-use-async'; it returns the same (:status :data :error) plist
;;   plus the store flags, and re-renders the component whenever the
;;   entry changes (a refetch triggered by any view or an
;;   invalidation).
;; - Callback code (tabulated lists, composite loaders) calls
;;   `gascity-store-fetch' (one shot) and/or `gascity-store-subscribe'.
;; - The event router (§8.2, phase P3) calls `gascity-store-invalidate'
;;   or `gascity-store-invalidate-event'.
;;
;; Process callbacks are never run inside a TRAMP operation: for a
;; remote host the store's own bookkeeping happens in the sentinel, and
;; everything that can touch TRAMP or the UI (payload delivery,
;; subscriber notification, starting the next queued job) runs from
;; `run-at-time' 0.  Locally delivery is immediate, as before.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'vui)
(require 'gascity-custom)
(require 'gascity-error)
(require 'gascity-remote)
(require 'gascity-reader)
(require 'gascity-timer)

(declare-function gascity--log "gascity")
(declare-function gascity-beads-eldoc--invalidate "gascity-beads-eldoc"
                  (root kinds &optional types))
(declare-function tramp-dissect-file-name "tramp" (name &optional nodefault))
(declare-function tramp-file-name-host "tramp" (vec))

;;; Customization

(defcustom gascity-remote-max-inflight 3
  "Maximum concurrent gc processes per remote host and lane.
The store (`gascity-store') runs reads and actions in two lanes per
TRAMP connection; each lane starts at most this many processes at a
time and queues the rest.  Local cities are never capped.  Nil means
unlimited."
  :type '(choice (natnum :tag "Processes") (const :tag "Unlimited" nil))
  :group 'gascity)

(defcustom gascity-remote-async-timeout 30
  "Seconds before an asynchronous gc process is killed, nil for never.
The deadline of every read and action the store schedules
\(dashboard-v3 §8.3 R5).  On expiry the process is killed, a read keeps
its last good payload flagged as timed out, and the scheduler slot is
freed.  Applies to local processes too: a wedged gc must never hold a
view forever."
  :type '(choice (natnum :tag "Seconds") (const :tag "Never" nil))
  :group 'gascity)

(defcustom gascity-store-ttl-alist '((status . 5) (bd . 15) (doctor . manual))
  "Freshness per read kind, in seconds.
Each element is (KIND . TTL): KIND is the symbol of a gc argv's first
token (`status', `bd', `session', …), TTL a number of seconds or the
symbol `manual' (fresh until invalidated).  Kinds not listed use
`gascity-store-default-ttl'.  A request for a fresh entry is answered
from the store without spawning gc; an explicit refresh (`g') always
re-reads."
  :type '(alist :key-type symbol
                :value-type (choice number (const manual)))
  :group 'gascity)

(defcustom gascity-store-default-ttl 5
  "Freshness in seconds of a read kind absent from `gascity-store-ttl-alist'."
  :type 'number
  :group 'gascity)

(defcustom gascity-store-degraded-grace 30
  "Seconds a degraded payload is held off by the last non-degraded one.
Some reads answer with a payload that is not a failure but is degraded
evidence: `gc status' with `partial' set reports `unknown' for every
agent whose liveness probe did not answer, though that probe may answer
again a moment later.  Replacing a settled payload with one of those
flips a whole roster to `unknown', and two views of the store that last
rendered at different moments then disagree about the same agent
\(ga-0onhi) - the reason `gascity-store-payload-degraded-p' exists.
The store keeps the last non-degraded payload for at most this long
\(the normal TTL still schedules the refresh, so a sustained
improvement lands at once); after it the degraded payload is accepted,
so a probe that never answers again is shown for what it is instead of
freezing the views on a stale roster.  Nil keeps the last good payload
for as long as degraded refreshes last."
  :type '(choice (natnum :tag "Seconds") (const :tag "Keep forever" nil))
  :group 'gascity)

(defcustom gascity-store-offline-backoff '(2 5 15 60)
  "Seconds between reconnect probes of an offline host.
The Nth retry waits the Nth element; the last element repeats."
  :type '(repeat number)
  :group 'gascity)

(defvar gascity-store-offline-regexp
  (concat "\\(?:Connection \\(?:refused\\|closed\\|reset\\|timed out\\)"
          "\\|Could not resolve hostname\\|No route to host\\|Host is down"
          "\\|Network is unreachable\\|Tramp failed to connect"
          "\\|Permission denied (publickey\\|probe timed out"
          "\\|synchronous remote call timed out\\|(exit 255)\\)")
  "Regexp matching a read failure that means the host is unreachable.
Such a failure flips the host `offline' instead of erroring the one
section (§8.3 R5).")

(defvar gascity-store-host-state-functions nil
  "Abnormal hook run when a host goes offline or comes back.
Called with (HOST STATE REASON): HOST the TRAMP prefix (\"\" for
local), STATE `online', `offline' or `probing', REASON the failure
text or nil.  Header lines use it to show `○ offline @host'.")

(defvar gascity-store-pending-functions nil
  "Abnormal hook run when an action target becomes pending or settles.
Called with (TARGET DIR PENDING): TARGET the object id the action
named, DIR its directory, PENDING non-nil while calls are outstanding.
Views that render `…' on a pending row re-render from here.")

(defvar gascity-store-live-p-function nil
  "Function of a directory answering whether a live event stream covers it.
When it answers non-nil, a completed action leaves the event log
\(kind `events') to the stream; the kinds the action touched are
invalidated either way (§8.5 \"Refresh\").")

(defvar gascity-store-inline-render-dispatch nil
  "Non-nil lets a read requested during a vui render spawn inline (tests).
Normally `gascity-store-use' only queues its read: the process starts
from the scheduler's timer, never inside a render or mount (QA F8
hardening, item 4).")

(defvar gascity-store--in-render nil
  "Non-nil while `gascity-store-use' requests a read from a vui render.")

(defvar gascity-store-synchronous-delivery nil
  "Non-nil delivers remote completions synchronously (tests only).
Normally a remote completion is deferred (`gascity-timer-at' 0) so it
never runs inside a TRAMP operation.")

;;; Payload quality

(cl-defgeneric gascity-store-payload-degraded-p (kind payload)
  "Return non-nil when PAYLOAD of read KIND is degraded evidence.
A degraded payload is not a failed read: it arrived, but its facts are
incomplete in a way a consumer must not present as definite (for `gc
status', a timed-out liveness probe: the payload is `partial' and every
agent the probe never reached reads `unknown').  Replacing a settled
payload with one of those is what
`gascity-store-degraded-grace' exists to avoid.  The domain that owns
KIND provides the method; with none, every payload is trusted.")

(cl-defmethod gascity-store-payload-degraded-p (_kind _payload)
  "Trust every payload of a KIND that defines no degradation rule."
  nil)

;;; Data structures

(cl-defstruct (gascity-store-entry (:constructor gascity-store--make-entry)
                                   (:copier nil))
  "One cached read."
  key dir args lines loader kind
  data has-data error timed-out fetched-at stale
  degraded-since
  job waiters subscribers rerun appended-at)

(cl-defstruct (gascity-store--host (:constructor gascity-store--make-host)
                                   (:copier nil))
  "Scheduler state of one host."
  name
  (reads nil) (actions nil)             ; FIFO job queues
  (running-reads 0) (running-actions 0) (running-fg 0)
  (state 'online) reason (backoff 0) retry-timer
  primed pump-timer)

(cl-defstruct (gascity-store--job (:constructor gascity-store--make-job)
                                  (:copier nil))
  "One scheduled gc process."
  lane host dir start entry buffers
  process timer done result deferrable
  ;; Actions only.
  target args label json on-success on-error echo invalidate)

(cl-defstruct (gascity-store--sub (:constructor gascity-store--make-sub)
                                  (:copier nil))
  "One subscription to an entry."
  entry fn buffer)

(defvar gascity-store--entries (make-hash-table :test 'equal)
  "Every store entry, keyed by (DIRECTORY . ARGV).")

(defvar gascity-store--hosts (make-hash-table :test 'equal)
  "Scheduler state per host name (TRAMP prefix, \"\" for local).")

(defvar gascity-store--good-dirs (make-hash-table :test 'equal)
  "Directories that answered a read this session (probe no more).")

(defvar gascity-store--targets (make-hash-table :test 'equal)
  "Outstanding action jobs per (HOST . TARGET), running one first.")

;;; Keys and kinds

(defun gascity-store--dir-host (dir)
  "Return the scheduler host name of DIR: its TRAMP prefix, or \"\"."
  ;; Pure (`gascity-remote-prefix'): never `file-remote-p', which
  ;; expands a host-only name over TRAMP.
  (or (gascity-remote-prefix dir) ""))

(defun gascity-store--host (name)
  "Return the scheduler state of host NAME, creating it."
  (or (gethash name gascity-store--hosts)
      (puthash name (gascity-store--make-host :name name
                                              :primed (string-empty-p name))
               gascity-store--hosts)))

(defun gascity-store--dir (dir)
  "Normalize DIR (default `default-directory') to its canonical spelling.
`gascity-remote-canonical-dir': \"/mock::/c/\" and \"/mock:HOST:/c/\"
name one entry, so dedup and invalidation hold across spellings.
Pure: TRAMP names are only dissected, never expanded."
  (gascity-remote-canonical-dir (or dir default-directory)))

(defun gascity-store-key (args &optional dir)
  "Return the store key of gc ARGS read in DIR (default `default-directory').
`--json' is dropped: the reader appends it, so a command object's argv
and a bare view argv name the same entry."
  (cons (gascity-store--dir dir) (remove "--json" args)))

(defun gascity-store-kind (args)
  "Return the read kind of gc ARGS: its first token as a symbol."
  (if (and (consp args) (stringp (car args)))
      (intern (car args))
    'custom))

(defun gascity-store--ttl (kind)
  "Return the TTL of read KIND: seconds or `manual'."
  (alist-get kind gascity-store-ttl-alist gascity-store-default-ttl))

(defun gascity-store--entry (dir args &optional lines loader)
  "Return the entry for ARGS read in DIR, creating it.
LINES and LOADER, when non-nil, are recorded on the entry (the latest
caller's closure wins; the key names the same read)."
  (let* ((key (gascity-store-key args dir))
         (entry (or (gethash key gascity-store--entries)
                    (puthash key (gascity-store--make-entry
                                  :key key :dir (car key) :args (cdr key)
                                  :kind (gascity-store-kind (cdr key)))
                             gascity-store--entries))))
    (when lines (setf (gascity-store-entry-lines entry) t))
    (when loader (setf (gascity-store-entry-loader entry) loader))
    entry))

(defun gascity-store--fresh-p (entry &optional max-age)
  "Return non-nil when ENTRY's payload may be served without a read.
MAX-AGE, when non-nil, overrides the kind's TTL."
  (and (gascity-store-entry-has-data entry)
       (not (gascity-store-entry-stale entry))
       (let ((ttl (or max-age (gascity-store--ttl (gascity-store-entry-kind entry)))))
         (or (eq ttl 'manual)
             (and (numberp ttl)
                  (< (- (float-time) (or (gascity-store-entry-fetched-at entry) 0))
                     ttl))))))

;;; Snapshots and subscribers

(defun gascity-store-offline-p (&optional dir)
  "Return non-nil when DIR's host (default `default-directory') is offline."
  (when-let* ((host (gethash (gascity-store--dir-host (gascity-store--dir dir))
                             gascity-store--hosts)))
    (memq (gascity-store--host-state host) '(offline probing))))

(defun gascity-store-host-status (&optional dir)
  "Return DIR's host scheduler status as a plist.
Keys: :state (`online', `offline' or `probing'), :reason, :reads and
:actions (running counts), :queued (waiting jobs).  Pure; DIR defaults
to `default-directory'."
  (let ((host (gascity-store--host
               (gascity-store--dir-host (gascity-store--dir dir)))))
    (list :state (gascity-store--host-state host)
          :reason (gascity-store--host-reason host)
          :reads (gascity-store--host-running-reads host)
          :actions (gascity-store--host-running-actions host)
          :queued (+ (length (gascity-store--host-reads host))
                     (length (gascity-store--host-actions host))))))

(defun gascity-store-hosts ()
  "Return the remote hosts the store has scheduled work on this session.
Each is a TRAMP prefix (\"/ssh:host:\"); the local host is left out.
Pure: reads the scheduler table only.  The Cities view lists the
cities of these hosts (dashboard-v3 §8.3 R8)."
  (let (hosts)
    (maphash (lambda (name _host)
               (unless (string-empty-p name) (push name hosts)))
             gascity-store--hosts)
    (sort hosts #'string<)))

(defun gascity-store-snapshot (entry)
  "Return ENTRY's state as a `vui-use-async'-compatible plist.
:status is `ready' whenever a payload is held — also while a refetch
is pending or after a failure (stale-while-revalidate: consumers keep
rendering it) — else `error' after a failure, else `pending'.  :data is
the last good payload, :error the last failure text.  Flags: :pending
\(a read in flight), :timed-out, :offline (the host is unreachable),
:stale (invalidated, refetch not yet answered), :fetched-at."
  (let ((has-data (gascity-store-entry-has-data entry))
        (err (gascity-store-entry-error entry))
        (job (gascity-store-entry-job entry)))
    (list :status (cond (has-data 'ready)
                        ((and err (not job)) 'error)
                        (t 'pending))
          :data (gascity-store-entry-data entry)
          :error err
          :pending (and job t)
          :timed-out (gascity-store-entry-timed-out entry)
          :offline (and (gascity-store-offline-p (gascity-store-entry-dir entry)) t)
          :stale (gascity-store-entry-stale entry)
          :fetched-at (gascity-store-entry-fetched-at entry)
          ;; Last change of the data: a read, or events appended from
          ;; the live stream.
          :updated-at (max (or (gascity-store-entry-fetched-at entry) 0)
                           (or (gascity-store-entry-appended-at entry) 0)))))

(defun gascity-store-buffer-pending-p (&optional buffer)
  "Return non-nil when a read BUFFER subscribes to is in flight.
BUFFER defaults to the current buffer.  Pure; auto-refresh timers use
it to skip a tick while the previous refresh is still loading."
  (let ((buffer (or buffer (current-buffer)))
        (pending nil))
    (maphash (lambda (_key entry)
               (when (and (not pending)
                          (gascity-store-entry-job entry)
                          (cl-some (lambda (sub)
                                     (eq (gascity-store--sub-buffer sub) buffer))
                                   (gascity-store-entry-subscribers entry)))
                 (setq pending t)))
             gascity-store--entries)
    pending))

(defun gascity-store-peek (args &optional dir)
  "Return the last good payload of ARGS in DIR, refreshing it in the background.
For completion candidates and other input-gathering paths (§8.5): the
answer is whatever the store holds — possibly stale, nil when cold —
and a read is scheduled when the entry is not fresh, so the next prompt
sees current data.  Never blocks.  DIR defaults to `default-directory'."
  (let ((entry (gascity-store--entry (gascity-store--dir dir) args)))
    (gascity-store--request entry :buffer (current-buffer))
    (gascity-store-entry-data entry)))

(defun gascity-store-get (args &optional dir)
  "Return the snapshot of ARGS read in DIR, or nil when never requested.
Never spawns anything; DIR defaults to `default-directory'.  First
runs completions whose deferral was lost (`gascity-timer-rescue')."
  (gascity-store--rescue)
  (when-let* ((entry (gethash (gascity-store-key args dir) gascity-store--entries)))
    (gascity-store-snapshot entry)))

(defun gascity-store--safe-call (fn &rest args)
  "Call FN with ARGS; report and swallow any error (never from a sentinel)."
  (condition-case err
      (apply fn args)
    (error
     (message "gascity: %s" (error-message-string err))
     nil)))

(defun gascity-store--notify (entry)
  "Call every live subscriber of ENTRY with its snapshot."
  (let ((snapshot (gascity-store-snapshot entry)))
    (dolist (sub (gascity-store-entry-subscribers entry))
      (let ((buffer (gascity-store--sub-buffer sub)))
        (if (and buffer (not (buffer-live-p buffer)))
            (gascity-store-unsubscribe sub)
          (gascity-store--safe-call (gascity-store--sub-fn sub) snapshot))))))

(defun gascity-store--subscribe-entry (entry fn &optional buffer)
  "Subscribe FN to ENTRY; drop it when BUFFER dies.  Return the handle."
  (let ((sub (gascity-store--make-sub :entry entry :fn fn :buffer buffer)))
    (push sub (gascity-store-entry-subscribers entry))
    sub))

(cl-defun gascity-store-subscribe (args fn &key dir lines loader buffer)
  "Call FN with a snapshot whenever the ARGS entry changes; return a handle.
The plain-callback consumer API (tabulated lists): FN receives the
plist of `gascity-store-snapshot' after every completed read of ARGS in
DIR (default `default-directory') — whoever requested it — and on host
state changes.  BUFFER (default the current buffer) owns the
subscription: it is dropped once BUFFER is killed.  LINES and LOADER
as for `gascity-store-fetch'.  Subscribing does not read; pair it with
`gascity-store-fetch' or `gascity-store-request'."
  (gascity-store--subscribe-entry
   (gascity-store--entry (gascity-store--dir dir) args lines loader)
   fn (or buffer (current-buffer))))

(defun gascity-store-unsubscribe (handle)
  "Remove subscription HANDLE (from `gascity-store-subscribe'); nil is a no-op."
  (when handle
    (let ((entry (gascity-store--sub-entry handle)))
      (setf (gascity-store-entry-subscribers entry)
            (delq handle (gascity-store-entry-subscribers entry))))))

;;; Deferral

(defvar vui--rendering-p)

(defun gascity-store--rescue ()
  "Run deferred calls whose timer was lost (`gascity-timer-rescue').
Not during a vui render: a rescued completion may pump and start a
process, and nothing may spawn inside a render or mount (QA F8
hardening); the watchdog runs it a moment later instead."
  (unless (or gascity-store--in-render (bound-and-true-p vui--rendering-p))
    (gascity-timer-rescue)))

(defun gascity-store--after (host fn)
  "Run FN now for a local HOST, else deferred (`gascity-timer-at' 0).
A remote completion must never run inside the TRAMP operation whose
`accept-process-output' dispatched the sentinel — and that operation
may suspend timers, discarding a plain `run-at-time' made here, which
lost the completion for good (B1): the deferred call survives it."
  (if (or gascity-store-synchronous-delivery
          (string-empty-p (gascity-store--host-name* host)))
      (funcall fn)
    (gascity-timer-at 0 fn)))

(defun gascity-store--host-name* (host)
  "Return HOST's name (HOST a host struct or a name string)."
  (if (stringp host) host (gascity-store--host-name host)))

;;; Scheduler

(defun gascity-store--job-visible-p (job)
  "Return non-nil when one of JOB's requesting buffers is visible."
  (cl-some (lambda (b) (and (buffer-live-p b) (get-buffer-window b 'visible)))
           (gascity-store--job-buffers job)))

(defun gascity-store--capacity (host lane)
  "Return how many more LANE jobs HOST may start now (a number)."
  (let ((running (if (eq lane 'action)
                     (gascity-store--host-running-actions host)
                   (gascity-store--host-running-reads host)))
        (cap (and (not (string-empty-p (gascity-store--host-name host)))
                  gascity-remote-max-inflight)))
    (pcase (gascity-store--host-state host)
      ('offline 0)
      ('probing (if (> (+ (gascity-store--host-running-reads host)
                          (gascity-store--host-running-actions host))
                       0)
                    0 1))
      (_ (if (numberp cap) (max 0 (- cap running)) most-positive-fixnum)))))

(defcustom gascity-store-background-kinds '(events bd convoy order)
  "Read kinds that yield to every other kind in a host's read queue.
Their reads are the heavy or high-churn ones (activity feeds, bead
lists, convoys, orders): an `order.*' / `bead.*' burst invalidates them
together with, say, a mail count, and on a capped remote host they must
not make the light read wait (dashboard-v3 §8.3 R9)."
  :type '(repeat symbol)
  :group 'gascity)

(defun gascity-store--job-background-p (job)
  "Return non-nil when JOB reads a `gascity-store-background-kinds' kind."
  (let ((entry (gascity-store--job-entry job)))
    (and entry (memq (gascity-store-entry-kind entry)
                     gascity-store-background-kinds))))

(defun gascity-store--pop (host lane)
  "Remove and return the next LANE job of HOST, or nil to wait.
Order: visible foreground, other foreground, other non-deferrable
jobs, then — only while no non-deferrable read runs on HOST — visible
deferrable ones, then FIFO.  A job is foreground unless its kind is in
`gascity-store-background-kinds'; deferrable jobs are background kinds
being re-read (their entry already holds data): first loads never wait."
  (let* ((queue (if (eq lane 'action)
                    (gascity-store--host-actions host)
                  (gascity-store--host-reads host)))
         (fg (lambda (j) (not (gascity-store--job-background-p j))))
         (job (or (cl-find-if (lambda (j) (and (gascity-store--job-visible-p j)
                                               (funcall fg j)))
                              queue)
                  (cl-find-if fg queue)
                  (cl-find-if (lambda (j) (not (gascity-store--job-deferrable j)))
                              queue)
                  ;; A deferrable read (a background kind re-read by an
                  ;; invalidation) starts only once no other read runs on
                  ;; the host: even uncapped (local) it would slow gc's
                  ;; answer to the light read of its batch (§8.3 R9).
                  ;; The read deadline bounds the wait.
                  (and (= 0 (gascity-store--host-running-fg host))
                       (or (cl-find-if #'gascity-store--job-visible-p queue)
                           (car queue))))))
    (when job
      (if (eq lane 'action)
          (setf (gascity-store--host-actions host) (delq job queue))
        (setf (gascity-store--host-reads host) (delq job queue))))
    job))

(defun gascity-store--pump-later (host &optional delay)
  "Pump HOST from a timer after DELAY seconds (default 0), once."
  (unless (gascity-timer-pending-p (gascity-store--host-pump-timer host))
    (setf (gascity-store--host-pump-timer host)
          (gascity-timer-at (or delay 0)
                       (lambda ()
                         (setf (gascity-store--host-pump-timer host) nil)
                         (gascity-store--pump host t))))))

(defun gascity-store--pump (host &optional from-timer)
  "Start queued jobs of HOST while its lanes have capacity.
A remote host is pumped synchronously only once primed (its first
dispatch — the synchronous first-contact resolution of gc — runs from
a timer, FROM-TIMER non-nil) and while its TRAMP channel is not
mid-command (a spawn from inside another TRAMP call would be
reentrant); otherwise the pump is retried from a timer."
  (gascity-store--rescue)
  (let ((name (gascity-store--host-name host)))
    (cond
     ((and (not (string-empty-p name))
           (not from-timer)
           (not (gascity-store--host-primed host))
           ;; The ssh pipe transport has no synchronous first contact.
           (not (gascity-reader--ssh-pipe-p name))
           (or (gascity-store--host-reads host) (gascity-store--host-actions host)))
      (gascity-store--pump-later host))
     ((and (not (string-empty-p name))
           ;; Only TRAMP's channel can be mid-command: the ssh pipe
           ;; transport never shares it, so its hosts skip the check.
           (not (gascity-reader--ssh-pipe-p name))
           (or (gascity-store--host-reads host) (gascity-store--host-actions host))
           (gascity-remote-connection-locked-p name))
      (gascity-store--pump-later host 0.1))
     (t
      (dolist (lane '(action read))
        (let (job)
          (while (and (> (gascity-store--capacity host lane) 0)
                      (setq job (gascity-store--pop host lane)))
            (unless (gascity-store--host-primed host)
              ;; First dispatch on this host: resolve its programs in
              ;; the background (ssh transport; no TRAMP I/O).
              (gascity-remote-prewarm name)
              (setf (gascity-store--host-primed host) t))
            (gascity-store--start job))))))))

(defun gascity-store--enqueue (job)
  "Queue JOB on its host and lane, then pump; virtual jobs start at once.
From inside a vui render the pump runs from a timer instead
\(`gascity-store-inline-render-dispatch')."
  (if (eq (gascity-store--job-lane job) 'virtual)
      (gascity-store--start job)
    (let ((host (gascity-store--job-host job)))
      (if (eq (gascity-store--job-lane job) 'action)
          (setf (gascity-store--host-actions host)
                (append (gascity-store--host-actions host) (list job)))
        (setf (gascity-store--host-reads host)
              (append (gascity-store--host-reads host) (list job))))
      (if (and gascity-store--in-render
               (not gascity-store-inline-render-dispatch))
          (gascity-store--pump-later host)
        (gascity-store--pump host)))))

(defun gascity-store--adjust-running (job delta)
  "Add DELTA to the running count of JOB's host lane (not for virtual).
Foreground reads are also counted apart (`running-fg'): background
reads wait for them (`gascity-store--pop')."
  (let ((host (gascity-store--job-host job)))
    (pcase (gascity-store--job-lane job)
      ('action (cl-incf (gascity-store--host-running-actions host) delta))
      ('read (cl-incf (gascity-store--host-running-reads host) delta)
             (unless (gascity-store--job-deferrable job)
               (cl-incf (gascity-store--host-running-fg host) delta))))))

(defun gascity-store--start (job)
  "Start JOB: count its slot, arm its deadline, run its start function.
The start function receives a FINISH closure; its first call wins
\(the deadline, a sentinel, or a synchronous launch failure), frees the
slot at once, and hands the result to `gascity-store--complete' —
deferred for a remote host."
  (gascity-store--adjust-running job 1)
  (let* ((finish
          (lambda (result)
            (if (gascity-store--job-done job)
                ;; A second answer of the same read: only a good payload
                ;; after a good first answer counts (newest data wins);
                ;; the killed process's errback after a deadline, or
                ;; anything after a failure, is dropped.
                (when (and (eq (car result) :ok)
                           (eq (car (gascity-store--job-result job)) :ok)
                           (gascity-store--job-entry job))
                  (gascity-store--after
                   (gascity-store--job-host job)
                   (lambda () (gascity-store--complete-read job result))))
              (setf (gascity-store--job-done job) t
                    (gascity-store--job-result job) result)
              ;; The deadline stays armed until the completion has run
              ;; (`gascity-store--complete' cancels it): it is a second
              ;; way out if the deferred completion were ever stuck.
              (gascity-store--adjust-running job -1)
              (gascity-store--after
               (gascity-store--job-host job)
               (lambda () (gascity-store--complete job result)))))))
    (when (and (numberp gascity-remote-async-timeout)
               (> gascity-remote-async-timeout 0)
               (not (eq (gascity-store--job-lane job) 'virtual)))
      (setf (gascity-store--job-timer job)
            (gascity-timer-at gascity-remote-async-timeout
                              (lambda ()
                                ;; Finished already: its completion is
                                ;; still pending — run it now.
                                (gascity-timer-drain)
                                (let ((proc (gascity-store--job-process job)))
                                  (funcall finish (list :timeout gascity-remote-async-timeout))
                                  (when (process-live-p proc)
                                    (ignore-errors (delete-process proc))))))))
    (let ((proc (condition-case err
                    (let ((default-directory (gascity-store--job-dir job)))
                      ;; A TRAMP `make-process' sets its connection up
                      ;; synchronously; a wedged setup ("Setup connection
                      ;; … using ssh" forever) must hit the R5 deadline
                      ;; like the process itself, and count as the host
                      ;; being unreachable.
                      (if (and (gascity-remote-prefix default-directory)
                               (not (gascity-reader--ssh-pipe-p))
                               (not (eq (gascity-store--job-lane job) 'virtual)))
                          (gascity-remote-with-timeout gascity-remote-async-timeout
                            (funcall (gascity-store--job-start job) finish))
                        (funcall (gascity-store--job-start job) finish)))
                  (error
                   (funcall finish (list :error (error-message-string err)))
                   nil))))
      (when (processp proc)
        (setf (gascity-store--job-process job) proc)))))

;;; Host state

(defun gascity-store--offline-error-p (host message)
  "Return non-nil when MESSAGE on remote HOST means the host is unreachable."
  (and (not (string-empty-p (gascity-store--host-name host)))
       (stringp message)
       (string-match-p gascity-store-offline-regexp message)))

(defun gascity-store--set-state (host state &optional reason)
  "Set HOST's STATE with REASON; run the hook and notify on a change."
  (unless (eq (gascity-store--host-state host) state)
    (setf (gascity-store--host-state host) state
          (gascity-store--host-reason host) reason)
    (run-hook-with-args 'gascity-store-host-state-functions
                        (gascity-store--host-name host) state reason)
    (let ((name (gascity-store--host-name host)))
      (maphash (lambda (_key entry)
                 (when (equal (gascity-store--dir-host
                               (gascity-store-entry-dir entry))
                              name)
                   (gascity-store--notify entry)))
               gascity-store--entries))))

(defun gascity-store--go-offline (host reason)
  "Flip HOST offline for REASON and schedule the next reconnect probe."
  (gascity-timer-cancel (gascity-store--host-retry-timer host))
  (let* ((steps gascity-store-offline-backoff)
         (n (gascity-store--host-backoff host))
         (delay (or (nth n steps) (car (last steps)) 60)))
    (setf (gascity-store--host-backoff host) (1+ n)
          (gascity-store--host-retry-timer host)
          (gascity-timer-at delay
                            (lambda ()
                              (setf (gascity-store--host-retry-timer host) nil)
                              (gascity-store--probe host)))))
  (when (fboundp 'gascity--log)
    (gascity--log 'error "Host %s offline: %s"
                  (gascity-store--host-name host) reason))
  (gascity-store--set-state host 'offline reason))

(defun gascity-store--probe (host)
  "Let HOST run one job as a reconnect probe; online when nothing queued."
  (if (or (gascity-store--host-reads host) (gascity-store--host-actions host))
      (progn (gascity-store--set-state host 'probing
                                       (gascity-store--host-reason host))
             (gascity-store--pump host t))
    (gascity-store--go-online host)))

(defun gascity-store--go-online (host)
  "Mark HOST reachable again: reset the backoff and resume its queues."
  (gascity-timer-cancel (gascity-store--host-retry-timer host))
  (setf (gascity-store--host-retry-timer host) nil
        (gascity-store--host-backoff host) 0)
  (unless (eq (gascity-store--host-state host) 'online)
    (gascity-store--set-state host 'online nil)
    (gascity-store--pump host)))

(defun gascity-store-reconnect (&optional dir)
  "Retry DIR's offline host now (default `default-directory').
The manual `g' path: skips the remaining backoff delay."
  (let ((host (gascity-store--host
               (gascity-store--dir-host (gascity-store--dir dir)))))
    (when (eq (gascity-store--host-state host) 'offline)
      (gascity-timer-cancel (gascity-store--host-retry-timer host))
      (setf (gascity-store--host-retry-timer host) nil)
      (gascity-store--probe host))))

;;; Completion

(defun gascity-store--complete (job result)
  "Settle JOB with RESULT and start whatever its host can run next.
RESULT is (:ok DATA), (:error MESSAGE), (:timeout SECONDS) or, for an
action, the plist of `gascity-reader-run-async'."
  (gascity-timer-cancel (gascity-store--job-timer job))
  (let ((host (gascity-store--job-host job)))
    (if (eq (gascity-store--job-lane job) 'action)
        (gascity-store--complete-action job result)
      (gascity-store--complete-read job result))
    (gascity-store--pump host)))

(defun gascity-store--complete-read (job result)
  "Settle read JOB with RESULT: update its entry, waiters, subscribers."
  (let* ((entry (gascity-store--job-entry job))
         (host (gascity-store--job-host job))
         ;; A late answer of a superseded job (another read of the
         ;; entry is in flight) updates the payload but leaves that
         ;; read, and the waiters it will answer, alone.
         (own (memq (gascity-store-entry-job entry) (list job nil)))
         (waiters (and own (gascity-store-entry-waiters entry))))
    (when own
      (setf (gascity-store-entry-job entry) nil
            (gascity-store-entry-waiters entry) nil)
      ;; Invalidated while this read ran: read once more (after the
      ;; delivery below), so the event's effect is not missed.
      (when (gascity-store-entry-rerun entry)
        (setf (gascity-store-entry-rerun entry) nil)
        ;; Local completions run inside the sentinel: a plain timer
        ;; here could be lost to TRAMP's timer suspension (B1).
        (gascity-timer-at 0 (lambda ()
                              (unless (gascity-store-entry-job entry)
                                (gascity-store--request entry :force t))))))
    (pcase (car result)
      (:ok
       (let* ((now (float-time))
              (kind (gascity-store-entry-kind entry))
              (fresh (cadr result))
              ;; A degraded answer (see
              ;; `gascity-store-payload-degraded-p') does not replace a
              ;; non-degraded payload while the grace window lasts: the
              ;; refresh is still scheduled by the TTL, so an improved
              ;; probe lands on the next one, and no view ever renders
              ;; the roster as `unknown' just because one probe timed
              ;; out (ga-0onhi).
              (degraded (gascity-store-payload-degraded-p kind fresh))
              (hold (and degraded
                         (gascity-store-entry-has-data entry)
                         (not (gascity-store-payload-degraded-p
                               kind (gascity-store-entry-data entry)))
                         (let ((since (gascity-store-entry-degraded-since entry)))
                           (cond ((null since)
                                  (setf (gascity-store-entry-degraded-since entry)
                                        now)
                                  t)
                                 ((or (null gascity-store-degraded-grace)
                                      (<= (- now since)
                                          gascity-store-degraded-grace))
                                  t)
                                 (t nil)))))
              (answer (if hold (gascity-store-entry-data entry) fresh)))
         (unless hold
           (setf (gascity-store-entry-data entry) fresh
                 (gascity-store-entry-has-data entry) t
                 (gascity-store-entry-degraded-since entry)
                 (and degraded now)))
         (setf (gascity-store-entry-error entry) nil
               (gascity-store-entry-timed-out entry) nil
               (gascity-store-entry-stale entry) nil
               (gascity-store-entry-fetched-at entry) now)
         (puthash (gascity-store-entry-dir entry) t gascity-store--good-dirs)
         (unless (eq (gascity-store--job-lane job) 'virtual)
           (gascity-store--go-online host))
         (dolist (w (reverse waiters))
           (when (car w) (gascity-store--safe-call (car w) answer)))
         (gascity-store--notify entry)))
      (:error
       (let ((msg (cadr result)))
         (if (and own
                  (not (eq (gascity-store--job-lane job) 'virtual))
                  (gascity-store--offline-error-p host msg))
             ;; Connection-level: the read is not wrong, the host is
             ;; gone.  Re-queue it at the head (waiters kept) and pause
             ;; the host instead of erroring the section.
             (let ((retry (gascity-store--make-job
                           :lane 'read :host host
                           :dir (gascity-store--job-dir job)
                           :start (gascity-store--job-start job)
                           :entry entry
                           :buffers (gascity-store--job-buffers job))))
               (setf (gascity-store-entry-job entry) retry
                     (gascity-store-entry-waiters entry) waiters)
               (push retry (gascity-store--host-reads host))
               (gascity-store--go-offline host msg))
           (when (eq (gascity-store--host-state host) 'probing)
             (gascity-store--go-online host))
           (setf (gascity-store-entry-error entry) msg
                 (gascity-store-entry-timed-out entry) nil)
           (dolist (w (reverse waiters))
             (when (cdr w) (gascity-store--safe-call (cdr w) msg)))
           (gascity-store--notify entry))))
      (:timeout
       (let ((msg (format "gc %s timed out after %ss (killed)"
                          (mapconcat (lambda (a) (format "%s" a))
                                     (gascity-store-entry-args entry) " ")
                          (cadr result))))
         (when (eq (gascity-store--host-state host) 'probing)
           (gascity-store--go-offline host msg))
         (setf (gascity-store-entry-error entry) msg
               (gascity-store-entry-timed-out entry) t)
         (dolist (w (reverse waiters))
           (when (cdr w) (gascity-store--safe-call (cdr w) msg)))
         (gascity-store--notify entry))))))

;;; Reads

(defvar gascity-store-loader-force nil
  "Non-nil while a composite loader runs for a forced refresh.
A `:loader' (see `gascity-store-fetch') captures it when it starts and
passes it as `:force' to the store reads it fans out to, so an explicit
refresh of the composite re-reads its parts instead of answering from
their TTL.")

(defun gascity-store--read-start (entry &optional force)
  "Return the start function of a read job for ENTRY.
FORCE is bound as `gascity-store-loader-force' around a composite
loader."
  (let ((args (gascity-store-entry-args entry))
        (lines (gascity-store-entry-lines entry))
        (loader (gascity-store-entry-loader entry))
        (dir (gascity-store-entry-dir entry)))
    (lambda (finish)
      (let ((ok (lambda (data) (funcall finish (list :ok data))))
            (err (lambda (msg) (funcall finish (list :error msg)))))
        (cond
         (loader (let ((gascity-store-loader-force force))
                   (funcall loader ok err))
                 nil)
         (t
          (let ((gascity-reader-skip-dir-probe
                 (or gascity-reader-skip-dir-probe
                     (gethash dir gascity-store--good-dirs))))
            (if lines
                (gascity-reader-read-async args ok err :lines t)
              (gascity-reader-read-async args ok err)))))))))

(cl-defun gascity-store--request (entry &key force max-age buffer deferrable)
  "Make sure ENTRY is fresh: join its read in flight or schedule one.
FORCE re-reads even a fresh entry (joining one in flight all the
same); MAX-AGE overrides the TTL; BUFFER is the requesting buffer
\(visible buffers are served first); DEFERRABLE marks a background
re-read that yields to foreground ones.  Returns non-nil when a read is in
flight afterwards."
  (gascity-store--rescue)
  (let ((job (gascity-store-entry-job entry)))
    (cond
     (job
      (when (and buffer (not (memq buffer (gascity-store--job-buffers job))))
        (push buffer (gascity-store--job-buffers job)))
      t)
     ((and (not force) (gascity-store--fresh-p entry max-age)) nil)
     (t
      (let* ((dir (gascity-store-entry-dir entry))
             (job (gascity-store--make-job
                   :lane (if (gascity-store-entry-loader entry) 'virtual 'read)
                   :host (gascity-store--host (gascity-store--dir-host dir))
                   :dir dir
                   :start (gascity-store--read-start entry force)
                   :entry entry
                   :buffers (and buffer (list buffer))
                   ;; A background kind's RE-read (it already shows data)
                   ;; may wait for the light reads of its batch; a first
                   ;; load never does.
                   :deferrable (or deferrable
                                   (and (gascity-store--entry-background-p entry)
                                        (gascity-store-entry-has-data entry)
                                        t)))))
        (setf (gascity-store-entry-job entry) job)
        (gascity-store--enqueue job)
        (and (gascity-store-entry-job entry) t))))))

(cl-defun gascity-store-request (args &key dir lines loader force max-age buffer)
  "Refresh the ARGS entry read in DIR as needed, without a callback.
LINES, LOADER, FORCE, MAX-AGE and BUFFER as for `gascity-store-fetch'.
Returns non-nil when a read is in flight afterwards."
  (gascity-store--request
   (gascity-store--entry (gascity-store--dir dir) args lines loader)
   :force force :max-age max-age :buffer (or buffer (current-buffer))))

(cl-defun gascity-store-fetch (args callback &optional errback
                                    &key dir lines loader force max-age buffer)
  "Deliver the payload of gc ARGS to CALLBACK once, through the store.
The drop-in replacement for `gascity-reader-read-async' (same
positional arguments and `:lines'): a fresh entry answers at once from
the store, a read in flight is joined, otherwise one is scheduled on
the host's read lane.  CALLBACK receives the payload; ERRBACK, when
non-nil, the failure text (a timeout included).  A read that fails
because the host is unreachable is not reported: it waits, queued,
for the host to come back.

DIR (default `default-directory') is where gc runs.  LINES reads JSON
Lines as `gascity-reader-read-async' does.  LOADER, a function of
\(RESOLVE REJECT), replaces the gc read by a composite computed from
other store reads — ARGS then only names the entry (its first token
still gives its kind).  FORCE re-reads even a fresh entry; MAX-AGE
overrides its TTL.  BUFFER (default the current buffer) is the
requester, for priority.  Returns the process of the read joined or
started when one is running (for liveness checks only: it is shared,
never kill it), else nil — answered from the store, or queued."
  (gascity-store--rescue)
  (let* ((entry (gascity-store--entry (gascity-store--dir dir) args lines loader)))
    (if (and (not force) (not (gascity-store-entry-job entry))
             (gascity-store--fresh-p entry max-age))
        (funcall callback (gascity-store-entry-data entry))
      (setf (gascity-store-entry-waiters entry)
            (cons (cons callback errback) (gascity-store-entry-waiters entry)))
      (gascity-store--request entry :force force :max-age max-age
                              :buffer (or buffer (current-buffer))))
    (let ((job (gascity-store-entry-job entry)))
      (and job (process-live-p (gascity-store--job-process job))
           (gascity-store--job-process job)))))

;;; vui hook

(defvar gascity-store--rerender-queue nil
  "Buffers whose vui root re-renders at the end of this command-loop turn.")

(defvar gascity-store--rerender-timer nil
  "The zero-delay timer flushing `gascity-store--rerender-queue'.")

(defun gascity-store--flush-rerenders ()
  "Re-render every queued vui root once."
  (let ((queue (nreverse gascity-store--rerender-queue)))
    (setq gascity-store--rerender-queue nil
          gascity-store--rerender-timer nil)
    (dolist (item queue)
      (let ((buffer (car item)) (instance (cdr item)))
        (when (buffer-live-p buffer)
          (with-current-buffer buffer
            (when-let* ((root (vui--find-root instance)))
              (gascity-store--safe-call #'vui--rerender-instance root))))))))

(defun gascity-store--visible-state (snapshot)
  "Return what a render can show of SNAPSHOT, to compare notifications.
The payload by identity (a new read is a new object), the rest by
value: a notification that changes none of it (an invalidation's stale
mark, a request joining a read in flight) re-renders nothing."
  (cons (plist-get snapshot :data)
        (list (plist-get snapshot :status) (plist-get snapshot :error)
              (plist-get snapshot :pending) (plist-get snapshot :timed-out)
              (plist-get snapshot :offline) (plist-get snapshot :fetched-at))))

(defun gascity-store--vui-notifier (instance buffer)
  "Return a subscriber re-rendering vui INSTANCE's root in BUFFER.
Notifications are coalesced: however many entries of the view change
within one command-loop turn (a refresh's reads landing, an offline
storm), the root re-renders once, from a zero-delay timer; and a
notification that changes nothing the view shows re-renders nothing
\(`gascity-store--visible-state').  With
`gascity-store-synchronous-delivery' (tests) the render is immediate."
  (let ((last nil))
    (lambda (snapshot)
      (let ((state (gascity-store--visible-state snapshot)))
        (unless (and last (eq (car state) (car last))
                     (equal (cdr state) (cdr last)))
          (setq last state)
          (when (buffer-live-p buffer)
            (if gascity-store-synchronous-delivery
                (with-current-buffer buffer
                  (when-let* ((root (vui--find-root instance)))
                    (vui--rerender-instance root)))
              (let ((item (cons buffer (with-current-buffer buffer
                                         (vui--find-root instance)))))
                (when (cdr item)
                  (unless (member item gascity-store--rerender-queue)
                    (push item gascity-store--rerender-queue))
                  (unless (gascity-timer-pending-p gascity-store--rerender-timer)
                    (setq gascity-store--rerender-timer
                          (gascity-timer-at 0 #'gascity-store--flush-rerenders))))))))))))

(defun gascity-store-use (args &rest keys)
  "Read gc ARGS through the store from inside a vui component.
The replacement for a `vui-use-async' over `gascity-reader-read-async':
call it unconditionally, in order, like any hook.  Returns the
`gascity-store-snapshot' plist — (:status :data :error) as
`vui-use-async' does, where :status stays `ready' with the last good
payload while a refresh is pending or after a failure, so a consumer
never unmounts on refresh — plus the store flags (:pending :timed-out
:offline :stale :fetched-at).  The component re-renders whenever the
entry changes, whoever caused it.

ARGS nil means \"nothing to read\" (a conditional load): the hook then
returns (:status ready :data DEFAULT) without touching the store.

KEYS: :tick — a refresh counter (the view's `refresh-tick'); a change
re-reads (joining a read already in flight, so several views
refreshing together cost one process).  :default — the data returned
for a nil ARGS.  :lines, :loader and :dir as for `gascity-store-fetch'."
  (let* ((instance vui--current-instance)
         (buffer (current-buffer))
         (tick (plist-get keys :tick))
         (entry (and args
                     (gascity-store--entry
                      (gascity-store--dir (plist-get keys :dir))
                      args (plist-get keys :lines) (plist-get keys :loader))))
         (key (and entry (gascity-store-entry-key entry)))
         (ref (vui-use-ref nil)))
    (vui-use-effect ()
      (lambda ()
        (gascity-store-unsubscribe (plist-get (car ref) :sub))
        (setcar ref nil)))
    (unless (bound-and-true-p vui--measuring-p)
      (let ((state (car ref)))
        (cond
         ((not (equal (plist-get state :key) key))
          (gascity-store-unsubscribe (plist-get state :sub))
          (setcar ref (list :key key :tick tick
                            :sub (and entry
                                      (gascity-store--subscribe-entry
                                       entry
                                       (gascity-store--vui-notifier instance buffer)
                                       buffer))))
          (when entry
            (let ((gascity-store--in-render t))
              (gascity-store--request entry :buffer buffer))))
         ((not (equal (plist-get state :tick) tick))
          (setcar ref (plist-put state :tick tick))
          (when entry
            (let ((gascity-store--in-render t))
              (gascity-store--request entry :force t :buffer buffer)))))))
    (if entry
        (gascity-store-snapshot entry)
      (list :status 'ready :data (plist-get keys :default) :error nil))))

;;; Invalidation

(defconst gascity-store-event-routes
  '(("session." session status agent rig)
    ("agent." session status agent rig)
    ("bead." bd convoy)
    ("mail." mail)
    ("order." order)
    ("convoy." convoy bd))
  "Read kinds each gc event type prefix invalidates (dashboard-v3 §8.2).
No prefix invalidates `events': the event feeds are appended to from
the stream (`gascity-store-append-events').")

(defconst gascity-store-action-routes
  '((session "session.") (runtime "session.") (rig "session." "bead.")
    (agent "agent.")
    (mail "mail.") (sling "bead." "session." "convoy.")
    (order "order." "bead.") (reload "session.") (bd "bead.")
    (convoy "convoy."))
  "Event prefixes a completed action of each argv kind stands for.
Mapped through `gascity-store-event-routes' when no live stream does
the invalidation (§8.5 \"Refresh\").  `agent' carries `agent.' because
the config-level agent verbs (`gc agent suspend'/`resume'/`add') emit
no `session.' event of their own but do move what the Agents table, the
cockpit, the rig dashboards and the session list render (plan §8,
REQ-010).")

(cl-defun gascity-store-invalidate (&key dir kind prefix (refetch t))
  "Mark matching store entries stale; refetch those somebody watches.
DIR restricts to entries read in DIR or below it (a city root covers
its rig repos); KIND is a kind symbol or list of them; PREFIX an argv
prefix list.  Omitted criteria match everything.  With REFETCH (the
default) an entry with live subscribers is re-read at once and they
re-render; the others refetch on their next request.  Returns the
number of entries matched.  The entry point of the event router
\(§8.2)."
  (let ((dir (and dir (gascity-store--dir dir)))
        (kinds (if (listp kind) kind (list kind)))
        (matched nil))
    (maphash
     (lambda (_key entry)
       (when (and (or (null dir)
                      (string-prefix-p dir (gascity-store-entry-dir entry)))
                  (or (null kind) (memq (gascity-store-entry-kind entry) kinds))
                  (or (null prefix)
                      (equal prefix (seq-take (gascity-store-entry-args entry)
                                              (length prefix)))))
         (push entry matched)))
     gascity-store--entries)
    ;; Foreground kinds first, so they reach the queue (and, uncapped,
    ;; the host) ahead of the heavy background reads of the same batch.
    (dolist (entry (append (seq-remove #'gascity-store--entry-background-p matched)
                           (seq-filter #'gascity-store--entry-background-p matched)))
      (setf (gascity-store-entry-stale entry) t)
      (when (and refetch
                 (cl-some #'gascity-store--sub-wants-refetch-p
                          (gascity-store-entry-subscribers entry)))
        (if (and (gascity-store-entry-job entry)
                 (not (eq (gascity-store--job-lane (gascity-store-entry-job entry))
                          'virtual)))
            ;; A read already in flight may predate the event: joining
            ;; it would show pre-event data.  Read once more after it.
            (setf (gascity-store-entry-rerun entry) t)
          (gascity-store--request entry :force t
                                  :deferrable (gascity-store--entry-background-p entry)))))
    (length matched)))

(defun gascity-store--entry-background-p (entry)
  "Return non-nil when ENTRY's kind is in `gascity-store-background-kinds'."
  (memq (gascity-store-entry-kind entry) gascity-store-background-kinds))

(defcustom gascity-store-refetch-hidden nil
  "Non-nil re-reads an invalidated entry even when no view of it is visible.
By default an invalidation (a live event, a completed action) re-reads
only entries some VISIBLE buffer shows; a buried view's entries are
just marked stale and re-read when the view is displayed again
\(`gascity-store--refresh-shown'), so a city's event stream does not
make hidden views spawn gc."
  :type 'boolean
  :group 'gascity)

(defun gascity-store--sub-wants-refetch-p (sub)
  "Return non-nil when subscription SUB should get an immediate refetch.
A subscription without a buffer (a plain callback) always does; a
buffer one only while its buffer is shown in a visible window, unless
`gascity-store-refetch-hidden'.  Pure."
  (let ((b (gascity-store--sub-buffer sub)))
    (or (null b)
        (and (buffer-live-p b)
             (or gascity-store-refetch-hidden
                 (get-buffer-window b 'visible))))))

(defun gascity-store--refresh-shown (frame)
  "Re-read the stale entries of the buffers FRAME now shows.
On `window-buffer-change-functions': a view buried while its reads were
invalidated catches up the moment it is displayed again.  The requests
run from a timer, outside redisplay; finding them is pure."
  (let ((buffers (delete-dups (mapcar #'window-buffer (window-list frame 'no-mini)))))
    (gascity-timer-at
     0
     (lambda ()
       (maphash (lambda (_key entry)
                  (when (and (gascity-store-entry-stale entry)
                             (not (gascity-store-entry-job entry))
                             (cl-some (lambda (sub)
                                        (memq (gascity-store--sub-buffer sub) buffers))
                                      (gascity-store-entry-subscribers entry)))
                    (gascity-store--request entry :force t)))
                gascity-store--entries)))))

(add-hook 'window-buffer-change-functions #'gascity-store--refresh-shown)

(defun gascity-store-append-events (dir events)
  "Append EVENTS (decoded `gc events' alists) to DIR's event-feed entries.
Every JSON-Lines `events' entry read under DIR (a city root) gets the
events it does not hold yet (by `seq') appended — the cockpit Activity
and any other feed then follow the live stream without re-reading
\(§8.2 \"any → Events: append, no re-read\").  Subscribers are
notified once per call.  Returns the number of entries touched."
  (let ((dir (gascity-store--dir dir))
        (n 0))
    (when events
      (maphash
       (lambda (_key entry)
         (when (and (eq (gascity-store-entry-kind entry) 'events)
                    (gascity-store-entry-lines entry)
                    (gascity-store-entry-has-data entry)
                    (string-prefix-p dir (gascity-store-entry-dir entry)))
           (let* ((data (gascity-store-entry-data entry))
                  (good (car data))
                  (seen (make-hash-table :test 'eql))
                  (fresh nil))
             (dolist (e good)
               (when-let* ((seq (alist-get 'seq e))) (puthash seq t seen)))
             (dolist (e events)
               (let ((seq (alist-get 'seq e)))
                 (unless (and seq (gethash seq seen))
                   (push e fresh))))
             (when fresh
               (cl-incf n)
               (setf (gascity-store-entry-data entry)
                     (cons (append good (nreverse fresh)) (cdr data))
                     (gascity-store-entry-appended-at entry) (float-time))
               (gascity-store--notify entry)))))
       gascity-store--entries))
    n))

(defun gascity-store-event-kinds (types)
  "Return the read kinds the gc event TYPES (a list of strings) route to."
  (delete-dups
   (cl-loop for type in types
            append (cl-loop for (prefix . ks) in gascity-store-event-routes
                            when (string-prefix-p prefix type) append ks))))

(defun gascity-store-invalidate-event (type &optional dir)
  "Invalidate the kinds gc event TYPE routes to, under DIR.
TYPE is an event type string (\"session.woke\"), or a list of them —
a debounced batch: its kinds are invalidated ONCE, so an entry that
several of the batch's types touch is re-read once, not once per type.
The routing table is `gascity-store-event-routes'.  Returns the number
of entries matched."
  (let ((kinds (gascity-store-event-kinds (if (listp type) type (list type)))))
    (if kinds (gascity-store-invalidate :dir dir :kind kinds) 0)))

(defcustom gascity-store-action-followups '(5 15 45 90 180)
  "Seconds after a completed action at which its kinds are invalidated again.
gc does not report the transitions an action sets off (a suspended
session going to sleep, a woken one becoming active: no session.*
event on gc 1.4.2), so the views re-read what the action touched a few
times; only visible views actually re-read (`gascity-store-invalidate'),
and dedup joins overlapping reads.  Nil disables the follow-ups."
  :type '(repeat number)
  :group 'gascity)

(defun gascity-store--invalidate-for-action (args dir)
  "Invalidate what a completed action with gc ARGS in DIR touched.
Always, live stream or not (§8.5 \"Refresh\"): not every verb emits
an event (`gc session nudge', `suspend' and `wake' do not), so waiting
for the stream left views stale (QA A1).  One batch invalidation for
all the prefixes the action's route names.  Only the event log itself
is left to a running stream, which keeps it current."
  (let ((prefixes (alist-get (gascity-store-kind args) gascity-store-action-routes)))
    (when prefixes
      (gascity-store-invalidate-event prefixes dir))
    ;; A rig add/remove/enable action changes which store owns a bead-id
    ;; prefix (beads-eldoc-prefix design §D).  Not every verb emits an event,
    ;; so refresh the map from here as well as from the live stream.
    (when (and (eq (gascity-store-kind args) 'rig)
               (fboundp 'gascity-beads-eldoc--invalidate))
      (gascity-beads-eldoc--invalidate dir 'all))
    (unless (and gascity-store-live-p-function
                 (funcall gascity-store-live-p-function dir))
      (gascity-store-invalidate :dir dir :kind 'events))))

;;; Actions

(defun gascity-store-log-buffer-name (dir)
  "Return the action log buffer name for the city at DIR.
\"*gascity-log: CITY*\", CITY the directory's base name, plus \"@HOST\"
for a remote DIR — computed from the name alone, no I/O."
  (let* ((local (file-local-name (directory-file-name dir)))
         (city (file-name-nondirectory local))
         (host (and (gascity-remote-prefix dir)
                    (tramp-file-name-host (tramp-dissect-file-name dir)))))
    (format "*gascity-log: %s%s*" city (if host (concat "@" host) ""))))

(defun gascity-store-log (dir format-string &rest args)
  "Append FORMAT-STRING with ARGS, time-stamped, to DIR's action log buffer."
  (with-current-buffer (get-buffer-create (gascity-store-log-buffer-name dir))
    (let ((inhibit-read-only t))
      (goto-char (point-max))
      (insert (format-time-string "%F %T ")
              (apply #'format format-string args)
              "\n"))))

(defun gascity-store--target-key (dir target)
  "Return the serialization key of TARGET on DIR's host."
  (cons (gascity-store--dir-host dir) target))

(defun gascity-store-action-pending-p (target &optional dir)
  "Return non-nil while an action on TARGET is outstanding on DIR's host.
DIR defaults to `default-directory'.  Pure; views render `…' on it."
  (and target
       (gethash (gascity-store--target-key (gascity-store--dir dir) target)
                gascity-store--targets)
       t))

(defun gascity-store-pending-targets (&optional dir)
  "Return the targets with outstanding actions on DIR's host."
  (let ((host (gascity-store--dir-host (gascity-store--dir dir)))
        (targets nil))
    (maphash (lambda (key jobs)
               (when (and jobs (equal (car key) host))
                 (push (cdr key) targets)))
             gascity-store--targets)
    targets))

(defun gascity-store--first-line (text)
  "Return the first non-blank line of TEXT, trimmed, or nil."
  (and (stringp text)
       (car (split-string (string-trim text) "\n" t "[ \t]+"))))

(defun gascity-store--complete-action (job result)
  "Settle action JOB with RESULT: echo, log, invalidate, run callbacks."
  (let* ((dir (gascity-store--job-dir job))
         (args (gascity-store--job-args job))
         (target (gascity-store--job-target job))
         (tkey (gascity-store--target-key dir target))
         (cmd (mapconcat #'identity args " "))
         (timeout (eq (car result) :timeout))
         (code (and (not timeout) (plist-get result :exit-code)))
         (stdout (and (not timeout) (plist-get result :stdout)))
         (stderr (and (not timeout) (plist-get result :stderr))))
    ;; Serialization: release this target, start its next call.
    (let ((rest (delq job (gethash tkey gascity-store--targets))))
      (if rest
          (progn (puthash tkey rest gascity-store--targets)
                 (gascity-store--enqueue (car rest)))
        (remhash tkey gascity-store--targets)
        (run-hook-with-args 'gascity-store-pending-functions target dir nil)))
    (cond
     ((eql code 0)
      (let ((payload (if (gascity-store--job-json job)
                         (condition-case nil
                             (gascity-reader-parse-json stdout)
                           (gascity-json-parse-error stdout))
                       stdout)))
        (when (gascity-store--job-invalidate job)
          (gascity-store--invalidate-for-action args dir)
          ;; The reconciler finishes what the action started later
          ;; (a woken session becomes active seconds to a minute on),
          ;; and gc emits no event for those transitions: look again.
          (dolist (delay gascity-store-action-followups)
            ;; Scheduled from a (local: synchronous) completion, i.e.
            ;; maybe inside a sentinel: survive timer suspension (B1).
            (gascity-timer-at delay #'gascity-store--invalidate-for-action args dir)))
        (if (gascity-store--job-on-success job)
            (gascity-store--safe-call (gascity-store--job-on-success job) payload)
          (when (gascity-store--job-echo job)
            (message "%s" (or (gascity-store--job-label job)
                              (format "gc %s: done" cmd)))))))
     (t
      (let* ((msg (cond
                   (timeout (format "gc %s timed out after %ss (killed)"
                                    cmd (cadr result)))
                   (t (format "gc %s failed: %s"
                              cmd
                              (or (gascity-store--first-line stderr)
                                  (gascity-reader--error-envelope-message stdout)
                                  (gascity-store--first-line stdout)
                                  (format "exit %s" code)))))))
        (gascity-store-log dir "%s\n  exit: %s\n  stderr:\n%s\n  stdout:\n%s"
                           msg (if timeout "timeout" code)
                           (or stderr "") (or stdout ""))
        (when (and (null code) (not timeout))
          (let ((host (gascity-store--job-host job)))
            (when (gascity-store--offline-error-p host stderr)
              (gascity-store--go-offline host stderr))))
        (if (gascity-store--job-on-error job)
            (gascity-store--safe-call (gascity-store--job-on-error job) msg)
          (message "%s" msg)))))))

(cl-defun gascity-store-action (args &key dir target label json
                                     on-success on-error (echo t)
                                     (invalidate t))
  "Start the mutating gc call ARGS in DIR and return at once (D9, §8.5).
ARGS is the gc argv (no executable); it runs on the action lane of
DIR's host (default `default-directory'), behind any earlier call on
the same TARGET (an object id string: session, rig, message, bead)
and under the `gascity-remote-async-timeout' deadline.  Until the call
returns TARGET is pending (`gascity-store-action-pending-p').

On success: ON-SUCCESS is called with the result (the decoded JSON
when JSON is non-nil, else stdout); without it LABEL (\"Suspended
foo\") is echoed when ECHO is non-nil.  The read kinds the call touched
are invalidated (`gascity-store-action-routes'), unless a live
stream covers DIR or INVALIDATE is nil (a read-only call such as
peek).  On failure the first stderr line is echoed — or passed to
ON-ERROR instead — and the whole stderr appended to the city's
`*gascity-log: CITY*' buffer.  Callbacks run outside any sentinel and
never signal.  Returns nil."
  (let* ((dir (gascity-store--dir dir))
         (host (gascity-store--host (gascity-store--dir-host dir)))
         (tkey (gascity-store--target-key dir (or target (list 'anonymous (random)))))
         (job (gascity-store--make-job
               :lane 'action :host host :dir dir
               :buffers (list (current-buffer))
               :target (or target (cdr tkey)) :args args :label label :json json
               :on-success on-success :on-error on-error :echo echo
               :invalidate invalidate)))
    (setf (gascity-store--job-start job)
          (lambda (finish) (gascity-reader-run-async args finish)))
    (let ((queue (gethash tkey gascity-store--targets)))
      (puthash tkey (append queue (list job)) gascity-store--targets)
      (unless queue
        (run-hook-with-args 'gascity-store-pending-functions
                            (gascity-store--job-target job) dir t)
        (gascity-store--enqueue job)))
    nil))

;;; Reset

(defun gascity-store-clear ()
  "Forget every payload and scheduler state; kill running store processes.
Subscribers are dropped too.  For tests and a hard reset."
  (maphash (lambda (_name host)
             (dolist (timer (list (gascity-store--host-retry-timer host)
                                  (gascity-store--host-pump-timer host)))
               (gascity-timer-cancel timer)))
           gascity-store--hosts)
  (maphash (lambda (_key entry)
             (when-let* ((job (gascity-store-entry-job entry)))
               (setf (gascity-store--job-done job) t)
               (gascity-timer-cancel (gascity-store--job-timer job))
               (when (process-live-p (gascity-store--job-process job))
                 (delete-process (gascity-store--job-process job)))))
           gascity-store--entries)
  (clrhash gascity-store--entries)
  (clrhash gascity-store--hosts)
  (clrhash gascity-store--good-dirs)
  (clrhash gascity-store--targets))

(provide 'gascity-store)
;;; gascity-store.el ends here
