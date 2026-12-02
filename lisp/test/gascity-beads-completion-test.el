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
;; and no live city or `bd' is ever touched.  WI-2 adds the allowed-prefix
;; gate and the completion table (plan §5, §9); WI-3 adds the buffer and
;; terminal install path and the clear/disable escape hatch (plan §10,
;; §11); WI-4 adds the live-invalidation and clear hooks, the bounded
;; refill interval, and the remote isolation proof (plan §6, §7, §11).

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

(defun gascity-beads-completion-test--map-with-prefixes (&rest prefixes)
  "Return a warm city map whose real prefixes are PREFIXES."
  (gascity-beads-eldoc--map-create
   :scope "test-scope"
   :city "/test-city/"
   :fetched-at 1.0
   :prefixes prefixes))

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

;;; Live invalidation and remote isolation (plan §6, §7, §11)

(ert-deftest gascity-test-beads-completion-live-hooks-registered ()
  "The module registers on the live and clear-cache hooks (plan §7).
Invalidation is event-driven; there is no timer and no poll."
  (should (memq #'gascity-beads-completion--invalidate
                gascity-live-invalidate-functions))
  (should (memq #'gascity-beads-completion-clear-cache
                gascity-beads-eldoc-clear-cache-functions)))

(ert-deftest gascity-test-beads-completion-live-invalidation-marks-stale ()
  "A `bd' batch marks the city's entries stale, other kinds do not.
The stale entry keeps serving; its refresh waits for
`gascity-beads-completion-refill-min-interval' and then runs exactly
once (plan §7, REQ-005)."
  (gascity-beads-completion-clear-cache)
  (let* ((city (gascity-beads-completion-test--make-city))
         (other-city (gascity-beads-completion-test--make-city))
         (store (gascity-remote-canonical-dir (concat city "store/")))
         (entry (gascity-beads-completion-test--put
                 (gascity-beads-completion-test--entry
                  city store
                  (list (gascity-beads-completion-test--issue "aa-1" "One")))))
         (other (gascity-beads-completion-test--put
                 (gascity-beads-completion-test--entry
                  other-city store
                  (list (gascity-beads-completion-test--issue "bb-1" "Two"))))))
    (unwind-protect
        (progn
          (gascity-beads-completion--invalidate
           city '(session agent) '("session.woke"))
          (should-not (gascity-beads-completion--entry-stale entry))
          (gascity-beads-completion--invalidate city '(bd) '("bead.updated"))
          (should (gascity-beads-completion--entry-stale entry))
          (should-not (gascity-beads-completion--entry-stale other))
          (gascity-beads-completion--invalidate other-city 'all)
          (should (gascity-beads-completion--entry-stale other))
          ;; The just-fetched entry is not re-read immediately.
          (let ((map (gascity-beads-completion-test--map city)))
            (gascity-beads-completion-test--with-store (list store) fetches
              (should (equal (gascity-beads-completion-test--ids
                              (gascity-beads-completion--issues map))
                             '("aa-1")))
              (should-not fetches)
              ;; Past the interval, the next request starts one read; a
              ;; second request while it is in flight starts none.
              (setf (gascity-beads-completion--entry-fetched-at entry)
                    (- (float-time)
                       (+ gascity-beads-completion-refill-min-interval 1)))
              (should (equal (gascity-beads-completion-test--ids
                              (gascity-beads-completion--issues map))
                             '("aa-1")))
              (should (= 1 (length fetches)))
              (gascity-beads-completion--issues map)
              (should (= 1 (length fetches))))))
      (delete-directory city t)
      (delete-directory other-city t))))

(ert-deftest gascity-test-beads-completion-eldoc-clear-drops-entries ()
  "An explicit prefix-map clear drops the completion cache (plan §7).
Nothing may answer from a map the clear dropped (REQ-007)."
  (gascity-beads-completion-clear-cache)
  (gascity-beads-completion-test--put
   (gascity-beads-completion-test--entry
    "s" "/store/city/"
    (list (gascity-beads-completion-test--issue "aa-1" "One"))))
  (puthash (cons "s" "aa-1") "/store/city/"
           gascity-beads-completion--origins)
  (gascity-beads-eldoc-clear-cache)
  (should (= 0 (hash-table-count gascity-beads-completion--entries)))
  (should (= 0 (hash-table-count gascity-beads-completion--origins))))

(ert-deftest gascity-test-beads-completion-eldoc-clear-resets-buffer-map ()
  "An explicit clear makes completion adopt the fresh map (plan §7, REQ-007).
The install-time snapshot captured the dropped map, so without a cold reset
the removed rig's `aa' prefix would keep triggering and the new rig's `bb'
prefix would never trigger once the fresh fill lands."
  (gascity-beads-completion-test--with-wiring
    (let* ((city (gascity-beads-completion-test--make-city))
           (scope (gascity-context-city-root city))
           (old (gascity-beads-eldoc--map-create
                 :scope scope :city city :fetched-at (float-time)
                 :prefixes '("aa") :stores '(("aa" . "/store/old-rig/"))))
           (new (gascity-beads-eldoc--map-create
                 :scope scope :city city :fetched-at (float-time)
                 :prefixes '("bb") :stores '(("bb" . "/store/new-rig/")))))
      (unwind-protect
          (cl-letf (((symbol-function 'gascity-store-fetch)
                     (lambda (&rest _) nil)))
            (puthash scope old gascity-beads-eldoc--maps)
            (with-temp-buffer
              (setq default-directory city)
              (gascity-beads-eldoc-install (current-buffer))
              (gascity-beads-completion-install (current-buffer))
              (should (eq (gascity-beads-completion--buffer-map) old))
              (gascity-beads-eldoc-clear-cache)
              ;; The fresh `gc rig list' fill landing:
              (puthash scope new gascity-beads-eldoc--maps)
              (gascity-beads-eldoc--reapply-buffers scope)
              (should (eq (gascity-beads-completion--buffer-map) new))
              (should-not (gascity-beads-completion--allowed-string-p
                           (gascity-beads-completion--buffer-map) "aa-1"))
              (should (gascity-beads-completion--allowed-string-p
                       (gascity-beads-completion--buffer-map) "bb-1"))))
        (remhash scope gascity-beads-eldoc--maps)
        (delete-directory city t)))))

(ert-deftest gascity-test-beads-completion-remote-isolation ()
  "A local and a remote scope never share entries or origins (REQ-007).
The same directory under two remote cities on one host is separate too,
and a local store spelling is not its TRAMP spelling (plan §11)."
  (gascity-beads-completion-clear-cache)
  (gascity-test-with-mock-remote
    (let* ((local (gascity-beads-completion-test--make-city))
           (other-local (gascity-beads-completion-test--make-city))
           (remote (concat "/mock::" local))
           (other (concat "/mock::" other-local))
           (store (concat local "store/"))
           (remote-store (concat "/mock::" store))
           (map-local (gascity-beads-completion-test--map local))
           (map-remote (gascity-beads-completion-test--map remote))
           (map-other (gascity-beads-completion-test--map other)))
      (unwind-protect
          (progn
            ;; Both the scope and the canonical store participate.
            (should-not (equal (gascity-beads-completion--key local store)
                               (gascity-beads-completion--key remote store)))
            (should-not (equal (gascity-beads-completion--key remote store)
                               (gascity-beads-completion--key other store)))
            (should-not (equal (gascity-beads-completion--key local store)
                               (gascity-beads-completion--key
                                local remote-store)))
            (gascity-beads-completion-test--put
             (gascity-beads-completion-test--entry
              local store
              (list (gascity-beads-completion-test--issue "aa-1" "Local"))))
            (gascity-beads-completion-test--put
             (gascity-beads-completion-test--entry
              remote remote-store
              (list (gascity-beads-completion-test--issue "aa-1" "Remote"))))
            (gascity-beads-completion-test--with-store (list store) _fetches
              (should (equal (gascity-beads-completion-test--ids
                              (gascity-beads-completion--issues map-local))
                             '("aa-1"))))
            (gascity-beads-completion-test--with-store (list remote-store) _fetches
              (should (equal (gascity-beads-completion-test--ids
                              (gascity-beads-completion--issues map-remote))
                             '("aa-1"))))
            (should (= 2 (hash-table-count
                          gascity-beads-completion--entries)))
            (should (equal (gethash (cons local "aa-1")
                                    gascity-beads-completion--origins)
                           (gascity-remote-canonical-dir store)))
            (should (equal (gethash (cons remote "aa-1")
                                    gascity-beads-completion--origins)
                           (gascity-remote-canonical-dir remote-store)))
            (should-not (equal (gethash (cons local "aa-1")
                                        gascity-beads-completion--origins)
                               (gethash (cons remote "aa-1")
                                        gascity-beads-completion--origins)))
            ;; A third scope on the same host stays separate as well.
            (gascity-beads-completion-test--put
             (gascity-beads-completion-test--entry
              other remote-store
              (list (gascity-beads-completion-test--issue "aa-1" "Other"))))
            (gascity-beads-completion-test--with-store (list remote-store) _fetches
              (gascity-beads-completion--issues map-other))
            (should (= 3 (hash-table-count
                          gascity-beads-completion--entries)))
            (should (= 3 (hash-table-count
                          gascity-beads-completion--origins))))
        (delete-directory local t)
        (delete-directory other-local t)))))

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

;;; Prefix gate and completion table (plan §5, §9)

(ert-deftest gascity-test-beads-completion-prefix-gate ()
  "Only known id prefixes and documented title words pass (REQ-006, §5)."
  (let ((map (gascity-beads-completion-test--map-with-prefixes "aa" "bb")))
    ;; A hyphenated token passes for a real prefix and only for one.
    (should (gascity-beads-completion--allowed-string-p map "aa-1"))
    (should (gascity-beads-completion--allowed-string-p map "bb-"))
    (should-not (gascity-beads-completion--allowed-string-p map "zz-1"))
    (should-not (gascity-beads-completion--allowed-string-p map "-aa"))
    ;; A bare token passes while it is still a prefix of a known prefix.
    (should (gascity-beads-completion--allowed-string-p map "a"))
    (should (gascity-beads-completion--allowed-string-p map "bb"))
    (let ((gascity-beads-completion-title-match nil))
      ;; A bare non-prefix is a title attempt: rejected when disabled.
      (should-not (gascity-beads-completion--allowed-string-p map "c"))
      (should-not (gascity-beads-completion--allowed-string-p map "widget")))
    ;; With the default option a bare title word passes to beads.el.
    (should (gascity-beads-completion--allowed-string-p map "widget"))
    ;; No map, no answer, regardless of the token.
    (should-not (gascity-beads-completion--allowed-string-p nil "aa-1"))))

(ert-deftest gascity-test-beads-completion-table-gates-before-reading ()
  "A rejected token yields an empty table and starts no store read.
An accepted one answers from the merged cache without a second read
(plan §5, verification 6)."
  (gascity-beads-completion-clear-cache)
  (let* ((scope "test-scope")
         (store (gascity-remote-canonical-dir "/store/city/"))
         (map (gascity-beads-completion-test--map-with-prefixes "aa" "bb")))
    (gascity-beads-completion-test--put
     (gascity-beads-completion-test--entry
      scope store (list (gascity-beads-completion-test--issue "aa-1" "One"))))
    (gascity-beads-completion-test--with-store (list store) fetches
      (cl-letf (((symbol-function 'gascity-beads-eldoc--buffer-map)
                 (lambda (&optional _) map)))
        (let ((table (gascity-beads-completion-table)))
          ;; Unknown hyphenated prefix: empty, and no read was scheduled.
          (should-not (all-completions "zz-1" table))
          (should-not (all-completions "cc" table))
          (should-not fetches)
          ;; Known prefix and partial prefix answer from the fresh cache.
          (should (equal (all-completions "aa" table) '("aa-1")))
          (should (equal (all-completions "a" table) '("aa-1")))
          (should-not fetches))))))

(ert-deftest gascity-test-beads-completion-table-metadata-cold ()
  "Metadata is beads.el's even with a cold map, and reads nothing (§9)."
  (let (calls)
    (cl-letf (((symbol-function 'gascity-beads-eldoc--buffer-map)
               (lambda (&optional _) nil))
              ((symbol-function 'gascity-beads-completion--issues)
               (lambda (_map) (push 'issues calls) nil))
              ((symbol-function 'gascity-store-fetch)
               (lambda (&rest _) (push 'read calls) nil))
              ((symbol-function 'gascity-beads-eldoc-map)
               (lambda (&optional _) (push 'fill calls) nil)))
      (let ((table (gascity-beads-completion-table)))
        ;; The category and its functions are delegated unchanged.
        (let ((meta (completion-metadata "" table nil))
              (expected (completion-metadata
                         "" (beads-completion-issue-table-from nil) nil)))
          (should (eq (alist-get 'category meta) 'beads-issue))
          (should (functionp (alist-get 'annotation-function meta)))
          (should (functionp (alist-get 'group-function meta)))
          (should (equal meta expected)))
        ;; No candidate is offered and no store read is started.
        (should-not (all-completions "aa" table))
        (should-not calls)))))

(ert-deftest gascity-test-beads-completion-table-title-match ()
  "A bare title word reaches beads.el's title matcher when enabled (§5)."
  (gascity-beads-completion-clear-cache)
  (let* ((scope "test-scope")
         (store (gascity-remote-canonical-dir "/store/city/"))
         (map (gascity-beads-completion-test--map-with-prefixes "aa")))
    (gascity-beads-completion-test--put
     (gascity-beads-completion-test--entry
      scope store (list (gascity-beads-completion-test--issue "aa-1" "Widget"))))
    (gascity-beads-completion-test--with-store (list store) _fetches
      (cl-letf (((symbol-function 'gascity-beads-eldoc--buffer-map)
                 (lambda (&optional _) map)))
        ;; beads.el's style owns the title match; gascity only scopes.
        (let ((completion-styles '(beads-issue-title)))
          (should (member "aa-1"
                          (completion-all-completions
                           "Widget" (gascity-beads-completion-table) nil
                           (length "Widget")))))
        ;; With the option nil a bare title word is rejected outright.
        (let ((gascity-beads-completion-title-match nil))
          (should-not (all-completions
                       "Widget" (gascity-beads-completion-table))))))))

(ert-deftest gascity-test-beads-completion-table-no-synchronous-spawn ()
  "Building and invoking the table never calls the synchronous boundary.
Only `gascity-store-fetch' may schedule a read (plan §6, §9)."
  (gascity-beads-completion-clear-cache)
  (let* ((store (gascity-remote-canonical-dir "/store/city/"))
         (map (gascity-beads-completion-test--map-with-prefixes "aa"))
         sync-calls)
    (gascity-beads-completion-test--with-store (list store) _fetches
      (cl-letf (((symbol-function 'gascity-reader-read)
                 (lambda (&rest _) (push 'reader-read sync-calls) nil))
                ((symbol-function 'process-file)
                 (lambda (&rest _) (push 'process-file sync-calls) nil))
                ((symbol-function 'gascity-beads-eldoc--buffer-map)
                 (lambda (&optional _) map)))
        (let ((table (gascity-beads-completion-table)))
          (funcall table "" nil 'metadata)
          (all-completions "aa" table)
          (should-not sync-calls))))))

;;; Buffer wiring and clear (plan §10, §11)

(defun gascity-beads-completion-test--make-city ()
  "Create a temporary city directory and return it, with a trailing slash."
  (let ((dir (file-name-as-directory
              (make-temp-file "gascity-completion-city" t))))
    (with-temp-file (expand-file-name "city.toml" dir)
      (insert ""))
    dir))

(defun gascity-beads-completion-test--warm-city-map (city)
  "Return a warm map scoped to CITY with one `aa' prefix."
  (gascity-beads-eldoc--map-create
   :scope (gascity-context-city-root city)
   :city city
   :fetched-at (float-time)
   :prefixes '("aa")
   :stores '(("aa" . "/store/rig/"))))

(defmacro gascity-beads-completion-test--with-wiring (&rest body)
  "Run BODY with an empty wiring registry and a clean cache."
  (declare (indent 0))
  `(progn
     (gascity-beads-completion-clear-cache)
     (clrhash gascity-beads-completion--buffers)
     (unwind-protect
         (progn ,@body)
       (gascity-beads-completion-clear-cache)
       (clrhash gascity-beads-completion--buffers))))

(ert-deftest gascity-test-beads-completion-install-wires-buffer ()
  "Install sets the buffer-local table function and CAPF, no global mode.
The captured city scope and map survive a worktree `default-directory',
and the buffer joins the weak registry (plan §10, REQ-004, REQ-011)."
  (require 'beads-completion nil t)
  (skip-unless (and (boundp 'beads-completion-table-function)
                    (fboundp 'beads-completion-at-point)))
  (let ((city (gascity-beads-completion-test--make-city)))
    (unwind-protect
        (gascity-beads-completion-test--with-wiring
          (let ((map (gascity-beads-completion-test--warm-city-map city))
                (global-mode (default-value 'beads-completion-mode)))
            (cl-letf (((symbol-function 'gascity-beads-eldoc-map)
                       (lambda (&optional dir)
                         (unless (equal dir city)
                           (error "fill asked for %S, not the city" dir))
                         map))
                      ((symbol-function 'beads-completion-mode)
                       (lambda (&rest _)
                         (error "install enabled a global completion mode"))))
              (with-temp-buffer
                (setq default-directory city)
                (should (eq (gascity-beads-completion-install
                             (current-buffer))
                            (current-buffer)))
                (should (eq beads-completion-table-function
                            #'gascity-beads-completion-table))
                (should (memq #'beads-completion-at-point
                              completion-at-point-functions))
                (should (eq gascity-beads-completion--map map))
                (should (equal gascity-beads-completion--scope
                               (gascity-context-city-root city)))
                (should (gethash (current-buffer)
                                 gascity-beads-completion--buffers))
                (should (eq (default-value 'beads-completion-mode)
                            global-mode))))))
      (delete-directory city t))))

(ert-deftest gascity-test-beads-completion-install-survives-major-mode ()
  "A major-mode switch re-applies the table function and CAPF (plan §10).
The factory installs before the mode runs, and the mode's
`kill-all-local-variables' drops the auto buffer-local table function;
`after-change-major-mode-hook' repairs both from the permanent scope."
  (require 'beads-completion nil t)
  (skip-unless (and (boundp 'beads-completion-table-function)
                    (fboundp 'beads-completion-at-point)))
  (let ((city (gascity-beads-completion-test--make-city)))
    (unwind-protect
        (gascity-beads-completion-test--with-wiring
          (let ((map (gascity-beads-completion-test--warm-city-map city)))
            (cl-letf (((symbol-function 'gascity-beads-eldoc-map)
                       (lambda (&optional _dir) map)))
              (with-temp-buffer
                (setq default-directory city)
                (gascity-beads-completion-install (current-buffer))
                (text-mode)
                (should (equal gascity-beads-completion--scope
                               (gascity-context-city-root city)))
                (should (eq gascity-beads-completion--map map))
                (should (eq beads-completion-table-function
                            #'gascity-beads-completion-table))
                (should (memq #'beads-completion-at-point
                              completion-at-point-functions))))))
      (delete-directory city t))))

(ert-deftest gascity-test-beads-completion-install-captures-own-map ()
  "A direct install answers from its captured map, not the worktree directory.
No eldoc installer runs here, and `default-directory' sits outside every
city tree; the table must still use the completion module's own snapshot
(plan §10, REQ-004)."
  (gascity-beads-completion-test--with-wiring
    (let* ((city (gascity-beads-completion-test--make-city))
           (worktree (file-name-as-directory
                      (make-temp-file "gascity-completion-worktree" t)))
           (map (gascity-beads-completion-test--warm-city-map city))
           (store (gascity-remote-canonical-dir "/store/rig/"))
           (asked nil))
      (unwind-protect
          (progn
            (gascity-beads-completion-test--put
             (gascity-beads-completion-test--entry
              (gascity-context-city-root city) store
              (list (gascity-beads-completion-test--issue "aa-1" "One"))))
            (cl-letf (((symbol-function 'gascity-beads-eldoc-map)
                       (lambda (&optional dir)
                         (setq asked dir)
                         map))
                      ((symbol-function 'gascity-beads-eldoc--buffer-map)
                       (lambda (&optional _dir)
                         (error "fell back to default-directory")))
                      ((symbol-function 'gascity-beads-completion--stores)
                       (lambda (_map) (list store))))
              (with-temp-buffer
                (setq default-directory worktree)
                (gascity-beads-completion-install (current-buffer) city)
                (should (equal asked city))
                ;; Re-pinning the buffer elsewhere cannot re-scope it.
                (setq default-directory "/")
                (should (eq (gascity-beads-completion--buffer-map) map))
                (should (equal (all-completions
                                "aa" (gascity-beads-completion-table))
                               '("aa-1"))))))
        (delete-directory city t)
        (delete-directory worktree t)))))

(ert-deftest gascity-test-beads-completion-install-no-city-is-a-no-op ()
  "Without a city root nothing is installed and no fill starts (D8, REQ-011)."
  (gascity-beads-completion-test--with-wiring
    (let ((outside (file-name-as-directory
                    (make-temp-file "gascity-completion-nocity" t))))
      (unwind-protect
          (cl-letf (((symbol-function 'gascity-beads-eldoc-map)
                     (lambda (&rest _) (error "started a fill"))))
            (with-temp-buffer
              (setq default-directory outside)
              (should-not (gascity-beads-completion-install
                           (current-buffer)))
              (should-not gascity-beads-completion--scope)
              (should-not gascity-beads-completion--map)
              (should-not (local-variable-p 'beads-completion-table-function))
              (should-not (memq (current-buffer)
                                (let (buffers)
                                  (maphash (lambda (buffer _)
                                             (push buffer buffers))
                                           gascity-beads-completion--buffers)
                                  buffers)))))
        (delete-directory outside t)))))

(ert-deftest gascity-test-beads-completion-install-honors-enabled ()
  "A nil enable option is a no-op that starts no fill (REQ-009)."
  (gascity-beads-completion-test--with-wiring
    (let ((city (gascity-beads-completion-test--make-city))
          (gascity-beads-completion-enabled nil))
      (unwind-protect
          (cl-letf (((symbol-function 'gascity-beads-eldoc-map)
                     (lambda (&rest _) (error "started a fill"))))
            (with-temp-buffer
              (setq default-directory city)
              (should-not (gascity-beads-completion-install
                           (current-buffer)))
              (should-not gascity-beads-completion--scope)
              (should-not (local-variable-p 'beads-completion-table-function))
              (should-not (gascity-beads-completion--reinstall))))
        (delete-directory city t)))))

(ert-deftest gascity-test-beads-completion-install-keeps-terminal-keys ()
  "Installing in a terminal-like buffer changes no keymap (REQ-004).
Only the table function and CAPF are set; completion stays reachable
from the backend's copy/edit mode, so no live-terminal key is stolen."
  (require 'beads-completion nil t)
  (skip-unless (and (boundp 'beads-completion-table-function)
                    (fboundp 'beads-completion-at-point)))
  (let ((city (gascity-beads-completion-test--make-city)))
    (unwind-protect
        (gascity-beads-completion-test--with-wiring
          (let ((map (gascity-beads-completion-test--warm-city-map city))
                (keymap (make-sparse-keymap))
                (before nil))
            (define-key keymap (kbd "M-TAB") #'ignore)
            (define-key keymap (kbd "C-M-i") #'ignore)
            (cl-letf (((symbol-function 'gascity-beads-eldoc-map)
                       (lambda (&optional _dir) map)))
              (with-temp-buffer
                (setq default-directory city)
                (use-local-map keymap)
                (setq before (current-local-map))
                (gascity-beads-completion-install (current-buffer))
                (should (eq (current-local-map) before))
                (should (eq (current-local-map) keymap))
                (should (eq beads-completion-table-function
                            #'gascity-beads-completion-table))
                (should (memq #'beads-completion-at-point
                              completion-at-point-functions))))))
      (delete-directory city t))))

(ert-deftest gascity-test-beads-completion-clear-restores-default ()
  "The clear path restores beads.el's default and removes the CAPF.
It also empties the registry and both caches (plan §10, REQ-009)."
  (require 'beads-completion nil t)
  (skip-unless (and (boundp 'beads-completion-table-function)
                    (fboundp 'beads-completion-at-point)))
  (let ((city (gascity-beads-completion-test--make-city)))
    (unwind-protect
        (gascity-beads-completion-test--with-wiring
          (let ((map (gascity-beads-completion-test--warm-city-map city)))
            (cl-letf (((symbol-function 'gascity-beads-eldoc-map)
                       (lambda (&optional _dir) map)))
              (with-temp-buffer
                (setq default-directory city)
                (gascity-beads-completion-install (current-buffer))
                (gascity-beads-completion-test--put
                 (gascity-beads-completion-test--entry
                  (gascity-context-city-root city) "/store/rig/"
                  (list (gascity-beads-completion-test--issue
                         "aa-1" "One"))))
                (gascity-beads-completion-clear)
                (should (eq beads-completion-table-function
                            (default-value 'beads-completion-table-function)))
                (should-not (memq #'beads-completion-at-point
                                  completion-at-point-functions))
                (should (= 0 (hash-table-count
                              gascity-beads-completion--buffers)))
                (should (= 0 (hash-table-count
                              gascity-beads-completion--entries)))
                (should (= 0 (hash-table-count
                              gascity-beads-completion--origins)))))))
      (delete-directory city t))))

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
