;;; gascity-cursor.el --- Keep point on its row across view rebuilds -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; This file is part of gascity.el.

;;; Commentary:

;; Every gascity view repaints by rebuilding its whole buffer: the vui
;; dashboards `erase-buffer' and reinsert their tree, the tabulated lists
;; call `tabulated-list-print'.  Emacs's own restore only remembers the id
;; of the row under point in the selected window, and gives up with
;; `goto-char (point-min)' when that row vanished; `erase-buffer' also
;; resets every other window's `window-point' to 1.  A refresh that
;; removes the selected row (an agent stopped, a run finished, a bead
;; closed) therefore jumped to line 1, and a buffer shown in a
;; non-selected window jumped to the top on every tick.
;;
;; This module is the one capture/restore pair both rendering paths use.
;; A capture is semantic rather than positional: the row's stable
;; identity (`tabulated-list-get-id' for tables, `gascity-section--line-id'
;; for vui sections), the cursor column, the line index, and every window
;; showing the buffer.  Restore finds the row again by identity, so a
;; reorder does not move point; when the row vanished it lands on the
;; nearest surviving row — the next one, else the previous one — and
;; never on line 1 unless the buffer holds no rows at all.  The restored
;; position is copied to every captured window, so a buffer shown in a
;; non-selected window stays put.

;;; Code:

(defun gascity-cursor-capture (id-function)
  "Capture point's semantic position in the current buffer.
ID-FUNCTION is called with point at the start of a line and returns that
line's stable identity — a value comparable with `equal' — or nil when
the line carries none (a blank line or a bare header).  The returned
plist records the identity, the cursor column, the line index and every
window showing the buffer; pass it to `gascity-cursor-restore' after the
buffer has been rebuilt."
  (list :id (funcall id-function)
        :column (current-column)
        :line (line-number-at-pos)
        :windows (get-buffer-window-list (current-buffer) nil t)))

(defun gascity-cursor--last-line-number ()
  "Return the number of the buffer's last line.
The empty line after a trailing newline is ignored, so a table with two
rows has a last line number of two, not three."
  (save-excursion
    (goto-char (point-max))
    (if (and (> (point) (point-min))
             (bolp))
        (1- (line-number-at-pos))
      (line-number-at-pos))))

(defun gascity-cursor--goto-line (n)
  "Move point to the start of line N, clamped to the buffer's last line.
N is 1-based; an empty buffer leaves point at `point-min'."
  (goto-char (point-min))
  (forward-line (1- (max 1 (min n (gascity-cursor--last-line-number))))))

(defun gascity-cursor--find-id (id id-function)
  "Move point to the start of the first line whose ID-FUNCTION value is ID.
Return non-nil when such a line exists; otherwise return nil with point
at `point-min'."
  (goto-char (point-min))
  (catch 'found
    (while (not (eobp))
      (when (equal (funcall id-function) id)
        (throw 'found t))
      (forward-line 1))
    (goto-char (point-min))
    nil))

(defun gascity-cursor--nearest-line (id-function)
  "Move point to the nearest line carrying an identity, or return nil.
Search starts at the current line start, letting ID-FUNCTION say whether
a line carries an identity.  The current line is assumed not to carry
one.  Look forward first — after a removed row, the next row has shifted
up into its place — then backward, for the case where the removed row
was the last one."
  (let ((start (point))
        (found nil))
    (while (and (not found) (not (eobp)))
      (forward-line 1)
      (unless (eobp)
        (setq found (funcall id-function))))
    (unless found
      (goto-char start)
      (while (and (not found) (not (bobp)))
        (forward-line -1)
        (setq found (funcall id-function))))
    (when (not found)
      (goto-char start))
    found))

(defun gascity-cursor-restore (cursor id-function)
  "Restore the semantic position CURSOR captured by `gascity-cursor-capture'.
ID-FUNCTION is the same line-identity function used to capture it.  Point
returns to the row carrying CURSOR's id, so a reorder leaves it on its
row; a vanished row lands on the nearest surviving row (the next one,
else the previous one) at the captured column, and only an empty buffer
falls back to `point-min'.  The restored position is propagated to every
window that was showing the buffer.  Return non-nil when the exact row
was found."
  (let* ((id (plist-get cursor :id))
         (col (plist-get cursor :column))
         (line (plist-get cursor :line))
         (windows (plist-get cursor :windows))
         (exact (and id (gascity-cursor--find-id id id-function)))
         (on-row exact))
    (unless exact
      (gascity-cursor--goto-line line)
      (cond
       ;; The captured line carried no identity (a blank or header line):
       ;; keep its index, clamped to the new contents.
       ((null id) (setq on-row t))
       ;; The row that shifted up into the captured line's place is the
       ;; preferred neighbour.
       ((funcall id-function) (setq on-row t))
       ((gascity-cursor--nearest-line id-function) (setq on-row t))
       ;; No identity anywhere: the list is empty.  Leave point at line 1.
       (t (goto-char (point-min)))))
    (when on-row
      (move-to-column col))
    (let ((pos (point))
          (buf (current-buffer)))
      (dolist (win windows)
        (when (and (window-live-p win)
                   (eq (window-buffer win) buf))
          (set-window-point win pos))))
    exact))

(provide 'gascity-cursor)
;;; gascity-cursor.el ends here
