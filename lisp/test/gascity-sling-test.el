;;; gascity-sling-test.el --- Sling picker union, menu state and the redesign suite -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; This file is part of gascity.el.

;;; Commentary:

;; The sling command's own suite.  Two generations live here side by
;; side because the sling redesign (sling-command) lands as
;; parallel work items while this suite (WI-10, REQ-013) is written
;; against the redesign's specified behavior:
;;
;; - S-1: the formula picker offered only `gc formula catalog' (opt-in
;;   pack formulas), so the city's own formulas could not be slung.  It
;;   now offers the union with `gc formula list', read through the store.
;; - S-2: `p' closed the sling menu and lost formula, target and vars; a
;;   following `S s' became a plain sling.  Preview now keeps the menu,
;;   and the state is remembered per city.
;;
;; - WI-9 (REQ-012): a real launch records the per-(city,formula)
;;   target memory (the Who default's memory tier — previews never
;;   record), `x' clears the infix values alongside the scope, and
;;   the remembered state still re-opens at `S'.
;; - The launch follow offer of the sling redesign (sling-command,
;;   WI-8 / REQ-009): a successful formula sling echoes
;;   `Launched workflow <id> (<formula> on <work>) — F: run view' and
;;   binds `F', for one keypress, to `gascity-run-show' on the created
;;   workflow root — named by the `gc sling --json' payload, else the
;;   newest run root resolved through the store, never a guess.  The
;;   plain route keeps its plain echo and no offer.
;; - The S-1/S-2 regressions (picker union, preview keeps the menu)
;;   exercise retained plumbing and hold under both layouts; their
;;   layout-coupled halves (the old `p' preview, the `:arg' scope key)
;;   are ported to the redesign (`P' full preview, `A'/`T' pickers,
;;   scope `:work') and skip until the redesigned layout is loaded
;;   (`gascity-test-sling-redesign-p').
;; - The redesign tests pin the plan-specified contracts: shape
;;   inference, the header sentence, typed-var heuristics, the Who
;;   default derivation, the bl-bdj trap and cross-store warnings,
;;   the follow offer, the live footer and the reserved-key set.
;;
;; Everything stubs the gc boundary (`gascity-test-with-store-stubs',
;; `cl-letf' on the reader functions) so the suite stays offline and
;; fast.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'gascity)
(require 'gascity-test-helpers)

;; Redesign APIs (WI-1..WI-9).  These exist only
;; once the redesign lands; the tests that use them skip otherwise.
(declare-function gascity-sling--shape "gascity-formula")
(declare-function gascity-sling--binding-targets-p "gascity-formula")
(declare-function gascity-sling--v2-trap-p "gascity-formula")
(declare-function gascity-sling--city-store "gascity-formula")
(declare-function gascity-sling--cross-store-p "gascity-formula")
(declare-function gascity-sling--title-slug "gascity-formula")
(declare-function gascity-sling-formula--var-class "gascity-formula")
(declare-function gascity-sling--derive-target "gascity-action")
(declare-function gascity-sling--footer "gascity-action")
(declare-function gascity-sling-dispatch-preview "gascity-action")

(defconst gascity-sling-test--city "/tmp/sling-city/")

(defconst gascity-sling-test--catalog
  '((formulas . [((name . "do-work") (description . "Do one bead"))
                 ((name . "build-basic") (description . "Full build"))]))
  "A `gc formula catalog' payload.")

(defconst gascity-sling-test--list
  `((city_path . "/tmp/sling-city")
    (formulas . [((name . "build-basic") (source . "/pack/build-basic.formula.toml"))
                 ((name . "do-work") (source . "/pack/do-work.formula.toml"))
                 ((name . "e2e-demo")
                  (source . "/tmp/sling-city/formulas/e2e-demo.formula.toml"))
                 ((name . "mol-extra") (source . "/pack/mol-extra.formula.toml"))]))
  "A `gc formula list' payload: two catalog formulas, one city, one pack.")

;;; Fixtures for the redesign tests

(defconst gascity-sling-test--drain-steps
  (vector '((id . "drain") (title . "Drain unit")
            (metadata . ((gc.kind . "drain")))))
  "Steps making `gascity-formula--needs-convoy' true (the `--on' shape).")

(defconst gascity-sling-test--v2-steps
  (vector '((id . "run") (title . "Run operator")
            (metadata . ((gc.run_target . "gc.run-operator")))))
  "Steps naming a binding-qualified run target (the bl-bdj trap shape).")

(defconst gascity-sling-test--roster
  '((:name "mayor" :state "active")
    (:name "hello-world/gc.implementation-worker" :rig "hello-world" :state "idle")
    (:name "hello-world/gc.run-operator" :rig "hello-world" :state "stopped")
    (:name "hello-world/gc.requirements-planner" :rig "hello-world" :state "idle"))
  "A roster as the agents loaders produce: one city agent, rig-scoped
ones (`:rig' absent means the city store), with scope and live state —
the Who picker's candidates and the footer's classification both read
it.")

(defmacro gascity-sling-test--with-city (&rest body)
  "Run BODY in the test city with empty formula caches and a stable key."
  (declare (indent 0))
  `(let ((default-directory gascity-sling-test--city)
         (gascity-formula-catalog-cache nil)
         (gascity-formula-list-cache nil)
         (gascity-formula-recipe-cache nil))
     (cl-letf (((symbol-function 'gascity-context-scope-key)
                (lambda (&optional _) gascity-sling-test--city))
               ((symbol-function 'gascity-command-formula-catalog!)
                (lambda (&rest _) (error "Synchronous catalog read"))))
       ,@body)))

(defun gascity-sling-test--answer (args callback &optional _errback &rest _)
  "Answer the formula reads from a timer, as a process sentinel would."
  (let ((payload (pcase args
                   (`("formula" "catalog") gascity-sling-test--catalog)
                   (`("formula" "list") gascity-sling-test--list)
                   (_ nil))))
    (run-at-time 0 nil (lambda () (funcall callback payload)))
    nil))

(defun gascity-sling-test--recipe (name steps &optional vars)
  "Decode a `gascity-formula' NAME with raw STEPS and VARS."
  (gascity-domain-decode
   'gascity-formula `((name . ,name) (steps . ,steps)
                      ,@(and vars `((vars . ,vars))))))

(defconst gascity-sling-test--build-basic
  (gascity-sling-test--recipe
   "build-basic"
   (vector '((id . "requirements") (title . "Requirements")
             (metadata . ((gc.kind . "work")
                          (gc.run_target . "gc.requirements-planner"))))
           '((id . "run") (title . "Run")
             (metadata . ((gc.run_target . "gc.run-operator"))))
           '((id . "publish") (title . "Publish")
             (metadata . ((gc.run_target . "mayor"))))
           '((id . "drain") (title . "Drain")
             (metadata . ((gc.kind . "drain")
                          (gc.run_target . "{{implementation_target}}")))))
   (vector '((name . "artifact_root") (required . t))
           '((name . "implementation_target") (required . t))))
  "A build-basic-shaped recipe: two binding-qualified run targets, a
plain-agent one, a `{{implementation_target}}' placeholder, a drain
step and two required vars.")

(defconst gascity-sling-test--live-build-basic
  (gascity-sling-test--recipe
   "build-basic"
   (vector '((id . "prepare") (metadata . ((gc.run_target . "gc.run-operator"))))
           '((id . "requirements")
             (metadata . ((gc.run_target . "gc.requirements-planner"))))
           '((id . "plan") (metadata . ((gc.run_target . "gc.design-author"))))
           '((id . "decompose")
             (metadata . ((gc.run_target . "gc.task-decomposer"))))
           '((id . "implement")
             (metadata . ((gc.run_target . "{{implementation_target}}"))))
           '((id . "review.setup")
             (metadata . ((gc.run_target . "gc.run-operator"))))
           '((id . "review") (metadata . ((gc.run_target . "gc.run-operator"))))
           '((id . "finalize")
             (metadata . ((gc.run_target . "gc.run-operator"))))
           '((id . "publish") (metadata . ((gc.run_target . "gc.publisher"))))))
  "A live-build-basic-shaped recipe (bright-lights, gc 1.5.1): the
operator coordinates four steps, every lane target one — a strict
plurality, so the formula rule derives `gc.run-operator'.")

(defconst gascity-sling-test--pancakes
  (gascity-sling-test--recipe
   "pancakes"
   (vector '((id . "cook") (title . "Cook")
             (metadata . ((gc.kind . "work") (gc.run_target . "mayor"))))))
  "A plain v1-shaped recipe: only plain-agent run targets, no drain.")

(defun gascity-sling-test--rigs ()
  "The bright-lights-shaped rig memo: the city HQ row and one rig."
  (list (gascity-domain-decode
         'gascity-rig '((name . "bright-lights") (prefix . "bl") (hq . t)))
        (gascity-domain-decode
         'gascity-rig '((name . "hello-world") (prefix . "hw")))))

(defun gascity-sling-test--all-specs (groups)
  "Flatten transient GROUPS into the list of suffix specs they hold.
A group vector's first element is its string header; the rest are
suffix specs (cons cells or nested vectors)."
  (apply #'append
         (mapcar (lambda (group)
                   (if (vectorp group) (append group nil) (list group)))
                 groups)))

;;; REQ-010: the client-side validators (WI-2 — pure, never blocking)

(ert-deftest gascity-test-sling-binding-targets-p ()
  "A binding-qualified run target contains a `.' and no `/'."
  (should (gascity-sling--binding-qualified-target-p "gc.run-operator"))
  (should-not (gascity-sling--binding-qualified-target-p "mayor"))
  (should-not (gascity-sling--binding-qualified-target-p
               "hello-world/polecat"))
  (should-not (gascity-sling--binding-qualified-target-p nil))
  ;; Over recipes: build-basic's steps carry them, a plain one does not,
  ;; and no formula picked is no.
  (should (gascity-sling--binding-targets-p gascity-sling-test--build-basic))
  (should-not (gascity-sling--binding-targets-p gascity-sling-test--pancakes))
  (should-not (gascity-sling--binding-targets-p nil)))

(ert-deftest gascity-test-sling-formula-run-target ()
  "A recipe's coordinating binding-qualified run target: a single
  distinct target answers, the strict plurality answers (the live
  build-basic's gc.run-operator), a tie is ambiguous, placeholders and
  plain agent names never qualify, and no recipe answers nothing."
  (should (equal (gascity-sling--formula-run-target
                   (gascity-sling-test--recipe
                    "one" gascity-sling-test--v2-steps))
                 "gc.run-operator"))
  (should (equal (gascity-sling--formula-run-target
                   gascity-sling-test--live-build-basic)
                 "gc.run-operator"))
  ;; Two distinct targets with one step each: ambiguous, no guess.
  (should-not (gascity-sling--formula-run-target
               gascity-sling-test--build-basic))
  ;; Only plain agent names and a placeholder: nothing qualifies.
  (should-not (gascity-sling--formula-run-target gascity-sling-test--pancakes))
  (should-not (gascity-sling--formula-run-target nil)))

(ert-deftest gascity-test-sling-v2-trap-p-and-warning ()
  "The bl-bdj trap: binding-qualified run targets with a city-scoped
target warn with the mockup §5a wording; a rig scope and free entry
degrade."
  (should (gascity-sling--v2-trap-p gascity-sling-test--build-basic "city"))
  (should-not (gascity-sling--v2-trap-p
               gascity-sling-test--build-basic "hello-world"))
  ;; Free entry (an unclassifiable target) never dead-ends: no warning.
  (should-not (gascity-sling--v2-trap-p gascity-sling-test--build-basic nil))
  ;; A plain formula with a city target is no trap at all.
  (should-not (gascity-sling--v2-trap-p gascity-sling-test--pancakes "city"))
  (should-not (gascity-sling--v2-trap-p nil "city"))
  (should (equal (gascity-sling--v2-trap-warning "hello-world")
                 "formulas v2 target: this formula needs a rig-scoped target — the chosen city agent will fail with \"unknown formulas v2 target\" (bl-bdj); pick a hello-world/* agent with T"))
  ;; Without a rig to suggest the wording stays generic.
  (should (equal (gascity-sling--v2-trap-warning)
                 "formulas v2 target: this formula needs a rig-scoped target — the chosen city agent will fail with \"unknown formulas v2 target\" (bl-bdj); pick a rig-scoped agent with T")))

(ert-deftest gascity-test-sling-cross-store-p-and-warning ()
  "Cross-store: a bead and a target in different stores warn; a city
target fires only for a rig-store bead (ga-6lo2o) and everything
unresolvable degrades."
  (let ((rigs (gascity-sling-test--rigs)))
    ;; The store resolves from the bead's id prefix via the rig memo.
    (should (equal (gascity-sling--bead-store "hw-ab12" rigs) "hello-world"))
    (should (equal (gascity-sling--bead-store "bl-5ja" rigs) "bright-lights"))
    ;; Freeform work text, a foreign prefix and a cold memo resolve to
    ;; nothing — never a guess.
    (should-not (gascity-sling--bead-store "fix the flaky test" rigs))
    (should-not (gascity-sling--bead-store "zz-9" rigs))
    (should-not (gascity-sling--bead-store "hw-ab12" nil))
    ;; The mockup §5b case: an hw bead slung at another rig's agent.
    (should (gascity-sling--cross-store-p "hw-ab12" "gascity.el" rigs))
    ;; Same store, and a city-store bead routed to a city agent — no
    ;; warning.
    (should-not (gascity-sling--cross-store-p "hw-ab12" "hello-world" rigs))
    (should-not (gascity-sling--cross-store-p "bl-5ja" "city" rigs))
    ;; ga-6lo2o: gc 1.5.1 refuses a rig-store bead routed to a city
    ;; agent ("refusing cross-store route: bead … lives in rig:… but
    ;; target … reads city:…").  The city agent reads the city store,
    ;; so the rig-store bead is a cross-store route.
    (should (gascity-sling--cross-store-p "hw-ab12" "city" rigs))
    ;; The city store is the HQ row of the memo; a memo without one
    ;; (or a cold one) degrades instead of guessing.
    (should (equal (gascity-sling--city-store rigs) "bright-lights"))
    (should-not (gascity-sling--city-store
                 (seq-remove #'gascity-rig-hq rigs)))
    (should-not (gascity-sling--cross-store-p
                 "hw-ab12" "city"
                 (seq-remove #'gascity-rig-hq rigs)))
    ;; Unresolvable sides degrade: free entry, freeform work, cold memo.
    (should-not (gascity-sling--cross-store-p "hw-ab12" nil rigs))
    (should-not (gascity-sling--cross-store-p "fix the login" "gascity.el" rigs))
    (should-not (gascity-sling--cross-store-p "hw-ab12" "gascity.el" nil))
    ;; The mockup §5b wording, verbatim.
    (should (equal (gascity-sling--cross-store-warning "hw-ab12" "gascity.el" rigs)
                   "cross-store route: bead hw-ab12 lives in the hello-world store but the target reads the gascity.el store — gc will refuse (pick a city agent or a hello-world agent)"))
    ;; A city target names the bead's own store as the remedy, not the
    ;; city agent that gc now refuses.
    (should (equal (gascity-sling--cross-store-warning "hw-ab12" "city" rigs)
                   "cross-store route: bead hw-ab12 lives in the hello-world store but the city target reads the city store — gc will refuse (pick a hello-world agent or re-file the bead in the city store)"))
    ;; A clean route builds no warning.
    (should-not (gascity-sling--cross-store-warning "hw-ab12" "hello-world" rigs))
    (should-not (gascity-sling--cross-store-warning "bl-5ja" "city" rigs))))

(ert-deftest gascity-test-sling-missing-pieces ()
  "The mockup §5c checks: a drain formula without work, missing
required vars and no target — pure, and `validate-values' still
refuses what the footer only warns about."
  ;; No work for a drain formula...
  (should (gascity-sling--missing-work-p gascity-sling-test--build-basic nil))
  (should (gascity-sling--missing-work-p gascity-sling-test--build-basic ""))
  (should-not (gascity-sling--missing-work-p
               gascity-sling-test--build-basic "bl-5ja"))
  ;; ...but a plain shape never fires: freeform text is its work.
  (should-not (gascity-sling--missing-work-p nil nil))
  (should-not (gascity-sling--missing-work-p gascity-sling-test--pancakes nil))
  (should (equal (gascity-sling--missing-work-warning
                   gascity-sling-test--build-basic)
                 "build-basic drains a bead — pick work with A (or point at one)"))
  ;; Missing required vars, in declared order; the footer's wording.
  (should (equal (gascity-sling--missing-required-vars
                   gascity-sling-test--build-basic nil)
                 '("artifact_root" "implementation_target")))
  (should (equal (gascity-sling--missing-required-vars
                   gascity-sling-test--build-basic
                   '(("artifact_root" . "plans/e2e/") ("implementation_target" . "x")))
                 nil))
  ;; A blank value counts as unset.
  (should (equal (gascity-sling--missing-required-vars
                   gascity-sling-test--build-basic
                   '(("artifact_root" . " ") ("implementation_target" . "gc.w")))
                 '("artifact_root")))
  (should (equal (gascity-sling--missing-vars-warning
                   '("artifact_root" "implementation_target"))
                 "Missing required vars: artifact_root, implementation_target"))
  (should-not (gascity-sling--missing-vars-warning nil))
  ;; No target.
  (should (gascity-sling--missing-target-p nil))
  (should (gascity-sling--missing-target-p " "))
  (should-not (gascity-sling--missing-target-p "mayor"))
  (should (equal gascity-sling--missing-target-warning
                 "No target — T to choose, or s will prompt"))
  ;; The signaling half still refuses at dispatch (REQ-008/009).
  (should-error (gascity-formula--validate-values
                 gascity-sling-test--build-basic nil)
                :type 'user-error))

;;; S-1: the picker offers every formula the city can run

(ert-deftest gascity-test-sling-choices-union ()
  "The picker's choices are the catalog plus `gc formula list': catalog
entries carry their description, a city formula `(city)', a pack
formula outside the catalog `(not in catalog)'."
  (gascity-sling-test--with-city
    (cl-letf (((symbol-function 'gascity-reader-read-async)
               #'gascity-sling-test--answer))
      (let (done)
        (gascity-formula-refresh-async nil (lambda () (setq done t)))
        (let ((n 0)) (while (and (not done) (< (cl-incf n) 100))
                       (accept-process-output nil 0.01)))
        (should done)))
    (should (equal (gascity-formula-choices)
                   '(("build-basic" . "Full build")
                     ("do-work" . "Do one bead")
                     ("e2e-demo" . "(city)")
                     ("mol-extra" . "(not in catalog)"))))))

(ert-deftest gascity-test-sling-picker-offers-city-formulas ()
  "`f' offers e2e-demo (a city formula) with its annotation, without a
synchronous gc read: a cold cache waits on the store reads."
  (gascity-sling-test--with-city
    (let (offered annotate)
      (cl-letf (((symbol-function 'gascity-reader-read-async)
                 #'gascity-sling-test--answer)
                ((symbol-function 'completing-read)
                 (lambda (_prompt collection &rest _)
                   (setq offered collection
                         annotate (plist-get completion-extra-properties
                                             :annotation-function))
                   "e2e-demo")))
        (should (equal (gascity-sling-formula--read-formula) "e2e-demo")))
      (should (member "e2e-demo" offered))
      (should (member "do-work" offered))
      (should (equal (funcall annotate "e2e-demo") "  (city)"))
      (should (equal (funcall annotate "do-work") "  Do one bead")))))

(ert-deftest gascity-test-sling-picker-nothing-to-offer ()
  "Both reads failing is a clear `user-error', never an empty picker."
  (gascity-sling-test--with-city
    (let ((gascity-remote-async-timeout 1))
      (cl-letf (((symbol-function 'gascity-reader-read-async)
                 (lambda (_args _cb &optional errback &rest _)
                   (run-at-time 0 nil (lambda () (funcall errback "boom")))
                   nil)))
        (should-error (gascity-sling-formula--read-formula) :type 'user-error)))))

(ert-deftest gascity-test-sling-entry-prefetches-formulas ()
  "Entering the sling menu starts the catalog, list and agent-list
reads through the store (no process in the stub): `-f' answers from
memory, and the Who default's convention rule finds its roster (WI-3)."
  (gascity-sling-test--with-city
    (gascity-test-with-store-stubs reads _actions
      (cl-letf (((symbol-function 'transient-setup) #'ignore)
                ((symbol-function 'gascity-sling-formula--bead-or-convoy-at-point)
                 (lambda () nil)))
        (gascity-sling-dispatch)
        (should (member '("formula" "catalog") (mapcar #'car reads)))
        (should (member '("formula" "list") (mapcar #'car reads)))
        ;; `gc agent list' too — the derived Who default's roster source
        ;; (WI-3): requested once at entry, async, so the derivation
        ;; answers from the store's cache.
        (should (member '("agent" "list") (mapcar #'car reads)))))))

;;; S-2: preview keeps the menu state; `s' slings what was previewed

(defmacro gascity-sling-test--with-menu (scope-var &rest body)
  "Run BODY with a fake live sling menu whose scope is SCOPE-VAR.
`transient-setup' re-setups update SCOPE-VAR; `transient-args' is nil."
  (declare (indent 1))
  `(cl-letf (((symbol-function 'transient-scope) (lambda () ,scope-var))
             ((symbol-function 'transient-args) (lambda (_p) nil))
             ((symbol-function 'transient-setup)
              (lambda (_name _l _s &rest args)
                (setq ,scope-var (plist-get args :scope)))))
     ,@body))

(ert-deftest gascity-test-sling-preview-keeps-state-and-s-slings-it ()
  "Plain path: `P' opens the full preview without prompting — the
routing plan is the dry run of the same sling, started through the
store — and the menu keeps its scope (work and target stay); `s' then
slings the same command without prompting, and forgets the city's
state (S-2, ported to the redesign: `p'→`P', scope `:work')."
  (skip-unless (and (fboundp 'gascity-sling-dispatch-preview)
                    (gascity-test-sling-redesign-p)))
  (let ((scope (list :city gascity-sling-test--city :formula nil
                     :target "sess-1" :work "gce-1"))
        (preview-buf nil))
    (gascity-sling-test--with-menu scope
      (gascity-test-with-store-stubs _reads actions
        (cl-letf (((symbol-function 'read-string)
                   (lambda (&rest _) (error "`P' and `s' must not prompt")))
                  ((symbol-function 'completing-read)
                   (lambda (&rest _) (error "`P' and `s' must not prompt")))
                  ((symbol-function 'gascity-view-get-buffer-create)
                   (lambda (_name &rest _)
                     (setq preview-buf (generate-new-buffer " *gc-sling-preview*"))
                     preview-buf))
                  ((symbol-function 'pop-to-buffer) (lambda (b &rest _) b)))
          (call-interactively #'gascity-sling-dispatch-preview)
          ;; The preview's routing plan is the dry run of this sling.
          (should (member '("sling" "sess-1" "gce-1" "--dry-run")
                         (mapcar #'car actions)))
          ;; The menu keeps its state: the scope still carries the work
          ;; and target the preview showed (S-2).
          (should (equal (plist-get scope :work) "gce-1"))
          (should (equal (plist-get scope :target) "sess-1"))
          ;; `s' right after: no prompt, the previewed command without
          ;; the dry run, as a real `--json' sling.
          (call-interactively #'gascity-sling-dispatch-run)
          (should (member '("sling" "sess-1" "gce-1" "--json")
                         (mapcar #'car actions)))
          (should-not (assoc gascity-sling-test--city
                             gascity-sling--remembered)))))
    (when (buffer-live-p preview-buf)
      (let ((kill-buffer-query-functions nil))
        (kill-buffer preview-buf)))))

(ert-deftest gascity-test-sling-preview-is-transient ()
  "`P' stays in the menu (a transient suffix), like `g', `r' and `A'."
  (skip-unless (fboundp 'gascity-sling-dispatch-preview))
  (should (oref (get 'gascity-sling-dispatch-preview 'transient--suffix)
                transient)))

(ert-deftest gascity-test-sling-reentry-restores-and-x-resets ()
  "Re-entering `S' in the same city restores the remembered formula,
target and work (a bead at point still names the work); `x' clears
everything and forgets the city (ported to the redesign's `:work'
scope key; the remembered-state contract itself is unchanged)."
  (skip-unless (gascity-test-sling-redesign-p))
  (let ((gascity-sling--remembered
         (list (cons gascity-sling-test--city
                     (cons (list :city gascity-sling-test--city
                                 :formula "e2e-demo" :target "mayor"
                                 :work "bl-1")
                           '("--var name=x")))))
        (captured nil))
    (gascity-test-with-store-stubs _reads _actions
      (cl-letf (((symbol-function 'transient-setup)
                 (lambda (_name _l _s &rest args) (setq captured args)))
                ((symbol-function 'gascity-formula-refresh-async) #'ignore)
                ((symbol-function 'gascity-sling-formula--bead-or-convoy-at-point)
                 (lambda () nil)))
        (let ((default-directory gascity-sling-test--city))
          (gascity-sling-dispatch))
        (should (equal (plist-get (plist-get captured :scope) :formula)
                       "e2e-demo"))
        (should (equal (plist-get (plist-get captured :scope) :target)
                       "mayor"))
        (should (equal (plist-get (plist-get captured :scope) :work) "bl-1"))
        (should (equal (plist-get captured :value) '("--var name=x")))
        ;; A bead at point wins the work.
        (cl-letf (((symbol-function 'gascity-sling-formula--bead-or-convoy-at-point)
                   (lambda () "bl-9")))
          (let ((default-directory gascity-sling-test--city))
            (gascity-sling-dispatch))
          (should (equal (plist-get (plist-get captured :scope) :work)
                         "bl-9")))
        ;; `x' resets work, formula and target, and forgets the city.
        (let ((scope (plist-get captured :scope)))
          (gascity-sling-test--with-menu scope
            (call-interactively #'gascity-sling-dispatch-reset)
            (should (null (plist-get scope :formula)))
            (should (null (plist-get scope :target)))
            (should (null (plist-get scope :work)))
            (should (equal (plist-get scope :city) gascity-sling-test--city))
            (should-not (assoc gascity-sling-test--city
                               gascity-sling--remembered))))))))

;;; The redesign: shape inference and the header sentence (WI-1)


(ert-deftest gascity-test-sling-header-sentence ()
  "The first header line is one sentence naming the shape, the work
and the target, with the mockup §1–§4 wording: plain names the bead
and the target; a formula without work says `(formula) on'; a drain
formula with work says `against bead …, drained by …'; a cold entry
shows both pick hints."
  (skip-unless (gascity-test-sling-redesign-p))
  ;; Plain: "Sling bead bl-5ja to mayor" (mockup §1).
  (should (string-match-p
           "Sling bead bl-5ja to mayor"
           (gascity-test-sling-header-text
            (list :city gascity-sling-test--city :formula nil
                  :work "bl-5ja" :target "mayor")
            nil)))
  ;; Formula without work: "Run pancakes (formula) on mayor" (§3).
  (should (string-match-p
           "Run do-work (formula) on mayor"
           (gascity-test-sling-header-text
            (list :city gascity-sling-test--city :formula "do-work"
                  :work nil :target "mayor")
            (gascity-sling-test--recipe "do-work" nil))))
  ;; Drain formula with work: "Run build-basic against bead bl-5ja,
  ;; drained by hello-world/gc.implementation-worker" (§4).
  (should (string-match-p
           "Run do-work against bead bl-5ja, drained by hello-world/gc.implementation-worker"
           (gascity-test-sling-header-text
            (list :city gascity-sling-test--city :formula "do-work"
                  :work "bl-5ja"
                  :target "hello-world/gc.implementation-worker")
            (gascity-sling-test--recipe "do-work" gascity-sling-test--drain-steps))))
  ;; Cold entry: both hints in one sentence (§2).
  (should (string-match-p
           "(no work — A or point at a bead)"
           (gascity-test-sling-header-text
            (list :city gascity-sling-test--city :formula nil
                  :work nil :target nil)
            nil))))

;;; The redesign: typed How vars (WI-5)



;;; The redesign: the derived Who default (WI-3)


;;; The redesign: client-side validation (WI-2, WI-6)




;;; The redesign: the follow offer (WI-8)

(ert-deftest gascity-test-sling-follow-offer ()
  "A formula-path launch echoes `Launched workflow <id> (<formula>
on <work>) — F: run view' and offers a momentary `F' that jumps to
`gascity-run-show' on the created workflow root; any other key
dismisses it.  A plain-route launch offers nothing (§9)."
  (skip-unless (gascity-test-sling-redesign-p))
  (let ((messages nil) (maps nil) (shown nil)
        (scope (list :city gascity-sling-test--city :formula "do-work"
                     :work "gce-1" :target "sess-1")))
    (gascity-sling-test--with-menu scope
      (gascity-test-with-store-stubs _reads _actions
        (cl-letf (((symbol-function 'message)
                   (lambda (fmt &rest args)
                     (push (apply #'format fmt args) messages)))
                  ((symbol-function 'set-transient-map)
                   (lambda (map &rest _) (push map maps) nil))
                  ((symbol-function 'gascity-run-show)
                   (lambda (run &rest _) (push run shown)))
                  ((symbol-function 'gascity-formula-recipe-cached)
                   (lambda (_name)
                     (gascity-sling-test--recipe
                      "do-work" gascity-sling-test--drain-steps)))
                  ;; Answer the launch at once like the store would.
                  ;; `gc sling --json' names the created workflow root
                  ;; in `molecule_id' — the field the WI-11 e2e pass
                  ;; confirmed live (the offer never guesses at any
                  ;; other field).
                  ((symbol-function 'gascity-command-act-async)
                   (lambda (command &rest rest)
                     (let ((on-success (plist-get rest :on-success)))
                       (when on-success
                         (funcall on-success
                                  '((molecule_id . "bl-9xyz")
                                    (workflow_id . "bl-9xyz")
                                    (root_bead_id . "bl-9xyz")
                                    (workflow_root_id . "bl-9xyz"))))
                     command))))
          ;; The formula path: the offer.
          (call-interactively #'gascity-sling-dispatch-run)
          (should (cl-some (lambda (m)
                             (string-match-p
                              "Launched workflow bl-9xyz (do-work on gce-1)" m))
                           messages))
          ;; The momentary map: `F' jumps to the run view.
          (should maps)
          (let ((binding (lookup-key (car maps) "F")))
            (should binding)
            (funcall binding)
            (should (member "bl-9xyz" shown)))
          ;; The plain route on the same stubs: no offer at all.
          (setq messages nil maps nil shown nil)
          (setq scope (list :city gascity-sling-test--city :formula nil
                            :work "gce-1" :target "sess-1"))
          (call-interactively #'gascity-sling-dispatch-run)
          (should-not maps)
          (should-not (cl-some (lambda (m)
                                (string-match-p "Launched workflow" m))
                              messages)))))))

;;; The redesign: the reserved set (WI-4)

(ert-deftest gascity-test-sling-reserved-set-matches-mockups ()
  "The redesigned reserved set is exactly the preview-first key
summary — `A f T c a n m t s r g x q' — with `p' freed and `P' retired
along with the old direct-launch/preview pair; the generated var keys
avoid it and `gascity-test-sling-reserved-keys-complete' keeps it in
sync with the bound layout."
  (skip-unless (gascity-test-sling-redesign-p))
  (let ((mockups '("A" "f" "T" "c" "a" "n" "m" "t" "s" "r" "g" "x" "q")))
    (should (= (length gascity-sling--reserved-keys) (length mockups)))
    (should-not (cl-set-difference gascity-sling--reserved-keys mockups
                                  :test #'equal))
    (should-not (cl-set-difference mockups gascity-sling--reserved-keys
                                   :test #'equal))
    (should-not (member "p" gascity-sling--reserved-keys))
    (should-not (member "P" gascity-sling--reserved-keys))))

;;; WI-1: shape inference and the one-sentence header (REQ-001/002)

(defconst gascity-sling-test--drain-recipe
  (gascity-sling-test--recipe
   "build-basic"
   '(((id . "implement") (title . "Implement owned work") (type . "task"))
     ((id . "drain") (title . "Drain the convoy") (type . "drain")
      (metadata . ((gc.kind . "drain"))))))
  "A recipe with a `gc.kind=drain' step — `needs-convoy' is true.")

(defconst gascity-sling-test--plain-recipe
  (gascity-sling-test--recipe
   "pancakes"
   '(((id . "mix") (title . "Mix the batter") (type . "task"))))
  "A recipe with no drain step and no `{{convoy_id}}' — targetless.")

(ert-deftest gascity-test-sling-shape-inference ()
  "The displayed shape is inferred from work + formula, never a flag:
no formula is the plain path regardless of work; a formula with work is
the `--on' shape; a formula without work is `--formula'.  A blank
work string counts as no work (WI-1, REQ-001/002)."
  (should (eq (gascity-sling--shape nil nil) 'plain))
  (should (eq (gascity-sling--shape "bl-5ja" nil) 'plain))
  (should (eq (gascity-sling--shape " " nil) 'plain))
  (should (eq (gascity-sling--shape "bl-5ja" "build-basic") 'on))
  (should (eq (gascity-sling--shape nil "pancakes") 'formula))
  (should (eq (gascity-sling--shape "" "pancakes") 'formula))
  (should (eq (gascity-sling--shape "   " "pancakes") 'formula)))

(ert-deftest gascity-test-sling-header-sentence-mockups ()
  "The header sentence renders the exact mockup §1–§4 wordings for the
shape × work-presence combinations, and the `drained by' clause
consults `gascity-formula--needs-convoy' on the cached recipe (§4/§5a);
a non-convoy recipe renders `on <target>' like the `--formula' shape.
A nil recipe degrades to the same wording without reading gc (D9)."
  ;; §1 — plain, fully pre-seeded.
  (should (equal (gascity-sling--header-sentence "bl-5ja" nil "mayor")
                 "Sling bead bl-5ja to mayor"))
  ;; §2 — cold entry, both hints.
  (should (equal (gascity-sling--header-sentence nil nil nil)
                 "Sling (no work — A or point at a bead) to (no target — T or default)"))
  ;; §3 — formula without work: the targetless --formula shape.
  (should (equal (gascity-sling--header-sentence nil "pancakes" "mayor")
                 "Run pancakes (formula) on mayor"))
  ;; §4 — formula with work: the --on shape, drained by the target
  ;; (needs-convoy on the cached recipe).
  (should (equal (gascity-sling--header-sentence
                  "bl-5ja" "build-basic"
                  "hello-world/gc.implementation-worker"
                  gascity-sling-test--drain-recipe)
                 "Run build-basic against bead bl-5ja, drained by hello-world/gc.implementation-worker"))
  ;; §5a — the same drain recipe with a city-scoped target.
  (should (equal (gascity-sling--header-sentence
                  "bl-5ja" "build-basic" "mayor"
                  gascity-sling-test--drain-recipe)
                 "Run build-basic against bead bl-5ja, drained by mayor")))

(ert-deftest gascity-test-sling-header-sentence-partial-scopes ()
  "The mockup hints stand in for each missing half of the sentence —
plain without target, plain without work, formula without target — and
freeform task text renders as the text itself, not `bead <id>' (the
id heuristic: one dash joining two alphanumeric runs)."
  (should (equal (gascity-sling--header-sentence "bl-5ja" nil nil)
                 "Sling bead bl-5ja to (no target — T or default)"))
  (should (equal (gascity-sling--header-sentence nil nil "mayor")
                 "Sling (no work — A or point at a bead) to mayor"))
  (should (equal (gascity-sling--header-sentence nil "pancakes" nil)
                 "Run pancakes (formula) on (no target — T or default)"))
  (should (equal
           (gascity-sling--header-sentence "fix the flaky timer test" nil "mayor")
           "Sling fix the flaky timer test to mayor")))

(ert-deftest gascity-test-sling-header-sentence-non-convoy-recipe ()
  "The `on' shape with a recipe that needs no convoy keeps the §3
`on <target>' preposition; a missing recipe degrades to the same
wording — no synchronous gc read on the render path (D9, WI-1)."
  (should (equal (gascity-sling--header-sentence
                  "bl-5ja" "pancakes" "mayor"
                  gascity-sling-test--plain-recipe)
                 "Run pancakes against bead bl-5ja, on mayor"))
  ;; Recipe nil (cold cache): degrade, never read gc.
  (should (equal (gascity-sling--header-sentence
                  "bl-5ja" "pancakes" "mayor" nil)
                 "Run pancakes against bead bl-5ja, on mayor")))

(ert-deftest gascity-test-sling-scope-info-renders-the-sentence ()
  "The menu header carries the sentence (the old field list is gone):
`gascity-sling--scope-info' wraps it in the raw unwrapped `(:info …)'
spec, reads the work from `:work' or the legacy `:arg' slot, and
passes the cached recipe through for the `drained by' clause (WI-1)."
  (should (equal (gascity-sling--scope-info
                   (list :formula nil :target nil :arg nil) nil)
                 (list :info "Sling (no work — A or point at a bead) to (no target — T or default)")))
  (should (equal (gascity-sling--scope-info
                   (list :formula nil :target "mayor" :work "bl-5ja") nil)
                 (list :info "Sling bead bl-5ja to mayor")))
  (should (equal (gascity-sling--scope-info
                   (list :formula "build-basic" :target "mayor" :arg "bl-5ja")
                   gascity-sling-test--drain-recipe)
                 (list :info "Run build-basic against bead bl-5ja, drained by mayor"))))
;;; WI-9 (REQ-012): launch memory and menu state

(ert-deftest gascity-test-sling-launch-records-target-memory ()
  "A real formula sling records its target under (city . formula) in
`gascity-sling--target-memory' — the Who default derivation's memory
tier — while the post-launch forget clears only the open-menu state:
launch memory and menu state are two different things."
  (let ((gascity-sling--target-memory nil)
        (gascity-sling--remembered
         (list (cons gascity-sling-test--city
                     (cons (list :city gascity-sling-test--city
                                 :formula "e2e-demo" :target "mayor" :arg "bl-1")
                           nil))))
        (scope (list :city gascity-sling-test--city :formula "e2e-demo"
                     :target "mayor" :arg "bl-1"))
        dispatched)
    (gascity-sling-test--with-menu scope
      (cl-letf (((symbol-function 'gascity-formula-recipe-cached)
                 (lambda (_name) nil))
                ((symbol-function 'gascity-sling-formula--current-values)
                 (lambda () nil))
                ((symbol-function 'gascity-sling-formula--dispatch)
                 (lambda (&rest _) (push t dispatched))))
        (call-interactively #'gascity-sling-dispatch-run)
        (should (= (length dispatched) 1))
        (should (equal (cdr (assoc (cons gascity-sling-test--city "e2e-demo")
                                   gascity-sling--target-memory))
                       "mayor"))
        ;; The real launch forgets the menu state, never the memory.
        (should-not (assoc gascity-sling-test--city
                           gascity-sling--remembered))))))

(ert-deftest gascity-test-sling-preview-records-no-target-memory ()
  "`p' previews without touching the launch memory: only a real `s'
records the (city, formula) target."
  (let ((gascity-sling--target-memory nil)
        (scope (list :city gascity-sling-test--city :formula "e2e-demo"
                     :target "mayor" :arg "bl-1"))
        previewed)
    (gascity-sling-test--with-menu scope
      (cl-letf (((symbol-function 'gascity-formula-recipe-cached)
                 (lambda (_name) nil))
                ((symbol-function 'gascity-sling-formula--current-values)
                 (lambda () nil))
                ((symbol-function 'gascity-sling-formula--dispatch)
                 (lambda (_r _t _a _v &optional preview _nudge _title)
                   (setq previewed preview))))
        (call-interactively #'gascity-sling-dispatch-preview)
        (should previewed)
        (should (null gascity-sling--target-memory))))))

(ert-deftest gascity-test-sling-plain-launch-records-nil-formula-memory ()
  "A plain launch has no formula, so its target records under the
(city, nil) pair (WI-3's rule 2 reads it back for the next plain
sling) — never under a formula."
  (let ((gascity-sling--target-memory nil)
        (scope (list :city gascity-sling-test--city :formula nil
                     :target nil :arg nil)))
    (gascity-sling-test--with-menu scope
      (cl-letf (((symbol-function 'gascity-sling--read-work)
                 (lambda (&optional _) "gce-1"))
                ((symbol-function 'gascity-sling--read-agent)
                 (lambda (_p &optional _i &rest _) "sess-1"))
                ((symbol-function 'gascity-command-act-async)
                 (lambda (&rest _))))
        (call-interactively #'gascity-sling-dispatch-run)
        (should (equal (cdr (assoc (cons gascity-sling-test--city nil)
                                   gascity-sling--target-memory #'equal))
                       "sess-1"))))))

(ert-deftest gascity-test-sling-refused-launch-records-no-target-memory ()
  "A launch the validation refuses records no target memory: the
recording runs after the dispatch, so a `user-error' thrown before any
gc invocation never reaches it."
  (let ((gascity-sling--target-memory nil)
        (scope (list :city gascity-sling-test--city :formula "e2e-demo"
                     :target "mayor" :arg "bl-1")))
    (gascity-sling-test--with-menu scope
      (cl-letf (((symbol-function 'gascity-formula-recipe-cached)
                 (lambda (_name) nil))
                ((symbol-function 'gascity-sling-formula--current-values)
                 (lambda () nil))
                ((symbol-function 'gascity-sling-formula--dispatch)
                 (lambda (&rest _)
                   (user-error "Var summary_path must be set"))))
        (should-error (call-interactively #'gascity-sling-dispatch-run)
                      :type 'user-error)
        (should (null gascity-sling--target-memory))))))

(ert-deftest gascity-test-sling-blank-target-records-no-target-memory ()
  "A blank target records no memory: the dispatch's own shape building
drops it, so it was never a target the launch really used."
  (let ((gascity-sling--target-memory nil)
        (scope (list :city gascity-sling-test--city :formula "e2e-demo"
                     :target nil :arg "bl-1"))
        dispatched)
    (gascity-sling-test--with-menu scope
      (cl-letf (((symbol-function 'gascity-formula-recipe-cached)
                 (lambda (_name) nil))
                ((symbol-function 'gascity-sling-formula--current-values)
                 (lambda () nil))
                ((symbol-function 'gascity-sling--read-agent)
                 (lambda (_p &optional _i &rest _) ""))
                ((symbol-function 'gascity-sling-formula--dispatch)
                 (lambda (&rest _) (push t dispatched))))
        (call-interactively #'gascity-sling-dispatch-run)
        (should (= (length dispatched) 1))
        (should (null gascity-sling--target-memory))))))

(ert-deftest gascity-test-sling-reset-clears-values-too ()
  "`x' clears the infix values alongside the scope: the re-setup carries
no `:value', so no var or routing flag survives the reset (REQ-012).
The per-(city, formula) launch memory is not menu state — `x' keeps it."
  (let ((gascity-sling--target-memory
         (list (cons (cons gascity-sling-test--city "e2e-demo") "mayor")))
        (scope (list :city gascity-sling-test--city :formula "e2e-demo"
                     :target "mayor" :arg "bl-1"))
        captured)
    (cl-letf (((symbol-function 'transient-scope) (lambda () scope))
              ((symbol-function 'transient-setup)
               (lambda (_name _l _s &rest args) (setq captured args))))
      (call-interactively #'gascity-sling-dispatch-reset)
      (dolist (key '(:formula :target :arg))
        (should (null (plist-get (plist-get captured :scope) key))))
      (should (equal (plist-get (plist-get captured :scope) :city)
                     gascity-sling-test--city))
      (should (null (plist-get captured :value)))
      (should-not (assoc gascity-sling-test--city
                         gascity-sling--remembered))
      ;; Launch memory survives the reset: only the menu state is cleared.
      (should (equal (cdr (assoc (cons gascity-sling-test--city "e2e-demo")
                                  gascity-sling--target-memory))
                     "mayor")))))
;;; The launch follow offer (WI-8, REQ-009)

(defconst gascity-sling-test--launched
  '((schema_version . "1") (ok . t) (success . t) (target . "mayor")
    (routed . t) (queued) (dry_run) (method . "on-formula")
    (molecule_id . "ga-1") (workflow_id . "wf-77")
    (convoy_id . "ga-2") (bead_id . "gce-9") (formula . "do-work"))
  "A successful formula `gc sling --json' payload, as gascity decodes
it (false and null both read nil): the created workflow root bead is
`molecule_id', the work bead `bead_id'.")

(ert-deftest gascity-test-sling-launched-root-is-the-payload-root ()
  "The created workflow root comes from the payload's `molecule_id' —
the schema's \"Created molecule/root workflow bead ID\" — and nothing
else: a blank or absent root, or a non-alist result (a failed JSON
parse hands back raw stdout), yields nil rather than an id the offer
would be guessing at."
  (should (equal (gascity-sling--launched-root gascity-sling-test--launched)
                 "ga-1"))
  (should-not (gascity-sling--launched-root
                '((ok . t) (workflow_id . "wf-77") (bead_id . "gce-9"))))
  (should-not (gascity-sling--launched-root
                '((molecule_id . "") (workflow_id . "wf-77"))))
  (should-not (gascity-sling--launched-root "raw stdout")))

(ert-deftest gascity-test-sling-launched-formula-and-work ()
  "The echo's parenthetical names the payload's own formula and work
bead, falling back to the dispatch's formula name and arg when the
payload does not carry them."
  (should (equal (gascity-sling--launched-formula
                  gascity-sling-test--launched "fallback")
                 "do-work"))
  (should (equal (gascity-sling--launched-formula "raw stdout" "fb")
                 "fb"))
  (should (equal (gascity-sling--launched-work
                  gascity-sling-test--launched "fallback")
                 "gce-9"))
  (should (equal (gascity-sling--launched-work
                  '((ok . t) (bead_id . "")) "gce-arg")
                 "gce-arg")))

(ert-deftest gascity-test-sling-newest-run-root-since-launch ()
  "The fallback picks the newest run root created at or after the
launch — carrying its rig store — never an older run, never a row it
cannot date, and nothing when the launch created none."
  (let ((beads `(((id . "ga-old") (created_at . "2026-09-27T10:00:00Z"))
                 ((id . "ga-new") (created_at . "2026-09-27T11:00:00Z")
                  (gascity-rig . "gascity.el"))
                 ((id . "ga-mid") (created_at . "2026-09-27T10:30:00Z"))
                 ((id . "ga-undated")))))
    (should (equal (gascity-sling--newest-run-root
                    beads (gascity-ui-parse-time "2026-09-27T10:15:00Z"))
                   '("ga-new" . "gascity.el")))
    ;; A root created exactly at SINCE counts: the launch's own second.
    (should (equal (gascity-sling--newest-run-root
                    beads (gascity-ui-parse-time "2026-09-27T11:00:00Z"))
                   '("ga-new" . "gascity.el")))
    ;; Nothing created since: no offer is better than a guess.
    (should-not (gascity-sling--newest-run-root
                 beads (gascity-ui-parse-time "2026-09-27T12:00:00Z")))
    (should-not (gascity-sling--newest-run-root nil 0.0))))

(ert-deftest gascity-test-sling-follow-offer-binds-one-F-jump ()
  "The offer echoes `Launched workflow <id> (<formula> on <work>) — F:
run view' and installs exactly one momentary binding: `F' jumps to
`gascity-run-show' on the root — in the owning rig store when known —
and any other key falls through to its own binding, the map holding
nothing else."
  (let ((shown nil)
        (echos nil)
        (pch pre-command-hook)
        (otlm overriding-terminal-local-map))
    (cl-letf (((symbol-function 'gascity-run-show)
               (lambda (run &optional _convoy rig)
                 (push (list run rig) shown)))
              ((symbol-function 'message)
               (lambda (format &rest args)
                 (push (apply #'format format args) echos))))
      (unwind-protect
          (progn
            (gascity-sling--follow-offer "ga-1" "do-work" "gce-9" "gascity.el")
            (should (equal (car echos)
                           "Launched workflow ga-1 (do-work on gce-9) — F: run view"))
            (let ((map overriding-terminal-local-map))
              (should (keymapp map))
              ;; Only `F': any other key dismisses and runs its own
              ;; binding.
              (should (commandp (lookup-key map "F")))
              (should-not (lookup-key map "x"))
              ;; The jump.
              (call-interactively (lookup-key map "F"))
              (should (equal shown '(("ga-1" "gascity.el"))))))
        ;; Restore the momentary state by hand: batch tests send no
        ;; keys, so the map and its pre-command hook would linger.
        (setq pre-command-hook pch
              overriding-terminal-local-map otlm)))))

(defun gascity-sling-test--dispatched-handler ()
  "Return the launch handler a formula dispatch attaches, with the
act stubbed to capture it."
  (let ((handlers nil))
    (cl-letf (((symbol-function 'gascity-command-act-async)
               (lambda (_command &rest kwargs)
                 (when-let* ((handler (plist-get kwargs :on-success)))
                   (push handler handlers)))))
      (gascity-sling-formula--dispatch
       (gascity-domain-decode 'gascity-formula '((name . "do-work")))
       "sess-1" "gce-9" nil))
    (car handlers)))

(ert-deftest gascity-test-sling-formula-launch-attaches-the-offer-plain-does-not ()
  "`s' dispatches exactly as today in both paths (D9): the formula
path alone attaches the launch handler — the follow offer, REQ-009 —
while the plain route keeps the plain act and its plain echo, with no
handler and no offer."
  ;; The formula path rides the handler along on the act.
  (should (functionp (gascity-sling-test--dispatched-handler)))
  ;; The plain path: no handler on the act, no offer at all.
  (let ((kwargs nil)
        (offers nil)
        (scope (list :city gascity-sling-test--city :formula nil
                     :target "sess-9" :arg "gce-abc")))
    (cl-letf (((symbol-function 'gascity-command-act-async)
               (lambda (_command &rest kw) (push kw kwargs)))
              ((symbol-function 'gascity-sling--follow-offer)
               (lambda (&rest _) (push t offers)))
              ((symbol-function 'gascity--refresh-current-view) #'ignore))
      (gascity-sling-test--with-menu scope
        (call-interactively #'gascity-sling-dispatch-run))
      (should (= (length kwargs) 1))
      (should-not (plist-get (car kwargs) :on-success))
      (should-not offers))))

(ert-deftest gascity-test-sling-launch-handler-offers-the-created-root ()
  "The handler turns the payload's created root into the echo plus the
`F' jump — without touching the store (the payload already answered)
or blocking anything (D9): the offer is its whole report."
  (let ((maps nil)
        (shown nil)
        (echos nil)
        (fetches nil))
    (cl-letf (((symbol-function 'set-transient-map)
               (lambda (map &rest _) (push map maps)))
              ((symbol-function 'gascity-run-show)
               (lambda (run &optional _convoy rig)
                 (push (list run rig) shown)))
              ((symbol-function 'gascity-rigs-cached)
               (lambda (&optional _dir) nil))
              ((symbol-function 'message)
               (lambda (format &rest args)
                 (push (apply #'format format args) echos)))
              ((symbol-function 'gascity-store-fetch)
               (lambda (&rest args) (push args fetches))))
      (let ((default-directory gascity-sling-test--city))
        (funcall (gascity-sling--launch-handler
                  (gascity-command-sling :target "sess-1" :arg "gce-9"
                                         :on "do-work")
                  "do-work" "gce-9")
                 gascity-sling-test--launched))
      (should (null fetches))
      (should (equal (car echos)
                     "Launched workflow ga-1 (do-work on gce-9) — F: run view"))
      (should (= (length maps) 1))
      (should (commandp (lookup-key (car maps) "F")))
      (call-interactively (lookup-key (car maps) "F"))
      ;; A cold rig memo: the jump opens the run in the city store.
      (should (equal shown '(("ga-1" nil)))))))

(ert-deftest gascity-test-sling-launch-handler-fallback-resolves-newest ()
  "A payload without a root (the field WI-11 confirms on a live
launch) does not guess and does not give up: the newest run root
created since the launch is resolved through the store — one
run-roots read of the city's stores — and the offer names it."
  (let ((now (current-time))
        (maps nil)
        (echos nil)
        (fetches nil))
    (cl-letf (((symbol-function 'set-transient-map)
               (lambda (map &rest _) (push map maps)))
              ((symbol-function 'message)
               (lambda (format &rest args)
                 (push (apply #'format format args) echos)))
              ((symbol-function 'gascity-store-fetch)
               (lambda (args callback &optional _errback &rest _)
                 (push args fetches)
                 (funcall callback
                          `(:beads
                            (((id . "ga-old")
                              (created_at
                               . ,(format-time-string
                                   "%Y-%m-%dT%H:%M:%SZ"
                                   (time-subtract now 3600) t)))
                             ((id . "ga-new")
                              (created_at
                               . ,(format-time-string
                                   "%Y-%m-%dT%H:%M:%SZ" (time-add now 30) t))
                              (gascity-rig . "gascity.el")))
                            :errors nil)))))
      (funcall (gascity-sling--launch-handler
                (gascity-command-sling :target "sess-1" :arg "gce-9"
                                       :on "do-work")
                "do-work" "gce-9")
               '((ok . t) (success . t) (target . "mayor")
                 (routed . t) (queued) (dry_run) (method . "on-formula")
                 (bead_id . "gce-9")))
      (should (equal (car fetches) gascity-sling--run-roots-key))
      (should (equal (car echos)
                     "Launched workflow ga-new (do-work on gce-9) — F: run view"))
      (should (= (length maps) 1)))))

(ert-deftest gascity-test-sling-launch-handler-no-root-plain-echo ()
  "A launch that resolves no root — no payload field, and no run root
created since it started — keeps the plain success echo and never
offers a jump: better no offer than a wrong one."
  (let ((now (current-time))
        (maps nil)
        (echos nil))
    (cl-letf (((symbol-function 'set-transient-map)
               (lambda (map &rest _) (push map maps)))
              ((symbol-function 'message)
               (lambda (format &rest args)
                 (push (apply #'format format args) echos)))
              ((symbol-function 'gascity-store-fetch)
               (lambda (_args callback &optional _errback &rest _)
                 (funcall callback
                          `(:beads
                            (((id . "ga-old")
                              (created_at
                               . ,(format-time-string
                                   "%Y-%m-%dT%H:%M:%SZ"
                                   (time-subtract now 3600) t))))
                            :errors nil)))))
      (funcall (gascity-sling--launch-handler
                (gascity-command-sling :target "sess-1" :arg "gce-9"
                                       :on "do-work")
                "do-work" "gce-9")
               '((ok . t) (success . t) (target . "mayor")
                 (routed . t) (queued) (dry_run) (method . "on-formula")))
      ;; The shared helper now knows the `sling' verb (review F1); the
      ;; target is the command's own, not the payload's answer.
      (should (equal (car echos) "Slung sess-1"))
      (should-not maps))))
;;; WI-3: the derived Who default (REQ-005)

(defconst gascity-sling-test--agent-list
  '((agents . [((name . "dog-1") (qualified_name . "bd.dog-1")
                (scope . "city"))
               ((name . "implementation-worker")
                (qualified_name . "hello-world/gc.implementation-worker")
                (scope . "rig"))
               ((name . "run-operator")
                (qualified_name . "hello-world/gc.run-operator")
                (scope . "rig"))]))
  "A `gc agent list' payload for the roster: one city-scoped agent,
two rig-scoped ones, and exactly one rig-scoped
`gc.implementation-worker' template.")

(defmacro gascity-sling-test--with-agent-list (payload &rest body)
  "Run BODY with the store's cached `gc agent list' payload as PAYLOAD.
The derivation reads the cache (`gascity-store-get'), never spawns —
this stub feeds it."
  (declare (indent 1) (debug t))
  `(cl-letf (((symbol-function 'gascity-store-get)
              (lambda (_args &optional _dir)
                (list :status 'ready :data ,payload))))
     ,@body))

(ert-deftest gascity-test-sling-derive-target-precedence ()
  "The rules fire in the design's order (REQ-005): the work bead's rig
default beats the target memory, the memory beats the
implementation-worker convention; each rule falls through on a miss."
  (let* ((city gascity-sling-test--city)
         (scope (list :city city :formula "build-basic" :target nil :arg "hw-12"))
         (roster (list (list :name "hello-world/gc.implementation-worker"
                             :rig "hello-world")))
         (memory (list (cons (cons city "build-basic") "hello-world/gc.reviewer"))))
    ;; Rule 1 over rules 2 and 3: the rig's default target answers.
    (cl-letf (((symbol-function 'gascity-rigs-cached)
               (lambda (&rest _)
                 (list (gascity-rig :name "hello-world" :prefix "hw"
                                   :default-sling-target
                                   "hello-world/gc.run-operator")))))
      (should (equal (gascity-sling--derive-target scope roster memory)
                     '(:target "hello-world/gc.run-operator"
                       :source rig-default))))
    ;; The plural default backs the singular, deterministically: its
    ;; first element, never gc's random pick — a shown default must
    ;; not flicker between renders.
    (cl-letf (((symbol-function 'gascity-rigs-cached)
               (lambda (&rest _)
                 (list (gascity-rig :name "hello-world" :prefix "hw"
                                   :default-sling-targets
                                   '("hello-world/gc.first"
                                     "hello-world/gc.second"))))))
      (should (equal (gascity-sling--derive-target scope roster memory)
                     '(:target "hello-world/gc.first" :source rig-default))))
    ;; Rule 1 misses (the rig reports no defaults): the memory.
    (cl-letf (((symbol-function 'gascity-rigs-cached)
               (lambda (&rest _)
                 (list (gascity-rig :name "hello-world" :prefix "hw")))))
      (should (equal (gascity-sling--derive-target scope roster memory)
                     '(:target "hello-world/gc.reviewer" :source memory)))
      ;; Rules 1 and 2 miss: the convention — the roster's single
      ;; rig-scoped implementation worker.
      (should (equal (gascity-sling--derive-target scope roster nil)
                     '(:target "hello-world/gc.implementation-worker"
                       :source implementation-worker))))
    ;; Nothing derives at all: nil, never a prompt-blocking default.
    (cl-letf (((symbol-function 'gascity-rigs-cached) (lambda (&rest _) nil)))
      (should-not (gascity-sling--derive-target scope nil nil)))))

(ert-deftest gascity-test-sling-derive-target-rig-default-fail-soft ()
  "Rule 1 skips fail-soft (Open Implementation Details): freeform
work text, a prefixless id, an unknown prefix or a cold rig memo never
error — the later rules still answer."
  (let* ((city gascity-sling-test--city)
         (memory (list (cons (cons city "build-basic") "hello-world/gc.reviewer")))
         (roster (list (list :name "hello-world/gc.implementation-worker"
                             :rig "hello-world"))))
    (dolist (work '("fix the docs"        ; freeform text — no prefix
                    "plaincity"            ; prefixless id
                    "zzz-9"))              ; a prefix no rig owns
      (let ((scope (list :city city :formula "build-basic" :target nil :arg work)))
        (cl-letf (((symbol-function 'gascity-rigs-cached)
                   (lambda (&rest _)
                     (list (gascity-rig :name "hello-world" :prefix "hw"
                                       :default-sling-target "hw/gc.one")))))
          ;; The rig default exists, but the work is not its bead:
          ;; the memory answers.
          (should (equal (gascity-sling--derive-target scope roster memory)
                         '(:target "hello-world/gc.reviewer" :source memory))))))
    ;; A cold rig memo with a real work bead: rule 1 still misses.
    (let ((scope (list :city city :formula "build-basic" :target nil :arg "hw-12")))
      (cl-letf (((symbol-function 'gascity-rigs-cached) (lambda (&rest _) nil)))
        (should (equal (gascity-sling--derive-target scope roster memory)
                       '(:target "hello-world/gc.reviewer" :source memory)))))))

(ert-deftest gascity-test-sling-derive-target-exactly-one-worker ()
  "The convention's exactly-one rule: one rig-scoped
`gc.implementation-worker' template derives; two (one per rig) are
ambiguous and skip; the same agent twice is still one; a city-scoped
worker never counts; a live session's suffixed instance is not the
template; none derives nothing."
  (let* ((one (list (list :name "hello-world/gc.implementation-worker"
                          :rig "hello-world")
                    (list :name "hello-world/gc.run-operator" :rig "hello-world")
                    (list :name "bd.dog-1" :rig nil)))
         (worker #'gascity-sling--implementation-worker-target))
    (should (equal (funcall worker one)
                   "hello-world/gc.implementation-worker"))
    ;; The same agent twice (a configured agent joined to its live
    ;; session) is still exactly one.
    (should (equal (funcall worker (append one (list (car one))))
                   "hello-world/gc.implementation-worker"))
    ;; Two rigs, one worker each: ambiguous — no default.
    (should-not (funcall worker
                         (append one
                                 (list (list :name
                                             "other-rig/gc.implementation-worker"
                                             :rig "other-rig")))))
    ;; A city-scoped worker does not count.
    (should-not (funcall worker
                         (list (list :name "gc.implementation-worker" :rig nil))))
    ;; A live session instance (a pool slot, `-18') is not the
    ;; template — never a convention answer.
    (should-not (funcall worker
                         (list (list :name
                                     "hello-world/gc.implementation-worker-18"
                                     :rig "hello-world"))))
    ;; None at all.
    (should-not (funcall worker
                         (list (list :name "hello-world/gc.run-operator"
                                     :rig "hello-world"))))))

(ert-deftest gascity-test-sling-derive-target-formula-run-target ()
  "The formula-derived Who default (ga-rghou): build-basic on a bead of
  a rig derives the QUALIFIED `<bead-rig>/gc.run-operator'; the rig
  default and the memory still win; freeform work, an unknown prefix
  and a cold memo/recipe never derive (fail-soft)."
  (let* ((city gascity-sling-test--city)
         (scope (list :city city :formula "build-basic" :target nil
                      :work "hw-aij"))
         (recipe gascity-sling-test--live-build-basic)
         (roster (list (list :name "hello-world/gc.implementation-worker"
                             :rig "hello-world")))
         (rigs (list (gascity-rig :name "hello-world" :prefix "hw"))))
    (cl-letf (((symbol-function 'gascity-rigs-cached)
               (lambda (&rest _) rigs)))
      ;; The formula rule, between the memory and the convention.
      (should (equal (gascity-sling--derive-target scope roster nil recipe)
                     '(:target "hello-world/gc.run-operator"
                       :source formula-run-target)))
      ;; The rig default still wins.
      (cl-letf (((symbol-function 'gascity-rigs-cached)
                 (lambda (&rest _)
                   (list (gascity-rig :name "hello-world" :prefix "hw"
                                     :default-sling-target
                                     "hello-world/gc.other")))))
        (should (equal (gascity-sling--derive-target scope roster nil recipe)
                       '(:target "hello-world/gc.other"
                         :source rig-default))))
      ;; The per-(city, formula) memory still wins.
      (should (equal (gascity-sling--derive-target
                      scope roster
                      (list (cons (cons city "build-basic")
                                  "hello-world/gc.remembered"))
                      recipe)
                     '(:target "hello-world/gc.remembered" :source memory)))
      ;; Freeform work and an unknown prefix resolve no rig: the formula
      ;; rule skips and the convention (or nothing) answers.
      (dolist (work '("fix the docs" "zzz-9"))
        (let ((free (plist-put (copy-sequence scope) :work work)))
          (should (equal (gascity-sling--derive-target free roster nil recipe)
                         '(:target "hello-world/gc.implementation-worker"
                           :source implementation-worker)))
          (should-not (gascity-sling--derive-target free nil nil recipe))))
      ;; A cold rig memo skips the formula rule too.
      (cl-letf (((symbol-function 'gascity-rigs-cached)
                 (lambda (&rest _) nil)))
        (should (equal (gascity-sling--derive-target scope roster nil recipe)
                       '(:target "hello-world/gc.implementation-worker"
                         :source implementation-worker)))))))

(ert-deftest gascity-test-sling-derive-target-reads-recipe-from-cache ()
  "The render-path derivation reads the picked formula's recipe from
  the cache only (`gascity-formula-recipe-remembered'): a warmed entry
  derives the formula rule, a cold one skips it without spawning gc."
  (let* ((city gascity-sling-test--city)
         (scope (list :city city :formula "build-basic" :target nil
                      :work "hw-aij"))
         (roster (list (list :name "hello-world/gc.implementation-worker"
                             :rig "hello-world")))
         (rigs (list (gascity-rig :name "hello-world" :prefix "hw"))))
    (cl-letf (((symbol-function 'gascity-sling--roster)
               (lambda (&optional _) roster))
              ((symbol-function 'gascity-rigs-cached)
               (lambda (&rest _) rigs))
              ((symbol-function 'gascity-context-scope-key)
               (lambda (&optional _) city))
              ((symbol-function 'gascity-command-formula-show!)
               (lambda (&rest _)
                 (error "the derivation must read the recipe cache only"))))
      ;; Warmed: the remembered recipe answers the formula rule.
      (let ((gascity-formula-recipe-cache
             (list (cons (cons city "build-basic")
                         gascity-sling-test--live-build-basic))))
        (should (equal (gascity-sling--derived-target scope)
                       '(:target "hello-world/gc.run-operator"
                         :source formula-run-target))))
      ;; Cold: no recipe, no formula rule — and still no gc read.
      (let ((gascity-formula-recipe-cache nil))
        (should (equal (gascity-sling--derived-target scope)
                       '(:target "hello-world/gc.implementation-worker"
                         :source implementation-worker)))))))

(ert-deftest gascity-test-sling-derive-target-follows-bead-scope ()
  "The derivation follows the bead's scope: a city bead derives the
city's mayor and never a rig target; a rig bead derives its rig's
worker and never the city's mayor; memory and formula answers from
another scope are skipped; freeform work keeps the legacy convention."
  (let* ((city gascity-sling-test--city)
         (roster (list (list :name "mayor" :rig nil)
                       (list :name "hello-world/gc.implementation-worker"
                             :rig "hello-world")))
         (rigs (list (gascity-rig :name "bright-lights" :prefix "bl" :hq t)
                     (gascity-rig :name "hello-world" :prefix "hw")))
         (city-scope (list :city city :formula "build-basic" :target nil
                           :work "bl-5ja"))
         (rig-scope (list :city city :formula "build-basic" :target nil
                          :work "hw-aij")))
    (cl-letf (((symbol-function 'gascity-rigs-cached)
               (lambda (&rest _) rigs)))
      ;; A city bead (prefix resolves to the HQ rig) derives the mayor.
      (should (equal (gascity-sling--derive-target city-scope roster nil)
                     '(:target "mayor" :source implementation-worker)))
      ;; A rig bead derives its rig's worker, not the mayor.
      (should (equal (gascity-sling--derive-target rig-scope roster nil)
                     '(:target "hello-world/gc.implementation-worker"
                       :source implementation-worker)))
      ;; A rig-scoped memory does not fit a city bead.
      (should (equal (gascity-sling--derive-target
                      city-scope roster
                      (list (cons (cons city "build-basic")
                                  "hello-world/gc.reviewer")))
                     '(:target "mayor" :source implementation-worker)))
      ;; A city-scoped memory fits a city bead.
      (should (equal (gascity-sling--derive-target
                      city-scope roster
                      (list (cons (cons city "build-basic") "mayor")))
                     '(:target "mayor" :source memory)))
      ;; A city bead's formula run-operator is rig-scoped: skipped.
      (should (equal (gascity-sling--derive-target
                      city-scope roster nil gascity-sling-test--live-build-basic)
                     '(:target "mayor" :source implementation-worker)))
      ;; Freeform work keeps the legacy convention (any single worker).
      (should (equal (gascity-sling--derive-target
                      (plist-put (copy-sequence city-scope) :work "fix the docs")
                      roster nil)
                     '(:target "hello-world/gc.implementation-worker"
                       :source implementation-worker))))))

(ert-deftest gascity-test-sling-target-memory-hit-and-miss ()
  "The per-(city, formula) target memory: a launch records its target,
the same pair derives it back (hit), another formula or another city
misses, a plain launch records under a nil formula, and an empty
target records nothing."
  (let ((city gascity-sling-test--city)
        (gascity-sling--target-memory nil))
    (gascity-sling--remember-target city "build-basic" "hello-world/gc.run-operator")
    ;; Hit: same city, same formula.
    (should (equal (gascity-sling--memory-target
                    (list :city city :formula "build-basic")
                    gascity-sling--target-memory)
                   "hello-world/gc.run-operator"))
    ;; Miss: another formula.
    (should-not (gascity-sling--memory-target
                 (list :city city :formula "do-work")
                 gascity-sling--target-memory))
    ;; Miss: another city.
    (should-not (gascity-sling--memory-target
                 (list :city "/other/city/" :formula "build-basic")
                 gascity-sling--target-memory))
    ;; A plain launch (no formula) records under nil.
    (gascity-sling--remember-target city nil "mayor")
    (should (equal (gascity-sling--memory-target
                    (list :city city :formula nil)
                    gascity-sling--target-memory)
                   "mayor"))
    ;; An empty target records nothing.
    (gascity-sling--remember-target city "e2e-demo" "")
    (should-not (gascity-sling--memory-target
                 (list :city city :formula "e2e-demo")
                 gascity-sling--target-memory))))

(ert-deftest gascity-test-sling-roster-reads-agent-list ()
  "The derivation's roster is the configured agents of `gc agent
list' — the sling targets (singleton agents and pool templates), not
the live sessions — read from the store's cache only, never a spawn
(D9): a warmed entry answers one plist per agent (`:name' the
qualified name, `:rig' its slash prefix, nil for city scope), a cold
store answers nil, and the full derivation fires the convention rule
over the warmed roster."
  (gascity-test-with-store-stubs reads _actions
    ;; Cold: no entry, no roster — the rule skips fail-soft.
    (should-not (gascity-sling--roster gascity-sling-test--city))
    ;; Warm the entry as the menu entry does; the stub parks the read.
    (gascity-store-request '("agent" "list") :dir gascity-sling-test--city)
    (should (member '("agent" "list") (mapcar #'car reads)))
    (funcall (nth 1 (car reads)) gascity-sling-test--agent-list)
    (should (equal (gascity-sling--roster gascity-sling-test--city)
                   (list (list :name "bd.dog-1" :rig nil)
                         (list :name "hello-world/gc.implementation-worker"
                               :rig "hello-world")
                         (list :name "hello-world/gc.run-operator"
                               :rig "hello-world"))))
    ;; The full derivation over the warmed roster: the single worker
    ;; template, tagged with its source.
    (cl-letf (((symbol-function 'gascity-rigs-cached) (lambda (&rest _) nil)))
      (should (equal (gascity-sling--derived-target
                      (list :city gascity-sling-test--city :formula nil
                            :target nil :arg nil))
                     '(:target "hello-world/gc.implementation-worker"
                       :source implementation-worker))))))

(ert-deftest gascity-test-sling-run-uses-derived-without-prompting ()
  "REQ-005: `s' with no set target and a derivable one launches on it
without prompting, and the launch records it as the city's (city,
formula) target memory."
  (let ((scope (list :city gascity-sling-test--city :formula "build-basic"
                     :target nil :arg "hw-12"))
        (gascity-sling--target-memory nil)
        dispatched)
    (gascity-sling-test--with-menu scope
      (gascity-sling-test--with-agent-list gascity-sling-test--agent-list
        (cl-letf (((symbol-function 'gascity-rigs-cached) (lambda (&rest _) nil))
                  ((symbol-function 'gascity-action--read-session)
                   (lambda (&rest _) (error "a derivable target must not prompt")))
                  ((symbol-function 'gascity-formula-recipe-cached)
                   (lambda (_name) nil))
                  ((symbol-function 'gascity-sling-formula--current-values)
                   (lambda () nil))
                  ((symbol-function 'gascity-sling-formula--dispatch)
                   (lambda (_recipe target _arg _values &optional _dry _nudge _title)
                     (setq dispatched target))))
          (call-interactively #'gascity-sling-dispatch-run)
          (should (equal dispatched "hello-world/gc.implementation-worker"))
          ;; The launch is remembered: the next launch derives it.
          (should (equal (cdr (assoc (cons gascity-sling-test--city "build-basic")
                                     gascity-sling--target-memory #'equal))
                         "hello-world/gc.implementation-worker")))))))

(ert-deftest gascity-test-sling-preview-uses-derived-but-records-nothing ()
  "`p' previews with the derived target — no prompt — but records no
memory: only a real launch is a choice (WI-3)."
  (let ((scope (list :city gascity-sling-test--city :formula nil
                     :target nil :arg "hw-12"))
        (gascity-sling--target-memory nil)
        shown)
    (gascity-sling-test--with-menu scope
      (gascity-sling-test--with-agent-list gascity-sling-test--agent-list
        (cl-letf (((symbol-function 'gascity-rigs-cached) (lambda (&rest _) nil))
                  ((symbol-function 'gascity-action--read-session)
                   (lambda (&rest _) (error "a derivable target must not prompt")))
                  ((symbol-function 'gascity-sling--show-plan)
                   (lambda (command) (setq shown command)))
                  ((symbol-function 'gascity-command-act-async)
                   (lambda (&rest _) (error "a preview must not act"))))
          (call-interactively #'gascity-sling-dispatch-preview)
          (should (equal (gascity-command-line shown)
                         '("gc" "sling" "hello-world/gc.implementation-worker"
                           "hw-12" "--dry-run")))
          (should-not gascity-sling--target-memory))))))

(ert-deftest gascity-test-sling-header-derived-tag ()
  "A target only DERIVED renders in the header sentence (REQ-005,
adapted to the merged one-sentence header of WI-1): what `s' would
launch, no field list; one set with `-T' renders plain; nothing
derivable keeps the no-target hint."
  (let ((info (lambda (scope) (nth 1 (gascity-sling--scope-info scope)))))
    (gascity-sling-test--with-agent-list gascity-sling-test--agent-list
      (should (string-match-p
               "Sling bead hw-12 to hello-world/gc.implementation-worker"
               (funcall info (list :city gascity-sling-test--city :formula nil
                                   :target nil :arg "hw-12"))))
      ;; A set target renders without derivation — `-T' overrides.
      (should (string-match-p
               "Sling bead hw-12 to sess-7"
               (funcall info (list :city gascity-sling-test--city :formula nil
                                   :target "sess-7" :arg "hw-12")))))
    ;; Nothing derivable (cold cache): the no-target hint.
    (should (string-match-p "to (no target — T or default)"
                            (funcall info (list :city gascity-sling-test--city
                                                :formula nil :target nil
                                                :arg nil))))))

(ert-deftest gascity-test-sling-target-read-seeds-derived ()
  "`-T' — the Who picker — is seeded with the derived target (WI-3):
RET keeps it, so a derivable target costs no typing."
  (let (seeded)
    (gascity-sling-test--with-agent-list gascity-sling-test--agent-list
      (cl-letf (((symbol-function 'gascity-rigs-cached) (lambda (&rest _) nil))
                ;; The picker answers from the joined roster's peeks;
                ;; the stub parks the store boundary — hand it the
                ;; fixture so the blocking accessor never runs.
                ((symbol-function 'gascity-sling--roster-cached)
                 (lambda (&optional _) gascity-sling-test--roster))
                ((symbol-function 'gascity-sling--read-agent)
                 (lambda (_prompt &optional initial &rest _)
                   (setq seeded initial) "picked"))
                ((symbol-function 'transient-scope)
                 (lambda () (list :city gascity-sling-test--city :formula nil
                                  :target nil :arg nil)))
                ((symbol-function 'transient-args) (lambda (_p) nil))
                ((symbol-function 'transient-setup) (lambda (&rest _))))
        (call-interactively #'gascity-sling-dispatch-target)
        (should (equal seeded "hello-world/gc.implementation-worker"))))))

(ert-deftest gascity-test-sling-target-read-offers-derived-role ()
  "A derived role default the roster's live-agent rows do not carry is
offered as a `role' candidate, so Tab lists the seed instead of
reporting `[No match]' for it (dogfood ga-40tbg.7)."
  (let (offered)
    ;; The real bright-lights roster lists live agents, never the
    ;; `hello-world/gc.implementation-worker' role the derivation names.
    (cl-letf (((symbol-function 'gascity-agents-roster)
               (lambda (&optional _) '((:name "mayor" :state active))))
              ((symbol-function 'completing-read)
               (lambda (_prompt collection &rest _)
                 (setq offered collection)
                 "hello-world/gc.implementation-worker")))
      (should (equal (gascity-sling--read-agent
                      "Target agent: "
                      "hello-world/gc.implementation-worker")
                     "hello-world/gc.implementation-worker")))
    (should (equal (cdr (assoc "hello-world/gc.implementation-worker" offered))
                   "role"))
    (should (equal (cdr (assoc "mayor" offered)) "city · active"))
    ;; A role the roster DOES carry is not offered twice.
    (cl-letf (((symbol-function 'gascity-agents-roster)
               (lambda (&optional _)
                 '((:name "hello-world/gc.implementation-worker"
                    :rig "hello-world" :state idle))))
              ((symbol-function 'completing-read)
               (lambda (_prompt collection &rest _)
                 (setq offered collection)
                 "hello-world/gc.implementation-worker")))
      (gascity-sling--read-agent "Target agent: "
                                 "hello-world/gc.implementation-worker"))
    (should (= (length (seq-filter
                        (lambda (c)
                          (equal (car c) "hello-world/gc.implementation-worker"))
                        offered))
               1))))

;;; WI-6: the live footer (REQ-007/REQ-010, mockup §1–§5)

;; The footer composes the WI-2 validators (gascity-formula) and the
;; WI-1 shape inference — sibling work items of the same redesign
;; that land as their own commits, so these tests stub each one AT ITS
;; CONTRACT: the predicates with WI-2's real decision rules (or a
;; captured-args stand-in), the builders with their canonical mockup
;; wording — the exact strings of gascity-formula's real builders —
;; the shape rule with WI-1's real body.  At integration the real
;; functions take over; the wording pinning stays meaningful because
;; the stubs mirror them verbatim.

(defun gascity-sling-test--vars-recipe (&optional vars)
  "Decode a minimal build-basic-like recipe with VARS (a raw vector)."
  (gascity-domain-decode
   'gascity-formula
   `((name . "build-basic") ,@(and vars `((vars . ,vars))))))

(defvar gascity-sling-test--footer-values nil
  "The `gascity-sling-formula--current-values' answer inside the tests.
Let-bound by a test to pin the footer's var count; the live infix
reader is stubbed so no transient state is touched.")

(defmacro gascity-sling-test--with-footer-deps (&rest body)
  "Run BODY with the footer's WI-1/WI-2 contract stubbed.
Nothing fires (every predicate answers nil), every builder words the
mockup-exact warning, the shape rule is WI-1's real one, and
`gascity-sling-formula--current-values' answers
`gascity-sling-test--footer-values' (let-bind it).  A test fires a
check by rebinding its predicate inside BODY."
  (declare (indent 0))
  `(let ((gascity-sling--missing-target-warning
          "No target — T to choose, or s will prompt"))
     (cl-letf
         (;; WI-1's shape rule, verbatim.
          ((symbol-function 'gascity-sling--shape)
           (lambda (work formula)
             (cond ((not formula) 'plain)
                   ((not (gascity-formula--blank work)) 'on)
                   (t 'formula))))
          ;; WI-2's scope classifier and lookup, verbatim.
          ((symbol-function 'gascity-agents-scope)
           (lambda (agent)
             (or (plist-get agent :rig)
                 (let ((name (plist-get agent :name)))
                   (if (and (stringp name) (string-search "/" name))
                       (substring name 0 (string-search "/" name))
                     "city")))))
          ((symbol-function 'gascity-agents-roster-scope)
           (lambda (target roster)
             (when-let* ((agent (seq-find (lambda (a)
                                            (equal (plist-get a :name) target))
                                          roster)))
               (gascity-agents-scope agent))))
          ;; WI-2's builders, canonical mockup wording.
          ((symbol-function 'gascity-sling--v2-trap-warning)
           (lambda (&optional rig)
             (format
              "formulas v2 target: this formula needs a rig-scoped target — the chosen city agent will fail with \"unknown formulas v2 target\" (bl-bdj); pick a %s with T"
              (if (gascity-formula--nonblank rig)
                  (format "%s/* agent" rig)
                "rig-scoped agent"))))
          ;; Verbatim WI-2 (gascity-formula): the bead named in full,
          ;; both stores the bead's prefix resolves to — here pinned to
          ;; hello-world, the mockup §5b store.
          ((symbol-function 'gascity-sling--cross-store-warning)
           (lambda (work scope _rigs)
             (format
              "cross-store route: bead %s lives in the %s store but the target reads the %s store — gc will refuse (pick a city agent or a %s agent)"
              work "hello-world" scope "hello-world")))
          ((symbol-function 'gascity-sling--missing-work-warning)
           (lambda (recipe)
             (format "%s drains a bead — pick work with A (or point at one)"
                     (or (gascity-formula-name recipe) "formula"))))
          ((symbol-function 'gascity-sling--missing-vars-warning)
           (lambda (names)
             (and names
                  (format "Missing required vars: %s"
                          (mapconcat #'identity names ", ")))))
          ((symbol-function 'gascity-sling--missing-target-p)
           (lambda (target) (gascity-formula--blank target)))
          ;; The live infix values: the test's let-bound fixture.
          ((symbol-function 'gascity-sling-formula--current-values)
           (lambda () gascity-sling-test--footer-values))
          ;; Nothing fires by default.
          ((symbol-function 'gascity-sling--derived-target)
           (lambda (&optional _) nil))
          ((symbol-function 'gascity-sling--v2-trap-p)
           (lambda (&rest _) nil))
          ((symbol-function 'gascity-sling--cross-store-p)
           (lambda (&rest _) nil))
          ((symbol-function 'gascity-sling--missing-work-p)
           (lambda (&rest _) nil))
          ((symbol-function 'gascity-sling--missing-required-vars)
           (lambda (&rest _) nil)))
       ,@body)))

(ert-deftest gascity-test-sling-footer-ready-plain-sentence ()
  "Mockup §1: a fully answered plain dispatch reads
`✓ Ready — plain route · target mayor (city) · no vars'.  The shape
comes from the WI-1 rule (no formula is the plain shape), the target
word from the roster (mayor is city-scoped), and the plain shape has
no vars at all."
  (gascity-sling-test--with-footer-deps
    (should
     (equal
      (gascity-sling--footer
       (list :city gascity-sling-test--city :formula nil
             :target "mayor" :arg "bl-5ja")
       gascity-sling-test--roster nil)
      "✓ Ready — plain route · target mayor (city) · no vars"))))

(ert-deftest gascity-test-sling-missing-required-vars-nil-recipe-degrades ()
  "A nil recipe (no formula picked — the plain shape) has no required
vars: the real validator degrades to nil instead of signalling.  The
WI-6 footer composes it with the recipe nil on every transient setup,
so an unguarded `gascity-formula-vars' on nil crashed the setup (the
WI-11 bright-lights pass, `No applicable method')."
  (should (null (gascity-sling--missing-required-vars nil nil)))
  (should (null (gascity-sling--missing-required-vars
                 (gascity-sling-test--recipe "pancakes" nil) nil))))

(ert-deftest gascity-test-sling-footer-ready-formula-sentence ()
  "Mockup §3: a formula without work is the targetless `--formula'
shape; pancakes declares no vars, so `0 vars' (not `no vars': a
formula is in scope, it just has nothing to answer)."
  (gascity-sling-test--with-footer-deps
    (should
     (equal
      (gascity-sling--footer
       (list :city gascity-sling-test--city :formula "pancakes"
             :target "mayor" :arg nil)
       gascity-sling-test--roster
       (gascity-domain-decode 'gascity-formula '((name . "pancakes"))))
      "✓ Ready — formula run · target mayor (city) · 0 vars"))))

(ert-deftest gascity-test-sling-footer-ready-on-sentence ()
  "Mockup §4: formula plus work is the targeted `--on' shape; the
vars word counts non-blank answers against the declared vars (2 of
3), and a rig-scoped target renders as just `rig-scoped' — the
qualification a v2 launch needs; the name sits in the Who line."
  (let ((gascity-sling-test--footer-values
         '(("artifact_root" . "plans/e2e-sling-v2/")
           ("push" . "true"))))
    (gascity-sling-test--with-footer-deps
      (should
       (equal
        (gascity-sling--footer
         (list :city gascity-sling-test--city :formula "build-basic"
               :target "hello-world/gc.implementation-worker"
               :arg "bl-5ja")
         gascity-sling-test--roster
         (gascity-sling-test--vars-recipe
          (vector '((name . "artifact_root"))
                  '((name . "push"))
                  '((name . "context_path")))))
        "✓ Ready — on run · target rig-scoped · 2 of 3 vars set")))))

(ert-deftest gascity-test-sling-footer-v2-trap-warning ()
  "Mockup §5a: a city-scoped target on a v2 formula warns verbatim —
and the footer feeds the validator the RECIPE and the target's
ROSTER-SCOPE (never the raw target name); the suggestion rig is the
first rig-scoped roster row (hello-world), a cold roster degrades to
the generic wording.  The warning is a string — it never blocks `s'."
  (let ((recipe (gascity-sling-test--vars-recipe))
        (trap-args nil))
    (gascity-sling-test--with-footer-deps
      (cl-letf (((symbol-function 'gascity-sling--v2-trap-p)
                 (lambda (r scope)
                   (setq trap-args (list r scope))
                   t)))
        (should
         (equal
          (gascity-sling--footer
           (list :city gascity-sling-test--city :formula "build-basic"
                 :target "mayor" :arg "bl-5ja")
           gascity-sling-test--roster recipe)
          "⚠ formulas v2 target: this formula needs a rig-scoped target — the chosen city agent will fail with \"unknown formulas v2 target\" (bl-bdj); pick a hello-world/* agent with T"))))
    (should (eq (nth 0 trap-args) recipe))
    (should (equal (nth 1 trap-args) "city"))
    ;; Cold roster: the suggestion stays generic.
    (gascity-sling-test--with-footer-deps
      (cl-letf (((symbol-function 'gascity-sling--v2-trap-p)
                 (lambda (&rest _) t)))
        (should
         (equal
          (gascity-sling--footer
           (list :city gascity-sling-test--city :formula "build-basic"
                 :target "mayor" :arg "bl-5ja")
           nil recipe)
          "⚠ formulas v2 target: this formula needs a rig-scoped target — the chosen city agent will fail with \"unknown formulas v2 target\" (bl-bdj); pick a rig-scoped agent with T"))))))

(ert-deftest gascity-test-sling-footer-derived-target-answers-checks ()
  "The Who default (WI-3) is a target for the footer's checks too.
With nothing set, the derived target suppresses the §5c missing-target
warning — `s' will not prompt — and a derived rig-scoped target on a
foreign-store bead shows the §5b cross-store warning before the
launch (the WI-11 bright-lights pass: gc refused the cross-rig launch
the footer had called `⚠ No target')."
  (gascity-sling-test--with-footer-deps
    (cl-letf (((symbol-function 'gascity-sling--derived-target)
               (lambda (&optional _)
                 (list :target "hello-world/gc.implementation-worker"))))
      (should-not
       (string-match-p "No target"
                       (gascity-sling--footer
                        (list :city gascity-sling-test--city
                              :formula nil :target nil :arg "bl-5ja")
                        gascity-sling-test--roster nil)))
      (cl-letf (((symbol-function 'gascity-sling--cross-store-p)
                 (lambda (_work _scope _rigs) t)))
        (should
         (string-match-p "cross-store route"
                         (gascity-sling--footer
                          (list :city gascity-sling-test--city
                                :formula nil :target nil :arg "bl-5ja")
                          gascity-sling-test--roster nil)))))))

(ert-deftest gascity-test-sling-footer-cross-store-warning ()
  "Mockup §5b: a rig-scoped target reading another store than the
work bead warns verbatim — and the footer feeds the validator the
WORK, the target's roster scope and the rig memo
(`gascity-rigs-cached' of the scope's city — nil here, a cold memo,
never a gc read)."
  (let ((cross-args nil))
    (gascity-sling-test--with-footer-deps
      (cl-letf (((symbol-function 'gascity-sling--cross-store-p)
                 (lambda (work scope rigs)
                   (setq cross-args (list work scope rigs))
                   t)))
        (should
         (equal
          (gascity-sling--footer
           (list :city gascity-sling-test--city :formula nil
                 :target "gascity.el/implementation-worker"
                 :arg "hw-ab12")
           (list (list :name "gascity.el/implementation-worker"
                       :rig "gascity.el"))
           nil)
          "⚠ cross-store route: bead hw-ab12 lives in the hello-world store but the target reads the gascity.el store — gc will refuse (pick a city agent or a hello-world agent)"))))
    (should (equal (nth 0 cross-args) "hw-ab12"))
    (should (equal (nth 1 cross-args) "gascity.el"))
    (should (null (nth 2 cross-args)))))

(ert-deftest gascity-test-sling-footer-missing-pieces-stack ()
  "Mockup §5c: the three missing pieces stack as `⚠' lines in order —
missing work for a drain formula, missing required vars, missing
target — the footer prefixes and joins them; no check ever refuses."
  (let ((recipe (gascity-sling-test--vars-recipe)))
    (gascity-sling-test--with-footer-deps
      (cl-letf (((symbol-function 'gascity-sling--missing-work-p)
                 (lambda (r work)
                   (and (eq r recipe) (gascity-formula--blank work))))
                ((symbol-function 'gascity-sling--missing-required-vars)
                 (lambda (r _values)
                   (and (eq r recipe) '("artifact_root")))))
        (should
         (equal
          (gascity-sling--footer
           (list :city gascity-sling-test--city :formula "build-basic"
                 :target nil :arg nil)
           nil recipe)
          "⚠ build-basic drains a bead — pick work with A (or point at one)\n⚠ Missing required vars: artifact_root\n⚠ No target — T to choose, or s will prompt"))))))

(ert-deftest gascity-test-sling-footer-recomputes-across-scope-changes ()
  "REQ-007: the footer is a pure function of the scope — each answer
that lands (the re-setups of a pick, a target, an arg) recomputes it:
the warnings of §5c peel away one by one until the ready sentence
remains, on the same recipe."
  (let ((recipe (gascity-sling-test--vars-recipe)))
    (gascity-sling-test--with-footer-deps
      (cl-letf (((symbol-function 'gascity-sling--missing-work-p)
                 (lambda (r work)
                   (and (eq r recipe) (gascity-formula--blank work)))))
        (let ((base (list :city gascity-sling-test--city
                          :formula "build-basic" :target nil :arg nil)))
          ;; Nothing answered: missing work, missing target.
          (should (equal (gascity-sling--footer base nil recipe)
                         "⚠ build-basic drains a bead — pick work with A (or point at one)\n⚠ No target — T to choose, or s will prompt"))
          ;; The target lands: the missing-target warning goes.
          (should (equal (gascity-sling--footer
                          (plist-put (copy-sequence base) :target "mayor")
                          gascity-sling-test--roster recipe)
                         "⚠ build-basic drains a bead — pick work with A (or point at one)"))
          ;; The work lands: ready.
          (should (equal (gascity-sling--footer
                          (plist-put (plist-put (copy-sequence base)
                                               :target "mayor")
                                     :arg "bl-5ja")
                          gascity-sling-test--roster recipe)
                         "✓ Ready — on run · target mayor (city) · 0 vars")))))))

(ert-deftest gascity-test-sling-footer-info-renders-in-every-setup ()
  "REQ-007: the footer renders as part of every transient setup — the
header group of `gascity-sling--children-specs' carries the footer
`:info' spec on every shape, and its description FUNCTION computes
`gascity-sling--footer' for the live scope (a function, so every
redraw recomputes it; the spec must not be a group's first element).
Parse-time stays pure: no roster read, no footer call — the spec is
built without touching the WI-2 surface, so no other menu test sees
the footer's dependencies."
  (let ((recipe (gascity-domain-decode 'gascity-formula
                                       '((name . "build-basic")))))
    (gascity-sling-test--with-city
      (gascity-test-with-store-stubs _reads _actions
        (gascity-sling-test--with-footer-deps
          (cl-letf (((symbol-function 'gascity-formula-recipe-cached)
                     (lambda (_name) recipe))
                    ((symbol-function 'gascity-context-city-name)
                     (lambda (&optional _dir) "testcity"))
                    ((symbol-function 'gascity-agents--roster)
                     (lambda (_data) gascity-sling-test--roster)))
            (dolist (scope (list
                            (list :city gascity-sling-test--city
                                  :formula "build-basic" :target "mayor"
                                  :arg "bl-5ja")
                            (list :city gascity-sling-test--city
                                  :formula nil :target "mayor"
                                  :arg "bl-5ja")))
              (let* ((groups (gascity-sling--children-specs scope))
                     (footer (aref (nth 0 groups) 2)))
                (should (eq (car footer) :info))
                (should (functionp (cadr footer)))
                ;; The description function renders the live footer of
                ;; this scope — re-evaluated at every format.
                (should
                 (equal (funcall (cadr footer))
                        (gascity-sling--footer
                         scope gascity-sling-test--roster
                         (and (plist-get scope :formula) recipe))))))))))))

(ert-deftest gascity-test-sling-footer-roster-cached-peeks-the-store ()
  "The footer's render path reads the roster from the store's cache —
peeking `status', `session list' and `agent list' (scheduling
background refreshes, never blocking, D9) — and joins them through
WI-2's `gascity-agents--roster'.  The work-bead read stays out: the
footer classifies targets, it does not link beads."
  (gascity-sling-test--with-city
    (gascity-test-with-store-stubs reads _actions
      (let (data)
        (cl-letf (((symbol-function 'gascity-agents--roster)
                   (lambda (payload)
                     (setq data payload)
                     gascity-sling-test--roster)))
          (should (equal
                   (gascity-sling--roster-cached gascity-sling-test--city)
                   gascity-sling-test--roster))
          (should (member '("status") (mapcar #'car reads)))
          (should (member '("session" "list") (mapcar #'car reads)))
          (should (member '("agent" "list") (mapcar #'car reads)))
          ;; The bead-linking join is not the footer's business.
          (should-not (member '("bd" "list") (mapcar #'car reads)))
          ;; The join sees exactly the peeks, keyed like the loaders.
          (should (plist-member data :status))
          (should (plist-member data :sessions))
          (should (plist-member data :agents))
          (should-not (plist-member data :work)))))))
;;; WI-7 (REQ-008): the `P' full preview buffer

(defconst gascity-sling-test--preview-recipe
  '((name . "do-work")
    (description . "Full lifecycle")
    (vars . [((name . "summary_path") (required . t))
             ((name . "mode") (pattern . "\\`[a-z]+\\'"))])
    (steps . [((id . "prepare") (title . "Prepare"))
              ((id . "implement") (title . "Implement")
               (metadata . ((gc.kind . "drain"))))])
    (deps . [((step_id . "implement") (depends_on_id . "prepare"))]))
  "A compiled `gc formula show' payload for the preview: one required
var, one pattern var, a drain step (so the formula needs a convoy),
and two steps of which one needs the other.")

(defun gascity-sling-test--preview-buffer ()
  "Return the live full-preview buffer, whatever city qualified it."
  (seq-find (lambda (b)
              (and (buffer-live-p b)
                   (string-prefix-p "*gc-sling: preview*" (buffer-name b))))
            (buffer-list)))

(defmacro gascity-sling-test--with-preview (reads actions values &rest body)
  "Run BODY with the full preview's gc boundary stubbed and fixtures set.
READS and ACTIONS record the store spawns
(`gascity-test-with-store-stubs'); the recipe cache answers from the
`gascity-sling-test--preview-recipe' fixture, the live var values are
VALUES, and the preview buffer plus the remembered menu state die with
the test."
  (declare (indent 3))
  `(let ((gascity-sling--remembered gascity-sling--remembered))
     (unwind-protect
         (let ((default-directory gascity-sling-test--city))
           (gascity-test-with-store-stubs ,reads ,actions
             (cl-letf (((symbol-function 'gascity-formula-recipe-cached)
                        (lambda (_name)
                          (gascity-domain-decode 'gascity-formula
                                                 gascity-sling-test--preview-recipe)))
                       ((symbol-function 'gascity-sling-formula--current-values)
                        (lambda () ,values))
                       ((symbol-function 'gascity-context-city-name)
                        (lambda (&optional _dir) "testcity"))
                       ((symbol-function 'pop-to-buffer)
                        (lambda (b &rest _) b)))
               ,@body)))
       (dolist (b (buffer-list))
         (when (and (buffer-live-p b)
                    (string-prefix-p "*gc-sling: preview*" (buffer-name b)))
           (let ((kill-buffer-query-functions nil))
             (kill-buffer b)))))))

(ert-deftest gascity-test-sling-full-preview-renders-sections ()
  "`P' paints the preview buffer at once, client-side (REQ-008): the
header sentence, the Validation checks with their full text, the
cached recipe's steps → needs DAG, and the Routing plan section
pending on the async dry run — exactly one gc spawn (the dry run,
the `p' command), nothing synchronous, and the buffer stays pinned
to the entered-from city."
  (gascity-sling-test--with-preview reads actions
      '(("summary_path" . "build/summary.md"))
    (let ((scope (list :city gascity-sling-test--city :formula "do-work"
                       :target "rig/agent" :arg "bl-1")))
      (gascity-sling--full-preview scope nil)
      (let ((buf (gascity-sling-test--preview-buffer)))
        (should buf)
        (with-current-buffer buf
          (should (eq major-mode 'gascity-sling-preview-mode))
          (should (equal default-directory gascity-sling-test--city))
          (let ((text (buffer-string)))
            (should (string-search "Sling preview — testcity" text))
            (should (string-search
                     "Run do-work against bead bl-1, drained by rig/agent" text))
            (should (string-search "Validation" text))
            (should (string-search "✓ target rig/agent" text))
            (should (string-search "✓ work bl-1 (the formula requires it)" text))
            (should (string-search "✓ required vars set: summary_path" text))
            (should (string-search "Recipe — do-work (steps → needs)" text))
            (should (string-search "needs nothing" text))
            (should (string-search "Implement" text))
            (should (string-search "needs prepare" text))
            (should (string-search "Routing plan (gc sling … --dry-run)" text))
            ;; First paint: the section waits on the dry run.
            (should (string-search "…" text)))))
      ;; One spawn, the dry run itself — the same command `p' shows,
      ;; built by the shared `gascity-sling-formula--command'.
      (should (null reads))
      (should (= (length actions) 1))
      (should (equal (car (car actions))
                     '("sling" "rig/agent" "bl-1" "--on" "do-work"
                       "--var" "summary_path=build/summary.md" "--dry-run"))))))

(ert-deftest gascity-test-sling-full-preview-fills-plan-when-answered ()
  "The Routing plan section fills with gc's dry-run stdout when the
async call answers (D9) — first paint never blocks on it — and a
failed dry run fills its first stderr line instead."
  (gascity-sling-test--with-preview reads actions
      '(("summary_path" . "build/summary.md"))
    (let ((scope (list :city gascity-sling-test--city :formula "do-work"
                       :target "rig/agent" :arg "bl-1")))
      (gascity-sling--full-preview scope nil)
      ;; gc answers: the captured stdout replaces the placeholder.
      (funcall (nth 1 (car actions))
               (list :exit-code 0
                     :stdout "Target:\n  Session config: rig/agent (min=0)\n"
                     :stderr "" :executable "gc"))
      (with-current-buffer (gascity-sling-test--preview-buffer)
        (should (string-search "Session config: rig/agent" (buffer-string)))
        ;; The pending line is gone (the heading keeps its own …).
        (should-not (string-search "\n  …\n" (buffer-string))))
      ;; A failing dry run: the failure's line lands in the section.
      (gascity-sling--full-preview scope nil)
      (funcall (nth 1 (car actions))
               (list :exit-code 1 :stdout "" :stderr "boom\n" :executable "gc"))
      (with-current-buffer (gascity-sling-test--preview-buffer)
        (should (string-search "failed: boom" (buffer-string)))
        (should-not (string-search "\n  …\n" (buffer-string)))))))

(ert-deftest gascity-test-sling-full-preview-formula-only-plan-names-no-work ()
  "A formula-only sling routes no work bead, so its Routing plan names
that instead of showing gc's literal `bd update {}' template (ga-rg917)."
  (gascity-sling-test--with-preview reads actions nil
    (let ((recipe (gascity-domain-decode
                   'gascity-formula
                   '((name . "e2e-demo")
                     (vars . [])
                     (steps . [((id . "run") (title . "Run"))])
                     (deps . []))))
          (scope (list :city gascity-sling-test--city :formula "e2e-demo"
                       :target "rig/agent" :arg "hw-71jq")))
      (cl-letf (((symbol-function 'gascity-formula-recipe-cached)
                 (lambda (_name) recipe)))
        (gascity-sling--full-preview scope nil))
      (should (= (length actions) 1))
      (funcall (nth 1 (car actions))
               (list :exit-code 0
                     :stdout (concat "Target:\n"
                                     "  Session config: rig/agent (min=0)\n"
                                     "  Sling query: bd update {} --set-metadata gc.routed_to=rig/agent\n")
                     :stderr "" :executable "gc"))
      (with-current-buffer (gascity-sling-test--preview-buffer)
        (let ((text (buffer-string)))
          (should-not (string-search "bd update {}" text))
          (should (string-search
                   "Sling query: (no work bead to route — formula-only sling)"
                   text)))))))

(ert-deftest gascity-test-sling-full-preview-convoy-plan-keeps-gc-template ()
  "A convoy-requiring formula with a work bead is not formula-only, so
its Routing plan keeps gc's own `Sling query' text (ga-rg917)."
  (gascity-sling-test--with-preview reads actions
      '(("summary_path" . "build/summary.md"))
    (let ((scope (list :city gascity-sling-test--city :formula "do-work"
                       :target "rig/agent" :arg "bl-1")))
      (gascity-sling--full-preview scope nil)
      (should (= (length actions) 1))
      (funcall (nth 1 (car actions))
               (list :exit-code 0
                     :stdout (concat "Target:\n"
                                     "  Session config: rig/agent (min=0)\n"
                                     "  Sling query: bd update {} --set-metadata gc.routed_to=rig/agent\n")
                     :stderr "" :executable "gc"))
      (with-current-buffer (gascity-sling-test--preview-buffer)
        (let ((text (buffer-string)))
          (should (string-search "Sling query: bd update {}" text))
          (should-not (string-search "no work bead to route" text)))))))

(ert-deftest gascity-test-sling-full-preview-launches-from-the-buffer ()
  "The preview buffer binds `s' to launching exactly what was
previewed (REQ-008): the dry-run command without `--dry-run', reported
as JSON — no prompts, the call started and the buffer quits — and the
city's remembered menu state is cleared like the menu's own `s'
(bug S-2).  `q' quits."
  (gascity-sling-test--with-preview reads actions
      '(("summary_path" . "build/summary.md"))
    (let ((scope (list :city gascity-sling-test--city :formula "do-work"
                       :target "rig/agent" :arg "bl-1")))
      (gascity-sling--full-preview scope nil)
      ;; What `P' holds is remembered for the city (S-2).
      (should (assoc gascity-sling-test--city gascity-sling--remembered))
      (with-current-buffer (gascity-sling-test--preview-buffer)
        (should (eq (key-binding "s") #'gascity-sling-preview-launch))
        (should (eq (key-binding "q") #'quit-window))
        (cl-letf (((symbol-function 'quit-window) #'ignore))
          (call-interactively #'gascity-sling-preview-launch)))
      ;; The launch: exactly the previewed command, minus `--dry-run',
      ;; as JSON (most recent spawn first).
      (should (= (length actions) 2))
      (let ((args (car (car actions))))
        (should (equal (seq-take args 3) '("sling" "rig/agent" "bl-1")))
        (should (equal (cadr (member "--on" args)) "do-work"))
        (should (member "--json" args))
        (should-not (member "--dry-run" args)))
      ;; A real launch forgets the city's remembered state (S-2).
      (should-not (assoc gascity-sling-test--city gascity-sling--remembered)))))

(ert-deftest gascity-test-sling-full-preview-warnings-never-a-gate ()
  "A dispatch that cannot run yet still previews (REQ-008): a missing
target, missing work for the convoy-requiring formula and a missing
required var render as full-text warnings, no dry run is asked for
at all, and the buffer's `s' stays bound — the preview is never a
gate; the menu's `s' works the same."
  (gascity-sling-test--with-preview reads actions nil
    (let ((scope (list :city gascity-sling-test--city :formula "do-work"
                       :target nil :arg nil)))
      (gascity-sling--full-preview scope nil)
      (should (null reads))
      (should (null actions))
      (with-current-buffer (gascity-sling-test--preview-buffer)
        (let ((text (buffer-string)))
          (should (string-search "⚠ no target" text))
          (should (string-search
                   "⚠ no work — do-work requires a target convoy" text))
          (should (string-search "⚠ missing required var: summary_path" text))
          (should (string-search "(no routing plan — no target" text))
          ;; The client-side sections still render in full.
          (should (string-search "Recipe — do-work (steps → needs)" text))
          (should (string-search "needs prepare" text))
          ;; Never a gate: the launch binding is live.
          (should (eq (key-binding "s") #'gascity-sling-preview-launch)))))))

(ert-deftest gascity-test-sling-full-preview-plain-path ()
  "`P' previews the plain dispatch too: the recipe section says there
is none, the dry run carries the menu's routing flags, and `s'
launches the plain command with `--json' — the plain path of
`gascity-sling--run' unchanged."
  (gascity-sling-test--with-preview reads actions nil
    (let ((scope (list :city gascity-sling-test--city :formula nil
                       :target "sess-1" :arg "gce-1")))
      (gascity-sling--full-preview scope '("--nudge" "--merge=direct"))
      (let ((args (car (car actions))))
        (should (= (length actions) 1))
        (should (equal (seq-take args 3) '("sling" "sess-1" "gce-1")))
        (should (member "--nudge" args))
        (should (member "direct" args))
        (should (member "--dry-run" args)))
      (with-current-buffer (gascity-sling-test--preview-buffer)
        (let ((text (buffer-string)))
          (should (string-search "Sling gce-1 to sess-1" text))
          (should (string-search "✓ target sess-1" text))
          (should (string-search
                   "(no formula picked — this dispatch is plain)" text))))
      ;; Launch: the plain command, JSON, no dry run, flags kept.
      (with-current-buffer (gascity-sling-test--preview-buffer)
        (cl-letf (((symbol-function 'quit-window) #'ignore))
          (call-interactively #'gascity-sling-preview-launch)))
      (should (= (length actions) 2))
      (let ((args (car (car actions))))
        (should (equal (seq-take args 3) '("sling" "sess-1" "gce-1")))
        (should (member "--nudge" args))
        (should (member "--json" args))
        (should-not (member "--dry-run" args))))))

(ert-deftest gascity-test-sling-full-preview-pattern-warning ()
  "A set var that fails its declared pattern warns in full text — the
`gascity-formula--validate-values' rules mirrored client-side — and
keeps the dry run from launching."
  (gascity-sling-test--with-preview reads actions
      '(("summary_path" . "build/summary.md") ("mode" . "Not-Valid!"))
    (let ((scope (list :city gascity-sling-test--city :formula "do-work"
                       :target "rig/agent" :arg "bl-1")))
      (gascity-sling--full-preview scope nil)
      ;; The pattern failure refuses the command build: no dry run.
      (should (null actions))
      (with-current-buffer (gascity-sling-test--preview-buffer)
        (should (string-search "⚠ var mode does not match pattern" (buffer-string)))
        (should (string-search "(no routing plan — see Validation above)"
                                (buffer-string)))))))

(ert-deftest gascity-test-sling-full-preview-validation-hook ()
  "Further checks (the sling redesign's roster-based warnings) join
the Validation section through
`gascity-sling-preview-validation-functions' — pure, in the city pin —
without touching the preview itself."
  (gascity-sling-test--with-preview reads actions nil
    (let ((gascity-sling-preview-validation-functions
           (list (lambda (_scope _recipe _values)
                   '("✓ no cross-store route")))))
      (gascity-sling--full-preview
       (list :city gascity-sling-test--city :formula nil
             :target "sess-1" :arg "gce-1")
       nil)
      (with-current-buffer (gascity-sling-test--preview-buffer)
        (should (string-search "✓ no cross-store route" (buffer-string)))))))

(ert-deftest gascity-test-sling-full-preview-uses-derived-target ()
  "`P' resolves the Who answer exactly like `s' (REQ-008, ga-x9gys.3).
With no target set but one derivable, the derived default fills the
header, satisfies the target validation, builds the `--dry-run' on it
and arms the buffer's `s' to launch it.  Before the fix the full
preview read only the scope's `:target', so it rendered `(no target — T
or default)' and asked for no routing plan while the menu's `s' would
have slung the derived target."
  (gascity-sling-test--with-preview reads actions nil
    (let ((scope (list :city gascity-sling-test--city :formula nil
                       :target nil :arg "hw-12")))
      (cl-letf (((symbol-function 'gascity-sling--derived-target)
                 (lambda (&optional _)
                   '(:target "hello-world/gc.implementation-worker"
                     :source implementation-worker))))
        (gascity-sling--full-preview scope nil)
        ;; The dry run is built on the derived target, not refused.
        (should (= (length actions) 1))
        (should (equal (car (car actions))
                       '("sling" "hello-world/gc.implementation-worker"
                         "hw-12" "--dry-run")))
        (with-current-buffer (gascity-sling-test--preview-buffer)
          (let ((text (buffer-string)))
            (should (string-search
                     "Sling hw-12 to hello-world/gc.implementation-worker" text))
            (should (string-search
                     "✓ target hello-world/gc.implementation-worker" text))
            (should-not (string-search "⚠ no target" text))))
        ;; `s' in the buffer launches the derived target, JSON, no dry run.
        (with-current-buffer (gascity-sling-test--preview-buffer)
          (cl-letf (((symbol-function 'quit-window) #'ignore))
            (call-interactively #'gascity-sling-preview-launch)))
        (should (= (length actions) 2))
        (let ((args (car (car actions))))
          (should (equal (seq-take args 3)
                         '("sling" "hello-world/gc.implementation-worker"
                           "hw-12")))
          (should (member "--json" args))
          (should-not (member "--dry-run" args)))))))

(ert-deftest gascity-test-sling-menu-s-opens-the-full-preview ()
  "The menu's `s' opens the full preview instead of launching.
The Actions group binds `s' to `gascity-sling-dispatch-full-preview'
with the preview-first label, and the retired `P' row is gone: the
preview buffer is the only interactive surface, where its own `s' or
`C-c C-c' launches and `q' aborts."
  (should (commandp 'gascity-sling-dispatch-full-preview))
  ;; `s' is bound in the Actions group of the stacked layout (its
  ;; position depends on the picked formula's How group, so the group
  ;; is found by content).
  (let* ((groups (gascity-sling--children-specs
                  (list :formula nil :target nil :work "bl-1")))
         (actions (seq-find (lambda (group)
                              (and (vectorp group)
                                   (seq-some (lambda (s)
                                               (and (consp s)
                                                    (equal (car s) "s")))
                                             (append group nil))))
                            groups))
         (specs (append actions nil)))
    (should (equal (list "s" "Preview & launch…"
                         'gascity-sling-dispatch-full-preview)
                   (assoc "s" specs)))
    ;; The old `P' preview row is retired with the direct launcher.
    (should-not (assoc "P" specs))
    (should-not (eq (nth 2 (assoc "s" specs))
                    'gascity-sling-dispatch-run)))
  ;; The reserved set stays in sync with the bindings (OQ-2): `s' is
  ;; reserved, the retired `P' is not.
  (should (member "s" gascity-sling--reserved-keys))
  (should-not (member "P" gascity-sling--reserved-keys)))

(ert-deftest gascity-test-sling-menu-s-preview-then-launch ()
  "Preview-first, plain shape: the menu's `s' paints the preview and
starts only the dry run; nothing is dispatched until the preview's own
`s' launches exactly what was previewed."
  (gascity-sling-test--with-preview reads actions nil
    (let ((scope (list :city gascity-sling-test--city :formula nil
                       :target "sess-1" :work "gce-1")))
      (gascity-sling-test--with-menu scope
        (call-interactively #'gascity-sling-dispatch-full-preview))
      ;; The menu keystroke previews: one spawn, the dry run.
      (should (null reads))
      (should (= (length actions) 1))
      (should (equal (car (car actions))
                     '("sling" "sess-1" "gce-1" "--dry-run")))
      (with-current-buffer (gascity-sling-test--preview-buffer)
        (should (eq major-mode 'gascity-sling-preview-mode))
        (cl-letf (((symbol-function 'quit-window) #'ignore))
          (call-interactively #'gascity-sling-preview-launch)))
      ;; Confirmed: the real plain sling, JSON, no dry run.
      (should (= (length actions) 2))
      (let ((args (car (car actions))))
        (should (equal (seq-take args 3) '("sling" "sess-1" "gce-1")))
        (should (member "--json" args))
        (should-not (member "--dry-run" args))))))

(ert-deftest gascity-test-sling-preview-then-launch-formula-on ()
  "Preview-first, targeted `--on' shape: the menu's `s' previews the
formula-on-work dispatch and the preview's `s' launches it (JSON, no
dry run).  The formula-only shape is its own test, because the preview
buffer's dry run is serialized per target and the stubs never answer
it."
  (gascity-sling-test--with-preview reads actions
      '(("summary_path" . "build/summary.md"))
    ;; Targeted `--on': formula with work.
    (let ((scope (list :city gascity-sling-test--city :formula "do-work"
                       :target "rig/agent" :work "bl-1")))
      (gascity-sling-test--with-menu scope
        (call-interactively #'gascity-sling-dispatch-full-preview))
      (should (= (length actions) 1))
      (should (equal (seq-take (car (car actions)) 3)
                     '("sling" "rig/agent" "bl-1")))
      (should (member "--on" (car (car actions))))
      (should (member "--dry-run" (car (car actions))))
      (with-current-buffer (gascity-sling-test--preview-buffer)
        (cl-letf (((symbol-function 'quit-window) #'ignore))
          (call-interactively #'gascity-sling-preview-launch)))
      (should (= (length actions) 2))
      (let ((args (car (car actions))))
        (should (equal (seq-take args 3) '("sling" "rig/agent" "bl-1")))
        (should (equal (cadr (member "--on" args)) "do-work"))
        (should (member "--json" args))
        (should-not (member "--dry-run" args))))))

(ert-deftest gascity-test-sling-preview-then-launch-formula-only ()
  "Preview-first, formula-only shape: the menu's `s' previews the
targetless `--formula' dispatch and the preview's `s' launches it."
  (gascity-sling-test--with-preview reads actions nil
    (let* ((plain (gascity-domain-decode
                   'gascity-formula
                   '((name . "e2e-demo")
                     (vars . [])
                     (steps . [((id . "run") (title . "Run"))])
                     (deps . []))))
           (scope (list :city gascity-sling-test--city :formula "e2e-demo"
                        :target "rig/agent" :work nil)))
      (cl-letf (((symbol-function 'gascity-formula-recipe-cached)
                 (lambda (_name) plain)))
        (gascity-sling-test--with-menu scope
          (call-interactively #'gascity-sling-dispatch-full-preview)))
      (should (= (length actions) 1))
      (should (member "--formula" (car (car actions))))
      (should (member "--dry-run" (car (car actions))))
      (with-current-buffer (gascity-sling-test--preview-buffer)
        (cl-letf (((symbol-function 'quit-window) #'ignore))
          (call-interactively #'gascity-sling-preview-launch)))
      (should (= (length actions) 2))
      (let ((args (car (car actions))))
        (should (equal (seq-take args 3) '("sling" "rig/agent" "e2e-demo")))
        (should (member "--formula" args))
        (should (member "--json" args))
        (should-not (member "--dry-run" args))))))

(ert-deftest gascity-test-sling-preview-aborts-with-q ()
  "`q' in the preview buffer aborts: nothing is dispatched, the city's
remembered menu state survives the abort, and `C-c C-c' is the same
explicit launch binding as `s'."
  (gascity-sling-test--with-preview reads actions nil
    (let ((scope (list :city gascity-sling-test--city :formula nil
                       :target "sess-1" :work "gce-1")))
      (gascity-sling--full-preview scope nil)
      (with-current-buffer (gascity-sling-test--preview-buffer)
        (should (eq (key-binding "q") #'quit-window))
        (should (eq (key-binding (kbd "C-c C-c"))
                    #'gascity-sling-preview-launch))
        (let ((closed nil))
          (cl-letf (((symbol-function 'quit-window)
                     (lambda (&rest _) (interactive) (setq closed t))))
            (call-interactively (key-binding "q")))
          (should closed)))
      ;; Only the dry run ran; aborting launched nothing and kept the
      ;; previewed state remembered for the next `S' (bug S-2).
      (should (= (length actions) 1))
      (should (null gascity-sling--target-memory))
      (should (assoc gascity-sling-test--city gascity-sling--remembered)))))

(ert-deftest gascity-test-sling-preview-launch-records-target-memory ()
  "The launch the preview confirms records the per-(city, formula)
target memory exactly like the menu's old `s' (WI-3 rule 2, REQ-012):
plain launches under FORMULA nil, formula launches under its name."
  (gascity-sling-test--with-preview reads actions nil
    (let ((gascity-sling--target-memory nil))
      ;; Plain: no formula.
      (gascity-sling--full-preview
       (list :city gascity-sling-test--city :formula nil
             :target "sess-1" :work "gce-1")
       nil)
      (with-current-buffer (gascity-sling-test--preview-buffer)
        (cl-letf (((symbol-function 'quit-window) #'ignore))
          (call-interactively #'gascity-sling-preview-launch)))
      (should (equal (cdr (assoc (cons gascity-sling-test--city nil)
                                 gascity-sling--target-memory))
                     "sess-1"))
      ;; The two previews share the buffer target; the stub never
      ;; answers the first dry run, so clear the scheduler between them.
      (gascity-store-clear)
      ;; Formula: recorded under its name.
      (cl-letf (((symbol-function 'gascity-sling-formula--current-values)
                 (lambda () '(("summary_path" . "build/summary.md")))))
        (gascity-sling--full-preview
         (list :city gascity-sling-test--city :formula "do-work"
               :target "rig/agent" :work "bl-1")
         nil))
      (with-current-buffer (gascity-sling-test--preview-buffer)
        (cl-letf (((symbol-function 'quit-window) #'ignore))
          (call-interactively #'gascity-sling-preview-launch)))
      (should (equal (cdr (assoc (cons gascity-sling-test--city "do-work")
                                 gascity-sling--target-memory))
                     "rig/agent")))))

;;; WI-11 post-approval findings F1–F6: regression tests

(ert-deftest gascity-test-sling-refused-read-survives ()
  "A refused numeric entry or an aborted read reports and keeps the
current value instead of quitting the whole menu (WI-11 finding F1)."
  (let ((obj (gascity-sling-formula--numeric-option
              :var-name "max_iterations" :var-seed "5")))
    (oset obj value "5")
    (cl-letf (((symbol-function 'transient-scope)
               (lambda () (list :formula "do-work")))
              ((symbol-function 'read-from-minibuffer)
               (lambda (&rest _) "10abc")))
      ;; The validation `user-error' no longer escapes the guarded read.
      (should (equal (gascity-sling-formula--read-guarded
                      obj (lambda () (gascity-sling-formula--read-numeric obj)))
                     "5")))
    (cl-letf (((symbol-function 'transient-scope)
               (lambda () (list :formula "do-work")))
              ((symbol-function 'read-from-minibuffer)
               (lambda (&rest _) (signal 'quit nil))))
      ;; `C-g' (a `quit' signal) no longer escapes either.
      (should (equal (gascity-sling-formula--read-guarded
                      obj (lambda () (gascity-sling-formula--read-numeric obj)))
                     "5")))
    ;; The generated numeric infix reads through that guard (F1).
    (cl-letf (((symbol-function 'gascity-sling-formula--read-guarded)
               (lambda (_obj _read) :guarded))
              ((symbol-function 'transient--show) #'ignore)
              ((symbol-function 'transient--post-exit) #'ignore))
      (should (eq (transient-infix-read obj) :guarded)))))
(ert-deftest gascity-test-sling-footer-redraw-remembers-late-values ()
  "A var answer typed after the last re-setup is snapshotted when the
footer redraws, so `S' re-entry restores it (WI-11 finding F2)."
  (let ((gascity-sling--remembered nil)
        (scope (list :city gascity-sling-test--city :formula "do-work"
                     :target "mayor" :work "bl-1"))
        (value '("--var artifact_root=plans/late/")))
    (cl-letf (((symbol-function 'gascity-sling--carried-args)
               (lambda () value))
              ((symbol-function 'gascity-sling--footer)
               (lambda (&rest _) "✓ Ready"))
              ((symbol-function 'gascity-sling--roster-cached)
               (lambda (&optional _) nil)))
      (funcall (plist-get (gascity-sling--footer-info scope nil) :info)))
    (should (equal (cdr (assoc gascity-sling-test--city gascity-sling--remembered))
                   (cons scope value)))))

(ert-deftest gascity-test-sling-current-values-reads-live-menu-at-setup ()
  "The formula var values come from the live suffix objects of the menu
being set up or redrawn, not the previously EXPORTED ones (dogfood
ga-40tbg.3).  During a re-setup `transient-current-suffixes' still
holds the OLD menu, so `transient-args' misses a var the new setup
seeded from its scope; `transient-get-value' reads `transient--suffixes'
and sees it.  With no live menu, fall back to `transient-args'."
  (let* ((recipe (gascity-sling-test--vars-recipe
                  (vector '((name . "artifact_root"))))))
    (cl-letf (((symbol-function 'gascity-sling-formula--scope-recipe)
               (lambda () recipe)))
      ;; A live menu (setup, redraw or dispatch): the live reader wins.
      (let ((transient--suffixes '(live)))
        (cl-letf (((symbol-function 'transient-get-value)
                   (lambda () '("--var artifact_root=plans/seeded/")))
                  ((symbol-function 'transient-args)
                   (lambda (_p)
                     (ert-fail "a live menu must be read, not the exported set"))))
          (should (equal (gascity-sling-formula--current-values)
                         '(("artifact_root" . "plans/seeded/"))))))
      ;; No live menu (a suffix invoked programmatically): exported set.
      (let ((transient--suffixes nil))
        (cl-letf (((symbol-function 'transient-args)
                   (lambda (_p) '("--var artifact_root=plans/seeded/")))
                  ((symbol-function 'transient-get-value)
                   (lambda ()
                     (ert-fail "no live menu: use the exported set"))))
          (should (equal (gascity-sling-formula--current-values)
                         '(("artifact_root" . "plans/seeded/")))))))))

(ert-deftest gascity-test-sling-file-dir-reads-host-localize ()
  "A typed path var read over a remote workdir is reduced to its
host-local form, since gc runs host-side and cannot consume a
`/ssh:HOST:…' name (WI-11 finding F3)."
  (let ((file (gascity-sling-formula--file-option :var-name "context_path"))
        (dir (gascity-sling-formula--directory-option
              :var-name "artifact_root"))
        (scope (list :city gascity-sling-test--city
                     :target "hello-world/gc.implementation-worker")))
    (gascity-test-ensure-mock-method)
    (cl-letf (((symbol-function 'transient-scope) (lambda () scope))
              ((symbol-function 'gascity-beads--rig-path)
               (lambda (_rig) "/mock::/tmp/hello-world/"))
              ((symbol-function 'read-file-name)
               (lambda (&rest _) "/mock::/tmp/hello-world/x.md"))
              ((symbol-function 'read-directory-name)
               (lambda (&rest _) "/mock::/tmp/hello-world/plans/y/")))
      (should (equal (gascity-sling-formula--read-file file)
                     "/tmp/hello-world/x.md"))
      (should (equal (gascity-sling-formula--read-directory dir)
                     "/tmp/hello-world/plans/y/")))))

(ert-deftest gascity-test-sling-var-seed-uses-derived-target ()
  "The `*_target' and `rig_name' seeds answer from the derived Who
default (injected as `:derived-target'), not only a `T'-set target
(WI-11 finding F5)."
  (let ((scope (list :derived-target "hello-world/gc.implementation-worker"
                     :work "hw-aij" :formula "build-basic")))
    (should (equal (gascity-sling-formula--var-seed
                    (gascity-formula-var :name "rig_name") scope)
                   "hello-world"))
    (should (equal (gascity-sling-formula--var-seed
                    (gascity-formula-var :name "implementation_target") scope)
                   "hello-world/gc.implementation-worker"))))

(ert-deftest gascity-test-sling-children-specs-seed-derived-target ()
  "`gascity-sling--children-specs' injects the derived Who default into
the var seeds, so the How group names what `s' would launch (F5)."
  (skip-unless (gascity-test-sling-redesign-p))
  (let* ((formula (gascity-test--formula-with-vars
                   (vector '((name . "implementation_target")))))
         (scope (list :city gascity-sling-test--city :formula "do-work"
                      :target nil :work "hw-aij")))
    (cl-letf (((symbol-function 'gascity-formula-recipe-cached)
               (lambda (_name) formula))
              ((symbol-function 'gascity-context-city-name)
               (lambda (&optional _dir) "testcity"))
              ((symbol-function 'gascity-sling--derived-target)
               (lambda (_scope)
                 (list :target "hello-world/gc.implementation-worker"
                       :source 'implementation-worker))))
      (let* ((groups (gascity-sling--children-specs scope))
             (specs (apply #'append
                           (mapcar (lambda (group)
                                     (if (vectorp group) (append group nil)
                                       (list group)))
                                   groups)))
             (infix (seq-find (lambda (s)
                                (and (consp s) (stringp (nth 1 s))
                                     (string-prefix-p "implementation_target"
                                                      (nth 1 s))))
                              specs)))
        (should infix)
        (should (equal (plist-get (nthcdr 3 infix) :var-seed)
                       "hello-world/gc.implementation-worker"))))))

(ert-deftest gascity-test-sling-work-title-peeks-picker-payload ()
  "The work title is peeked from the picker's cached composite read,
never a gc call (F6)."
  (cl-letf (((symbol-function 'transient-scope)
             (lambda () (list :city gascity-sling-test--city)))
            ((symbol-function 'gascity-store-peek)
             (lambda (&rest _)
               '(:beads (((id . "hw-1") (title . "Fix login")))
                 :convoys (((id . "cv-1") (title . "Convoy thing")))))))
    (should (equal (gascity-sling--work-title "hw-1") "Fix login"))
    (should (equal (gascity-sling--work-title "cv-1") "Convoy thing"))
    (should-not (gascity-sling--work-title "missing"))
    (should-not (gascity-sling--work-title "freeform text"))))

(ert-deftest gascity-test-sling-work-choices-skips-closed ()
  "Closed beads and convoys are not slingable and never offered; open
work keeps its `title · status · store' row."
  (let ((payload '(:beads (((id . "hw-1") (title . "Fix login") (status . "open"))
                           ((id . "hw-2") (title . "Old") (status . "closed")))
                  :convoys (((id . "cv-1") (title . "Live convoy") (status . "open"))
                            ((id . "cv-2") (title . "Done convoy") (status . "closed"))))))
    (should (equal (gascity-sling--work-choices payload)
                   '(("hw-1" . "Fix login · open · city")
                     ("cv-1" . "Live convoy · convoy · city"))))))

(ert-deftest gascity-test-sling-work-picker-carries-title ()
  "A bead picked with `A' carries its title into the scope, so the
`artifact_root' seed re-derives exactly as a bead at point does
(WI-11 finding F6b)."
  (let ((scope (list :city gascity-sling-test--city :formula "build-basic"
                     :target "mayor" :work nil))
        (captured nil))
    (cl-letf (((symbol-function 'transient-scope) (lambda () scope))
              ((symbol-function 'transient-args) (lambda (_p) '("--var a=1")))
              ((symbol-function 'gascity-sling--work-choices-wait)
               (lambda () '(("hw-aij" . "Fix it · open · hello-world"))))
              ((symbol-function 'completing-read) (lambda (&rest _) "hw-aij"))
              ((symbol-function 'gascity-sling--work-title)
               (lambda (work) (and (equal work "hw-aij") "Fix the thing")))
              ((symbol-function 'transient-setup)
               (lambda (_name _l _s &rest args) (setq captured args))))
      (call-interactively #'gascity-sling-dispatch-work))
    (should (equal (plist-get (plist-get captured :scope) :work) "hw-aij"))
    (should (equal (plist-get (plist-get captured :scope) :work-title)
                   "Fix the thing"))))

(ert-deftest gascity-test-sling-carried-args-drops-convention-seeds ()
  "A var still holding its convention seed is not carried across a
re-setup, so the new scope re-derives it; an edited var and the
non-var routing flags are carried (ga-40tbg.6)."
  (let ((transient-current-command 'gascity-sling-dispatch)
        (opt (gascity-sling-formula--directory-option
              :var-name "artifact_root" :var-seed "plans/build-basic/"))
        (target-opt (gascity-sling-formula--agent-option
                     :var-name "implementation_target" :var-seed nil)))
    (let ((transient--suffixes (list opt target-opt)))
      ;; The unedited seed is dropped; the flag stays.
      (cl-letf (((symbol-function 'transient-get-value)
                 (lambda () '("--var artifact_root=plans/build-basic/"
                              "--nudge"))))
        (should (equal (gascity-sling--carried-args) '("--nudge"))))
      ;; An edited var and a var without a seed are kept.
      (cl-letf (((symbol-function 'transient-get-value)
                 (lambda () '("--var artifact_root=plans/custom/"
                              "--var implementation_target=mayor"
                              "--title=keep-me"))))
        (should (equal (gascity-sling--carried-args)
                       '("--var artifact_root=plans/custom/"
                         "--var implementation_target=mayor"
                         "--title=keep-me")))))
    ;; With no live menu state nothing is dropped (hermetic callers).
    (let ((transient-current-command nil)
          (transient--suffixes nil))
      (cl-letf (((symbol-function 'transient-args)
                 (lambda (_) '("--var artifact_root=plans/build-basic/"))))
        (should (equal (gascity-sling--carried-args)
                       '("--var artifact_root=plans/build-basic/")))))))

(ert-deftest gascity-test-sling-work-pick-reseeds-convention-default ()
  "Picking a work bead after a formula drops the frozen formula-name
`artifact_root' seed so the new setup re-derives it from the bead's
title (ga-40tbg.6)."
  (let ((captured nil)
        (transient-current-command 'gascity-sling-dispatch)
        (transient--suffixes
         (list (gascity-sling-formula--directory-option
                :var-name "artifact_root" :var-seed "plans/build-basic/")))
        (scope (list :city gascity-sling-test--city :formula "build-basic"
                     :target nil :work nil)))
    (cl-letf (((symbol-function 'gascity-sling--work-choices-wait)
               (lambda ()
                 '(("bl-ha1r" . "dogfood 2026-10-17 sling target · open · bl"))))
              ((symbol-function 'completing-read) (lambda (&rest _) "bl-ha1r"))
              ((symbol-function 'gascity-sling--work-title)
               (lambda (_) "dogfood 2026-10-17 sling target"))
              ((symbol-function 'transient-scope) (lambda () scope))
              ((symbol-function 'transient-get-value)
               (lambda () '("--var artifact_root=plans/build-basic/")))
              ((symbol-function 'gascity-sling--remember) #'ignore)
              ((symbol-function 'transient-setup)
               (lambda (_n _l _s &rest args) (setq captured args))))
      (call-interactively #'gascity-sling-dispatch-work))
    (should (equal (plist-get (plist-get captured :scope) :work) "bl-ha1r"))
    (should (equal (plist-get (plist-get captured :scope) :work-title)
                   "dogfood 2026-10-17 sling target"))
    ;; The formula-name fallback seed is gone from the carried args, so
    ;; the new setup's artifact_root re-derives as plans/dogfood-.../.
    (should-not (member "--var artifact_root=plans/build-basic/"
                        (plist-get captured :value)))))

;;; F9: the formula shape's opt-in `--nudge' and `--title' routing flags

(ert-deftest gascity-test-sling-formula-command-carries-nudge ()
  "F9: `gascity-sling-formula--command' threads `--nudge' into both
the `--formula' and `--on' shapes when the switch is on, and leaves
the default (off) command untouched (no `--nudge')."
  (let ((plain gascity-sling-test--pancakes)
        (on (gascity-sling-test--recipe "drain-demo"
                                        gascity-sling-test--drain-steps)))
    ;; `--formula' shape (no convoy): off then on.
    (let ((off (gascity-command-line
                (gascity-sling-formula--command plain "sess-1" nil nil)))
          (nudged (gascity-command-line
                   (gascity-sling-formula--command plain "sess-1" nil nil nil t))))
      (should (member "--formula" off))
      (should-not (member "--nudge" off))
      (should (member "--formula" nudged))
      (should (member "--nudge" nudged)))
    ;; `--on' shape (convoy-requiring): off then on.
    (let ((off (gascity-command-line
                (gascity-sling-formula--command on "sess-1" "gce-1" nil)))
          (nudged (gascity-command-line
                   (gascity-sling-formula--command on "sess-1" "gce-1" nil nil t))))
      (should (member "--on" off))
      (should-not (member "--nudge" off))
      (should (member "--on" nudged))
      (should (member "--nudge" nudged)))))

(ert-deftest gascity-test-sling-formula-command-carries-title ()
  "F9-adjacent: `gascity-sling-formula--command' threads `--title'
into both the `--formula' and `--on' shapes when the flag is
non-blank, and emits no `--title' for a blank value, so the default
command stays byte-identical."
  (let ((plain gascity-sling-test--pancakes)
        (on (gascity-sling-test--recipe "drain-demo"
                                        gascity-sling-test--drain-steps)))
    ;; `--formula' shape (no convoy): off then on.
    (let ((off (gascity-command-line
                (gascity-sling-formula--command plain "sess-1" nil nil)))
          (titled (gascity-command-line
                   (gascity-sling-formula--command
                    plain "sess-1" nil nil nil nil "Wisp root"))))
      (should (member "--formula" off))
      (should-not (member "--title" off))
      (should (member "--formula" titled))
      (should (member "--title" titled))
      (should (member "Wisp root" titled)))
    ;; `--on' shape (convoy-requiring): off then on.
    (let ((off (gascity-command-line
                (gascity-sling-formula--command on "sess-1" "gce-1" nil)))
          (titled (gascity-command-line
                   (gascity-sling-formula--command
                    on "sess-1" "gce-1" nil nil nil "Wisp root"))))
      (should (member "--on" off))
      (should-not (member "--title" off))
      (should (member "--on" titled))
      (should (member "--title" titled))
      (should (member "Wisp root" titled)))
    ;; A blank title emits no `--title' on either shape (default
    ;; command byte-identical).
    (let ((blank (gascity-command-line
                  (gascity-sling-formula--command plain "sess-1" nil nil)))
          (spaces (gascity-command-line
                   (gascity-sling-formula--command
                    plain "sess-1" nil nil nil nil "   "))))
      (should (equal blank spaces)))))

(ert-deftest gascity-test-sling-full-preview-formula-nudge-default ()
  "F9: with the switch off the formula full preview is unchanged — its
dry run carries no `--nudge'."
  (gascity-sling-test--with-preview reads actions
      '(("summary_path" . "build/summary.md"))
    (let ((scope (list :city gascity-sling-test--city :formula "do-work"
                       :target "rig/agent" :arg "bl-1")))
      (gascity-sling--full-preview scope nil)
      (let ((args (car (car actions))))
        (should (member "--dry-run" args))
        (should-not (member "--nudge" args))))))

(ert-deftest gascity-test-sling-full-preview-formula-carries-nudge ()
  "F9: the formula full preview threads `--nudge' into both its dry run
and its launch when the menu's switch is on."
  (gascity-sling-test--with-preview reads actions
      '(("summary_path" . "build/summary.md"))
    (let ((scope (list :city gascity-sling-test--city :formula "do-work"
                       :target "rig/agent" :arg "bl-1")))
      ;; Switch on: the dry run carries `--nudge'.
      (gascity-sling--full-preview scope '("--nudge"))
      (let ((args (car (car actions))))
        (should (member "--nudge" args))
        (should (member "--dry-run" args)))
      ;; Launch: the previewed command minus `--dry-run', nudge kept.
      (with-current-buffer (gascity-sling-test--preview-buffer)
        (cl-letf (((symbol-function 'quit-window) #'ignore))
          (call-interactively #'gascity-sling-preview-launch)))
      (let ((args (car (car actions))))
        (should (member "--nudge" args))
        (should-not (member "--dry-run" args))))))

(ert-deftest gascity-test-sling-full-preview-formula-carries-title ()
  "F9-adjacent: the formula full preview threads `--title' into both
its dry run and its launch when the menu's flag is set."
  (gascity-sling-test--with-preview reads actions
      '(("summary_path" . "build/summary.md"))
    (let ((scope (list :city gascity-sling-test--city :formula "do-work"
                       :target "rig/agent" :arg "bl-1")))
      ;; Flag set: the dry run carries `--title'.
      (gascity-sling--full-preview scope '("--title=Wisp root"))
      (let ((args (car (car actions))))
        (should (member "--title" args))
        (should (member "Wisp root" args))
        (should (member "--dry-run" args)))
      ;; Launch: the previewed command minus `--dry-run', title kept.
      (with-current-buffer (gascity-sling-test--preview-buffer)
        (cl-letf (((symbol-function 'quit-window) #'ignore))
          (call-interactively #'gascity-sling-preview-launch)))
      (let ((args (car (car actions))))
        (should (member "--title" args))
        (should (member "Wisp root" args))
        (should-not (member "--dry-run" args))))))

(ert-deftest gascity-test-sling-run-threads-formula-nudge ()
  "F9: `gascity-sling--run' parses the transient args on the formula
branch and threads `--nudge' into the dispatch; with the switch off
no nudge is passed."
  (let ((scope (list :city gascity-sling-test--city :formula "pancakes"
                     :target "sess-1" :work "bl-1"))
        (gascity-sling--target-memory nil)
        captured)
    (cl-letf (((symbol-function 'transient-scope) (lambda () scope))
              ((symbol-function 'gascity-formula-recipe-cached)
               (lambda (_name) gascity-sling-test--pancakes))
              ((symbol-function 'gascity-sling-formula--current-values)
               (lambda () nil))
              ((symbol-function 'gascity-sling-formula--dispatch)
               (lambda (_recipe _target _arg _values &optional _dry nudge _title)
                 (setq captured nudge))))
      (gascity-sling--run '("--nudge") nil)
      (should (eq captured t))
      (setq captured :unset)
      (gascity-sling--run nil nil)
      (should (null captured)))))

(ert-deftest gascity-test-sling-run-threads-formula-title ()
  "F9-adjacent: `gascity-sling--run' parses `--title=' on the formula
branch and threads it into the dispatch; with no flag no title is
passed."
  (let ((scope (list :city gascity-sling-test--city :formula "pancakes"
                     :target "sess-1" :work "bl-1"))
        (gascity-sling--target-memory nil)
        captured)
    (cl-letf (((symbol-function 'transient-scope) (lambda () scope))
              ((symbol-function 'gascity-formula-recipe-cached)
               (lambda (_name) gascity-sling-test--pancakes))
              ((symbol-function 'gascity-sling-formula--current-values)
               (lambda () nil))
              ((symbol-function 'gascity-sling-formula--dispatch)
               (lambda (_recipe _target _arg _values &optional _dry _nudge title)
                 (setq captured title))))
      (gascity-sling--run '("--title=Wisp root") nil)
      (should (equal captured "Wisp root"))
      (setq captured :unset)
      (gascity-sling--run nil nil)
      (should (null captured)))))

(ert-deftest gascity-test-sling-formula-shape-renders-carved-flags ()
  "F9/F9-adjacent: the formula shape renders the carved-out `-n' and
`-t' flags once a target is known — explicit or derived — while the
default shape (no target) and the plain-only flags are unchanged."
  (let ((nudge '("-n" "Nudge target after routing" "--nudge"))
        (title '("-t" "Wisp root title" "--title=")))
    (cl-letf (((symbol-function 'gascity-formula-recipe-cached)
               (lambda (_name) gascity-sling-test--pancakes))
              ((symbol-function 'gascity-context-city-name)
               (lambda (&optional _dir) "testcity"))
              ((symbol-function 'gascity-sling--derived-target)
               (lambda (_scope) (list :target nil :source nil))))
      ;; Formula shape with an explicit target: both carved flags
      ;; render; the rest of the plain-only flag group stays off.
      (let ((specs (gascity-sling-test--all-specs
                    (gascity-sling--children-specs
                     (list :city gascity-sling-test--city :formula "pancakes"
                           :target "sess-1" :work "bl-1")))))
        (should (member nudge specs))
        (should (member title specs))
        (should-not (member '("-c" "Skip auto-convoy" "--no-convoy") specs))
        (should-not (member '("-a" "Reassign (clear human assignee)" "--reassign") specs))
        (should-not (member '("-m" "Merge strategy" "--merge=" :choices ("direct" "mr" "local")) specs)))
      ;; Formula shape with only a derived target: both render too.
      (cl-letf (((symbol-function 'gascity-sling--derived-target)
                 (lambda (_scope)
                   (list :target "hello-world/gc.implementation-worker"
                         :source 'implementation-worker))))
        (let ((specs (gascity-sling-test--all-specs
                      (gascity-sling--children-specs
                       (list :city gascity-sling-test--city :formula "pancakes"
                             :target nil :work "bl-1")))))
          (should (member nudge specs))
          (should (member title specs))))
      ;; Formula shape with no target at all: the pre-F9 render is unchanged.
      (let ((specs (gascity-sling-test--all-specs
                    (gascity-sling--children-specs
                     (list :city gascity-sling-test--city :formula "pancakes"
                           :target nil :work nil)))))
        (should-not (member nudge specs))
        (should-not (member title specs)))
      ;; The plain shape keeps its full routing-flag group unchanged.
      (let ((specs (gascity-sling-test--all-specs
                    (gascity-sling--children-specs
                     (list :city gascity-sling-test--city :formula nil
                           :target nil :work "bl-1")))))
        (should (member nudge specs))
        (should (member title specs))
        (should (member '("-c" "Skip auto-convoy" "--no-convoy") specs))))))

(provide 'gascity-sling-test)
;;; gascity-sling-test.el ends here
