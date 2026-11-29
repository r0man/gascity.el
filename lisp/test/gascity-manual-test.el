;;; gascity-manual-test.el --- ERT tests for the manual and screenshot pipeline -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; This file is part of gascity.el.

;;; Commentary:

;; WI-6 of plans/user-manual (REQ-006, REQ-007, REQ-008): the
;; machine-checkable half of the manual and the reproducible screenshot
;; pipeline.  The tests read the tracked sources --- capture.sh's
;; manifest and scope resolver, gascity-shots.el's shot list,
;; doc/gascity.texi's `@shot' macro and area map, and fixture.sh's
;; isolation variables --- instead of a live city, so they run under
;; `make check' without the graphical capture stack.  Only bash is
;; spawned; the parts that need sway, a GUI Emacs or ImageMagick stay in
;; `capture.sh --self-test' and are skipped there without those tools.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'json)
(require 'subr-x)

;;; Locations and process helpers

(defconst gascity-manual-test--root
  (expand-file-name "../.."
                    (file-name-directory (or load-file-name buffer-file-name)))
  "Repository root: the directory holding doc/ and lisp/.")

(defun gascity-manual-test--read (path)
  "Return the contents of repo-relative PATH as a string."
  (with-temp-buffer
    (insert-file-contents (expand-file-name path gascity-manual-test--root))
    (buffer-string)))

(defun gascity-manual-test--call (&rest argv)
  "Run ARGV in the repository root.
The first element of ARGV is the program; the rest are its arguments.
Return a plist with :status, the captured :stdout and the captured
:stderr."
  (let ((errfile (make-temp-file "gascity-manual-err")))
    (unwind-protect
        (with-temp-buffer
          (let ((default-directory gascity-manual-test--root))
            (list :status (apply #'call-process (car argv) nil (list t errfile) nil
                                 (cdr argv))
                  :stdout (buffer-string)
                  :stderr (with-temp-buffer
                            (insert-file-contents errfile)
                            (buffer-string)))))
      (delete-file errfile))))

;;; The vendored demo dataset

(defconst gascity-manual-test--fixture-jsonl
  "doc/screenshots/fixtures/beads-fixture.jsonl"
  "Vendored canonical demo issue dataset, a byte-for-byte beads.el copy.")

(defun gascity-manual-test--sha256 (path)
  "Return the lowercase SHA-256 hex digest of repo-relative PATH.
The file is read literally into a unibyte buffer, so the digest is over
the bytes on disk rather than a re-encoded multibyte representation."
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert-file-contents-literally
     (expand-file-name path gascity-manual-test--root))
    (secure-hash 'sha256 (current-buffer))))

(defun gascity-manual-test--fixture-readme-digest ()
  "Return the `sha256' digest literal recorded in fixtures/README.md.
CI has no sibling beads.el checkout, so that literal --- not the source
file --- is the cross-repo contract the test compares against."
  (let ((text (gascity-manual-test--read "doc/screenshots/fixtures/README.md")))
    (unless (string-match "sha256[^0-9a-f\n]*\\([0-9a-f]\\{64\\}\\)" text)
      (ert-fail "fixtures/README.md records no sha256 digest literal"))
    (match-string 1 text)))

(defun gascity-manual-test--fixture-issues ()
  "Return the issue records in the vendored JSONL fixture.
Each record is a JSON alist; the file also carries non-issue lines
(comments, dependencies) which are filtered out by `_type'."
  (let ((text (gascity-manual-test--read gascity-manual-test--fixture-jsonl)))
    (delq nil
          (mapcar (lambda (line)
                    (let ((record (json-read-from-string line)))
                      (when (equal "issue" (alist-get '_type record))
                        record)))
                  (split-string text "\n" t)))))

;;; Parsers for the tracked sources

(defun gascity-manual-test--manifest ()
  "Parse capture.sh's MANIFEST into (THEME SUFFIX VIEW ...) rows."
  (let* ((text (gascity-manual-test--read "doc/screenshots/capture.sh"))
         (start (string-match "read -r -d '' MANIFEST <<'EOF'[^\n]*\n" text)))
    (should start)
    (let* ((body (substring text (match-end 0)))
           (end (string-match "^EOF" body)))
      (should end)
      (mapcar (lambda (line) (split-string line "[ \t]+" t))
              (split-string (substring body 0 end) "\n" t)))))

(defun gascity-manual-test--views ()
  "Return the manifest view names, deduplicated, in manifest order."
  (let (views)
    (dolist (row (gascity-manual-test--manifest))
      (dolist (view (cddr row))
        (unless (member view views) (push view views))))
    (nreverse views)))

(defun gascity-manual-test--output-names ()
  "Return every committed image base name (VIEW+SUFFIX) in the manifest."
  (let (names)
    (dolist (row (gascity-manual-test--manifest))
      (let ((suffix (nth 1 row)))
        (dolist (view (cddr row))
          (push (concat view suffix) names))))
    (nreverse names)))

(defun gascity-manual-test--image-files ()
  "Return the file names of every PNG committed under doc/images/."
  (sort (mapcar #'file-name-nondirectory
                (directory-files
                 (expand-file-name "doc/images" gascity-manual-test--root)
                 t "\\.png\\'"))
        #'string<))

(defun gascity-manual-test--shot-names ()
  "Return the view names defined in gascity-shots.el's shot list."
  (let* ((text (gascity-manual-test--read "doc/screenshots/gascity-shots.el"))
         (start (string-match "(defun gascity-shots-all" text))
         (end (string-match "(defun gascity-shots--wrapped" text))
         names)
    (should start)
    (should end)
    (let ((region (substring text start end)))
      (while (string-match "(list \"\\([^\"]+\\)\"" region)
        (push (match-string 1 region) names)
        (setq region (substring region (match-end 0)))))
    (nreverse names)))

(defun gascity-manual-test--texi-shots ()
  "Return the image base names embedded by `@shot' in doc/gascity.texi."
  (let ((text (gascity-manual-test--read "doc/gascity.texi")) names)
    (while (string-match "@shot{\\([^,}]+\\)" text)
      (let ((name (string-trim (match-string 1 text))))
        ;; The macro's own documentation comment spells `@shot{NAME,
        ;; CAPTION}'; only the real `<view>-<theme>' names count.
        (when (string-match-p "^[a-z0-9-]+-[a-z][a-z0-9-]*$" name)
          (push name names)))
      (setq text (substring text (match-end 0))))
    (nreverse names)))

(defun gascity-manual-test--area-map ()
  "Return the image base names in the manual's Area to Screenshot Map."
  (let* ((text (gascity-manual-test--read "doc/gascity.texi"))
         (start (string-match "@node Area to Screenshot Map" text))
         (end (string-match "@end multitable" text))
         names)
    (should start)
    (should end)
    (dolist (line (split-string (substring text start end) "\n"))
      (when (string-prefix-p "@item " line)
        (let ((columns (split-string line "@tab")))
          (dolist (name (split-string (nth 1 columns) "," t "[ \t\n]+"))
            (push (string-trim name) names)))))
    (nreverse names)))

(defun gascity-manual-test--view-sources ()
  "Return the view names declared in capture.sh's VIEW_SOURCES map."
  (let* ((text (gascity-manual-test--read "doc/screenshots/capture.sh"))
         (start (string-match "declare -A VIEW_SOURCES=(" text))
         (end (string-match "^)" text (or start 0)))
         (region (and start (substring text start (or end (length text)))))    
         keys)
    (should start)
    (should end)
    (while (string-match "\\[\\([a-z0-9-]+\\)\\]=" region)
      (push (match-string 1 region) keys)
      (setq region (substring region (match-end 0))))
    (nreverse keys)))

(defun gascity-manual-test--formula-scope-section ()
  "Return the `[vars.scope]' section of the tracked formula, or nil."
  (let* ((text (gascity-manual-test--read
                ".beads/formulas/user-manual-screenshots.formula.toml"))
         (start (string-match "^\\[vars\\.scope\\]" text)))
    (and start
         (substring text start (or (string-match "^\\[" text (match-end 0))
                                   (length text))))))

(defun gascity-manual-test--beads-isolation-vars ()
  "Return beads.el's `beads-test-isolation-env-vars', or nil when unavailable."
  (let ((dir (expand-file-name "~/workspace/beads.el/lisp/test/")))
    (when (file-directory-p dir)
      (add-to-list 'load-path dir)
      (require 'beads-integration-test nil t)
      (and (boundp 'beads-test-isolation-env-vars)
           (symbol-value 'beads-test-isolation-env-vars)))))

(defun gascity-manual-test--unset-location-vars (text)
  "Return the gc location/identity names TEXT unsets after `unset GC_CITY'.
The list may continue across lines with a trailing backslash.  Used to
compare capture.sh's copy against fixture.sh's `unset_gc_location_vars'
body, which duplicate the same 12 names (RF-2)."
  (when (string-match "unset GC_CITY\\(\\(?:\\\\\n\\|[^\n]\\)*\\)" text)
    (split-string (match-string 1 text) "[ \t\n\\\\]+" t)))

(defun gascity-manual-test--key-registry-const (name)
  "Return the value of the key-registry test's NAME `defconst'.
NAME is a symbol; its literal `(defconst NAME VALUE ...)' form is read
from `gascity-key-registry-test.el' so this file need not load the
package just to learn the registered surface."
  (let* ((text (gascity-manual-test--read
                "lisp/test/gascity-key-registry-test.el"))
         (start (string-match (concat "(defconst "
                                      (regexp-quote (symbol-name name))
                                      "\\b")
                              text)))
    (should start)
    (let ((form (read (substring text start))))
      (should (eq (car form) 'defconst))
      (eval (nth 2 form) t))))

(defun gascity-manual-test--deffn-blocks ()
  "Return the text of every `@deffn @dots{} @end deffn' block in the manual.
The reference coverage test asserts a definition entry, not a bare
mention, so it must look inside these blocks."
  (let ((text (gascity-manual-test--read "doc/gascity.texi")) blocks)
    (while (string-match "^@deffn " text)
      (let ((start (match-beginning 0))
            (end (string-match "^@end deffn" text (match-end 0))))
        (if end
            (progn
              (push (substring text start end) blocks)
              (setq text (substring text end)))
          (setq text (substring text (match-end 0))))))
    (nreverse blocks)))

(defun gascity-manual-test--deffn-names ()
  "Return every name defined by a `@deffn @dots{}' line in the manual."
  (let ((text (gascity-manual-test--read "doc/gascity.texi")) names)
    (while (string-match "^@deffn {[^}]*} \\([^ \n]+\\)" text)
      (push (match-string 1 text) names)
      (setq text (substring text (match-end 0))))
    (nreverse names)))

(defun gascity-manual-test--keymap-defvr-names ()
  "Return every name defined by `@defvr {Keymap} NAME' in the manual."
  (let ((text (gascity-manual-test--read "doc/gascity.texi")) names)
    (while (string-match "^@defvr {Keymap} \\([^ \n]+\\)" text)
      (push (match-string 1 text) names)
      (setq text (substring text (match-end 0))))
    (nreverse names)))

(defun gascity-manual-test--index-lines (kind)
  "Return the entries of the `@KINDindex' index in the manual.
KIND is \"fn\", \"v\", \"k\" or \"c\"; a key entry keeps any
`@r{(...)}' qualifier it carries."
  (let* ((text (gascity-manual-test--read "doc/gascity.texi"))
         (regexp (concat "^@" kind "index \\(.+\\)$"))
         names)
    (while (string-match regexp text)
      (push (string-trim (match-string 1 text)) names)
      (setq text (substring text (match-end 0))))
    (nreverse names)))

(defconst gascity-manual-test--concepts
  '("bead" "rig" "city" "sling" "convoy" "polecat" "workflow"
    "store" "live refresh")
  "The core vocabulary the manual must define and cross-link (REQ-003).")

(defun gascity-manual-test--info-index-node (text node)
  "Return the region of built Info TEXT for index NODE, or nil."
  (when (string-match (concat "Node: " (regexp-quote node) "\\b") text)
    (let ((start (match-beginning 0)))
      (if (string-match "\nFile: " text (match-end 0))
          (substring text start (match-beginning 0))
        (substring text start)))))

(defun gascity-manual-test--generated-commands ()
  "Return every `gascity-command-*' class in the generated command table."
  (let ((text (gascity-manual-test--read "doc/generated/commands.texi")) names)
    (while (string-match "^@item @code{\\(gascity-command-[^}]+\\)}" text)
      (push (match-string 1 text) names)
      (setq text (substring text (match-end 0))))
    (nreverse names)))

(defun gascity-manual-test--generated-options ()
  "Return every `gascity-*' user option in the generated option table."
  (let ((text (gascity-manual-test--read "doc/generated/options.texi")) names)
    (while (string-match "^@item @code{\\(gascity-[^}\n]+\\)}" text)
      (push (match-string 1 text) names)
      (setq text (substring text (match-end 0))))
    (nreverse names)))

(defun gascity-manual-test--defopt-names ()
  "Return every name defined by a `@defopt' line in the manual."
  (let ((text (gascity-manual-test--read "doc/gascity.texi")) names)
    (while (string-match "^@defopt \\([^ \n]+\\)" text)
      (push (match-string 1 text) names)
      (setq text (substring text (match-end 0))))
    (nreverse names)))

(defun gascity-manual-test--user-option-defvr-names ()
  "Return every name defined by `@defvr {User Option} NAME' in the manual."
  (let ((text (gascity-manual-test--read "doc/gascity.texi")) names)
    (while (string-match "^@defvr {User Option} \\([^ \n]+\\)" text)
      (push (match-string 1 text) names)
      (setq text (substring text (match-end 0))))
    (nreverse names)))

(defun gascity-manual-test--generated-tables ()
  "Return the base names of the tracked `doc/generated/*.texi' tables.
Read from the directory rather than a hard-coded list, so a new generated
table must be wired into the build, the manual and the drift check."
  (sort (mapcar #'file-name-nondirectory
                (directory-files
                 (expand-file-name "doc/generated" gascity-manual-test--root)
                 t "\\.texi\\'"))
        #'string<))

(defconst gascity-manual-test--standard-default-shots
  '("cities-default" "mail-inbox-default"
    "order-list-default" "remote-cities-default" "rig-list-default")
  "The default-theme shots added when the screenshot theme standardized (REQ-005).
Pinned so a rename that drops one from the manifest, the shot list or the
manual fails the gate instead of silently shrinking the shipped set.")

(defun gascity-manual-test--nodes ()
  "Return every `@node' name in doc/gascity.texi, in order."
  (let ((text (gascity-manual-test--read "doc/gascity.texi")) names)
    (while (string-match "^@node \\(.+\\)$" text)
      (push (string-trim (match-string 1 text)) names)
      (setq text (substring text (match-end 0))))
    (nreverse names)))

(defun gascity-manual-test--menu-targets ()
  "Return every node named by a menu entry in doc/gascity.texi.
Handle both the `* Node::  description' form and the
`* Label: Node.  description' form used when the menu label differs
from the node name."
  (let ((text (gascity-manual-test--read "doc/gascity.texi")) targets)
    (dolist (line (split-string text "\n"))
      (when (string-match "\\`\\* \\(.*\\)" line)
        (let ((entry (match-string 1 line)))
          (cond
           ((string-match "\\`\\(.*?\\)::" entry)
            (push (string-trim (match-string 1 entry)) targets))
           ((string-match "\\`\\(.*?\\): \\(.*?\\)\\.\\s-*" entry)
            (push (string-trim (match-string 2 entry)) targets))))))
    targets))

;;; Tests

(ert-deftest gascity-test-manual-fixture-parses ()
  "The fixture config and every pipeline script are well-formed (REQ-003)."
  (let ((toml (gascity-manual-test--read "doc/screenshots/fixtures/city.toml")))
    (dolist (section '("[workspace]" "[providers.claude]" "[daemon]"))
      (should (string-match-p (regexp-quote section) toml)))
    (should (string-match-p "^name = \"gascity-fixture\"" toml)))
  (dolist (script '("doc/screenshots/capture.sh"
                    "doc/screenshots/fixture.sh"
                    "doc/screenshots/fixtures/gascity-fixture.sh"))
    (should (equal 0 (plist-get (gascity-manual-test--call "bash" "-n" script)
                                :status)))))

(ert-deftest gascity-test-manual-fixture-digest ()
  "The vendored demo dataset matches its recorded digest (REQ-001).
beads.el's canonical demo issues are vendored byte for byte so both
manuals describe the same beads.  The tracked file is hashed against
the digest literal in `fixtures/README.md'; a drift in either fails
there instead of silently diverging from the other manual."
  (let ((file (expand-file-name gascity-manual-test--fixture-jsonl
                                gascity-manual-test--root))
        (digest (gascity-manual-test--fixture-readme-digest)))
    (should (file-exists-p file))
    (should (equal digest
                   (gascity-manual-test--sha256
                    gascity-manual-test--fixture-jsonl))))
  ;; The dataset covers the roles both manuals describe: twelve issues
  ;; `demo-1' ... `demo-12', with an epic, a blocked issue, an in-progress
  ;; issue and a closed one.
  (let ((issues (gascity-manual-test--fixture-issues)))
    (should (= 12 (length issues)))
    (should (equal (mapcar (lambda (issue) (alist-get 'id issue)) issues)
                   (mapcar (lambda (n) (format "demo-%d" n))
                           (number-sequence 1 12))))
    (dolist (spec '(("demo-10" . "epic")
                    ("demo-3" . "in_progress")
                    ("demo-4" . "blocked")
                    ("demo-6" . "closed")))
      (let ((issue (cl-find (car spec) issues
                            :key (lambda (i) (alist-get 'id i)) :test #'equal)))
        (ert-info ((format "%s %s" (car spec) (cdr spec)))
          (should issue)
          (should (member (cdr spec)
                          (list (alist-get 'issue_type issue)
                                (alist-get 'status issue)))))))))

(ert-deftest gascity-test-manual-fixture-hash-in-manual ()
  "The manual records the vendored fixture's exact SHA-256 (REQ-001, REQ-011).
The fixture README carries the cross-repository contract; the manual must
state the same literal so a reader can verify the dataset the images show."
  (let ((digest (gascity-manual-test--fixture-readme-digest))
        (texi (gascity-manual-test--read "doc/gascity.texi")))
    (should (string-match-p (regexp-quote digest) texi))))

(ert-deftest gascity-test-manual-scope-parser ()
  "The capture scope resolver maps all, changed and subset scopes (REQ-002)."
  (let* ((all (gascity-manual-test--views))
         (res (gascity-manual-test--call "bash" "doc/screenshots/capture.sh"
                                         "--list-scope" "--scope" "all")))
    (should (equal 0 (plist-get res :status)))
    (should (equal all (split-string (plist-get res :stdout) "\n" t))))
  (let ((res (gascity-manual-test--call "bash" "doc/screenshots/capture.sh"
                                        "--list-scope" "--scope" "cockpit,health")))
    (should (equal 0 (plist-get res :status)))
    (should (equal '("cockpit" "health")
                   (split-string (plist-get res :stdout) "\n" t))))
  (let ((process-environment
         (cons "GASCITY_SHOT_CHANGED_FILES=lisp/gascity-health.el"
               process-environment)))
    (let* ((res (gascity-manual-test--call "bash" "doc/screenshots/capture.sh"
                                           "--list-scope" "--scope" "changed"))
           (views (split-string (plist-get res :stdout) "\n" t)))
      (should (equal 0 (plist-get res :status)))
      (should (member "health" views))))
  (let ((res (gascity-manual-test--call "bash" "doc/screenshots/capture.sh"
                                        "--list-scope" "--scope" "nope")))
    (should-not (equal 0 (plist-get res :status)))
    (should (string-match-p "nope" (plist-get res :stderr)))))

(ert-deftest gascity-test-manual-capture-root-resolution ()
  "capture.sh finds the repo root from any working directory (REQ-015).
It resolves the root with `git rev-parse --show-toplevel' (or its own
parent-parent), so `make screenshots' can run it by absolute path."
  (let ((text (gascity-manual-test--read "doc/screenshots/capture.sh")))
    (should (string-match-p "rev-parse --show-toplevel" text)))
  (let* ((script (expand-file-name "doc/screenshots/capture.sh"
                                   gascity-manual-test--root))
         (tmp (make-temp-file "gascity-capture-cwd" t))
         (errfile (make-temp-file "gascity-manual-err"))
         (views (gascity-manual-test--views)))
    (unwind-protect
        (with-temp-buffer
          (let ((default-directory (file-name-as-directory tmp)))
            (should (equal 0 (call-process
                              "bash" nil (list t errfile) nil script
                              "--list-scope" "--scope" "all")))
            (should (equal views (split-string (buffer-string) "\n" t)))))
      (delete-file errfile)
      (delete-directory tmp t))))

(ert-deftest gascity-test-manual-manifest-views-have-shots ()
  "Every manifest view has a shot thunk, and vice versa (REQ-001, REQ-006)."
  (let ((views (gascity-manual-test--views))
        (shots (gascity-manual-test--shot-names)))
    (dolist (view views)
      (should (member view shots)))
    (dolist (shot shots)
      (should (member shot views)))))

(ert-deftest gascity-test-manual-default-theme-pinned ()
  "The capture pipeline is the built-in default theme only (REQ-006, REQ-007).
One manifest row (token `default', suffix `-default'), every output and
embedded shot on that suffix, and no third-party theme name in the tracked
pipeline or the manual.  The two scripts must not assign or read the
engine's `screenshot-theme-library' hook; the engine's `defvar' and the
README's documentation of it as intentionally unused stay (plan D8)."
  (let ((rows (gascity-manual-test--manifest)))
    (should (= 1 (length rows)))
    (should (equal "default" (nth 0 (car rows))))
    (should (equal "-default" (nth 1 (car rows))))
    (dolist (name (gascity-manual-test--output-names))
      (should (string-suffix-p "-default" name)))
    (dolist (name (gascity-manual-test--texi-shots))
      (should (string-suffix-p "-default" name))))
  (dolist (file '("doc/screenshots/capture.sh"
                  "doc/screenshots/gascity-shots.el"
                  "doc/screenshots/README.md"
                  "doc/screenshots/fixtures/README.md"
                  "doc/gascity.texi"))
    (let ((text (gascity-manual-test--read file)))
      (ert-info ((format "%s third-party theme" file))
        (dolist (stale '("ef-themes" "ef-deuteranopia" "ef-cyprus" "modus"))
          (should-not (string-match-p (regexp-quote stale) text)))
        (should-not (string-match-p "\\bef-" text)))))
  (dolist (file '("doc/screenshots/capture.sh"
                  "doc/screenshots/gascity-shots.el"))
    (should-not (string-match-p "screenshot-theme-library"
                                (gascity-manual-test--read file))))
  (should (string-match-p "screenshot-theme-library"
                          (gascity-manual-test--read
                           "doc/screenshots/README.md"))))

(ert-deftest gascity-test-manual-texi-shots-resolve ()
  "Every manifest image is embedded by `@shot' and exists on disk (REQ-001)."
  (let ((outputs (gascity-manual-test--output-names))
        (shots (gascity-manual-test--texi-shots)))
    (dolist (name outputs)
      (should (member name shots))
      (should (file-exists-p
               (expand-file-name (concat "doc/images/" name ".png")
                                 gascity-manual-test--root)))
      (should (file-exists-p
               (expand-file-name (concat "doc/images/" name "-thumb.png")
                                 gascity-manual-test--root))))
    (dolist (name shots)
      (should (member name outputs)))))

(ert-deftest gascity-test-manual-image-inventory ()
  "doc/images holds exactly the manifest's outputs and nothing stale (REQ-007).
Every manifest view contributes `<view>-default.png' and
`<view>-default-thumb.png' --- 26 views, 52 files --- and no `-dark',
`-light' or other orphan image survives a theme or view rename."
  (let ((outputs (gascity-manual-test--output-names))
        (files (gascity-manual-test--image-files))
        expected)
    (should (= 26 (length outputs)))
    (dolist (name outputs)
      (push (concat name ".png") expected)
      (push (concat name "-thumb.png") expected))
    (setq expected (sort expected #'string<))
    (ert-info ((format "expected %d images" (length expected)))
      (should (equal expected files)))
    (dolist (file files)
      (dolist (stale '("-dark" "-light" "cockpit-light"))
        (ert-info ((format "stale image %s" file))
          (should-not (string-match-p (regexp-quote stale) file)))))))

(ert-deftest gascity-test-manual-area-map-resolves ()
  "Every Area to Screenshot Map entry names a manifest image (REQ-001)."
  (let ((outputs (gascity-manual-test--output-names)))
    (dolist (name (gascity-manual-test--area-map))
      (should (member name outputs)))))

(ert-deftest gascity-test-manual-isolation-vars-match-beads ()
  "Every fixture script's isolation variables equal beads.el's constant.
This covers `gascity-fixture.sh', the process that actually runs
`gc bd import' while seeding, so it cannot drift from the tested list
(REQ-006, AC-6)."
  (let ((beads (gascity-manual-test--beads-isolation-vars)))
    (skip-unless beads)
    (dolist (script '("doc/screenshots/fixture.sh"
                      "doc/screenshots/fixtures/gascity-fixture.sh"))
      (let ((res (gascity-manual-test--call "bash" script
                                            "print-isolation-vars")))
        (should (equal 0 (plist-get res :status)))
        (should (equal beads (split-string (plist-get res :stdout) "\n" t)))))
    ;; The 12-name gc location/identity list lives in both capture.sh and
    ;; fixture.sh (`unset_gc_location_vars'); a drift between the copies
    ;; silently reintroduces the WI-07 non-reproducible capture, so assert
    ;; the two lists are equal rather than trusting a sync comment (RF-2).
    (let ((capture (gascity-manual-test--unset-location-vars
                    (gascity-manual-test--read "doc/screenshots/capture.sh")))
          (fixture (gascity-manual-test--unset-location-vars
                    (gascity-manual-test--read "doc/screenshots/fixture.sh"))))
      (should (> (length capture) 1))
      (should (equal capture fixture)))))

(ert-deftest gascity-test-manual-view-sources-cover-manifest ()
  "Every manifest view has a VIEW_SOURCES entry (REQ-002).
Without this, `--scope changed' silently skips a view added to the
manifest but forgotten in the map."
  (let ((sources (gascity-manual-test--view-sources)))
    (dolist (view (gascity-manual-test--views))
      (should (member view sources)))))

(ert-deftest gascity-test-manual-formula-scope-var ()
  "The tracked formula declares one `scope' variable with a value set.
Asserts the var name, its default, and the documented values
(REQ-002, AC-3), instead of relying on a `gc formula show' that can
resolve a sibling repository's formula."
  (let ((text (gascity-manual-test--read
               ".beads/formulas/user-manual-screenshots.formula.toml"))
        (section (gascity-manual-test--formula-scope-section)))
    (should (string-match-p (regexp-quote "formula = \"user-manual-screenshots\"")
                            text))
    (should section)
    (should (string-match-p "default = \"all\"" section))
    ;; The description is the machine-readable value set: all, changed, subset.
    (should (string-match-p "`all`" section))
    (should (string-match-p "`changed`" section))
    (should (string-match-p "comma-separated" section))))

(ert-deftest gascity-test-manual-formula-alias-equal ()
  "The tracked formula's two file names are byte-identical (REQ-002)."
  (should (equal (gascity-manual-test--read
                  ".beads/formulas/user-manual-screenshots.formula.toml")
                 (gascity-manual-test--read
                  ".beads/formulas/user-manual-screenshots.toml"))))

(ert-deftest gascity-test-manual-formula-describes-shared-fixture ()
  "The screenshot formula describes the shared fixture pair (REQ-005).
The fixture is now the `${TMPDIR:-/tmp}/demo-project' checkout registered
as `demo-rig' in the `gascity-fixture' city, so every step's prose must
name that pair and must no longer describe the retired `$city/rig'
layout or the old role-addressed `demo-<role>' bead set.  The scope
variable contract and the step structure stay untouched."
  (let ((text (gascity-manual-test--read
               ".beads/formulas/user-manual-screenshots.formula.toml")))
    (should (string-match-p "demo-project" text))
    (should (string-match-p "gascity-fixture" text))
    (dolist (stale '("$city/rig" "role-addressed" "demo-<role>"
                     "demo-epic-manual" "demo-task-manual" "demo-task-fixture"
                     "demo-task-capture" "demo-bug-render" "demo-chore-cleanup"
                     "demo-mail-thread"))
      (ert-info ((format "stale reference: %s" stale))
        (should-not (string-match-p (regexp-quote stale) text))))
    (dolist (step '("prepare" "seed" "capture" "verify" "teardown"))
      (should (string-match-p (format "id = \"%s\"" step) text)))))

(ert-deftest gascity-test-manual-capture-project-export ()
  "capture.sh exports the shared project path only for a consuming shot.
`GASCITY_SHOT_DIR' stays the city gc resolves from the fixture.  The
manifest resolves rigs through gc, so `GASCITY_SHOT_PROJECT' has
no consumer and must not be exported as dead configuration (REQ-005)."
  (let ((text (gascity-manual-test--read "doc/screenshots/capture.sh")))
    (should (string-match-p "export GASCITY_SHOT_DIR" text))
    (should (string-match-p "demo-project" text))
    (should-not (string-match-p "export GASCITY_SHOT_PROJECT" text))))

(ert-deftest gascity-test-manual-key-registry-coverage ()
  "Every registered view, key and verb has a reference entry (REQ-002, REQ-003).
The key registry is the coverage checklist: each view must have a
`@deffn {Command}' entry naming its view, mode and keymap; every
universal and vui contract key must carry a `@kindex'; and every agent
verb must have a `@deffn {Command}' entry with its `@kindex' key(s).  A
new view, keymap or agent command -- or a removed reference entry --
fails this test until `doc/gascity.texi' documents it."
  (let* ((texi (gascity-manual-test--read "doc/gascity.texi"))
         (blocks (gascity-manual-test--deffn-blocks))
         (views (gascity-manual-test--key-registry-const
                 'gascity-key-registry--views))
         (contract (gascity-manual-test--key-registry-const
                    'gascity-key-registry--contract))
         (vui-contract (gascity-manual-test--key-registry-const
                        'gascity-key-registry--vui-contract))
         (namespaced (gascity-manual-test--key-registry-const
                      'gascity-key-registry--namespaced-verbs))
         (agent-only (gascity-manual-test--key-registry-const
                      'gascity-key-registry--agent-only-verbs))
         (command-block-p
          (lambda (regexp)
            (cl-some (lambda (block)
                       (and (string-match-p "\\`@deffn {Command} " block)
                            (string-match-p regexp block)))
                     blocks))))
    ;; Every view has a definition entry naming its view, mode and keymap.
    (dolist (view views)
      (let* ((name (symbol-name (car view)))
             (map (symbol-name (nth 1 view)))
             (mode (string-remove-suffix "-map" map)))
        (ert-info ((format "view %s" name))
          (should (funcall command-block-p
                           (concat "@code{" (regexp-quote name) "}"))))
        (ert-info ((format "view %s mode" name))
          (should (funcall command-block-p
                           (concat "@code{" (regexp-quote mode) "}"))))
        (ert-info ((format "view %s map" name))
          (should (funcall command-block-p
                           (concat "@code{" (regexp-quote map) "}"))))
        ;; Widen the assertion to functions: the view's own definition
        ;; block carries the command's `@fnindex' entry (REQ-003, D8).
        (let ((block (cl-find-if
                      (lambda (b) (string-match-p (regexp-quote map) b))
                      blocks)))
          (ert-info ((format "view %s fnindex" name))
            (should block)
            (should (string-match "\\`@deffn {Command} \\([^ \n]+\\)" block))
            (should (string-match-p
                     (regexp-quote (concat "@fnindex " (match-string 1 block)))
                     block))))))
    ;; Every universal and vui contract key is in the key index.
    (dolist (key (append contract vui-contract))
      (ert-info ((format "key %s" key))
        (should (string-match-p (regexp-quote (concat "@kindex " key)) texi))))
    ;; Every namespaced (`a' prefix) verb has an entry and its key index.
    (dolist (entry namespaced)
      (let ((key (car entry))
            (cmd (symbol-name (cdr entry))))
        (ert-info ((format "a %s -> %s" key cmd))
          (should (funcall command-block-p
                           (concat "@deffn {Command} " (regexp-quote cmd))))
          (should (string-match-p
                   (regexp-quote (concat "@kindex a " key)) texi)))))
    ;; Every agent-only bare alias has its command entry and key index.
    (dolist (entry agent-only)
      (let ((key (car entry)))
        (dolist (cmd (cdr entry))
          (ert-info ((format "bare %s -> %s" key (symbol-name cmd)))
            (should (funcall command-block-p
                             (concat "@deffn {Command} "
                                     (regexp-quote (symbol-name cmd)))))
            (should (string-match-p
                     (regexp-quote (concat "@kindex " key)) texi))))))))

(ert-deftest gascity-test-manual-command-coverage ()
  "Every generated command class has a reference entry (REQ-002, REQ-003).
The command registry, as emitted to `doc/generated/commands.texi', is the
coverage checklist: every concrete `gascity-command-*' class must have a
`@deffn {Command}' entry and an `@fnindex' entry in the Command and
Variable Reference chapter.  A new command class -- or a removed
reference entry -- fails this test until `doc/gascity.texi' documents it."
  (let ((commands (gascity-manual-test--generated-commands))
        (blocks (gascity-manual-test--deffn-blocks))
        (texi (gascity-manual-test--read "doc/gascity.texi")))
    (should (> (length commands) 40))
    (dolist (command commands)
      (ert-info ((format "command %s" command))
        (should (cl-some (lambda (block)
                           (string-match-p
                            (concat "\\`@deffn {Command} "
                                    (regexp-quote command) "\\b")
                            block))
                         blocks))
        (should (string-match-p
                 (regexp-quote (concat "@fnindex " command)) texi))))))

(ert-deftest gascity-test-manual-reference-coverage ()
  "Every generated user option has a reference entry (REQ-002).
The generated `doc/generated/options.texi' table is the checklist: every
`gascity-*' user option needs a `@defopt'/`@defvr {User Option}' entry
and a `@vindex' in the reference chapters, so a new option or a removed
entry fails here.  Per plan-review O1 the entries are hand-written;
`options.texi' is only the enumeration.  The view/key/verb surface and
the printed-index contract have their own single owners,
`gascity-test-manual-key-registry-coverage' and
`gascity-test-manual-reference-entry-indexes' (RF-3)."
  (let ((texi (gascity-manual-test--read "doc/gascity.texi"))
        (options (gascity-manual-test--generated-options))
        (defopt (gascity-manual-test--defopt-names))
        (defvr (gascity-manual-test--user-option-defvr-names)))
    ;; Every generated user option has a definition and a variable index
    ;; entry, written once by hand in the reference chapters.
    (should (> (length options) 30))
    (dolist (option options)
      (ert-info ((format "option %s" option))
        (should (or (member option defopt) (member option defvr)))
        (should (string-match-p
                 (regexp-quote (concat "@vindex " option)) texi))))))

(ert-deftest gascity-test-manual-generated-tables-tracked ()
  "The generated reference tables are shipped and included (REQ-014).
A normal `make' builds the manual from the tracked `doc/generated/*.texi';
if a table drops out of `gascity_TEXINFOS' it stops shipping, and
`make check-doc-drift' would have nothing to compare against.  Each file
must also be `@include'd by `doc/gascity.texi' or the generated tables
never reach the built manual, and listed in the top-level `EXTRA_DIST' so
the drift-checked artifact ships.  The table list is read from the
directory, so a new `options.texi'-style table cannot bypass the checks."
  (let ((makefile (gascity-manual-test--read "doc/Makefile.am"))
        (top (gascity-manual-test--read "Makefile.am"))
        (texi (gascity-manual-test--read "doc/gascity.texi"))
        (tables (gascity-manual-test--generated-tables)))
    ;; The new option table is one of the tracked generated tables.
    (should (member "options.texi" tables))
    (dolist (base tables)
      (let ((include (concat "generated/" base)))
        (ert-info ((format "%s" include))
          (should (string-match-p (regexp-quote include) makefile))
          (should (string-match-p (regexp-quote (concat "@include " include))
                                  texi))
          (should (string-match-p
                   (regexp-quote (concat "doc/generated/" base)) top)))))))

(ert-deftest gascity-test-manual-standard-shots-present ()
  "Every standardized default-theme shot is committed and embedded (REQ-005, REQ-006).
The manifest, the shot list and the manual must agree on the names the
theme standardization added; a rename that drops one from any of the three
fails here rather than quietly shipping a smaller screenshot set."
  (let ((outputs (gascity-manual-test--output-names))
        (shots (gascity-manual-test--shot-names))
        (embedded (gascity-manual-test--texi-shots)))
    (dolist (name gascity-manual-test--standard-default-shots)
      (ert-info ((format "%s" name))
        (should (member name outputs))
        (should (member (string-remove-suffix "-default" name) shots))
        (should (member name embedded))))))

(ert-deftest gascity-test-manual-html-presentation-held ()
  "The built HTML keeps the shipped presentation (REQ-010).
The manual stays a self-contained HTML tree: the stylesheet is inlined
through `--css-include', the lightbox script through the `PRE_BODY_CLOSE'
customization variable, and the screenshot images are mirrored into the
output directory.  The stylesheet bounds the previews, and Org is not
reintroduced as a manual source."
  (let ((makefile (gascity-manual-test--read "doc/Makefile.am"))
        (css (gascity-manual-test--read "doc/manual.css"))
        (texi (gascity-manual-test--read "doc/gascity.texi")))
    ;; Inlined stylesheet and lightbox, mirrored images.
    (should (string-match-p "--css-include=.*manual\\.css" makefile))
    (should (string-match-p "PRE_BODY_CLOSE" makefile))
    (should (string-match-p "lightbox\\.js" makefile))
    (should (string-match-p "html-local" makefile))
    (should (string-match-p "images" makefile))
    ;; The stylesheet bounds the inline preview and the lightbox image.
    (should (string-match-p "div\\.screenshot img" css))
    (should (string-match-p "max-width" css))
    ;; A Texinfo source, not Org: no Org keywords or Org major mode.
    (should-not (string-match-p "\n#\\+" (concat "\n" texi)))
    (should-not (string-match-p "org-mode" texi))))

(ert-deftest gascity-test-manual-nodes-reachable ()
  "Every `@node' is named by some menu entry (REQ-001, REQ-004).
BR-2 requires a complete `@menu'/`@node' tree with no dead ends, so a
section that is moved or added without a matching menu entry fails
here rather than building a manual a reader cannot navigate."
  (let ((nodes (gascity-manual-test--nodes))
        (targets (gascity-manual-test--menu-targets)))
    (should (> (length nodes) 1))
    (dolist (node nodes)
      (unless (equal node "Top")
        (ert-info ((format "node %s" node))
          (should (member node targets)))))))

(ert-deftest gascity-test-manual-quality-sections ()
  "The manual carries the Guix/PostgreSQL quality elements (REQ-013).
A review checklist in test form: a concept section, a task-organized
reference, worked examples, complete indexes, correct cross-references,
a contributing chapter and a troubleshooting chapter, plus the two
required autotools/lint nodes."
  (let ((texi (gascity-manual-test--read "doc/gascity.texi")))
    ;; Concept, terminology, examples, reference, troubleshooting, contributing.
    (dolist (node '("@node Introduction"
                    "@node Terminology"
                    "@node Worked Examples"
                    "@node View and Key Reference"
                    "@node Troubleshooting"
                    "@node Contributing"))
      (ert-info ((format "node %s" node))
        (should (string-match-p (regexp-quote node) texi))))
    ;; The two nodes W6 is required to add.
    (dolist (node '("@node Building and installing with autotools"
                    "@node Linting and documentation drift"))
      (ert-info ((format "new node %s" node))
        (should (string-match-p (regexp-quote node) texi))))
    ;; Concept, function and variable index entries all appear.
    (dolist (index '("@cindex " "@fnindex " "@vindex " "@kindex "))
      (should (string-match-p (regexp-quote index) texi)))
    ;; Both printed indexes are wired: the variable index is folded into
    ;; the function index (`@syncodeindex vr fn'), and the key index prints.
    (should (string-match-p "@syncodeindex vr fn" texi))
    (should (string-match-p "@printindex fn" texi))
    ;; Cross-references are present.
    (should (string-match-p "@xref{" texi))
    (should (string-match-p "@pxref{" texi))))

(ert-deftest gascity-test-manual-reference-entry-indexes ()
  "Every reference entry has its explicit printed-index entry (REQ-003).
The manual has four reference entry kinds: `@deffn', `@defopt',
`@defvr {User Option}' and `@defvr {Keymap}'.  Each `@deffn' name must
appear on a `@fnindex' line and each option or keymap name on a
`@vindex' line, so the printed indexes name every entry a reader can
look up.  A definition added without its index entry fails here."
  (let ((fnindex (gascity-manual-test--index-lines "fn"))
        (vindex (gascity-manual-test--index-lines "v"))
        (deffn (gascity-manual-test--deffn-names))
        (defopt (gascity-manual-test--defopt-names))
        (defvr (gascity-manual-test--user-option-defvr-names))
        (keymaps (gascity-manual-test--keymap-defvr-names)))
    (should (> (length deffn) 80))
    (dolist (name deffn)
      (ert-info ((format "@deffn %s fnindex" name))
        (should (member name fnindex))))
    (should (> (length keymaps) 15))
    (dolist (name (append defopt defvr keymaps))
      (ert-info ((format "definition %s vindex" name))
        (should (member name vindex))))))

(ert-deftest gascity-test-manual-concepts-cross-referenced ()
  "Every core concept is defined once and cross-linked (REQ-003, D8).
The Terminology section is the single definition point; the task
chapters must cross-reference it the first time they lean on a concept.
The Introduction names the chapter, and the body carries at least one
`@pxref{Terminology}' per concept, so the cross-reference web the
Concepts chapter promises actually exists."
  (let ((texi (gascity-manual-test--read "doc/gascity.texi")))
    (dolist (concept gascity-manual-test--concepts)
      (ert-info ((format "concept %s cindex" concept))
        (should (string-match-p
                 (regexp-quote (concat "@cindex " concept)) texi))))
    ;; The Introduction names the Concepts chapter...
    (should (string-match-p (regexp-quote "@ref{Concepts") texi))
    ;; ...and the task chapters each link back to the Terminology section.
    (should (>= (length (split-string texi "@pxref{Terminology}" t))
                (1+ (length gascity-manual-test--concepts))))))

(ert-deftest gascity-test-manual-info-indexes-populated ()
  "Both printed indexes are populated in the built Info output (REQ-003).
Building the manual with `makeinfo' and reading the two generated index
nodes proves the `@printindex' lines are wired to entries, not merely
that index commands appear in the source.  Skipped when `makeinfo' is
not installed."
  (skip-unless (executable-find "makeinfo"))
  (let* ((info (make-temp-file "gascity-manual" nil ".info"))
         (res (gascity-manual-test--call "makeinfo" "--no-split"
                                         "-o" info "doc/gascity.texi")))
    (unwind-protect
        (progn
          (should (equal 0 (plist-get res :status)))
          (let* ((text (with-temp-buffer
                         (insert-file-contents info)
                         (buffer-string)))
                 (key (gascity-manual-test--info-index-node text "Key Index"))
                 (fn (gascity-manual-test--info-index-node
                      text "Command and Variable Index")))
            (should key)
            (should (string-match-p "^\\* .*:\\s-+" key))
            (should fn)
            (should (string-match-p "^\\* .*:\\s-+" fn))))
      (delete-file info))))

(ert-deftest gascity-test-manual-no-burningswell ()
  "The offline leak gate is wired and effective (REQ-009, REQ-011).
The private `burningswell' host must not reappear in the manual
sources: the script is executable, `make check' runs it through the
`check-leak' target, it passes on the tracked tree, and an injected
token makes it fail with the offending `file:line' rather than
passing silently."
  (let ((script (expand-file-name "scripts/check-no-burningswell.sh"
                                  gascity-manual-test--root))
        (makefile (gascity-manual-test--read "Makefile.am")))
    ;; The gate is shipped, executable and wired into `make check'.
    (should (file-executable-p script))
    (should (string-match-p (regexp-quote "check-leak") makefile))
    (should (string-match-p (regexp-quote "check-no-burningswell.sh") makefile))
    ;; The tracked sources are clean.
    (should (equal 0 (plist-get (gascity-manual-test--call script) :status)))
    ;; An injected token fails, naming the file and line.
    (let ((tmp (make-temp-file "gascity-leak" t)))
      (unwind-protect
          (progn
            (make-directory (expand-file-name "scripts" tmp) t)
            (make-directory (expand-file-name "doc" tmp) t)
            (let ((copy (expand-file-name
                         "scripts/check-no-burningswell.sh" tmp)))
              (copy-file script copy t)
              (set-file-modes copy #o755)
              (with-temp-file (expand-file-name "doc/gascity.texi" tmp)
                (insert "a leak: burningswell.com\n"))
              (let ((res (gascity-manual-test--call copy)))
                (should-not (equal 0 (plist-get res :status)))
                (should (string-match-p
                         "doc/gascity\\.texi:[0-9]+:.*burningswell"
                         (plist-get res :stdout))))))
        (delete-directory tmp t)))))

(ert-deftest gascity-test-manual-fixture-shared-project ()
  "The fixture lifecycle owns one shared project and one deterministic city.
P2 (REQ-002, REQ-003): `fixture.sh` creates `${TMPDIR}/demo-project`,
registers it as `demo-rig`, seeds the canonical JSONL plus the documented
role objects, and `--verify` pins the observable state.  This is the
static half; `fixture.sh --verify` is the live half."
  (let ((fixture (gascity-manual-test--read "doc/screenshots/fixture.sh"))
        (seed (gascity-manual-test--read
               "doc/screenshots/fixtures/gascity-fixture.sh"))
        (readme (gascity-manual-test--read
                 "doc/screenshots/fixtures/README.md")))
    ;; Shared project path + marker + printed contract.
    (should (string-match-p "demo-project" fixture))
    (should (string-match-p "gascity-fixture-project" fixture))
    (should (string-match-p "FIXTURE_PROJECT" fixture))
    ;; The seed script imports the vendored dataset, never hand-writes it.
    (should (string-match-p "beads-fixture\\.jsonl" seed))
    (should (string-match-p "bd.*--rig.*import" seed))
    (dolist (gone '("demo-epic-manual" "demo-task-manual" "demo-task-fixture"
                    "demo-task-capture" "demo-bug-render" "demo-chore-cleanup"
                    "demo-mail-thread"))
      (should-not (string-match-p (regexp-quote gone) seed)))
    ;; Deterministic role objects the canonical file cannot carry.
    (dolist (role '("demo-mail-review" "demo-session-dev" "demo-session-review"
                    "demo-agent" "demo-reviewer" "demo-rig/gc.reviewer"
                    "demo-rig/gc.implementation-worker"))
      (should (string-match-p (regexp-quote role) seed)))
    ;; The run graph names the shared demo, and review iteration 1 fails.
    (should (string-match-p "build-basic on demo-10" seed))
    (should (string-match-p "demo-11" seed))
    ;; --verify checks the vendored digest and the canonical status anchors.
    (dolist (pin '("sha256" "demo-10" "demo-3" "demo-4" "demo-6"))
      (should (string-match-p (regexp-quote pin) fixture)))
    ;; The README records the shared project and the session seed.
    (dolist (pin '("demo-project" "gascity-fixture-project"
                   "6504c508bd25f3a2efc8a0e99bc940767b3306ae41352077fa446d2d6c319ca8"
                   "demo-session-dev" "demo-session-review"))
      (should (string-match-p (regexp-quote pin) readme)))
    ;; `--teardown' refuses a non-marker project (the shared path is also
    ;; beads.el's fixture path); `--verify' exercises that refusal live and
    ;; ends by removing the fixture.
    (should (string-match-p "teardown accepted a non-marker project" fixture))
    (should (string-match-p
             (regexp-quote "missing $FIXTURE_PROJECT_MARKER") fixture))
    (should (string-match-p "fixture.sh: PASS" fixture))
    ;; The offline shell check covers that guard without a live city.
    (should (string-match-p "--self-test" fixture))))

(ert-deftest gascity-test-manual-fixture-warms-pack-cache ()
  "`fixture.sh --create' warms the fixture GC_HOME's pack-import cache.
A cold cache made the first cockpit paint report the status probe
incomplete and every agent `unknown' (ga-dkxzm).  The fixture's imports
are the bundled packs, so the install is offline; it must run with the
fixture GC_HOME, never the caller's."
  (let ((fixture (gascity-manual-test--read "doc/screenshots/fixture.sh"))
        (manual (gascity-manual-test--read "doc/gascity.texi")))
    (should (string-match-p "install_fixture_imports" fixture))
    (should (string-match-p
             "GC_HOME=\"\\$home\" gc --city \"\\$city\" import install"
             fixture))
    (should (string-match-p
             "seed_gc_home \"\\$city\"\n  install_fixture_imports \"\\$city\""
             fixture))
    ;; The manual no longer asks the reader to run the install by hand.
    (should-not (string-match-p "gc import install   # first run only" manual))
    (should (string-match-p
             "warms\nthe fixture @env{GC_HOME}'s pack-import cache" manual))))

(ert-deftest gascity-test-manual-fixture-lock-contract ()
  "Both pipelines serialize on the one shared demo-project lock.
The project at `${TMPDIR}/demo-project' is also beads.el's fixture path,
so a run must not rebuild or tear it down under a concurrent run.  The
fixture holds an advisory flock for every mutating command, capture.sh
holds the same lock for a whole capture, and the inherited
FIXTURE_LOCK_HELD marker keeps nested calls from deadlocking.  The live
serialization check is part of `fixture.sh --self-test'."
  (let ((fixture (gascity-manual-test--read "doc/screenshots/fixture.sh"))
        (capture (gascity-manual-test--read "doc/screenshots/capture.sh"))
        (readme (gascity-manual-test--read "doc/screenshots/README.md"))
        (gitignore (gascity-manual-test--read ".gitignore")))
    ;; One normalized TMPDIR, one shared lock path, one bounded wait.
    (dolist (text (list fixture capture))
      (should (string-match-p "FIXTURE_TMPDIR=\"\\${TMPDIR:-/tmp}\"" text))
      (should (string-match-p "demo-project\\.lock" text)))
    (should (string-match-p
             "FIXTURE_LOCK_TIMEOUT=\"\\${FIXTURE_LOCK_TIMEOUT:-600}\""
             fixture))
    (should (string-match-p "flock -w" fixture))
    (should (string-match-p "timed out after" fixture))
    (should (string-match-p "FIXTURE_LOCK_HELD" fixture))
    ;; Every mutating command acquires the lock before it runs; the offline
    ;; commands do not need the project and stay runnable while another
    ;; capture holds it.  The command itself runs directly, not through a
    ;; helper, so `set -e' keeps failing assertions fatal.
    (dolist (command '("create_fixture" "seed_fixture"
                       "teardown_fixture" "verify_fixture"))
      (should (string-match-p
               (concat "acquire_fixture_lock; " command) fixture)))
    (should-not (string-match-p "with_lock" fixture))
    (let ((acquire (string-match "^if \\[ -z \"\\$PROJECT\" \\]; then\n  acquire_fixture_lock" capture))
          (self-test (string-match "--self-test)" capture))
          (compress (string-match "COMPRESS_ONLY\" = 1" capture)))
      (should acquire)
      (should self-test)
      (should compress)
      (should (< self-test acquire))
      (should (< compress acquire)))
    ;; capture.sh holds the lock for the whole run and marks nested calls.
    (should (string-match-p "acquire_fixture_lock" capture))
    (should (string-match-p "export FIXTURE_LOCK_HELD=1" capture))
    (should (string-match-p "GASCITY_SHOT_LOCK_TIMEOUT" capture))
    (should (string-match-p "GASCITY_SHOT_LOCK_TIMEOUT" readme))
    (should (string-match-p "demo-project\\.lock" readme))
    (should (string-match-p "serialize" readme))
    ;; Split `makeinfo --split-size' outputs are build artifacts too.
    (should (string-match-p "^/doc/gascity\\.info$" gitignore))
    (should (string-match-p "^/doc/gascity\\.info-\\*$" gitignore))))

(ert-deftest gascity-test-manual-fixture-self-test ()
  "fixture.sh --self-test proves the guards without a city (REQ-004).
The shared `demo-project' path is also beads.el's fixture path, so a
project without our marker must never be deleted; the check also proves
repeated teardown is idempotent and that a held lock serializes a second
create instead of sharing the project.  Running the tracked shell check
here keeps the guarantee exercised by `make check' without a live gc.  The
check is offline by construction and reports its captured output, so a red
CI leg names the failing guard instead of only an exit status."
  (let ((res (gascity-manual-test--call "bash" "doc/screenshots/fixture.sh"
                                        "--self-test")))
    (unless (equal 0 (plist-get res :status))
      (ert-fail (format "fixture.sh --self-test exited %s\n--- stdout ---\n%s\n--- stderr ---\n%s"
                        (plist-get res :status)
                        (plist-get res :stdout)
                        (plist-get res :stderr))))
    (should (string-match-p "self-test: PASS" (plist-get res :stderr)))))

(provide 'gascity-manual-test)
;;; gascity-manual-test.el ends here
