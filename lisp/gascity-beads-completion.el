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
;; (REQ-001, REQ-002, REQ-005).
;;
;; Cache keys include the city scope and the canonical store directory,
;; so a local city and the same directory over TRAMP — and two remote
;; cities on one host — never share candidates (REQ-007).  The same scope
;; is part of the origin table's key, so duplicate ids in different
;; cities cannot overwrite one another's origin.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
;; The be-4jmyf API is a soft dependency: an older installed beads.el
;; must still load this package.  `gascity-beads-completion-prerequisite-ok-p'
;; makes the missing API visible at runtime (REQ-010).
(require 'beads-completion nil t)
(require 'gascity-context)
(require 'gascity-domain)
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
completion behavior; `--brief' keeps the payload small because
completion needs only id, title, status, priority, and issue type.")

(defun gascity-beads-completion--expired-p (entry)
  "Return non-nil when ENTRY is past `gascity-beads-completion-ttl'."
  (when-let* ((fetched (gascity-beads-completion--entry-fetched-at entry)))
    (> (- (float-time) fetched) gascity-beads-completion-ttl)))

(defun gascity-beads-completion--too-soon-p (entry)
  "Return non-nil when ENTRY's last failure is too recent for a retry."
  (let ((failed (gascity-beads-completion--entry-failed-at entry)))
    (and failed
         (> failed 0)
         (< (- (float-time) failed) gascity-beads-completion-retry-delay))))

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
The map comes from `gascity-beads-eldoc--buffer-map', the same snapshot
rule the eldoc installer and `C-c b' use, so an attach buffer pinned to
an out-of-city worktree still answers for its captured city.  Issues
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
  (let ((map (gascity-beads-eldoc--buffer-map))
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

(provide 'gascity-beads-completion)
;;; gascity-beads-completion.el ends here
