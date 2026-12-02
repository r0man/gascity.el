;;; gascity-beads-completion-test.el --- Tests for bead completion foundation -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; This file is part of gascity.el.

;;; Commentary:

;; WI-1 of the city-wide bead completion plan (plan §1-4, §6, §8): the
;; be-4jmyf prerequisite, the per-`(scope, store)' cache, the single-flight
;; asynchronous read, the city-store-first store order, the merge and its
;; scoped origin table, and the no-synchronous-spawn invariant.
;;
;; The store boundary is stubbed: `gascity-store-fetch' and
;; `gascity-store-get' are replaced per test so callbacks are fired by hand
;; and no live city or `bd' is ever touched.  The prefix gate, the
;; completion table, buffer wiring, and invalidation hooks belong to later
;; work items and are not exercised here.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'gascity)
(require 'gascity-test-helpers)

;;; Fixtures

(defun gascity-beads-completion-test--map (&optional scope)
  "Return a warm city map for SCOPE (default \"test-scope\")."
  (gascity-beads-eldoc--map-create
   :scope (or scope "test-scope")
   :city "/test-city/"
   :fetched-at 1.0))

(defun gascity-beads-completion-test--issue (id title &optional status priority)
  "Return a decoded `beads-issue' with ID, TITLE, STATUS and PRIORITY."
  (beads-from-json
   'beads-issue
   `((id . ,id)
     (title . ,title)
     (status . ,(or status "open"))
     (priority . ,(or priority 2)))))

(defun gascity-beads-completion-test--entry (scope store issues
                                                   &optional fetched-at)
  "Return a cache entry for SCOPE and STORE holding ISSUES.
FETCHED-AT defaults to now; the entry's `store-at' matches it."
  (gascity-beads-completion--entry-create
   :scope scope
   :store (gascity-remote-canonical-dir store)
   :issues issues
   :fetched-at (or fetched-at (float-time))
   :store-at (or fetched-at 0)))

(defun gascity-beads-completion-test--put (entry)
  "Install ENTRY in the completion cache and return it."
  (puthash (cons (gascity-beads-completion--entry-scope entry)
                 (gascity-beads-completion--entry-store entry))
           entry
           gascity-beads-completion--entries)
  entry)

(defun gascity-beads-completion-test--ids (issues)
  "Return the ids of ISSUES, decoded or not."
  (mapcar (lambda (issue)
            (if (eieio-object-p issue) (oref issue id) issue))
          issues))

(defmacro gascity-beads-completion-test--with-store (stores fetches
                                                            &rest body)
  "Run BODY with STORES as the city's store list and FETCHES recording reads.
STORES is an expression evaluating to a list of store directories.
FETCHES names a variable that collects each `gascity-store-fetch'
call as (ARGS CALLBACK ERRBACK DIR)."
  (declare (indent 2))
  `(let ((,fetches nil))
     (cl-letf (((symbol-function 'gascity-beads-completion--stores)
                (lambda (_map) ,stores))
               ;; A faithful store snapshot: a recorded read is pending, so
               ;; the offline reconciliation does not mistake it for a read
               ;; the host never answered.
               ((symbol-function 'gascity-store-get)
                (lambda (&rest _)
                  (and ,fetches (list :pending t :updated-at 0))))
               ((symbol-function 'gascity-store-fetch)
                (lambda (args callback &optional errback &rest plist)
                  (push (list args callback errback (plist-get plist :dir))
                        ,fetches)
                  nil)))
       ,@body)))

;;; Prerequisite

(ert-deftest gascity-test-beads-completion-prerequisite ()
  "The build's beads.el carries the be-4jmyf completion API (REQ-010)."
  (should (gascity-beads-completion-prerequisite-ok-p))
  (should (fboundp 'beads-completion-issue-table-from))
  (should (boundp 'beads-completion-table-function)))

;;; Store enumeration

(ert-deftest gascity-test-beads-completion-stores-city-first-and-dedup ()
  "The city store comes first and canonical duplicates collapse.
The map's HQ row already names the city store; the resolved city store
must not appear twice (plan §4)."
  (let ((map (gascity-beads-eldoc--map-create
              :scope "s"
              :city "/test-city/"
              :fetched-at 1.0
              :stores '(("aa" . "/store/city/")
                        ("bb" . "/store/rig/")
                        ("cc" . "/store/rig/")))))
    (cl-letf (((symbol-function 'gascity-beads--city-store)
               (lambda (_dir) "/store/city/")))
      (should (equal (gascity-beads-completion--stores map)
                     (list (gascity-remote-canonical-dir "/store/city/")
                           (gascity-remote-canonical-dir "/store/rig/")))))))

(ert-deftest gascity-test-beads-completion-stores-cold-map ()
  "A cold map enumerates nothing and consults no store or city root."
  (cl-letf (((symbol-function 'gascity-beads--city-store)
             (lambda (_dir) (error "cold map resolved a city store")))
            ((symbol-function 'gascity-store-fetch)
             (lambda (&rest _) (error "cold map started a read"))))
    (should-not (gascity-beads-completion--stores nil))
    (should-not (gascity-beads-completion--stores
                 (gascity-beads-eldoc--map-create
                  :scope "s" :city "/test-city/")))
    (should-not (gascity-beads-completion--prepare nil))
    (should-not (gascity-beads-completion--issues nil))))

;;; Cache, TTL, single flight

(ert-deftest gascity-test-beads-completion-cache-ttl-single-flight ()
  "A cache entry refreshes once when expired and never concurrently.
The old issues keep serving while the one refresh is in flight
(REQ-005)."
  (gascity-beads-completion-clear-cache)
  (let* ((scope "test-scope")
         (store (gascity-remote-canonical-dir "/store/city/"))
         (old (- (float-time) (+ gascity-beads-completion-ttl 10)))
         (map (gascity-beads-completion-test--map scope)))
    (gascity-beads-completion-test--put
     (gascity-beads-completion-test--entry
      scope store (list (gascity-beads-completion-test--issue "aa-1" "Kept"))
      old))
    (gascity-beads-completion-test--with-store (list store) fetches
      (should (equal (gascity-beads-completion-test--ids
                      (gascity-beads-completion--issues map))
                     '("aa-1")))
      (should (= 1 (length fetches)))
      (should (equal (nth 0 (car fetches)) gascity-beads-completion--args))
      (should (equal (nth 3 (car fetches)) store))
      ;; A second request while the first is in flight starts no read and
      ;; still serves the last good issues.
      (should (equal (gascity-beads-completion-test--ids
                      (gascity-beads-completion--issues map))
                     '("aa-1")))
      (should (= 1 (length fetches))))))

(ert-deftest gascity-test-beads-completion-cold-entry-reads-once ()
  "A cold entry starts exactly one read across repeated requests."
  (gascity-beads-completion-clear-cache)
  (let ((map (gascity-beads-completion-test--map))
        (store (gascity-remote-canonical-dir "/store/city/")))
    (gascity-beads-completion-test--with-store (list store) fetches
      (should-not (gascity-beads-completion--issues map))
      (should-not (gascity-beads-completion--issues map))
      (should (= 1 (length fetches))))))

(ert-deftest gascity-test-beads-completion-land-decodes-and-stamps ()
  "A landed payload decodes into issues and remembers the snapshot time."
  (gascity-beads-completion-clear-cache)
  (let* ((store (gascity-remote-canonical-dir "/store/city/"))
         (entry (gascity-beads-completion-test--put
                 (gascity-beads-completion--entry-create
                  :scope "s" :store store :fetching t)))
         (payload '((issues . [((id . "aa-1") (title . "One")
                               (status . "open") (priority . 2))]))))
    (cl-letf (((symbol-function 'gascity-store-get)
               (lambda (&rest _) (list :updated-at 42.0 :data payload))))
      (gascity-beads-completion--land entry payload))
    (should (equal (gascity-beads-completion-test--ids
                    (gascity-beads-completion--entry-issues entry))
                   '("aa-1")))
    (should (equal (oref (car (gascity-beads-completion--entry-issues entry))
                         title)
                   "One"))
    (should (= (gascity-beads-completion--entry-store-at entry) 42.0))
    (should (gascity-beads-completion--entry-fetched-at entry))
    (should-not (gascity-beads-completion--entry-fetching entry))
    (should-not (gascity-beads-completion--entry-stale entry))))

(ert-deftest gascity-test-beads-completion-failure-keeps-last-good ()
  "A failed read keeps the last good issues and blocks an early retry.
Another store is unaffected because its own entry is independent
(REQ-001, REQ-005)."
  (gascity-beads-completion-clear-cache)
  (let* ((scope "test-scope")
         (store (gascity-remote-canonical-dir "/store/city/"))
         (old (- (float-time) (+ gascity-beads-completion-ttl 10)))
         (entry (gascity-beads-completion-test--put
                 (gascity-beads-completion-test--entry
                  scope store
                  (list (gascity-beads-completion-test--issue "aa-1" "Kept"))
                  old)))
         (map (gascity-beads-completion-test--map scope)))
    (setf (gascity-beads-completion--entry-stale entry) t)
    (gascity-beads-completion-test--with-store (list store) fetches
      (should (equal (gascity-beads-completion-test--ids
                      (gascity-beads-completion--issues map))
                     '("aa-1")))
      (should (= 1 (length fetches)))
      (funcall (nth 2 (car fetches)) "bd exploded")
      (should (gascity-beads-completion--entry-failed-at entry))
      (should-not (gascity-beads-completion--entry-fetching entry))
      (should (equal (gascity-beads-completion-test--ids
                      (gascity-beads-completion--entry-issues entry))
                     '("aa-1")))
      ;; Still stale, but the retry delay forbids a second read.
      (should (equal (gascity-beads-completion-test--ids
                      (gascity-beads-completion--issues map))
                     '("aa-1")))
      (should (= 1 (length fetches))))))

(ert-deftest gascity-test-beads-completion-adopts-newer-snapshot ()
  "A read another consumer already landed is adopted, not repeated."
  (gascity-beads-completion-clear-cache)
  (let* ((scope "test-scope")
         (store (gascity-remote-canonical-dir "/store/city/"))
         (entry (gascity-beads-completion-test--put
                 (gascity-beads-completion-test--entry
                  scope store
                  (list (gascity-beads-completion-test--issue "old-1" "Old"))
                  5.0)))
         (payload '((issues . [((id . "new-1") (title . "New"))])))
         (map (gascity-beads-completion-test--map scope))
         fetches)
    (cl-letf (((symbol-function 'gascity-beads-completion--stores)
               (lambda (_map) (list store)))
              ((symbol-function 'gascity-store-get)
               (lambda (&rest _)
                 (list :updated-at 10.0 :fetched-at 10.0
                       :pending nil :data payload)))
              ((symbol-function 'gascity-store-fetch)
               (lambda (&rest _) (push 'read fetches) nil)))
      (should (equal (gascity-beads-completion-test--ids
                      (gascity-beads-completion--issues map))
                     '("new-1"))))
    (should-not fetches)
    (should (= (gascity-beads-completion--entry-store-at entry) 10.0))))

(ert-deftest gascity-test-beads-completion-offline-reconcile ()
  "An entry stuck in `fetching' after an offline re-queue is failed.
The store never calls back for an unreachable host, so the snapshot —
not only the callback — is authoritative (plan §6)."
  (gascity-beads-completion-clear-cache)
  (let* ((scope "test-scope")
         (store (gascity-remote-canonical-dir "/store/city/"))
         (old (- (float-time) (+ gascity-beads-completion-ttl 10)))
         (entry (gascity-beads-completion-test--put
                 (gascity-beads-completion--entry-create
                  :scope scope :store store
                  :issues (list (gascity-beads-completion-test--issue
                                 "aa-1" "Kept"))
                  :fetched-at old :store-at old :fetching t)))
         (map (gascity-beads-completion-test--map scope))
         fetches)
    (cl-letf (((symbol-function 'gascity-beads-completion--stores)
               (lambda (_map) (list store)))
              ((symbol-function 'gascity-store-get)
               (lambda (&rest _) (list :updated-at 0 :pending nil)))
              ((symbol-function 'gascity-store-fetch)
               (lambda (&rest _) (push 'read fetches) nil)))
      (gascity-beads-completion--prepare map))
    (should-not (gascity-beads-completion--entry-fetching entry))
    (should (gascity-beads-completion--entry-failed-at entry))
    (should (equal (gascity-beads-completion-test--ids
                    (gascity-beads-completion--entry-issues entry))
                   '("aa-1")))
    ;; The just-recorded failure blocks the refresh this pass would
    ;; otherwise have started (the entry is expired).
    (should-not fetches)))

;;; Merge and origins

(ert-deftest gascity-test-beads-completion-merge-city-first ()
  "The first issue per id wins in store order; bad ids are dropped."
  (gascity-beads-completion-clear-cache)
  (let* ((city (gascity-beads-completion-test--entry
                "s" "/store/city/"
                (list (gascity-beads-completion-test--issue "aa-1" "City one")
                      (gascity-beads-completion-test--issue "aa-2" "City two"))))
         (rig (gascity-beads-completion-test--entry
               "s" "/store/rig/"
               (list (gascity-beads-completion-test--issue "aa-1" "Rig one")
                     (gascity-beads-completion-test--issue "bb-9" "Rig nine")
                     (gascity-beads-completion-test--issue "" "No id")
                     (gascity-beads-completion-test--issue nil "Nil id"))))
         (pairs (gascity-beads-completion--merge (list city rig))))
    (should (equal (gascity-beads-completion-test--ids
                    (mapcar #'car pairs))
                   '("aa-1" "aa-2" "bb-9")))
    (should (equal (oref (car (car pairs)) title) "City one"))
    (should (equal (cdr (car pairs))
                   (gascity-remote-canonical-dir "/store/city/")))))

(ert-deftest gascity-test-beads-completion-origins-are-scoped ()
  "Origins are keyed by both scope and id, so cities cannot collide."
  (gascity-beads-completion-clear-cache)
  (let* ((city (gascity-remote-canonical-dir "/store/city/"))
         (one "scope-one")
         (two "scope-two")
         (map-one (gascity-beads-completion-test--map one))
         (map-two (gascity-beads-completion-test--map two)))
    (gascity-beads-completion-test--put
     (gascity-beads-completion-test--entry
      one city (list (gascity-beads-completion-test--issue "aa-1" "One"))))
    (gascity-beads-completion-test--put
     (gascity-beads-completion-test--entry
      two city (list (gascity-beads-completion-test--issue "aa-1" "Two"))))
    (gascity-beads-completion-test--with-store (list city) _fetches
      (should (equal (gascity-beads-completion-test--ids
                      (gascity-beads-completion--issues map-one))
                     '("aa-1")))
      (should (equal (gascity-beads-completion-test--ids
                      (gascity-beads-completion--issues map-two))
                     '("aa-1"))))
    (should (equal (gethash (cons one "aa-1")
                            gascity-beads-completion--origins)
                   city))
    (should (equal (gethash (cons two "aa-1")
                            gascity-beads-completion--origins)
                   city))))

(ert-deftest gascity-test-beads-completion-clear-cache ()
  "The clear path drops both the entry table and the origin table."
  (gascity-beads-completion-clear-cache)
  (gascity-beads-completion-test--put
   (gascity-beads-completion-test--entry
    "s" "/store/city/"
    (list (gascity-beads-completion-test--issue "aa-1" "One"))))
  (puthash (cons "s" "aa-1") "/store/city/"
           gascity-beads-completion--origins)
  (should (> (hash-table-count gascity-beads-completion--entries) 0))
  (should (> (hash-table-count gascity-beads-completion--origins) 0))
  (gascity-beads-completion-clear-cache)
  (should (= 0 (hash-table-count gascity-beads-completion--entries)))
  (should (= 0 (hash-table-count gascity-beads-completion--origins))))

;;; Non-blocking

(ert-deftest gascity-test-beads-completion-no-synchronous-spawn ()
  "Completion reads never call the synchronous gc boundary.
Only `gascity-store-fetch' may schedule a read (REQ-005, plan §6)."
  (gascity-beads-completion-clear-cache)
  (let ((map (gascity-beads-completion-test--map))
        (store (gascity-remote-canonical-dir "/store/city/"))
        sync-calls)
    (cl-letf (((symbol-function 'gascity-reader-read)
               (lambda (&rest _) (push 'reader-read sync-calls) nil))
              ((symbol-function 'process-file)
               (lambda (&rest _) (push 'process-file sync-calls) nil))
              ((symbol-function 'gascity-beads-completion--stores)
               (lambda (_map) (list store)))
              ((symbol-function 'gascity-store-get)
               (lambda (&rest _) nil))
              ((symbol-function 'gascity-store-fetch)
               (lambda (&rest _) nil)))
      (gascity-beads-completion--issues map)
      (should-not sync-calls))))

;;; gascity-beads-completion-test.el ends here
