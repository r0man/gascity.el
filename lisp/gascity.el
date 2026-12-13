;;; gascity.el --- Magit-style porcelain for Gas City -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; Author: Gas City Contributors
;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1") (transient "0.10.1") (vui "1.0.0") (beads "0.1.0"))
;; Keywords: tools, processes
;; URL: https://github.com/r0man/gascity.el

;;; Commentary:

;; gascity.el is a Magit-style, keyboard-first Emacs porcelain for the
;; Gas City (`gc') CLI.  Every view is a function of `gc ... --json'
;; output: gascity renders gc's state and dispatches its commands, the
;; way Magit fronts git.
;;
;; The porcelain — the status dashboard, the lists, and the detail views
;; — is hand-built in the deliberate magit/forge style: sectioned,
;; keyboard-driven buffers (vui for the heterogeneous dashboard/detail
;; views, `tabulated-list-mode' for homogeneous lists).  The EIEIO
;; command layer (`gascity-command' on beads.el's `beads-meta') is used
;; only as the execution + parse layer — it runs `gc' commands and
;; decodes their `--json' output — not as an auto-generated UI.
;; Transient menus, where present (`gascity-dispatch', bound to `?' in
;; every view and to `M-x gascity-dispatch'), are a command-dispatch
;; backend, not the primary interface.  Bead UI is delegated to
;; beads.el.
;;
;; This entry point loads the porcelain: the gc -> JSON bridge
;; (`gascity-reader', sync and async), the command layer
;; (`gascity-command' + `gascity-types'), context resolution
;; (`gascity-context'), the typed read-payload domain objects
;; (`gascity-domain', decoded via beads.el's `beads-from-json'), the
;; formula-metadata module (`gascity-formula', the catalog/recipe reads,
;; per-city caches and client-side validation the formula-aware sling
;; transient consumes), the city cockpit (`gascity-dashboard'), the
;; tabulated lists (`gascity-tabulated'), the agent actions — Dired and
;; tmux attach via beads.el's terminal module (`gascity-terminal') — the
;; mutating-command dispatch (`gascity-action'), and the vui detail views:
;; the rig dashboard (`gascity-rig') and the session/polecat detail
;; (`gascity-session').  Bead UI is delegated to beads.el, scoped to a
;; rig's store (`gascity-rig-beads', and store-scoped bead detail in
;; `gascity-section'); remaining polish arrives in later phases — see
;; docs/DESIGN.md.

;;; Code:

(require 'transient)
(require 'beads-prefix)
(require 'gascity-custom)
(require 'gascity-timer)
(require 'gascity-ui)
(require 'gascity-cursor)
(require 'gascity-event)
(require 'gascity-error)
(require 'gascity-remote)
(require 'gascity-reader)
(require 'gascity-store)
(require 'gascity-command)
(require 'gascity-context)
(require 'gascity-types)
(require 'gascity-domain)
(require 'gascity-formula)
(require 'gascity-command-status)
(require 'gascity-terminal)
(require 'gascity-live)
(require 'gascity-section)
(require 'gascity-beads-eldoc)
(require 'gascity-beads-completion)
(require 'gascity-tabulated)
(require 'gascity-status)
(require 'gascity-action)
(require 'gascity-beads-sling)
(require 'gascity-rig)
(require 'gascity-pulse)
(require 'gascity-dashboard)
(require 'gascity-health)
(require 'gascity-cities)
(require 'gascity-agents)
(require 'gascity-runs)
(require 'gascity-run-stage)
(require 'gascity-run)
(require 'gascity-session)
(require 'gascity-events)
(require 'gascity-mail)
(require 'gascity-bookmark)

;;; City targeting

;; The one wiring point for the reader's city-targeting hook
;; (plans/sessions-list-city-targeting, D1): `gascity-reader' cannot
;; `require' `gascity-context' (load-order cycle — context requires
;; reader), so the installation happens here, after both modules have
;; loaded.  From here on every sync and async read leads its argv with
;; `--city <host-local root>' when the calling buffer sits in a city.
(setq gascity-reader-city-args-function #'gascity-context-city-args)

;;; Debug logging

(defun gascity--log (level format-string &rest args)
  "Append a log line to the `*gascity-log*' buffer when debugging is on.
LEVEL is `error', `info', or `verbose'.  FORMAT-STRING and ARGS are
passed to `format'.  Honours `gascity-enable-debug' and
`gascity-debug-level'."
  (when (and gascity-enable-debug
             (pcase gascity-debug-level
               ('error (eq level 'error))
               ('info (memq level '(error info)))
               ('verbose t)
               (_ nil)))
    (let ((line (format "%s [%-7s] %s\n"
                        (format-time-string "%F %T")
                        (upcase (symbol-name level))
                        (apply #'format format-string args))))
      (with-current-buffer (get-buffer-create "*gascity-log*")
        (goto-char (point-max))
        (let ((inhibit-read-only t))
          (insert line))))))

;;; Front door

;;;###autoload (autoload 'gascity "gascity" nil t)
(defun gascity ()
  "Open the Gas City cockpit (`gascity-dashboard').
The package front door: like `M-x gascity-dashboard', it resolves the
city from the invocation directory and opens its cockpit.  The one
hand-written verb menu is `gascity-dispatch', bound to `?' in every
gascity view and still reachable as `M-x gascity-dispatch'; its Jump
group reaches every porcelain view and its Agent/Work/City groups route
the mutating actions (F4, plans/ux/magit-parity-plan.md §4.3)."
  (interactive)
  (call-interactively #'gascity-dashboard))

(provide 'gascity)
;;; gascity.el ends here
