;;; gascity-cursor-test.el --- Point anchors across view refreshes -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; This file is part of gascity.el.

;;; Commentary:

;; ERT coverage for `gascity-cursor' and the two render paths that use it:
;; `gascity-tabulated--refresh-display' and the semantic re-render advice on
;; `gascity-section-mode' buffers.  The cases are the acceptance matrix of
;; ga-1nwv7: a vanished row lands on its nearest surviving neighbour, never
;; on `point-min'; a reorder follows its row; an empty list is the lone
;; `point-min' case; a no-op refresh moves neither point nor column; and
;; every window showing the buffer keeps its point across the rebuild.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'gascity)
(require 'gascity-test-helpers)

;;; Shared fixtures

(defun gascity-cursor-test--row (id name note)
  "Return a tabulated-list entry with ID and the NAME/NOTE cells."
  (list id (vector name note)))

(defmacro gascity-cursor-test--with-table (&rest body)
  "Run BODY in a ready `tabulated-list-mode' buffer with two columns."
  (declare (indent 0) (debug t))
  `(with-temp-buffer
     (tabulated-list-mode)
     (setq-local tabulated-list-format [("Name" 10 t) ("Note" 12 t)]
                 tabulated-list-padding 1)
     (tabulated-list-init-header)
     (setq gascity-tabulated--current-page 1
           gascity-tabulated--page-size 100
           gascity-tabulated--base-name "Cursor")
     ,@body))

(defun gascity-cursor-test--goto (text)
  "Move point to the start of TEXT and return its column."
  (goto-char (point-min))
  (search-forward text)
  (goto-char (match-beginning 0))
  (current-column))

(defun gascity-cursor-test--tabulated (entries)
  "Show ENTRIES in the current tabulated-list buffer."
  (setq gascity-tabulated--all-entries entries)
  (gascity-tabulated--refresh-display))

(defun gascity-cursor-test--section-insert (ids)
  "Replace the buffer with a section header and one row per ID.
Rows carry the `gascity-bead' identity property the vui dashboards use,
and the buffer is stamped the way a rendered section view is."
  (let ((inhibit-read-only t))
    (erase-buffer)
    (insert (propertize "Things" 'gascity-section t) "\n")
    (dolist (id ids)
      (insert "  " (propertize (format "row-%s" id) 'gascity-bead id) "\n"))
    (gascity-section-stamp-things)))

(defun gascity-cursor-test--section-rerender (instance ids)
  "Re-render INSTANCE's buffer as the section rows IDS."
  (gascity-section--around-rerender
   (lambda (_instance)
     (gascity-cursor-test--section-insert ids))
   instance))

(defmacro gascity-cursor-test--with-section (&rest body)
  "Run BODY in a `gascity-section-mode' buffer showing rows a, b and c."
  (declare (indent 0) (debug t))
  `(gascity-test-with-temp-view
     (gascity-section-mode)
     (let ((instance (vui-instance--create :buffer (current-buffer))))
       (gascity-cursor-test--section-insert '("a" "b" "c"))
       ,@body)))

(defun gascity-cursor-test--stamped-id (id)
  "Return the semantic id a rendered section row for bead ID carries.
`gascity-section-stamp-things' wraps the row identity in a `beads-thing'
plist, which `gascity-section--line-id' reports as a `thing' cons."
  (cons 'thing (format "%s" (cons 'bead id))))

;;; Tabulated-list path

(ert-deftest gascity-test-cursor-tabulated-vanished-row-lands-on-next ()
  "Removing the row at point lands on the next row, same column."
  (gascity-cursor-test--with-table
    (gascity-cursor-test--tabulated
     (list (gascity-cursor-test--row 'a "A" "a-note")
           (gascity-cursor-test--row 'b "B" "b-note")
           (gascity-cursor-test--row 'c "C" "c-note")))
    (let ((col (gascity-cursor-test--goto "b-note")))
      (gascity-cursor-test--tabulated
       (list (gascity-cursor-test--row 'a "A" "a-note")
             (gascity-cursor-test--row 'c "C" "c-note")))
      (should (eq (tabulated-list-get-id) 'c))
      (should (= (current-column) col))
      (should (> (point) (point-min))))))

(ert-deftest gascity-test-cursor-tabulated-vanished-last-row-lands-on-previous ()
  "Removing the last row lands on the previous (now last) row."
  (gascity-cursor-test--with-table
    (gascity-cursor-test--tabulated
     (list (gascity-cursor-test--row 'a "A" "a-note")
           (gascity-cursor-test--row 'b "B" "b-note")))
    (let ((col (gascity-cursor-test--goto "b-note")))
      (gascity-cursor-test--tabulated
       (list (gascity-cursor-test--row 'a "A" "a-note")))
      (should (eq (tabulated-list-get-id) 'a))
      (should (= (current-column) col)))))

(ert-deftest gascity-test-cursor-tabulated-reorder-follows-row ()
  "A surviving row keeps point when the rows are reordered."
  (gascity-cursor-test--with-table
    (gascity-cursor-test--tabulated
     (list (gascity-cursor-test--row 'a "A" "a-note")
           (gascity-cursor-test--row 'b "B" "b-note")
           (gascity-cursor-test--row 'c "C" "c-note")))
    (let ((col (gascity-cursor-test--goto "b-note")))
      (gascity-cursor-test--tabulated
       (list (gascity-cursor-test--row 'c "C" "c-note")
             (gascity-cursor-test--row 'b "B" "b-note")
             (gascity-cursor-test--row 'a "A" "a-note")))
      (should (eq (tabulated-list-get-id) 'b))
      (should (= (current-column) col)))))

(ert-deftest gascity-test-cursor-tabulated-empty-list-is-point-min ()
  "An empty list is the only case that falls back to `point-min'."
  (gascity-cursor-test--with-table
    (gascity-cursor-test--tabulated
     (list (gascity-cursor-test--row 'a "A" "a-note")
           (gascity-cursor-test--row 'b "B" "b-note")))
    (gascity-cursor-test--goto "b-note")
    (gascity-cursor-test--tabulated nil)
    (should (= (point) (point-min)))
    (should-not (tabulated-list-get-id))))

(ert-deftest gascity-test-cursor-tabulated-no-op-refresh-keeps-point ()
  "Refreshing unchanged rows moves neither point nor column."
  (gascity-cursor-test--with-table
    (let ((entries (list (gascity-cursor-test--row 'a "A" "a-note")
                         (gascity-cursor-test--row 'b "B" "b-note")
                         (gascity-cursor-test--row 'c "C" "c-note"))))
      (gascity-cursor-test--tabulated entries)
      (let ((col (gascity-cursor-test--goto "b-note"))
            (pos (point)))
        (gascity-cursor-test--tabulated entries)
        (should (= (point) pos))
        (should (= (current-column) col))
        (should (eq (tabulated-list-get-id) 'b))))))

(ert-deftest gascity-test-cursor-tabulated-restores-every-window ()
  "A list in two windows keeps both window-points on the surviving row."
  (let ((buf (get-buffer-create " *gascity-cursor-tabulated*"))
        (config (current-window-configuration)))
    (unwind-protect
        (progn
          (with-current-buffer buf
            (tabulated-list-mode)
            (setq-local tabulated-list-format [("Name" 10 t) ("Note" 12 t)]
                        tabulated-list-padding 1)
            (tabulated-list-init-header)
            (setq gascity-tabulated--current-page 1
                  gascity-tabulated--page-size 100
                  gascity-tabulated--base-name "Cursor"))
          (delete-other-windows)
          (set-window-buffer (selected-window) buf)
          (let ((other (split-window (selected-window) nil 'below)))
            (set-window-buffer other buf)
            (with-current-buffer buf
              (gascity-cursor-test--tabulated
               (list (gascity-cursor-test--row 'a "A" "a-note")
                     (gascity-cursor-test--row 'b "B" "b-note")
                     (gascity-cursor-test--row 'c "C" "c-note")))
              (let ((col (gascity-cursor-test--goto "b-note")))
                (set-window-point (selected-window) (point))
                (set-window-point other (point))
                (gascity-cursor-test--tabulated
                 (list (gascity-cursor-test--row 'a "A" "a-note")
                       (gascity-cursor-test--row 'c "C" "c-note")))
                (dolist (win (list (selected-window) other))
                  (save-excursion
                    (goto-char (window-point win))
                    (should (eq (tabulated-list-get-id) 'c))
                    (should (= (current-column) col))))))))
      (set-window-configuration config)
      (when (buffer-live-p buf)
        (kill-buffer buf)))))

;;; Vui section path

(ert-deftest gascity-test-cursor-section-vanished-row-lands-on-next ()
  "Removing the row at point lands on the next row, same column."
  (gascity-cursor-test--with-section
    (let ((col (gascity-cursor-test--goto "row-b")))
      (gascity-cursor-test--section-rerender instance '("a" "c"))
      (should (equal (gascity-section--line-id) (gascity-cursor-test--stamped-id "c")))
      (should (= (current-column) col))
      (should (> (point) (point-min))))))

(ert-deftest gascity-test-cursor-section-vanished-last-row-lands-on-previous ()
  "Removing the last section row lands on the previous row."
  (gascity-cursor-test--with-section
    (goto-char (point-min))
    (re-search-forward "row-c")
    (goto-char (match-beginning 0))
    (let ((col (current-column)))
      (gascity-cursor-test--section-rerender instance '("a" "b"))
      (should (equal (gascity-section--line-id) (gascity-cursor-test--stamped-id "b")))
      (should (= (current-column) col)))))

(ert-deftest gascity-test-cursor-section-reorder-follows-row ()
  "A surviving row keeps point when the section rows are reordered."
  (gascity-cursor-test--with-section
    (let ((col (gascity-cursor-test--goto "row-b")))
      (gascity-cursor-test--section-rerender instance '("c" "a" "b"))
      (should (equal (gascity-section--line-id) (gascity-cursor-test--stamped-id "b")))
      (should (= (current-column) col)))))

(ert-deftest gascity-test-cursor-section-empty-list-is-point-min ()
  "A section with no identity rows falls back to `point-min'."
  (gascity-cursor-test--with-section
    (gascity-cursor-test--goto "row-b")
    (gascity-cursor-test--section-rerender instance nil)
    (should (= (point) (point-min)))))

(ert-deftest gascity-test-cursor-section-no-op-rerender-keeps-point ()
  "Re-rendering identical rows moves neither point nor column."
  (gascity-cursor-test--with-section
    (let ((col (gascity-cursor-test--goto "row-b"))
          (pos (point)))
      (gascity-cursor-test--section-rerender instance '("a" "b" "c"))
      (should (= (point) pos))
      (should (= (current-column) col))
      (should (equal (gascity-section--line-id) (gascity-cursor-test--stamped-id "b"))))))

(ert-deftest gascity-test-cursor-section-restores-every-window ()
  "A section buffer in two windows keeps both window-points on its row."
  (gascity-test-with-temp-view
    (gascity-section-mode)
    (let ((instance (vui-instance--create :buffer (current-buffer)))
          (config (current-window-configuration)))
      (unwind-protect
          (progn
            (gascity-cursor-test--section-insert '("a" "b" "c"))
            (delete-other-windows)
            (set-window-buffer (selected-window) (current-buffer))
            (let ((other (split-window (selected-window) nil 'below)))
              (set-window-buffer other (current-buffer))
              (let ((col (gascity-cursor-test--goto "row-b")))
                (set-window-point (selected-window) (point))
                (set-window-point other (point))
                (gascity-cursor-test--section-rerender instance '("a" "c"))
                (dolist (win (list (selected-window) other))
                  (save-excursion
                    (goto-char (window-point win))
                    (should (equal (gascity-section--line-id) (gascity-cursor-test--stamped-id "c")))
                    (should (= (current-column) col)))))))
        (set-window-configuration config)))))

(provide 'gascity-cursor-test)
;;; gascity-cursor-test.el ends here
