;;; gascity-section.el --- Shared vui section mode + agent actions -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; This file is part of gascity.el.

;;; Commentary:

;; Foundations shared by gascity's rich (vui) views.
;;
;; `gascity-section-mode' derives from `beads-section-mode' (which
;; derives from `vui-mode'), inheriting the vui reconciler and widget
;; navigation (TAB/S-TAB).  The vui chain binds no `q', so this mode
;; adds `q' to bury (its keymap); gascity's detail/dashboard modes
;; derive from it and inherit that binding.
;;
;; It also provides the state->face helpers and the two agent actions
;; the read-only porcelain exposes from both the dashboard and the
;; session list: open the agent's worktree in Dired, and attach to its
;; tmux session.  Both act on the "agent at point", which is resolved
;; from a `gascity-agent' text property (vui buffers) or the
;; tabulated-list entry id (list buffers).  An agent is a `gascity-agent'
;; object (gascity-domain.el): name/work-dir/session-name/socket/running,
;; read through accessors rather than `plist-get'.

;;; Code:

(require 'seq)                    ; seq-find (section-header scan)
(require 'beads-section)
(require 'beads-thing)
(require 'vui)
(require 'wid-edit)
(require 'gascity-custom)
(require 'gascity-cursor)        ; semantic point capture/restore across re-renders
(require 'gascity-context)
(require 'gascity-domain)        ; typed rig/agent objects + at-point generic
(require 'gascity-remote)        ; host-local path localization (remote cities)
(require 'gascity-types)         ; gascity-command-rig-list! (rig-store lookup)
(require 'gascity-store)         ; background rig-list refresh for prompts
(require 'gascity-live)          ; every view joins its city's event stream
(require 'gascity-terminal)

;; Bead UI is delegated to beads.el (DESIGN.md §4.3).  Its entry points
;; live in modules we do not hard-require (so this package byte-compiles
;; without beads on the load path); reference them by name, soft-require
;; their providing module at call time, and guard with `fboundp'.
(declare-function beads-show "beads-command-show")
(declare-function beads-dashboard "beads-dashboard")

;; The city's prefix→store map and its spawn-free resolver live in
;; `gascity-beads-eldoc' (loaded after this module; it requires nothing
;; from here at load time, so these are `declare-function' only).  Every
;; read-side resolution in this module — `C-c b', `gascity-bead-show' —
;; goes through them.
(declare-function gascity-beads-eldoc-map-ready-p "gascity-beads-eldoc" nil)
(declare-function gascity-beads-eldoc-store-for-id "gascity-beads-eldoc" (id))

;;; Base mode

(defun gascity-section-activate ()
  "Activate the widget at point in a gascity section buffer.
The base \"drill in\" action: derived modes inherit this rather than
`beads-section-mode's issue visitor, and override it where they have a
richer notion of activation (the dashboard, for instance)."
  (interactive)
  (if (widget-at (point))
      (widget-button-press (point))
    (user-error "Nothing to drill into here")))

;;; Section navigation

;; The vui dashboards render their content as a run of top-level sections
;; — the city and each rig on the status board; the header/agents/beads/
;; orders/dolt blocks of a rig; the state/hook/history blocks of an agent.
;; Each section's *header* line is stamped with a `gascity-section' text
;; property by the dashboards' render code (the gascity analogue of a
;; magit section's heading — but a plain property, since these views are
;; vui, not magit-section).  `N'/`P' walk between those headers: the
;; coarse counterpart to `n'/`p' line movement.  We scan for header
;; *starts* (a position carrying the property whose predecessor does not)
;; rather than leaning on `text-property-search''s NOT-CURRENT skip, whose
;; behaviour at a region's first/last position is position-sensitive.

(defun gascity-section--header-starts ()
  "Return the buffer positions that begin a `gascity-section' header, in order.
A header start is a position carrying the `gascity-section' property whose
preceding character does not — including `point-min' when it carries it."
  (let ((pos (point-min))
        (starts nil))
    (when (get-text-property pos 'gascity-section)
      (push pos starts))
    (while (setq pos (next-single-property-change pos 'gascity-section))
      (when (get-text-property pos 'gascity-section)
        (push pos starts)))
    (nreverse starts)))

(defun gascity-section-next ()
  "Move point to the next top-level section header.
Section headers are the city/rig/… lines the vui dashboards stamp with a
`gascity-section' text property; this jumps between them, the coarse
counterpart to `n' (`next-line').  Stops at the last section — signalling
a `user-error' rather than wrapping, matching `next-line' at end of
buffer."
  (interactive)
  (let ((next (seq-find (lambda (p) (> p (point)))
                        (gascity-section--header-starts))))
    (if next
        (goto-char next)
      (user-error "No next section"))))

(defun gascity-section-previous ()
  "Move point to the previous top-level section header.
The backward counterpart of `gascity-section-next' (see there); from a
section's body this lands on that section's own header.  Stops at the
first section — signalling a `user-error' rather than wrapping."
  (interactive)
  (let ((prev (seq-find (lambda (p) (< p (point)))
                        (reverse (gascity-section--header-starts)))))
    (if prev
        (goto-char prev)
      (user-error "No previous section"))))

;;; Things: TAB / S-TAB / SPC in every vui view (dashboard-v3 §5.4)
;;
;; The motion itself is beads.el's thing primitive (`beads-thing-forward'
;; and friends): a thing is a run of text carrying one `beads-thing'
;; value.  The cockpit stamps its things while rendering; the other vui
;; views (rig dashboard, agent detail, run detail) stamp nothing, so the
;; commands below first mark their things from the identity properties
;; their rows already carry — a section header (`gascity-section'), an
;; agent, bead or rig row — and give those headers a fold: SPC hides the
;; section body with an `invisible' overlay, re-applied after every
;; re-render so a fold survives refresh.

(defvar-local gascity-section--folded nil
  "Header texts of the sections folded in this (non-cockpit) vui view.")

(defun gascity-section--line-thing ()
  "Return the thing to stamp on the current line, or nil.
Section headers become `section' things; object rows `row' things."
  (let ((header (gascity-section--line-property 'gascity-section))
        (id (gascity-section--line-id)))
    (cond (header
           (let ((text (string-trim (buffer-substring-no-properties
                                     (line-beginning-position)
                                     (line-end-position)))))
             (list :kind 'section :id text
                   :toggle (lambda () (gascity-section--toggle-fold text)))))
          (id (list :kind 'row :id id)))))

(defun gascity-section-stamp-things ()
  "Mark this vui view's things with `beads-thing' where unmarked.
Idempotent and cheap (one pass over the lines); lines already carrying
a `beads-thing' (the cockpit's own stamps) are left alone."
  (let ((inhibit-read-only t)
        (inhibit-modification-hooks t)
        (buffer-undo-list t))
    (save-excursion
      (goto-char (point-min))
      (while (not (eobp))
        (let ((beg (line-beginning-position))
              (end (line-end-position)))
          (unless (text-property-not-all beg end 'beads-thing nil)
            (when-let* ((thing (gascity-section--line-thing)))
              (let ((start (save-excursion
                             (back-to-indentation) (point))))
                (when (< start end)
                  (put-text-property start end 'beads-thing thing))))))
        (forward-line 1)))))

(defun gascity-section--section-end (pos)
  "Return the end of the section body whose header line holds POS."
  (save-excursion
    (goto-char pos)
    (forward-line 1)
    (let ((next (seq-find (lambda (p) (> p (point)))
                          (gascity-section--header-starts))))
      (if next
          (save-excursion (goto-char next) (line-beginning-position))
        (point-max)))))

(defun gascity-section--apply-folds ()
  "Hide the bodies of the folded sections of this view."
  (remove-overlays (point-min) (point-max) 'gascity-section-fold t)
  (dolist (start (gascity-section--header-starts))
    (let ((text (save-excursion
                  (goto-char start)
                  (string-trim (buffer-substring-no-properties
                                (line-beginning-position) (line-end-position))))))
      (when (member text gascity-section--folded)
        (let* ((body (save-excursion (goto-char start) (line-end-position)))
               (end (gascity-section--section-end start))
               (ov (make-overlay body (max body (1- end)))))
          (overlay-put ov 'invisible t)
          (overlay-put ov 'gascity-section-fold t)
          (overlay-put ov 'after-string (propertize " …" 'face 'gascity-dim)))))))

(defun gascity-section--toggle-fold (text)
  "Fold or unfold the section whose header reads TEXT."
  (setq gascity-section--folded
        (if (member text gascity-section--folded)
            (remove text gascity-section--folded)
          (cons text gascity-section--folded)))
  (gascity-section--apply-folds))

(defun gascity-thing-forward (&optional n)
  "Move to the Nth next thing (TAB), marking this view's things first."
  (interactive "p")
  (unless (derived-mode-p 'tabulated-list-mode)
    (gascity-section-stamp-things))
  (beads-thing-forward n))

(defun gascity-thing-backward (&optional n)
  "Move to the Nth previous thing (S-TAB), marking this view's things first."
  (interactive "p")
  (unless (derived-mode-p 'tabulated-list-mode)
    (gascity-section-stamp-things))
  (beads-thing-backward n))

(defun gascity-thing-toggle ()
  "Toggle the thing at point (SPC): fold, expand, or open its detail."
  (interactive)
  (unless (derived-mode-p 'tabulated-list-mode)
    (gascity-section-stamp-things))
  (beads-thing-toggle))

(defun gascity-thing-define-keys (map)
  "Install the §5.4 movement keys and the §5.1 globals in MAP; return MAP.
TAB/S-TAB/SPC go through the gascity wrappers of beads.el's thing
commands (see `beads-thing-define-keys'), `?' opens the dispatch and
`j' the jump prefix — the same in every gascity view."
  (beads-thing-define-keys map)
  (dolist (key '("TAB" "<tab>"))
    (keymap-set map key #'gascity-thing-forward))
  (dolist (key '("<backtab>" "S-TAB" "S-<tab>"))
    (keymap-set map key #'gascity-thing-backward))
  (keymap-set map "SPC" #'gascity-thing-toggle)
  (dolist (cmd '(vui-forward widget-forward forward-button))
    (define-key map (vector 'remap cmd) #'gascity-thing-forward))
  (dolist (cmd '(vui-backward widget-backward backward-button))
    (define-key map (vector 'remap cmd) #'gascity-thing-backward))
  ;; Defined in gascity-dashboard (loaded later); quoted, resolved at
  ;; key time.
  (keymap-set map "?" 'gascity-dispatch)
  (keymap-set map "j" 'gascity-jump-prefix)
  ;; `W' live refresh and `/' filter mean the same in every view (§5.1);
  ;; a view without a filter says so instead of inserting `/'.
  (keymap-set map "W" 'gascity-live-toggle)
  (keymap-set map "/" #'gascity-no-filter)
  map)

(defun gascity-no-filter ()
  "Report that this view has no filter (`/' in a view without one)."
  (interactive)
  (user-error "This view has no filter"))

(defvar-keymap gascity-section-mode-map
  :doc "Keymap for `gascity-section-mode'."
  :parent beads-section-mode-map
  ;; Shadow `beads-section-mode's RET (its beads issue visitor) with a
  ;; gascity-appropriate default, honouring \"RET drills in everywhere\".
  "RET" #'gascity-section-activate
  ;; Section navigation, bound here so every vui dashboard inherits it:
  ;; `N'/`P' jump between top-level sections (city/rig/…), the coarse
  ;; counterpart to `n'/`p' line movement — which are bound here too so
  ;; every vui dashboard moves by line uniformly (the status board used
  ;; to bind these locally).  (The at-point nudge that used to live on
  ;; `N' moves to `M' in the dashboards that bind it.)
  "N" #'gascity-section-next
  "P" #'gascity-section-previous
  "n" #'next-line
  "p" #'previous-line
  ;; Bind `q' to bury here so all three vui views — the status dashboard,
  ;; the rig dashboard, and the session/polecat detail — inherit it
  ;; through this parent map.  The vui keymap chain
  ;; (`beads-section-mode-map' -> `vui-mode-map' -> `widget-keymap')
  ;; binds no `q'; without this, `q' falls through to the global
  ;; `self-insert-command' and errors "Text is read-only" — yet every
  ;; view's header line promises "q bury".  `quit-window' matches the
  ;; tabulated lists (which inherit it from `tabulated-list-mode-map')
  ;; and the magit/forge convention (gce-0d5).
  "q" #'quit-window)

(gascity-thing-define-keys gascity-section-mode-map)
;; `S' is sling in every view (dashboard-v3 §5.3); defined in
;; gascity-action, resolved at key time.
(keymap-set gascity-section-mode-map "S" 'gascity-sling-dispatch)

;; `C-c b' opens the bead id at point in the store that owns it — the
;; read-only twin of beads.el's own `C-c b'.  It resolves through the
;; same prefix→store map beads eldoc uses, so the command opens exactly
;; the store eldoc named (D3, REQ-013); `C-c' is otherwise unused in
;; this map (DESIGN-write-actions.md §10).
(keymap-set gascity-section-mode-map "C-c b" #'gascity-bead-show-at-point)

;; `C-c s' opens a shell in the city directory (ghostel on a remote city,
;; so the login shell and profile are the host's).  A plain shell is not
;; an at-point verb: it belongs to the view/city, like `W' and `/'.  The
;; terminal attach buffers' `C-c s' (the scroll sub-mode) is a different
;; keymap and is unaffected.
(keymap-set gascity-section-mode-map "C-c s" #'gascity-shell)

;;; The `a' agent/rig verb prefix (F1)
;;
;; A view that can also show beads must not give `d'/`s'/`w'/`i'/`t'/
;; `D'/`K'/`M' a non-bead meaning on a bead row: beads.el already uses
;; those letters for bead verbs, and the same physical key would then
;; switch meaning as you cross from a beads buffer into a gascity one.
;; The mixed vui views (the rig dashboard, the session detail) therefore
;; move their agent verbs under this prefix; agent-only views (the
;; cockpit and the Agents views) additionally keep the fast single-letter
;; aliases, the plan's sanctioned exception
;; (plans/ux/magit-parity-plan.md §4.1).
(defvar-keymap gascity-agent-map
  :doc "The `a' agent/rig verb prefix of gascity views (F1).
`a n' nudges, `a s' suspends, `a w' wakes, `a k' kills, `a D'
drains, `a r' resets, `a u' undrains, `a t' attaches, `a d' direds,
`a i' opens the detail and `a v' peeks — the agent verbs, namespaced
so they never collide with beads.el's bead keys on a bead row.  The
session/agent porcelain adds `a N' (new session), `a A' (attach or
resume), `a l' (logs), `a !' (submit with intent), `a S'/`a R'
(config-level suspend/resume of the agent at point) and `a +'
(scaffold an agent)."
  "n" 'gascity-session-nudge-at-point
  "s" 'gascity-dashboard-suspend
  "w" 'gascity-session-wake-at-point
  "k" 'gascity-session-kill-at-point
  "D" 'gascity-session-drain-at-point
  "r" 'gascity-dashboard-reset
  "u" 'gascity-session-undrain-at-point
  "t" #'gascity-tmux-at-point
  "d" #'gascity-dired-at-point
  "i" 'gascity-polecat-detail-at-point
  "v" 'gascity-session-peek-at-point
  ;; Session/agent porcelain (§7): new, attach/resume, logs, submit and
  ;; the config-level agent verbs.  Every key is additive; `a r' (session
  ;; reset) stays distinct from `a R' (config resume), and `a s' (session
  ;; suspend) from `a S' (config suspend).  The commands are defined in
  ;; gascity-action and gascity-session (WI-2/WI-3/WI-4); a keymap binds
  ;; the symbol, resolved when the key is pressed.
  "N" 'gascity-session-new
  "A" 'gascity-session-attach
  "l" 'gascity-session-logs
  "!" 'gascity-session-submit-at-point
  "S" 'gascity-agent-config-suspend-at-point
  "R" 'gascity-agent-config-resume-at-point
  "+" 'gascity-agent-add)

(defalias 'gascity-agent-prefix gascity-agent-map
  "The `a' agent/rig verb prefix bound in every gascity vui view (F1).")
(keymap-set gascity-section-mode-map "a" 'gascity-agent-prefix)

;;; `+' / `-': more or fewer rows in a capped section

(defcustom gascity-dashboard-section-batch 10
  "Rows `+' adds to (and `-' takes from) a capped section at point.
The cockpit's sections, the rig dashboard's bead sections and an
unfolded churn row start at their cap (`gascity-dashboard-section-rows',
`gascity-dashboard-churn-unfold-rows'); `+' shows this many more, `-'
this many fewer, never below the cap."
  :type 'natnum
  :group 'gascity)

(defun gascity-section-extra (key extra)
  "Return the rows added to section KEY in the EXTRA alist (0 when none)."
  (or (cdr (assoc key extra)) 0))

(defun gascity-section--expand-key ()
  "Return the expandable section at point (the line's `gascity-expand-key')."
  (gascity-section--line-property 'gascity-expand-key))

(defun gascity-section--goto-section (key)
  "Move point to the first line of expandable section KEY, if any."
  (let ((pos (text-property-any (point-min) (point-max) 'gascity-expand-key key)))
    (when pos (goto-char pos) (beginning-of-line))))

(defun gascity-section--has-more-p (key)
  "Return non-nil when section KEY shows a `… N more' line.
That line carries `gascity-expand-more'; a section whose rows all fit
has none, so `+' there has nothing to show."
  (let ((pos (point-min)) found)
    (while (and (not found)
                (setq pos (text-property-any pos (point-max) 'gascity-expand-more t)))
      (if (equal (get-text-property pos 'gascity-expand-key) key)
          (setq found t)
        (setq pos (or (next-single-property-change pos 'gascity-expand-more)
                      (point-max)))))
    found))

(defun gascity-section--expand (delta)
  "Add DELTA rows to the capped section at point (root state :extra).
The count never drops below the section's cap, and `+' needs rows left
to show.  View state: it survives `g', `C-u g' resets it.  Point stays
on its row, else on the section's first line."
  (let ((key (or (gascity-section--expand-key)
                 (user-error "No section with more rows here")))
        (root (and (boundp 'vui--root-instance) vui--root-instance))
        (cursor (gascity-cursor-capture #'gascity-section--cursor-id)))
    (unless (and root (or (< delta 0) (gascity-section--has-more-p key)))
      (user-error "No section with more rows here"))
    (let* ((state (vui-instance-state root))
           (extra (plist-get state :extra))
           (old (gascity-section-extra key extra))
           (new (max 0 (+ old delta))))
      (if (= new old)
          (message "Already at the default size")
        (setf (vui-instance-state root)
              (plist-put state :extra
                         (if (zerop new)
                             (assoc-delete-all key (copy-sequence extra))
                           (cons (cons key new) (assoc-delete-all key (copy-sequence extra))))))
        (vui-flush-sync)
        (gascity-cursor-restore cursor #'gascity-section--cursor-id)
        (unless (and (plist-get cursor :id)
                     (equal (gascity-section--cursor-id) (plist-get cursor :id)))
          (gascity-section--goto-section key))))))

(defun gascity-section-more ()
  "Show `gascity-dashboard-section-batch' more rows of the section at point (`+')."
  (interactive)
  (gascity-section--expand gascity-dashboard-section-batch))

(defun gascity-section-less ()
  "Show `gascity-dashboard-section-batch' fewer rows, down to the cap (`-')."
  (interactive)
  (gascity-section--expand (- gascity-dashboard-section-batch)))

(defun gascity-section-reset-extra ()
  "Forget every `+' expansion of this view (root state :extra)."
  (when-let* ((root (and (boundp 'vui--root-instance) vui--root-instance)))
    (setf (vui-instance-state root)
          (plist-put (vui-instance-state root) :extra nil))))

(keymap-set gascity-section-mode-map "+" #'gascity-section-more)
(keymap-set gascity-section-mode-map "-" #'gascity-section-less)

(define-derived-mode gascity-section-mode beads-section-mode "GasCity"
  "Base major mode for gascity vui section buffers.
Derives from `beads-section-mode' for the vui reconciler and widget
navigation.  The vui keymap chain binds no `q', so this mode binds
`q' to `quit-window' (bury); concrete views (the status dashboard,
detail views) derive from this, inherit `q', and add their own keys.
Every such view joins its city's live event stream on creation
\(`gascity-live-attach', dashboard-v3 §8.2): its store reads are
invalidated by the stream and re-render on their own; killing the
buffer detaches it.  `W' toggles the stream."
  :interactive nil
  :group 'gascity
  (gascity-live-attach (current-buffer)))

;;; Semantic cursor preservation across vui re-renders
;;
;; vui's re-render `erase-buffer's the whole buffer and then restores point by
;; WIDGET PATH (`vui--save-cursor-position' / `--restore-cursor-position').  Two
;; gaps surface once a section buffer refreshes on a timer (the status
;; dashboard's 5s tick, gce-pt6):
;;
;;   1. A widget path is unstable when async data changes a section's row count
;;      or order — a rig starts/stops, an agent appears/leaves — so point drifts
;;      off the row it was on.
;;   2. `erase-buffer' resets every window's `window-point' to 1, and vui
;;      restores only `window-start' (the viewport), never `window-point'.
;;      `goto-char' inside `with-current-buffer' moves only the buffer's own
;;      point, so a buffer shown in a NON-selected window jumps to the top on
;;      every tick.
;;
;; Layer semantic restoration on top of vui's widget-path pass with an `:around'
;; advice on `vui--rerender-instance': before the re-render capture point with
;; `gascity-cursor-capture' (the SEMANTIC id of the row at point — its
;; rig/agent/bead identity, stable across a reorder — the column and the windows
;; showing the buffer); after, `gascity-cursor-restore' puts point back on that
;; row, or on its nearest surviving neighbour when the row vanished, and syncs
;; every one of those windows' `window-point' to it.
;; The advice gates on `gascity-section-mode', so it is a no-op for every other
;; buffer — beads.el's own vui dashboards included, since `beads-section-mode' is
;; this mode's PARENT, not a child.  It is purely additive: vui's own pass still
;; runs, and gascity-status.el's collapse + stale-while-revalidate behaviour is
;; untouched.  Ported from gastown.el (gastown-status-buffer.el).

(defun gascity-section--line-property (prop)
  "Return the value of text property PROP anywhere on the current line, or nil.
Scans from `line-beginning-position' to `line-end-position': a row's identity
property starts past its leading indent, not at column 0, so a bare
`get-text-property' at point would miss it when point sits in the margin."
  (let ((beg (line-beginning-position))
        (end (line-end-position)))
    (or (get-text-property beg prop)
        (let ((pos (next-single-property-change beg prop nil end)))
          (and pos (get-text-property pos prop))))))

(defun gascity-section--line-id ()
  "Return a semantic identifier for the row on the current line, or nil.
Reuses the identity text properties the vui dashboards already stamp, most
specific first: a `gascity-agent' object (by name), a `gascity-bead' id, a
`gascity-rig' name, then a `gascity-pool' template name.  Returns a cons of
\(KIND . IDENTITY-STRING) — stable across a re-render even when rows are
added, removed, or reordered, and comparable with `equal' — or nil on a line
carrying no such identity (a blank line or a bare city/section header), where
`gascity-cursor' preserves the line index instead."
  (let ((agent (gascity-section--line-property 'gascity-agent))
        (bead (gascity-section--line-property 'gascity-bead))
        (rig (gascity-section--line-property 'gascity-rig))
        (pool (gascity-section--line-property 'gascity-pool))
        (thing (gascity-section--line-property 'beads-thing)))
    (cond
     ((and (consp thing) (keywordp (car thing)) (plist-get thing :id))
      (cons 'thing (format "%s" (plist-get thing :id))))
     ((gascity-agent-p agent) (cons 'agent (or (gascity-agent-name agent) "")))
     ((and (stringp bead) (not (string-empty-p bead))) (cons 'bead bead))
     ((and (stringp rig) (not (string-empty-p rig))) (cons 'rig rig))
     ((and (stringp pool) (not (string-empty-p pool))) (cons 'pool pool)))))

(defun gascity-section--cursor-id ()
  "Return the cursor identity of the row at point, or nil on a header line.
Like `gascity-section--line-id', except that a section header carries no
row identity: a vanished row must land on a surviving row or on
`point-min', never on the header that happens to remain on its line."
  (unless (gascity-section--line-property 'gascity-section)
    (gascity-section--line-id)))

(defun gascity-section--around-rerender (orig instance)
  "Advice around `vui--rerender-instance' for semantic cursor restoration.
ORIG is the wrapped `vui--rerender-instance'; INSTANCE the component instance
being re-rendered.  For a `gascity-section-mode' buffer, capture the semantic
id (`gascity-section--line-id') and column of the row at point plus the windows
showing the buffer, run ORIG, then restore point to the row with that id and
propagate it to every captured window's `window-point' (the fix for the
non-selected-window jump — see the section commentary).  For any other buffer
this is a pass-through, so vui's behaviour elsewhere is unchanged."
  (let* ((buf (vui-instance-buffer instance))
         (in-section (and buf
                          (buffer-live-p buf)
                          (with-current-buffer buf
                            (derived-mode-p 'gascity-section-mode)))))
    (if (not in-section)
        (funcall orig instance)
      (let ((cursor (with-current-buffer buf
                      (gascity-cursor-capture #'gascity-section--cursor-id))))
        (funcall orig instance)
        (with-current-buffer buf
          (gascity-section-stamp-things)
          (when gascity-section--folded
            (gascity-section--apply-folds))
          ;; `erase-buffer' reset every window-point to 1; the restore puts
          ;; point back on its semantic row (or its nearest neighbour) and
          ;; propagates it to all windows that were showing the buffer.
          (gascity-cursor-restore cursor #'gascity-section--cursor-id))))))

;; Install semantic cursor preservation for every gascity vui section buffer.
;; The advice gates itself on `gascity-section-mode', so it is a no-op for all
;; other buffers and safe to install once at load.  Guard against duplicate
;; advice when the module is reloaded.
(unless (advice-member-p #'gascity-section--around-rerender 'vui--rerender-instance)
  (advice-add 'vui--rerender-instance :around #'gascity-section--around-rerender))

;;; In-place refresh

(defun gascity-section-refresh-instance (buffer)
  "Bump the `:refresh-tick' state of the vui component mounted in BUFFER.
gascity's vui views (status, rig dashboard, session/polecat detail) all
key their `vui-use-async' loads on a `refresh-tick' state field, so
incrementing it re-fetches every section while preserving component
state (collapse flags, point).  Returns non-nil when a live instance was
refreshed in place; nil when BUFFER has no mounted instance (the caller
then does a cold mount)."
  (and (buffer-live-p buffer)
       (with-current-buffer buffer
         (when (and (boundp 'vui--root-instance) vui--root-instance)
           (let* ((instance vui--root-instance)
                  (state (vui-instance-state instance))
                  (tick (or (plist-get state :refresh-tick) 0)))
             (setf (vui-instance-state instance)
                   (plist-put state :refresh-tick (1+ tick)))
             (vui-flush-sync)
             t)))))

;;; tmux socket resolution

(defun gascity-resolve-tmux-socket (&optional city-name no-probe)
  "Return the tmux -L socket name for the city's agents.
Gas City runs one tmux server per city, named after the city.  Honours
`gascity-tmux-socket' when set; otherwise uses CITY-NAME (e.g. from a
`gc status' payload already in hand), then the city name resolved from
directory context, and finally a gc-backed lookup
\(`gascity-context-gc-city-name') so callers without a payload in hand
stay correct even when `default-directory' is outside the city tree.
May return nil (no city found), meaning the default tmux server.

With NO-PROBE the gc-backed step is skipped: the vui dashboards call
this from their RENDER function, which must never run a synchronous
`gc' — on a remote city that is a multi-second stall inside redisplay,
and their payload already carries `city_name', so the step only ever
fired when the payload lacked it.  Only a caller with no payload in
hand (the session list) leaves NO-PROBE nil.

The city-name step is a deliberate inference: gc does not expose the tmux
server socket in `--json' (the old `gt' did).  When gc grows a stable
socket field, read it here in preference to the inference (see gce-je4)."
  (or gascity-tmux-socket
      city-name
      (gascity-context-city-name)
      (and (not no-probe) (gascity-context-gc-city-name))))

;;; State -> face

(defun gascity-section-state-face (running &optional suspended)
  "Return the gascity face for an agent/rig given RUNNING and SUSPENDED."
  (cond (suspended 'gascity-suspended)
        (running 'gascity-running)
        (t 'gascity-stopped)))

;;; Object at point — one resolver, polymorphic visit (gce-fjt)
;;
;; Every view stamps the typed domain object it renders: vui rows carry it
;; on a text property, tabulated lists carry it as the entry id, and a detail
;; buffer carries its subject buffer-locally.  `gascity-object-at-point' is
;; the single precedence ladder that recovers it; `gascity-at-point-visit'
;; (gascity-domain.el) dispatches the default drill-in action by the object's
;; class, replacing the per-payload-kind `cond' the activate commands carried.
;; The per-kind resolvers below (`gascity-agent-at-point' etc.) narrow the
;; result to one type for the action keys that act on a specific kind.

(defvar-local gascity-section--agent nil
  "The subject `gascity-agent' of a single-agent detail buffer, or nil.
The session/polecat detail view renders one agent and sets this so the
agent actions act on the buffer's subject regardless of point.  List and
dashboard buffers leave it nil and resolve the agent per row instead.")

(defun gascity-object-at-point ()
  "Return the typed domain object at point, or nil.
Resolves, in order, from a `gascity-agent' text property (vui agent rows),
a `gascity-bead' text property (vui bead rows — a bead-id string), the entry
id of a `tabulated-list-mode' buffer (a `gascity-rig'/`gascity-agent'/
`gascity-convoy'/`gascity-mail'/`gascity-order' for the typed lists), or the
buffer-local `gascity-section--agent' subject (a single-agent detail buffer).
The result is what `gascity-at-point-visit' dispatches on; the per-kind
resolvers below narrow it to a single type."
  (or (get-text-property (point) 'gascity-agent)
      (get-text-property (point) 'gascity-bead)
      (and (derived-mode-p 'tabulated-list-mode) (tabulated-list-get-id))
      gascity-section--agent))

(cl-defmethod gascity-at-point-visit ((agent gascity-agent))
  "Visit AGENT: attach its tmux terminal (the porcelain's primary action)."
  (gascity-agent-attach-tmux agent))

(cl-defmethod gascity-at-point-visit ((id string))
  "Visit the bead ID: open it in beads.el, scoped to its store."
  (gascity-bead-show id))

;;; Agent at point

(defun gascity-agent-at-point ()
  "Return the `gascity-agent' at point, or nil.
Narrows `gascity-object-at-point' to an agent: a `gascity-agent' text
property (vui rows), a session-list entry id, or a detail buffer's subject.
Rows whose object is a different type (a rig, convoy, …) yield nil."
  (let ((obj (gascity-object-at-point)))
    (and (gascity-agent-p obj) obj)))

;;; Agent actions

(defun gascity-agent--work-dir (agent)
  "Return AGENT's working directory as a path string, or signal a `user-error'.
AGENT is a `gascity-agent'.  Prefers the `work-dir' recorded on the agent's
session bead (its git worktree); when none was recorded, falls back to the
live working directory of the agent's tmux pane (resolved from its
`session-name'/`socket'), mirroring gastown.  Signals a clean `user-error'
— never an internal error — when no directory can be resolved or the
resolved directory is missing on disk.  Shared by `gascity-agent-dired' and
`gascity-agent-beads' so `d' and `b' resolve an agent's worktree identically."
  (let* ((name (or (gascity-agent-name agent) "agent"))
         (recorded (gascity-agent-work-dir agent))
         (dir (if (and recorded (stringp recorded) (not (string-empty-p recorded)))
                  recorded
                (gascity-terminal-pane-cwd (gascity-agent-session-name agent)
                                           (gascity-agent-socket agent)))))
    (unless (and dir (stringp dir) (not (string-empty-p dir)))
      (user-error "No working directory recorded for %s" name))
    ;; gc (and the tmux pane probe) report host-local paths; for a view of
    ;; a remote city, re-prefix so Dired/beads open it on that host.
    (setq dir (gascity-remote-localize-path dir))
    (unless (file-directory-p dir)
      (user-error "Directory not found for %s: %s" name dir))
    dir))

(defun gascity-agent-dired (agent)
  "Open Dired on AGENT's working directory.
AGENT is a `gascity-agent'; the directory is resolved by
`gascity-agent--work-dir' (the recorded worktree, else the live tmux pane
cwd), which signals a clean `user-error' when none can be resolved."
  (dired (gascity-agent--work-dir agent)))

(defun gascity-agent-attach-tmux (agent)
  "Attach to AGENT's tmux session in a terminal buffer.
AGENT is a `gascity-agent'; its `session-name' (and optional `socket' and
`work-dir') drive `gascity-terminal-attach-tmux'.  The agent's rig store
rides along as the fourth argument — from the rig memo only
\(`gascity-beads--rig-store-cached'), never a fresh `gc rig list': it
scopes the attach buffer's project and beads eldoc, and an attach must
not stall on a synchronous remote read for that."
  (gascity-terminal-attach-tmux (gascity-agent-session-name agent)
                                (gascity-agent-socket agent)
                                (gascity-agent-work-dir agent)
                                (gascity-beads--rig-store-cached
                                 (gascity-agent-rig agent))))

(defun gascity-rig-dired (name dir)
  "Open Dired on rig NAME's directory DIR.
DIR is the rig's `path' (as `gc rig list'/`gc status' report it) — a
host-local path, re-prefixed for a remote city.  Like
`gascity-agent-dired', this signals a clean `user-error' — never an
internal error — when DIR is absent (the rig has no local checkout) or
missing on disk, so `d' on such a rig no-ops gracefully."
  (let ((dir (gascity-remote-localize-path dir)))
    (cond
     ((or (null dir) (not (stringp dir)) (string-empty-p dir))
      (user-error "No local directory for rig %s" (or name "?")))
     ((not (file-directory-p dir))
      (user-error "Directory not found for rig %s: %s" (or name "?") dir))
     (t (dired dir)))))

;;;###autoload
(defun gascity-dired-at-point ()
  "Open Dired on the agent worktree or rig directory at point.
On an agent row, opens the agent's worktree (`gascity-agent-dired').  On a
rig header, opens the rig's local directory — the `path' gc reports for
it, stamped on the header as the `gascity-rig-dir' text property.  Signals
a clean `user-error' when neither is at point, or when the rig has no
recorded directory (it no-ops gracefully)."
  (interactive)
  (let ((agent (gascity-agent-at-point)))
    (cond
     (agent (gascity-agent-dired agent))
     ((get-text-property (point) 'gascity-rig)
      (gascity-rig-dired (get-text-property (point) 'gascity-rig)
                         (get-text-property (point) 'gascity-rig-dir)))
     (t (user-error "No agent or rig at point")))))

(defun gascity-rig-row-p ()
  "Return non-nil when point is on a rig row of a vui view (not an agent).
The cockpit's Rigs rows and the rig dashboard's title line carry the
rig name as `gascity-rig'; agent rows carry a `gascity-agent' too."
  (and (get-text-property (point) 'gascity-rig)
       (not (get-text-property (point) 'gascity-agent))))

;;; Agents with no session (pool slots)

(defun gascity-agent-sessionless-p (name &optional dir)
  "Return non-nil when agent NAME is known to have no gc session.
A pool slot (`bd.dog-1') is configured in `gc status' but has no
session until work arrives, so the session verbs (wake, nudge, kill,
…) have nothing to act on.  Known means the store holds DIR's `gc
session list' and no open row names NAME (alias, agent name, tmux
session name or id); with no list in hand this returns nil and the
verb runs.  Pure: a store lookup."
  (let ((snap (gascity-store-get '("session" "list") dir)))
    (and (stringp name)
         (eq (plist-get snap :status) 'ready)
         (not (seq-some
               (lambda (s)
                 (and (not (alist-get 'closed s))
                      (not (equal (alist-get 'state s) "closed"))
                      (member name (list (alist-get 'alias s) (alist-get 'agent_name s)
                                         (alist-get 'session_name s) (alist-get 'id s)))))
               (alist-get 'sessions (plist-get snap :data)))))))

(defun gascity-agent-sessionless-hint (name)
  "Return how session-less agent NAME gets a session, for drawers and help."
  (if (string-match-p "-[0-9]+\\'" name)
      "no session; pool slots start when work arrives"
    "no session"))

(defun gascity-agent-sessionless-message (name)
  "Return why the session verbs do not apply to session-less agent NAME."
  (format "%s has %s" name (gascity-agent-sessionless-hint name)))

(defun gascity-agent-check-session (name)
  "Signal a `user-error' when agent NAME has no session; return NAME."
  (when (gascity-agent-sessionless-p name)
    (user-error "%s" (gascity-agent-sessionless-message name)))
  name)

;;;###autoload
(defun gascity-tmux-at-point ()
  "Attach to the tmux session of the agent at point."
  (interactive)
  (let ((agent (gascity-agent-at-point)))
    (unless agent (user-error "No agent at point"))
    (gascity-agent-check-session (gascity-agent-name agent))
    (gascity-agent-attach-tmux agent)))

;;; Bead at point — delegate display to beads.el (DESIGN.md §4.3)

(defun gascity-bead-at-point ()
  "Return the bead id (a string) at point, or nil.
Narrows `gascity-object-at-point' to a `gascity-bead' text-property string
\(vui detail/dashboard rows, stamped with the bead id)."
  (let ((obj (gascity-object-at-point)))
    (and (stringp obj) (not (string-empty-p obj)) obj)))

(defun gascity-mail-at-point ()
  "Return the `gascity-mail-message' at point, or nil.
Narrows `gascity-object-at-point' to a mail message — the entry id of a
row in the `gascity-mail-inbox-mode' list — or reads the message a mail
thread buffer stamps on its text.  Rows resolving to a different
type yield nil."
  (let ((obj (or (get-text-property (point) 'gascity-mail-message)
                 (gascity-object-at-point))))
    (and (gascity-mail-message-p obj) obj)))

(defun gascity-section-beads (data)
  "Return the bead list from a `gc bd …' JSON payload DATA.
gc emits either a bare array of beads or an object wrapping them under
`issues'; tolerate both and always return a list."
  (let ((beads (if (vectorp data) data (alist-get 'issues data))))
    (append beads nil)))

;;; Remote bd resolution across the delegation (DESIGN.md §4.3)
;;
;; beads.el builds every `bd' command line through `beads-command-line'
;; — its `:around' method prepends `beads-executable', a bare "bd" by
;; default — and it does so at *build time*, in the invoking buffer:
;; the delegated entry call, a later `g' refresh, a dashboard section's
;; async loader.  On a remote city those buffers carry the store's
;; TRAMP `default-directory', so the bare name resolves against
;; `tramp-remote-path' — which omits Guix profile directories — and
;; every delegated view fails with exit 127 while gascity's own
;; gc/tmux invocations resolve fine (gce-9hh).  A `let' around the
;; entry points cannot reach the later refreshes, and beads.el's view
;; modes share no common base mode a hook could target — so filter the
;; one choke point every bd command line passes through, resolving the
;; program the same zero-setup way as gc and tmux
;; (`gascity-remote-find-executable': `tramp-remote-path' first, then
;; the `beads-remote-search-path' profile directories, cached per
;; connection).

(defun gascity-beads--resolve-command-line (line)
  "Resolve LINE's program for a remote `default-directory'.
LINE is a bd command line, (PROGRAM ARG...), as built by beads.el's
`beads-command-line'.  For a remote `default-directory', a bare
PROGRAM (the stock `beads-executable', \"bd\") is resolved to an
absolute host-local path with `gascity-remote-find-executable' — the
zero-setup resolution gascity's own gc/tmux invocations get.  A local
directory, an already-absolute PROGRAM (e.g. a user-set
`beads-executable'), and an unresolvable name all pass through
unchanged; the last fails exactly where it always did, with beads.el's
own error surface.  Installed as `:filter-return' advice on
`beads-command-line'."
  (if (and (consp line) (stringp (car line)))
      (cons (gascity-remote-find-executable (car line)) (cdr line))
    line))

;; Install the resolution on beads.el's command-line builder, which is
;; already defined here: `beads-section' (required above) requires
;; `beads-command'.  The resolver is the identity for local directories
;; and absolute names, so this is a no-op everywhere but a remote store
;; view and safe to install once at load.  Guard against duplicate
;; advice when the module is reloaded.
(unless (advice-member-p #'gascity-beads--resolve-command-line 'beads-command-line)
  (advice-add 'beads-command-line :filter-return
              #'gascity-beads--resolve-command-line))

;;; Bead-store scoping (DESIGN.md §4.3, §9.1)
;;
;; beads.el resolves *which* store to act on from `default-directory'
;; (its entries walk up for a `.beads'/VC root; there is no store/prefix
;; argument on the high-level commands).  So gascity scopes a delegated
;; view by binding `default-directory' to the rig's repo path — the
;; directory holding its `.beads/', which gc reports as `path'.

(defun gascity-rigs ()
  "Return the city's rigs as a list of `gascity-rig' objects.
Decodes `gc rig list''s `rigs' vector via `beads-from-json' (the single
decode site for rig payloads).  Signals like `gascity-command-rig-list!' on
failure; callers that tolerate absence wrap the call in `ignore-errors'.
A successful read is memoized for this host (`gascity-rigs-remember'),
so the spawn-free readers (`gascity-rigs-cached',
`gascity-beads--rig-store-cached', `gascity-beads--bead-path-cached')
answer from it afterwards."
  (gascity-rigs-remember
   (gascity-domain-decode-list 'gascity-rig
                               (alist-get 'rigs (gascity-command-rig-list!)))))

(defun gascity-beads--view-city-root (&optional dir)
  "Return the city root the current view belongs to, or nil.
DIR defaults to `default-directory'.  When DIR does not sit inside a
city — a view buffer whose `default-directory' was changed under it,
the reported `j b' failure (ga-n81xm) — fall back to the buffer's
pinned view root (`gascity-context-project-root'), the identity
`gascity-view-get-buffer-create' gave it.  A buffer that is not a
gascity view has no pinned root and answers nil, as does a view whose
pinned root is itself outside every city.  Memoized walk only: never
spawns gc."
  (let ((dir (expand-file-name (or dir default-directory))))
    (or (gascity-context-city-root dir)
        (and gascity-context-project-root
             (gascity-context-city-root gascity-context-project-root)))))

(defun gascity-beads--view-city-name (&optional dir)
  "Return the basename of the view's city root, or nil.
DIR defaults to `default-directory'.  Passed to beads.el's board as its
`:city' label so the header names the city the view actually belongs
to, not the ambient `GC_CITY' (which can be another city when a view's
buffer sits in a different tree)."
  (when-let* ((root (gascity-beads--view-city-root dir)))
    (file-name-nondirectory (directory-file-name root))))

(defun gascity-rig-names-for-prompt ()
  "Return the city's rig names for a completion prompt, never blocking.
Answers from the rig memo (`gascity-rigs-cached'); the store's
`gc rig list' entry is refreshed in the background (fresh entries answer
at once and update the memo first), so a cold memo offers no candidates
this time — free entry still works — and fills in for the next prompt
\(dashboard-v3 §8.5).  The refresh runs in the view's own city
\(`gascity-beads--view-city-root'), so a buffer whose ambient directory
was lost cannot memoize another city's rigs (ga-n81xm)."
  (let ((dir (or (gascity-beads--view-city-root) default-directory)))
    (gascity-store-fetch
     '("rig" "list")
     (lambda (payload)
       (gascity-rigs-remember
        (gascity-domain-decode-list 'gascity-rig (alist-get 'rigs payload))
        dir))
     #'ignore :dir dir)
    (delq nil (mapcar #'gascity-rig-name (gascity-rigs-cached dir)))))

(defun gascity-beads--rig-path (rig)
  "Return the absolute store directory for RIG, or nil.
RIG is a rig name (string) or a `gascity-rig'.  The store directory is the
rig's repo `path' (the directory that holds its `.beads/'), re-prefixed
for a remote city so beads.el resolves the store on the city's host.  A
name is resolved against `gascity-rigs'; any failure degrades to nil."
  (let ((rig (cond ((gascity-rig-p rig) rig)
                   ((stringp rig)
                    (or (seq-find (lambda (r) (equal (gascity-rig-name r) rig))
                                  (gascity-rigs-cached))
                        (ignore-errors
                          (seq-find (lambda (r) (equal (gascity-rig-name r) rig))
                                    (gascity-rigs))))))))
    (when-let* ((path (and rig (gascity-rig-path rig)))
                ((stringp path))
                ((not (string-empty-p path))))
      (file-name-as-directory
       (expand-file-name (gascity-remote-localize-path path))))))

(defun gascity-beads--id-prefix (id)
  "Return the store prefix of bead ID (text before the first `-'), or nil."
  (when (and (stringp id) (string-match "\\`\\([^-]+\\)-" id))
    (match-string 1 id)))

(defun gascity-beads--bead-path (id)
  "Return the store directory owning bead ID, or nil.
Gas City routes beads by id prefix (`gce-*' -> the gascity.el rig).  The
city's prefix→store map answers first (`gascity-beads--bead-path-cached',
which never spawns); only a map that cannot answer falls through to the
one synchronous `gc rig list' read, which resolves the prefix through
`gascity-command-rig-list!'.

That synchronous read is the single deliberate exception to the
non-blocking rule (DESIGN.md, dashboard-v3 D9): it survives only where a
wrong answer is worse than one read — a bead *write* pinned to the
wrong store (`gascity-action--bead-store', `gascity-bead-note--run') and
`gascity-bead-show''s no-directory fallback.  Every eldoc / `C-c b' path
uses `gascity-beads--bead-path-cached' instead.  Failures degrade to nil
so callers fall back to the ambient directory."
  (or (gascity-beads--bead-path-cached id)
      (when-let* ((prefix (gascity-beads--id-prefix id))
                  (rig (ignore-errors
                         (seq-find (lambda (r)
                                     (equal (gascity-rig-prefix r) prefix))
                                   (gascity-rigs)))))
        (gascity-beads--rig-path rig))))

;; The spawn-free readers.  `gascity-beads--rig-store-cached' answers from
;; the rig memo (`gascity-rigs-cached'); `gascity-beads--bead-path-cached'
;; answers from the city's prefix→store map (`gascity-beads-eldoc'), which
;; is the one resolution implementation for bead reads.  Neither ever runs
;; a synchronous `gc rig list' (a multi-second stall on a remote city), so
;; the UI paths that use them — wiring beads eldoc, `C-c b', hovering an
;; id in a transcript — never block.  A cold cache degrades to nil rather
;; than to an unrelated store.

(defun gascity-beads--rig-store-cached (name)
  "Return the store directory of the memoized rig NAME, or nil.
NAME is a rig name string; nil (a city-scoped agent) or an unknown or
uncached rig gives nil.  Resolution via `gascity-beads--rig-path' from
the `gascity-rigs-cached' list — no spawn."
  (when-let* ((name (and (stringp name) name))
              (rig (seq-find (lambda (r) (equal (gascity-rig-name r) name))
                             (gascity-rigs-cached))))
    (gascity-beads--rig-path rig)))

(defun gascity-beads-call-with-rig-store (rig fn)
  "Call FN with the bead store directory of RIG, never blocking for it.
RIG is a rig name or a `gascity-rig'.  From the object's own path or
the rig memo at once; with a cold memo the rig list is read through the
store (async, D9: no synchronous `gc rig list' on the command loop) and
FN runs when it arrives, in the view's own city
\(`gascity-beads--view-city-root') — the same city the memo and the
store entry are keyed by, so a buffer whose ambient directory was lost
still resolves its rigs (ga-n81xm).  An unknown rig echoes and FN is
not called."
  (let* ((dir (or (gascity-beads--view-city-root) default-directory))
         (store (if (gascity-rig-p rig)
                    (gascity-beads--rig-path rig)
                  (gascity-beads--rig-store-cached rig))))
    (if store
        (funcall fn store)
      (message "Resolving rig %s…" rig)
      (gascity-store-fetch
       '("rig" "list")
       (lambda (payload)
         (let ((default-directory dir))
           (gascity-rigs-remember
            (gascity-domain-decode-list 'gascity-rig (alist-get 'rigs payload))
            dir)
           (if-let* ((store (gascity-beads--rig-store-cached rig)))
               (funcall fn store)
             (message "Could not resolve the bead store for rig %s" rig))))
       (lambda (err)
         (message "gc rig list: %s"
                  (car (split-string (format "%s" err) "\n" t))))
       :dir dir))))

(defun gascity-beads--bead-path-cached (id)
  "Return the store directory owning bead ID, or nil.
A thin wrapper over the city's prefix→store map
\(`gascity-beads-eldoc-store-for-id'): the current buffer's captured
snapshot when its city matches, else the city's cached map, else nil.
Never spawns, never consults `default-directory' — the answer comes from
the map alone, so a cold map is nil rather than an unrelated store's
\"no issues found\" (REQ-006/REQ-011).

The resolver an attach buffer hands beads eldoc as
`beads-eldoc-directory' (a function of the id) is the same function, so
hovering an id in a terminal never spawns gc synchronously and `C-c b'
opens the store eldoc named (REQ-013)."
  (gascity-beads-eldoc-store-for-id id))

(defun gascity-beads--city-store (&optional dir)
  "Return the city root's own bead store for DIR, or nil.
The city root directory itself (`gascity-context-city-root') — the tree
holding the city-level `.beads' store gc routes prefix-less city beads
through — re-prefixed for a remote city exactly like rig stores are
\(`gascity-remote-localize-path').  DIR resolves through
`gascity-beads--view-city-root', so a gascity view buffer keeps
answering from the city it was opened for even when its ambient
`default-directory' was changed under it (ga-n81xm).  Nil when neither
DIR nor the view belongs to a city."
  (when-let* ((root (gascity-beads--view-city-root dir)))
    (file-name-as-directory
     (expand-file-name (gascity-remote-localize-path root)))))

(defun gascity-beads--create-store (&optional store)
  "Return the store directory a quick-capture bead create should target.
STORE selects it explicitly: a rig name resolves that rig's store
\(`gascity-beads--rig-path'); the string \"city\" resolves the city
root's own store.  STORE nil (programmatic calls) resolves contextually:
a rig at point keeps the rig-store behavior; otherwise the city store.
Nil — no explicit store, no rig at point, no city root — means the
ambient directory: the caller emits no `-C' and defers to gc's own
routing, exactly as create always did when nothing resolved.

The returned directory names the store as Emacs sees it (TRAMP-prefixed
on a remote city); the `-C' a gc process receives must name the store as
that host sees it, so callers derive it with `file-local-name' — the
same split `gascity-beads--show-in-store' makes for delegated reads."
  (cond
   ((and (stringp store) (string-empty-p store))
    (gascity-beads--create-store nil))
   ((equal store "city") (gascity-beads--city-store))
   ((stringp store) (gascity-beads--rig-path store))
   (t (or (gascity-beads--rig-path (gascity-context-rig-name))
          (gascity-beads--city-store)))))

(defun gascity-beads--show-in-store (id store)
  "Display bead ID with beads.el, scoped to the bead store at STORE.
STORE is the bead's store directory as Emacs sees it (TRAMP-prefixed
on a remote city), or nil for the ambient directory.

Gas City's shared Dolt server can resolve a working directory to a
*different* rig's database than its `.beads' config names, so bd's
cwd mode opens a cross-rig or city-level bead (a convoy listed via `gc
convoy list', say) with \"no issues found\" (gce-bhr).  `beads-show''s
`:directory' makes STORE the buffer's store: bd runs on STORE's host
with `--directory' (host-local), for this lookup and every refresh
and action in the buffer (dashboard-v3 §12 B1).  With no STORE there
is nothing to scope, so defer to beads.el's own resolution."
  (if store
      (beads-show id :directory store)
    (beads-show id)))

(defun gascity-bead-show (id &optional directory)
  "Open bead ID in beads.el, scoped to its rig's bead store.
gascity does not render beads itself; it hands ID to beads.el's detail
view (DESIGN.md §4.3).  The store is DIRECTORY when supplied, else the
store of the rig that owns ID's prefix; with neither, beads.el falls back
to the ambient directory (a single-rig checkout already sits in the right
tree).  `gascity-beads--show-in-store' scopes beads.el to that store via
`bd --directory' (-C) rather than cwd-mode, so a city-level convoy opens
even when the shared Dolt server would misroute the working directory to
another rig's database (gce-bhr).  Resolves DESIGN §9.1."
  (cond
   ((or (null id) (and (stringp id) (string-empty-p id)))
    (user-error "No bead to show"))
   (t
    (unless (fboundp 'beads-show)
      (require 'beads-command-show nil t))
    (if (fboundp 'beads-show)
        (gascity-beads--show-in-store
         id
         (or (and directory (file-name-as-directory
                             (expand-file-name directory)))
             (gascity-beads--bead-path id)))
      (user-error "Beads.el is not available to show %s" id)))))

;;;###autoload
(defun gascity-bead-visit ()
  "Open the bead at point in beads.el, scoped to its store."
  (interactive)
  (gascity-bead-show (or (gascity-bead-at-point)
                         (user-error "No bead at point"))))

;;; Beads board — delegate a rig store or agent worktree to beads.el (DESIGN.md §4.3)

;;;###autoload
(defun gascity-rig-beads (rig)
  "Open beads.el's board for RIG, scoped to that rig's bead store.
RIG is a rig name (string) or a `gascity-rig'.  Delegates to beads.el's
project board (`beads-dashboard'), scoping it to RIG's store directory
via its `:directory' keyword, so beads.el renders that rig's beads
\(DESIGN.md §4.3).  Called interactively, prompts for the rig, defaulting
to the contextual one."
  (interactive
   (list (completing-read
          "Beads for rig: "
          (gascity-rig-names-for-prompt)
          nil nil nil nil (gascity-context-rig-name-cached))))
  (let ((name (if (stringp rig) rig (gascity-rig-name rig))))
    (unless (fboundp 'beads-dashboard)
      (require 'beads-dashboard nil t))
    (unless (fboundp 'beads-dashboard)
      (user-error "Beads.el is not available to show beads for %s"
                  (or name "?")))
    (gascity-beads-call-with-rig-store
     rig (lambda (dir)
           (beads-dashboard :directory dir
                            :city (gascity-beads--view-city-name))))))

(defun gascity-agent-beads (agent)
  "Open beads.el's board scoped to AGENT's worktree.
AGENT is a `gascity-agent' — its `work-dir' is the git worktree gc records
on its session bead.  Resolves the directory via `gascity-agent--work-dir'
\(the recorded worktree, else the live tmux pane cwd) and passes it to
beads.el's board via its `:directory' keyword so it renders that
worktree's `.beads/' store.  Mirrors `gascity-rig-beads' for a rig
\(DESIGN.md §4.3); signals a clean `user-error' when no worktree resolves
or beads.el is unavailable."
  (let ((dir (gascity-agent--work-dir agent))
        (name (or (gascity-agent-name agent) "agent")))
    (unless (fboundp 'beads-dashboard)
      (require 'beads-dashboard nil t))
    (if (fboundp 'beads-dashboard)
        (beads-dashboard :directory (file-name-as-directory (expand-file-name dir))
                         :city (gascity-beads--view-city-name))
      (user-error "Beads.el is not available to show beads for %s" name))))

;;;###autoload
(defun gascity-rig-beads-at-point ()
  "Open beads.el's board for the rig at point, scoped to its store."
  (interactive)
  (gascity-rig-beads (or (gascity-rig-at-point)
                         (user-error "No rig at point"))))

;;;###autoload
(defun gascity-beads-at-point ()
  "Open beads.el's board for the agent worktree or rig at point.
On an agent row, opens the board scoped to the agent's worktree
\(`gascity-agent-beads').  On a rig header — or any line resolving to a
rig but no agent — opens the rig's whole store (`gascity-rig-beads').
Mirrors `gascity-dired-at-point's agent-before-rig precedence so `b' on
an agent row opens its worktree's beads, not its rig's store.  Signals a
clean `user-error' when neither is at point."
  (interactive)
  (let ((agent (gascity-agent-at-point)))
    (cond
     (agent (gascity-agent-beads agent))
     ((gascity-rig-at-point) (gascity-rig-beads (gascity-rig-at-point)))
     (t (user-error "No agent or rig at point")))))

(defconst gascity-beads-cold-message "Resolving bead stores…"
  "Message shown while a city's bead-id prefix map is still cold.
One asynchronous `gc rig list' fills the map, which can take seconds
on a remote city.  Both `C-c b' and the bead-id eldoc backend say this
until it lands, instead of opening or querying an unrelated store
\(REQ-006, REQ-011).")

;;;###autoload
(defun gascity-bead-show-at-point ()
  "Open the bead whose id is at point in beads.el, scoped to its store.
The id comes from a vui row stamped with a bead (`gascity-bead-at-point')
or, in plain text — an agent transcript in a tmux attach buffer
\(`vterm-copy-mode' puts point on it), a shell buffer, a mail body —
from beads.el's id detection (`beads-issue-id-at-point', honouring the
buffer's `beads-issue-id-prefixes').  The store is the one owning the
id's prefix, from the city's prefix→store map
\(`gascity-beads--bead-path-cached', the function beads eldoc's installed
resolver calls) — the identical answer eldoc gives (REQ-013).

A cold map never opens the ambient store.  A plain-text id is hidden by
the deny-all allowlist while the map is cold, and a vui row's stamped id
bypasses that allowlist, so an unresolvable id means the map has not
landed yet: start the one deduplicated fill and say so, rather than
calling `gascity-bead-show' with nil (which would open the buffer's own
directory — the wrong-store open of REQ-006/REQ-011, e.g. a cockpit bead
row against the city store).  Once the fill lands the buffer resolves
without being reopened.  Bound to \[gascity-bead-show-at-point] in
attach buffers and in every vui/tabulated view (D3)."
  (interactive)
  (let ((id (or (gascity-bead-at-point)
                (and (fboundp 'beads-issue-id-at-point)
                     (beads-issue-id-at-point
                      (and (boundp 'beads-issue-id-prefixes)
                           beads-issue-id-prefixes))))))
    (unless id (user-error "No bead id at point"))
    (let* ((id (substring-no-properties id))
           (store (gascity-beads-eldoc-store-for-id id)))
      (cond
       (store (gascity-bead-show id store))
       ;; Cold city, or a map that has not landed a single store yet (its
       ;; first fill is still answering): defer, never resolve against the
       ;; buffer's `default-directory'.  `store-for-id' is also what kicks
       ;; the one deduplicated fill.
       ((not (gascity-beads-eldoc-map-ready-p))
        (message "%s" gascity-beads-cold-message))
       ;; Warm map, but no store claims this prefix: say so instead of
       ;; opening an unrelated store.
       (t (user-error "No bead store owns %s" id))))))

;;; Rig at point

(defun gascity-rig-at-point ()
  "Return the rig name at point, or nil.
Narrows `gascity-object-at-point': the name of a `gascity-rig' (the rig
list), or the rig of the agent at point (so the rig dashboard opens from an
agent row in the status dashboard or session list).  Falls back to a
`gascity-rig' text property — the name string a status-dashboard rig header
carries for its keymap — when no typed object is at point."
  (let ((obj (gascity-object-at-point)))
    (cond ((gascity-rig-p obj) (gascity-rig-name obj))
          ((gascity-agent-p obj) (gascity-agent-rig obj))
          ((get-text-property (point) 'gascity-rig)))))

(defun gascity-rig-at-point-hq-p ()
  "Return non-nil when the rig at point is the city HQ.
`gc rig list' includes the city HQ as a row with `hq' set, so it shows up
in `gascity-rig-list-mode'.  But the HQ is not a `city.toml' rig: `gc rig
status' rejects it, so it has no rig dashboard.  Only a rig-list entry
\(a `gascity-rig') carries `hq' — an agent's rig is a bare name — so this
returns nil outside the rig list."
  (let ((obj (gascity-object-at-point)))
    (and (gascity-rig-p obj) (gascity-rig-hq obj) t)))

(provide 'gascity-section)
;;; gascity-section.el ends here
