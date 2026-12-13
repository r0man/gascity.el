;;; gascity-beads-completion.el --- City-wide bead-id completion -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; This file is part of gascity.el.

;;; Commentary:

;; Foundation of city-wide, rig-aware bead-id completion (plan §1-4, §6,
;; §8).  A gascity city owns several bead stores: the city root's own
;; store plus the store of every rig the city's prefix map knows
;; (`gascity-beads-eldoc').  This module keeps one decoded issue list per
;; `(city scope, store)`, refreshes each list through the existing
;; asynchronous payload store, and merges the per-store lists in
;; city-store-first order.
;;
;; It deliberately implements no matcher, annotator, grouper, sorter, or
;; completion style: beads.el owns every one of those decisions
;; (`beads-completion-issue-table-from', the be-4jmyf contract).  This
;; module adds only the allowed-prefix gate and the completion table that
;; wraps beads.el's, so an id-shaped token is answered for the whole city
;; while every matching, annotation, grouping, and sorting decision stays
;; in beads.el (REQ-003, plan §5, §9).
;;
;; Reads go through `gascity-store-fetch' with `:dir' a store directory
;; from the city map, so they run on the city's host, join an in-flight
;; identical read, and obey the store's deadline and offline backoff.
;; Nothing here runs `gc', `bd', `process-file', or a TRAMP round trip
;; synchronously (REQ-005, REQ-010): every read is one asynchronous
;; `bd list --all -n 0 --brief' per store, deduplicated by the store.
;;
;; The cache is stale-while-revalidate: an expired entry keeps serving
;; its last good issues while one refresh runs, a failed store keeps its
;; last good issues and backs off for `gascity-beads-completion-retry-delay',
;; and one failing store never hides another store's candidates
;; (REQ-001, REQ-002, REQ-005).  A `bd' live-invalidation batch marks
;; the city's entries stale (bounded by
;; `gascity-beads-completion-refill-min-interval'), and dropping the
;; city prefix map drops the entries through
;; `gascity-beads-eldoc-clear-cache-functions' (plan §7).  A read that
;; an unreachable host never answers is reconciled from the store
;; snapshot on the next request instead of wedging the entry in
;; `fetching' forever (plan §6).
;;
;; Cache keys include the city scope and the canonical store directory,
;; so a local city and the same directory over TRAMP — and two remote
;; cities on one host — never share candidates (REQ-007).  The same scope
;; is part of the origin table's key, so duplicate ids in different
;; cities cannot overwrite one another's origin.
;;
;; Invalidation is event-driven, never polled: `bd' (or resumed `all')
;; batches on `gascity-live-invalidate-functions' mark the city's entries
;; stale, and an explicit clear of the prefix map drops them.  The next
;; completion request adopts a newer store snapshot, reconciles a read
;; the offline path never answered, or starts one bounded refresh while
;; the last good issues keep serving (plan §6, §7; REQ-002, REQ-005).
;;
;; The install path (plan §10, §11) is `gascity-beads-completion-install':
;; it captures the city scope and this module's own map snapshot in
;; permanent buffer locals, registers the buffer in a weak registry, and
;; applies only the buffer-local table function plus the CAPF from
;; beads.el.  It never calls `beads-completion-mode' or any global mode,
;; and installs nothing outside a city (REQ-004, REQ-009, REQ-011).
;; `gascity-beads-completion-clear' is the escape hatch: it restores
;; beads.el's default table function, removes the CAPF from registered
;; live buffers, and drops the cache.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
;; The be-4jmyf API is a soft dependency: an older installed beads.el
;; must still load this package.  `gascity-beads-completion-prerequisite-ok-p'
;; makes the missing API visible at runtime (REQ-010).
(require 'beads-completion nil t)
(require 'gascity-context)
(require 'gascity-domain)
(require 'gascity-live)
(require 'gascity-remote)
(require 'gascity-section)
(require 'gascity-store)
(require 'gascity-beads-eldoc)

(declare-function gascity--log "gascity")
;; Soft dependency: an older installed beads.el must still load this file.
(declare-function beads-completion-issue-table-from "beads-completion" (issues))

;;; Options

(defcustom gascity-beads-completion-enabled t
  "Enable city-wide bead-id completion in gascity-owned buffers.
Nil removes the completion wiring from gascity buffers; it never
enables or disables beads.el's global completion mode."
  :type 'boolean
  :group 'gascity)

(defcustom gascity-beads-completion-title-match t
  "Allow bare tokens to match bead titles, not only id prefixes.
When non-nil, a token without a hyphen that is not a known prefix in
progress is still offered to beads.el's `beads-issue-title' matcher, so
typing a word from a title works as it does in beads.el.  Nil makes the
table strictly prefix-gated: only an id-shaped token whose prefix is in
the city map, or a partial known prefix, triggers a lookup.  Candidates
always come only from the city map's stores either way; this option
never enables an ambient-store read."
  :type 'boolean
  :group 'gascity)

(defcustom gascity-beads-completion-ttl 300
  "Seconds a per-store completion issue cache stays fresh.
Past it candidates are still served while one asynchronous refresh runs.
Shorter than `gascity-beads-eldoc-map-ttl' because completion includes
closed beads and answers user keystrokes; longer than the store's `bd'
TTL so a completion invocation does not re-read a large store."
  :type 'integer
  :group 'gascity)

(defcustom gascity-beads-completion-refill-min-interval 30
  "Minimum seconds between two event-driven completion cache refreshes."
  :type 'integer
  :group 'gascity)

(defcustom gascity-beads-completion-retry-delay 60
  "Seconds after a failed store read before completion retries it.
The store's last good payload keeps serving meanwhile."
  :type 'integer
  :group 'gascity)

;;; Prerequisite

(defun gascity-beads-completion-prerequisite-ok-p ()
  "Return non-nil when beads.el provides the completion API.
The be-4jmyf contract is `beads-completion-issue-table-from' (a table
over a caller-supplied issue list) and the buffer-local
`beads-completion-table-function' indirection.  A soft `require' keeps
gascity loadable against an older beads.el; the install path and the
prerequisite ERT test use this predicate so a missing API fails loudly
instead of silently dropping the feature (REQ-010)."
  (and (fboundp 'beads-completion-issue-table-from)
       (boundp 'beads-completion-table-function)))

;;; Data model

(cl-defstruct (gascity-beads-completion--entry
               (:constructor gascity-beads-completion--entry-create))
  scope                                 ; gascity-context-scope-key
  store                                 ; canonical store directory
  issues                                ; decoded beads-issue objects, or nil
  fetched-at                            ; float-time of the last successful decode
  store-at                              ; the store snapshot's :updated-at used
  (stale nil)                           ; serve issues, refresh when asked
  (fetching nil)                        ; a read is in flight
  (failed-at 0))                        ; float-time of the last failure

(defvar gascity-beads-completion--entries (make-hash-table :test 'equal)
  "Map from (SCOPE . CANONICAL-STORE) to a completion cache entry.")

(defvar gascity-beads-completion--origins (make-hash-table :test 'equal)
  "Map from (SCOPE . ISSUE-ID) to the store that supplied the winning issue.
The scope in the key keeps two cities — local and remote, or two remote
cities on one host — from overwriting one another (REQ-007).")

(defun gascity-beads-completion--key (scope store)
  "Return the cache key for SCOPE and STORE."
  (cons scope (gascity-remote-canonical-dir store)))

(defun gascity-beads-completion-clear-cache ()
  "Drop every per-store completion entry and every recorded origin."
  (interactive)
  (clrhash gascity-beads-completion--entries)
  (clrhash gascity-beads-completion--origins))

(defun gascity-beads-completion--ensure-entry (scope store)
  "Return SCOPE's cache entry for STORE, creating it when absent."
  (let ((key (gascity-beads-completion--key scope store)))
    (or (gethash key gascity-beads-completion--entries)
        (puthash key
                 (gascity-beads-completion--entry-create
                  :scope scope
                  :store (cdr key))
                 gascity-beads-completion--entries))))

;;; Enumerating a city's stores

(defun gascity-beads-completion--stores (map)
  "Return MAP's city store first, then its rig stores, deduplicated.
The map's own `stores' alist is already localized and in `gc rig list'
order; the city root store is resolved once with
`gascity-beads--city-store' and put first.  Directories are compared by
`gascity-remote-canonical-dir', preserving the first occurrence, so the
HQ row's city store and the resolved city store are one entry.

A cold MAP (nil, or no completed fill) returns nil: the caller has
already started the one asynchronous map fill, and no store and no
ambient `default-directory' is consulted (REQ-006)."
  (when (and map (gascity-beads-eldoc--map-fetched-at map))
    (let ((ordered (cons (gascity-beads--city-store
                          (gascity-beads-eldoc--map-city map))
                         (mapcar #'cdr (gascity-beads-eldoc--map-stores map))))
          (seen (make-hash-table :test 'equal))
          stores)
      (dolist (store ordered)
        (when (stringp store)
          (let ((canonical (gascity-remote-canonical-dir store)))
            (unless (gethash canonical seen)
              (puthash canonical t seen)
              (push canonical stores)))))
      (nreverse stores))))

;;; Asynchronous per-store reads

(defconst gascity-beads-completion--args
  '("bd" "list" "--all" "-n" "0" "--brief")
  "The per-store read behind one completion cache entry.
`--all' includes closed beads, matching beads.el's single-store
completion behavior.  `--brief' trims the human-readable table only;
under the reader's appended `--json' the payload is the full bead
record list, so a large city's first fill reads megabytes per store.
`gascity-beads-completion-enabled' is the documented opt-out.")

(defun gascity-beads-completion--expired-p (entry)
  "Return non-nil when ENTRY is past `gascity-beads-completion-ttl'."
  (when-let* ((fetched (gascity-beads-completion--entry-fetched-at entry)))
    (> (- (float-time) fetched) gascity-beads-completion-ttl)))

(defun gascity-beads-completion--too-soon-p (entry)
  "Return non-nil when ENTRY must not start another read yet.
A failed read waits `gascity-beads-completion-retry-delay'.  A good
read is not repeated within `gascity-beads-completion-refill-min-interval'
unless the entry is past `gascity-beads-completion-ttl'.  That interval
is what bounds a live-invalidation burst: the event only marks entries
stale, and this predicate keeps the following requests from re-reading
them on every batch (REQ-005, plan §7)."
  (let ((now (float-time))
        (failed (gascity-beads-completion--entry-failed-at entry))
        (fetched (gascity-beads-completion--entry-fetched-at entry)))
    (or (and failed
             (> failed 0)
             (< (- now failed) gascity-beads-completion-retry-delay))
        (and fetched
             (not (gascity-beads-completion--expired-p entry))
             (< (- now fetched) gascity-beads-completion-refill-min-interval)))))

(defun gascity-beads-completion--land (entry payload)
  "Decode PAYLOAD into ENTRY and mark it fresh.
The store snapshot's `:updated-at' is remembered so a later request can
adopt a read that happened for another reason instead of starting a
duplicate one.  Returns ENTRY."
  (let* ((store (gascity-beads-completion--entry-store entry))
         (snapshot (gascity-store-get gascity-beads-completion--args store))
         (updated (or (plist-get snapshot :updated-at) (float-time))))
    (setf (gascity-beads-completion--entry-issues entry)
          (gascity-domain-decode-list 'beads-issue
                                      (gascity-section-beads payload))
          (gascity-beads-completion--entry-fetched-at entry) (float-time)
          (gascity-beads-completion--entry-store-at entry) updated
          (gascity-beads-completion--entry-fetching entry) nil
          (gascity-beads-completion--entry-stale entry) nil
          (gascity-beads-completion--entry-failed-at entry) 0)
    entry))

(defun gascity-beads-completion--fail (entry err)
  "Record ENTRY's failed read with ERR, keeping its last good issues.
No retry starts before `gascity-beads-completion-retry-delay'.  Returns
ENTRY."
  (setf (gascity-beads-completion--entry-fetching entry) nil
        (gascity-beads-completion--entry-failed-at entry) (float-time))
  (when (fboundp 'gascity--log)
    (gascity--log 'error "bd list for bead completion failed in %s: %s"
                  (gascity-beads-completion--entry-store entry)
                  (if (stringp err) err (format "%s" err))))
  entry)

(defun gascity-beads-completion--refresh (entry)
  "Start at most one asynchronous read for ENTRY.
The read is `gascity-beads-completion--args' through
`gascity-store-fetch' with `:dir' the entry's store, so it joins an
in-flight identical read and runs on the city's host.  A failure keeps
the previous issues and blocks a retry for
`gascity-beads-completion-retry-delay'.  Returns ENTRY."
  (unless (or (gascity-beads-completion--entry-fetching entry)
              (gascity-beads-completion--too-soon-p entry))
    (setf (gascity-beads-completion--entry-fetching entry) t)
    (gascity-store-fetch
     gascity-beads-completion--args
     (lambda (payload) (gascity-beads-completion--land entry payload))
     (lambda (err) (gascity-beads-completion--fail entry err))
     :dir (gascity-beads-completion--entry-store entry))
    entry))

;;; Invalidation

(defun gascity-beads-completion--entries-of (root)
  "Return the entries of ROOT's city, or every entry when ROOT is nil.
Scopes are city roots keyed by `gascity-context-scope-key'; they are
compared canonically with `gascity-remote-canonical-dir', so
\"/ssh:host:/c/\" and \"/ssh:host:/c\" name one city.  An empty scope is
never canonicalized: `expand-file-name' would turn it into the current
`default-directory' and match an unrelated city."
  (let ((want (and root (gascity-remote-canonical-dir root)))
        entries)
    (maphash
     (lambda (_key entry)
       (let ((scope (gascity-beads-completion--entry-scope entry)))
         (when (or (null want)
                   (and (stringp scope)
                        (not (string-empty-p scope))
                        (equal want
                               (gascity-remote-canonical-dir scope))))
           (push entry entries))))
     gascity-beads-completion--entries)
    (nreverse entries)))

(defun gascity-beads-completion--invalidate (root kinds &optional _types)
  "Mark ROOT's completion cache entries stale after a live batch.
Registered on `gascity-live-invalidate-functions', which calls it with
\(ROOT KINDS TYPES).  Only KINDS `all' (a resume) or containing `bd' can
change a store's bead list; session, agent, mail and order batches are
ignored.  The stale entries keep serving their last good issues and the
next completion request refreshes them through
`gascity-beads-completion--prepare' — at most once per
`gascity-beads-completion-refill-min-interval' per store, so a busy
stream never turns completion into a poll (REQ-005, plan §7).  ROOT nil
means every city."
  (when (or (eq kinds 'all) (memq 'bd kinds))
    (dolist (entry (gascity-beads-completion--entries-of root))
      (setf (gascity-beads-completion--entry-stale entry) t))))

;;; Snapshot synchronization

(defun gascity-beads-completion--snapshot-newer-p (entry snapshot)
  "Return non-nil when SNAPSHOT holds data newer than ENTRY's decode."
  (let ((updated (plist-get snapshot :updated-at))
        (seen (gascity-beads-completion--entry-store-at entry)))
    (and snapshot
         updated
         (> updated (or seen 0)))))

(defun gascity-beads-completion--adopt (entry snapshot)
  "Decode SNAPSHOT's payload into ENTRY without starting a read.
Used when another consumer already refreshed the store entry.  Returns
ENTRY."
  (when-let* ((data (plist-get snapshot :data)))
    (setf (gascity-beads-completion--entry-issues entry)
          (gascity-domain-decode-list 'beads-issue
                                      (gascity-section-beads data))
          (gascity-beads-completion--entry-fetched-at entry)
          (or (plist-get snapshot :fetched-at) (float-time))
          (gascity-beads-completion--entry-store-at entry)
          (plist-get snapshot :updated-at)
          (gascity-beads-completion--entry-fetching entry) nil
          (gascity-beads-completion--entry-stale entry) nil
          (gascity-beads-completion--entry-failed-at entry) 0))
  entry)

(defun gascity-beads-completion--reconcile (entry snapshot)
  "Clear ENTRY's in-flight flag when SNAPSHOT is no longer pending.
An unreachable host is the one failure `gascity-store' deliberately
does not report: the read is re-queued and the errback may never fire.
If ENTRY still says `fetching' but SNAPSHOT no longer reports a
pending read, treat the read as failed — keeping the last good
issues — so an offline transition cannot wedge the cache forever.
Returns ENTRY."
  (when (and (gascity-beads-completion--entry-fetching entry)
             (not (plist-get snapshot :pending)))
    (setf (gascity-beads-completion--entry-fetching entry) nil
          (gascity-beads-completion--entry-failed-at entry) (float-time)))
  entry)

(defun gascity-beads-completion--prepare-store (scope store)
  "Reconcile SCOPE's cache entry for STORE with its store snapshot.
Adopt a newer snapshot, mark an expired or stale entry, and start at
most one asynchronous refresh.  Returns the entry."
  (let* ((entry (gascity-beads-completion--ensure-entry scope store))
         (snapshot (gascity-store-get gascity-beads-completion--args store)))
    (gascity-beads-completion--reconcile entry snapshot)
    (cond
     ;; Another consumer's read already landed: decode it, do not re-read.
     ((gascity-beads-completion--snapshot-newer-p entry snapshot)
      (gascity-beads-completion--adopt entry snapshot))
     ;; Cold: nothing has ever been decoded for this store.
     ((null (gascity-beads-completion--entry-fetched-at entry))
      (gascity-beads-completion--refresh entry))
     ;; Stale (an invalidation) or past the TTL: keep serving, refresh.
     ((or (gascity-beads-completion--entry-stale entry)
          (gascity-beads-completion--expired-p entry)
          (plist-get snapshot :stale))
      (setf (gascity-beads-completion--entry-stale entry) t)
      (gascity-beads-completion--refresh entry)))
    entry))

(defun gascity-beads-completion--prepare (map)
  "Reconcile MAP's store entries with the store snapshots.
Adopt a newer snapshot, mark expired or stale entries, and start at most
one asynchronous refresh per store.  The entries are returned in store
order, city store first, or nil for a cold MAP."
  (when-let* ((stores (gascity-beads-completion--stores map)))
    (let ((scope (gascity-beads-eldoc--map-scope map)))
      (mapcar (lambda (store)
                (gascity-beads-completion--prepare-store scope store))
              stores))))

;;; Merge and deduplicate

(defun gascity-beads-completion--merge (entries)
  "Merge ENTRIES' issues, returning one (ISSUE . STORE) pair per id.
Pure: no cache mutation, no origin recording, no refresh.  The first
issue for an id wins, so the city store beats a rig store and a later
duplicate never replaces the winner's title, status, or annotation
source (REQ-002).  Issues whose id is nil or empty are dropped."
  (let ((seen (make-hash-table :test 'equal))
        merged)
    (dolist (entry entries)
      (dolist (issue (gascity-beads-completion--entry-issues entry))
        (let ((id (oref issue id)))
          (when (and (stringp id)
                     (not (string-empty-p id))
                     (not (gethash id seen)))
            (puthash id t seen)
            (push (cons issue (gascity-beads-completion--entry-store entry))
                  merged)))))
    (nreverse merged)))

(defun gascity-beads-completion--issues (map)
  "Prepare MAP's entries, then return the merged, de-duplicated issues.
This is the table path: it may start asynchronous reads and is
therefore not a pure helper.  The winning store of every id is recorded
in `gascity-beads-completion--origins' under `(SCOPE . ID)' (REQ-002,
REQ-007)."
  (when-let* ((entries (gascity-beads-completion--prepare map)))
    (let ((scope (gascity-beads-eldoc--map-scope map))
          (pairs (gascity-beads-completion--merge entries)))
      (dolist (pair pairs)
        (puthash (cons scope (oref (car pair) id))
                 (cdr pair)
                 gascity-beads-completion--origins))
      (mapcar #'car pairs))))

;;; Allowed-prefix gate

(defun gascity-beads-completion--allowed-string-p (map string)
  "Return non-nil when STRING is a token this city's table may answer for.
MAP is the city's prefix -> store map and STRING the CAPF token.  A nil
MAP answers nil before any prefix or store is consulted: the cold-map
path has already started the one asynchronous map fill.

A hyphenated STRING is an id attempt: the text before its first hyphen
must be one of the map's real prefixes, so an unknown `zz-' token never
starts a city-wide lookup (REQ-006).  A bare STRING passes when some map
prefix starts with it (a known prefix still being typed).  Otherwise the
token is a title-match attempt and passes only when
`gascity-beads-completion-title-match' is non-nil.

This is scoping, not matching: only the map is read here, never a store,
and a passed token is handed to beads.el unchanged (plan §5)."
  (when (and map (stringp string))
    (let ((prefixes (gascity-beads-eldoc--map-prefixes map)))
      (cond
       ((string-match "-" string)
        (member (substring string 0 (string-match "-" string)) prefixes))
       ((cl-some (lambda (prefix) (string-prefix-p string prefix)) prefixes)
        t)
       (t gascity-beads-completion-title-match)))))

;;; The completion table

(defun gascity-beads-completion--table (issues)
  "Return beads.el's issue table over ISSUES, or nil without the API."
  (and (gascity-beads-completion-prerequisite-ok-p)
       (beads-completion-issue-table-from issues)))

(defun gascity-beads-completion-table ()
  "Return a city-wide completion table over the current buffer's city.
The map comes from `gascity-beads-completion--buffer-map': this buffer's
captured completion scope first, then the eldoc snapshot, so an attach
buffer pinned to an out-of-city worktree still answers for its captured
city and a direct install without the eldoc installer still resolves
its city.  Issues
come from `gascity-beads-completion--issues' (city store and rig stores
merged); beads.el's `beads-completion-issue-table-from' owns the
candidates, properties, metadata, group, and sort (REQ-001, REQ-003).

The returned function delegates `metadata' to beads.el even while cold,
applies `gascity-beads-completion--allowed-string-p' to candidate
actions only, and answers an empty table (`complete-with-action' over
nil) when the gate rejects or beads.el's API is missing.  Issues are
resolved on the first accepted candidate action, after the gate, so a
rejected token starts no store read; the table is rebuilt per
invocation and nothing here waits, falls back synchronously, or sets a
timer (plan §9)."
  (let ((map (gascity-beads-completion--buffer-map))
        (table 'unset))
    (lambda (string pred action)
      (cond
       ((not (gascity-beads-completion-prerequisite-ok-p))
        (complete-with-action action nil string pred))
       ((eq action 'metadata)
        ;; Completion UIs must see beads.el's category, annotation,
        ;; group, and style functions even when no issue is cached yet.
        (funcall (gascity-beads-completion--table nil) string pred action))
       ((not (gascity-beads-completion--allowed-string-p map string))
        (complete-with-action action nil string pred))
       (t
        (when (eq table 'unset)
          (setq table (gascity-beads-completion--table
                       (and map (gascity-beads-completion--issues map)))))
        (if table
            (funcall table string pred action)
          (complete-with-action action nil string pred)))))))

;;; Buffer wiring (plan §10, §11)

;; This is the only buffer-local installation of city-wide bead
;; completion.  It deliberately does not call `beads-completion-mode' or
;; any global completion mode (REQ-011): the table function and the CAPF
;; are installed per buffer, and only in buffers that belong to a city.

(defvar-local gascity-beads-completion--scope nil
  "The city scope this buffer's bead completion answers for.
Captured by `gascity-beads-completion-install' from the install
context (a `gascity-context-scope-key'), never re-derived from the
buffer's `default-directory'.  Nil in buffers gascity does not own.
Permanent local: every view enables its major mode after the factory
installed the wiring, and `kill-all-local-variables' must not lose the
city the buffer was opened for.")
(put 'gascity-beads-completion--scope 'permanent-local t)

(defvar-local gascity-beads-completion--map nil
  "The city map snapshot captured for this buffer, or nil while cold.
Captured by `gascity-beads-completion-install' so a direct install
without the eldoc installer still answers for the buffer's city.  The
eldoc snapshot remains authoritative when it is present and in scope.
Permanent local for the same reason as
`gascity-beads-completion--scope'.")
(put 'gascity-beads-completion--map 'permanent-local t)

(defvar gascity-beads-completion--buffers (make-hash-table :test 'eq :weakness 'key)
  "Weak registry of the buffers the install path wired.
Weakly keyed by buffer, so a killed buffer is forgotten without a
prune pass; `gascity-beads-completion-clear' walks it to unapply the
wiring from the live ones.")

(defun gascity-beads-completion--buffers-go-cold ()
  "Reset every installed buffer's captured map so the next lookup is live.
Runs after `gascity-beads-eldoc-clear-cache' dropped every city map: the
buffer-local `gascity-beads-completion--map' captured at install would
otherwise keep answering from a map the clear discarded (plan §7,
REQ-007).  The captured scope is permanent-local, so `--buffer-map'
falls through to `gascity-beads-completion--map-for-scope' and adopts the
fresh map as soon as the fill lands.  Buffers gascity does not own have
no captured scope and are left alone."
  (maphash
   (lambda (buffer _)
     (when (buffer-live-p buffer)
       (with-current-buffer buffer
         (when gascity-beads-completion--scope
           (setq gascity-beads-completion--map nil)))))
   gascity-beads-completion--buffers))

(defun gascity-beads-completion--map-for-scope (scope)
  "Return the warm city map for SCOPE, or nil while it is cold.
Reads the landed map table directly: this is the captured-city lookup
that must never re-derive a city from a worktree `default-directory'."
  (when scope
    (when-let* ((map (gethash scope gascity-beads-eldoc--maps)))
      (when (gascity-beads-eldoc--map-fetched-at map)
        map))))

(defun gascity-beads-completion--buffer-map (&optional dir)
  "Return the prefix to store map the current buffer completes against.
The buffer's captured completion snapshot is authoritative when its
scope matches the captured city (plan §10); otherwise answer the warm
map of the captured scope, and only then fall back to
`gascity-beads-eldoc--buffer-map' (the installed eldoc snapshot, or the
city map of DIR, defaulting to `default-directory', when neither
install ran).  A worktree `default-directory' therefore never
re-scopes a buffer whose city was captured at install time (REQ-008)."
  (let ((scope gascity-beads-completion--scope)
        (snapshot gascity-beads-completion--map))
    (cond
     ((and snapshot
           (equal (gascity-beads-eldoc--map-scope snapshot) scope))
      snapshot)
     ((gascity-beads-completion--map-for-scope scope))
     (t (gascity-beads-eldoc--buffer-map dir)))))

(defun gascity-beads-completion--apply (buffer)
  "Apply BUFFER's installed completion contract.
Sets the buffer-local `beads-completion-table-function' to
`gascity-beads-completion-table' and adds `beads-completion-at-point'
to the buffer's local `completion-at-point-functions'.  Idempotent, and
a no-op against a beads.el without the indirection.  Binds no key and
touches no keymap.  Returns BUFFER."
  (when (buffer-live-p buffer)
    (require 'beads-completion nil t)
    (with-current-buffer buffer
      (when (boundp 'beads-completion-table-function)
        (setq-local beads-completion-table-function
                    #'gascity-beads-completion-table))
      (when (fboundp 'beads-completion-at-point)
        (add-hook 'completion-at-point-functions
                  #'beads-completion-at-point nil t)))
    buffer))

(defun gascity-beads-completion-install (&optional buffer dir)
  "Install city-wide bead completion in BUFFER for DIR's city.
BUFFER defaults to the current buffer.  DIR is the city context to
capture, defaulting to BUFFER's `default-directory'; it is the city
root for a view and the origin city's root for an attach.  The scope
and this module's own map snapshot are captured now in permanent
buffer locals, so a later major-mode switch, a worktree-pinned attach,
or a changed `default-directory' never re-derives the city (plan §10).

No city context — DIR outside any city tree — installs nothing and
starts no fill, leaving beads.el's own behavior untouched (D8,
REQ-011).  A nil `gascity-beads-completion-enabled' is likewise a
no-op; nothing here calls `beads-completion-mode' or any global mode.
Returns BUFFER when installed, nil otherwise."
  (let ((buffer (or buffer (current-buffer))))
    (when (and (buffer-live-p buffer)
               gascity-beads-completion-enabled)
      (let* ((dir (or dir (buffer-local-value 'default-directory buffer)))
             (city (gascity-context-city-root dir)))
        (when city
          (with-current-buffer buffer
            (setq gascity-beads-completion--scope
                  (gascity-context-scope-key dir))
            (setq gascity-beads-completion--map (gascity-beads-eldoc-map dir))
            (puthash buffer t gascity-beads-completion--buffers)
            (gascity-beads-completion--apply buffer)
            buffer))))))

(defun gascity-beads-completion--reinstall ()
  "Re-apply this buffer's city-wide bead completion after a mode switch.
On `after-change-major-mode-hook', like the eldoc reinstall: every view
enables its major mode AFTER the factory installed the wiring, and the
mode's `kill-all-local-variables' drops the auto buffer-local table
function and the CAPF.  The scope is permanent-local, so it survives to
re-apply from.  Guarded by the enable option; a no-op in buffers
gascity does not own (no captured scope)."
  (when (and gascity-beads-completion-enabled
             gascity-beads-completion--scope)
    (gascity-beads-completion--apply (current-buffer))))

(defun gascity-beads-completion-clear ()
  "Remove the city-wide completion wiring and drop the caches.
Restores beads.el's default `beads-completion-table-function' in every
registered live buffer, removes `beads-completion-at-point' from their
local `completion-at-point-functions', and clears the per-store cache
and the scoped origin table.  It is the escape hatch for a user who
turns `gascity-beads-completion-enabled' off in a running session; it
never enables or disables beads.el's global completion mode."
  (interactive)
  (maphash
   (lambda (buffer _)
     (when (buffer-live-p buffer)
       (with-current-buffer buffer
         (when (boundp 'beads-completion-table-function)
           (setq-local beads-completion-table-function
                       (default-value 'beads-completion-table-function)))
         (when (boundp 'completion-at-point-functions)
           (setq-local
            completion-at-point-functions
            (remq #'beads-completion-at-point
                  completion-at-point-functions))))))
   gascity-beads-completion--buffers)
  (clrhash gascity-beads-completion--buffers)
  (gascity-beads-completion-clear-cache))

;;; Hook registration (plan §10)

;; Every buffer the view factory creates (vui views, tabulated lists,
;; agent/session detail, compose buffers) goes through the one install
;; path; attach buffers are wired by `gascity-terminal--beads-integrate'.
(add-hook 'gascity-view-created-functions #'gascity-beads-completion-install)

;; Major-mode setup must not lose the wiring.
(add-hook 'after-change-major-mode-hook #'gascity-beads-completion--reinstall)

;; A `bd' batch (or a resumed `all') can change every store's bead list;
;; the entries are marked stale and refreshed by the next request.
(add-hook 'gascity-live-invalidate-functions
          #'gascity-beads-completion--invalidate)

;; An explicit clear drops the prefix to store map, so the completion
;; entries it named must not answer from it (plan §7, REQ-007).
(add-hook 'gascity-beads-eldoc-clear-cache-functions
          #'gascity-beads-completion-clear-cache)

;; The install-time snapshot captured the dropped map, so each buffer must
;; fall back to the live table before the fresh fill lands (plan §7).
(add-hook 'gascity-beads-eldoc-clear-cache-functions
          #'gascity-beads-completion--buffers-go-cold)

(provide 'gascity-beads-completion)
;;; gascity-beads-completion.el ends here
