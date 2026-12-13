;;; gascity-terminal-remote-shell-test.el --- Remote shell decisions -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; This file is part of gascity.el.

;;; Commentary:

;; The pure and semi-pure halves of the remote-shell repair (ga-9m5t8):
;; the /etc/passwd login-shell parser, the `ghostel-tramp-shells'
;; fallback decision and its advice, vterm's matching remote-shell
;; fallback, and `gascity-shell's local/remote choice.  Nothing here connects to a
;; host: remote decisions only need a TRAMP-shaped `default-directory',
;; which `file-remote-p' dissects without I/O.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'gascity)

(defconst gascity-terminal-remote-shell-test-remote-dir
  "/ssh:example:/home/roman/city/"
  "A TRAMP-shaped directory for the decision tests (never connected).")

;;; The /etc/passwd parser

(ert-deftest gascity-test-terminal-passwd-login-shell ()
  "The parser returns the seventh field for an exact user match."
  (let ((passwd (concat "root:x:0:0:root:/root:/bin/bash\n"
                        "roman:x:1000:1000::/home/roman:/bin/zsh\n")))
    (should (equal (gascity-terminal--passwd-login-shell passwd "roman")
                   "/bin/zsh"))
    (should (equal (gascity-terminal--passwd-login-shell passwd "root")
                   "/bin/bash")))
  ;; A user name that is a prefix of another entry must not match.
  (should-not (gascity-terminal--passwd-login-shell
               "roman:x:1000:1000::/home/roman:/bin/bash\n" "rom"))
  ;; NIS `+/-' entries and malformed short lines are ignored.
  (should-not (gascity-terminal--passwd-login-shell
               "+roman::0:0:::\nroman:x:1\n" "roman"))
  ;; No input, no user, an empty user: nil.
  (should-not (gascity-terminal--passwd-login-shell nil "roman"))
  (should-not (gascity-terminal--passwd-login-shell "roman:x:1:1::/:/bin/sh\n" ""))
  (should-not (gascity-terminal--passwd-login-shell "roman:x:1:1::/:/bin/sh\n" nil)))

(ert-deftest gascity-test-terminal-login-shell-p ()
  "Only shells ghostel starts login+interactive count as recognized."
  (should (gascity-terminal--login-shell-p "bash"))
  (should (gascity-terminal--login-shell-p
           "/run/current-system/profile/bin/bash"))
  (should (gascity-terminal--login-shell-p "/usr/bin/zsh"))
  (should-not (gascity-terminal--login-shell-p "/bin/sh"))
  (should-not (gascity-terminal--login-shell-p "/bin/dash"))
  (should-not (gascity-terminal--login-shell-p ""))
  (should-not (gascity-terminal--login-shell-p nil)))

;;; The ghostel-tramp-shells fallback decision

(ert-deftest gascity-test-terminal-ghostel-fallback-p ()
  "Only the stock unresolved `login-shell' entry is repaired.
An explicit shell, fallback, extra argument or catch-all entry is the
user's answer and never rewritten."
  (let ((stock '(("ssh" login-shell) ("docker" "/bin/sh"))))
    (should (gascity-terminal--ghostel-login-shell-fallback-p "ssh" stock))
    (should-not (gascity-terminal--ghostel-login-shell-fallback-p "docker" stock))
    (should-not (gascity-terminal--ghostel-login-shell-fallback-p "sftp" stock)))
  ;; Explicit fallback, extra args, explicit shell: untouched.
  (should-not (gascity-terminal--ghostel-login-shell-fallback-p
               "ssh" '(("ssh" login-shell "/bin/zsh"))))
  (should-not (gascity-terminal--ghostel-login-shell-fallback-p
               "ssh" '(("ssh" login-shell nil "-i"))))
  (should-not (gascity-terminal--ghostel-login-shell-fallback-p
               "ssh" '(("ssh" "/bin/sh"))))
  ;; A catch-all entry answers for the method: respect it.
  (should-not (gascity-terminal--ghostel-login-shell-fallback-p
               "ssh" '(("ssh" login-shell) (t "bash")))))

(ert-deftest gascity-test-terminal-ghostel-spec-fallback ()
  "The advice supplies the remote shell only for the stock unresolved case.
`ghostel-tramp-shells' is a defcustom of ghostel (not loaded in this
suite), so the fixture sets its global value and restores it; a
lexical `let' would not be visible to the compiled producer, which
reads the dynamic value."
  (let ((saved (and (boundp 'ghostel-tramp-shells) ghostel-tramp-shells)))
    (unwind-protect
        (progn
          ;; Remote, stock entry, detection failed: the repair answers.
          (setq ghostel-tramp-shells '(("ssh" login-shell)))
          (let ((default-directory
                 gascity-terminal-remote-shell-test-remote-dir))
            (cl-letf (((symbol-function 'gascity-terminal--remote-login-shell)
                       (lambda (&optional _dir) "/bin/bash")))
              (should (equal (gascity-terminal--ghostel-tramp-shell-spec
                              (lambda (_method) nil) "ssh")
                             '("/bin/bash")))))
          ;; A resolved spec is ghostel's own answer, untouched.
          (let ((default-directory
                 gascity-terminal-remote-shell-test-remote-dir))
            (should (equal (gascity-terminal--ghostel-tramp-shell-spec
                            (lambda (_method) '("/bin/zsh" "-i")) "ssh")
                           '("/bin/zsh" "-i"))))
          ;; A local buffer is never repaired.
          (let ((default-directory "/tmp/"))
            (should-not (gascity-terminal--ghostel-tramp-shell-spec
                         (lambda (_method) nil) "ssh"))))
      (setq ghostel-tramp-shells saved))))

(ert-deftest gascity-test-terminal-remote-login-shell ()
  "The passwd login shell wins; an unusable one falls through to the list."
  (let ((default-directory gascity-terminal-remote-shell-test-remote-dir)
        (gascity-remote-shell-fallback '("/bin/bash" "bash")))
    ;; A recognized passwd shell is the answer.
    (cl-letf (((symbol-function 'gascity-terminal--remote-passwd-shell)
               (lambda (&optional _dir)
                 "/run/current-system/profile/bin/bash")))
      (should (equal (gascity-terminal--remote-login-shell)
                     "/run/current-system/profile/bin/bash")))
    ;; /bin/sh is not login+interactive for ghostel: use the first
    ;; absolute fallback executable on the host.
    (cl-letf (((symbol-function 'gascity-terminal--remote-passwd-shell)
               (lambda (&optional _dir) "/bin/sh"))
              ((symbol-function 'file-executable-p)
               (lambda (path) (equal path "/ssh:example:/bin/bash"))))
      (should (equal (gascity-terminal--remote-login-shell) "/bin/bash")))
    ;; Nothing resolves (no bare-name entry to accept on PATH alone).
    (let ((gascity-remote-shell-fallback '("/bin/bash")))
      (cl-letf (((symbol-function 'gascity-terminal--remote-passwd-shell)
                 (lambda (&optional _dir) nil))
                ((symbol-function 'file-executable-p) (lambda (_path) nil)))
        (should-not (gascity-terminal--remote-login-shell)))))
  ;; A local directory has no remote login shell.
  (let ((default-directory "/tmp/"))
    (should-not (gascity-terminal--remote-login-shell))))

;;; The vterm remote-shell fallback

(ert-deftest gascity-test-terminal-vterm-fallback-p ()
  "Only the stock unresolved `login-shell' entry is repaired.
An explicit shell, fallback or catch-all entry is the user's answer."
  (let ((stock '(("ssh" login-shell) ("docker" "/bin/sh"))))
    (should (gascity-terminal--vterm-login-shell-fallback-p "ssh" stock))
    (should-not (gascity-terminal--vterm-login-shell-fallback-p "docker" stock))
    (should-not (gascity-terminal--vterm-login-shell-fallback-p "sftp" stock)))
  (should-not (gascity-terminal--vterm-login-shell-fallback-p
               "ssh" '(("ssh" login-shell "/bin/zsh"))))
  (should-not (gascity-terminal--vterm-login-shell-fallback-p
               "ssh" '(("ssh" "/bin/sh"))))
  (should-not (gascity-terminal--vterm-login-shell-fallback-p
               "ssh" '(("ssh" login-shell) (t "bash")))))

(ert-deftest gascity-test-terminal-vterm-spec-fallback ()
  "The advice supplies the remote shell only for the stock unresolved case.
`vterm-tramp-shells' is a defcustom of vterm (not loaded in this suite),
so the fixture sets its global value and restores it; a lexical `let'
would not be visible to the compiled producer."
  (let ((saved (and (boundp 'vterm-tramp-shells) vterm-tramp-shells)))
    (unwind-protect
        (progn
          (setq vterm-tramp-shells '(("ssh" login-shell)))
          (let ((default-directory
                 gascity-terminal-remote-shell-test-remote-dir))
            (cl-letf (((symbol-function 'gascity-terminal--remote-login-shell)
                       (lambda (&optional _dir) "/bin/bash")))
              (should (equal (gascity-terminal--vterm-tramp-shell
                              (lambda (_method) nil) "ssh")
                             "/bin/bash"))))
          (let ((default-directory
                 gascity-terminal-remote-shell-test-remote-dir))
            (should (equal (gascity-terminal--vterm-tramp-shell
                            (lambda (_method) "/bin/zsh") "ssh")
                           "/bin/zsh")))
          (let ((default-directory "/tmp/"))
            (should-not (gascity-terminal--vterm-tramp-shell
                         (lambda (_method) nil) "ssh"))))
      (setq vterm-tramp-shells saved))))

;;; gascity-shell

(ert-deftest gascity-test-terminal-shell-directory ()
  "An explicit DIR wins; otherwise the city root, then `default-directory'."
  (should (equal (gascity-terminal--shell-directory "/tmp/project")
                 "/tmp/project/"))
  (cl-letf (((symbol-function 'gascity-context-city-root)
             (lambda (&rest _) "/city/")))
    (let ((default-directory "/elsewhere/"))
      (should (equal (gascity-terminal--shell-directory) "/city/"))))
  (cl-letf (((symbol-function 'gascity-context-city-root)
             (lambda (&rest _) nil)))
    (let ((default-directory "/elsewhere/"))
      (should (equal (gascity-terminal--shell-directory) "/elsewhere/")))))

(ert-deftest gascity-test-terminal-shell-remote-without-ghostel ()
  "A remote shell without ghostel is a clear error, never a local shell."
  (let ((default-directory gascity-terminal-remote-shell-test-remote-dir))
    (cl-letf (((symbol-function 'gascity-terminal--ghostel-ready-p)
               (lambda () nil))
              ((symbol-function 'gascity-context-city-root)
               (lambda (&rest _) default-directory)))
      (should-error (gascity-shell) :type 'user-error))))

(ert-deftest gascity-test-terminal-shell-ghostel ()
  "The ghostel path creates a city-qualified buffer in DIR."
  (let ((default-directory gascity-terminal-remote-shell-test-remote-dir)
        created)
    (cl-letf (((symbol-function 'gascity-terminal--ghostel-ready-p)
               (lambda () t))
              ((symbol-function 'gascity-context-city-root)
               (lambda (&rest _) nil))
              ((symbol-function 'ghostel-create)
               (lambda (name &optional _display _identity)
                 (setq created (list name default-directory))
                 (generate-new-buffer name)))
              ((symbol-function 'gascity-context-install-project)
               (lambda (&rest _) nil))
              ((symbol-function 'gascity-terminal--beads-integrate)
               (lambda (buffer _city) buffer)))
      (let ((buf (gascity-shell)))
        (unwind-protect
            (progn
              (should (buffer-live-p buf))
              (should (equal (nth 1 created)
                             gascity-terminal-remote-shell-test-remote-dir))
              ;; The name is host- and city-qualified (the shared scheme).
              (should (string-match-p "\\`\\*gascity-shell@/ssh:example:"
                                      (nth 0 created)))
              (with-current-buffer buf
                (should (equal default-directory
                               gascity-terminal-remote-shell-test-remote-dir))))
          (kill-buffer buf))))))

(ert-deftest gascity-test-terminal-shell-local-beads ()
  "A local city without ghostel falls back to beads.el's terminal backend."
  (let ((default-directory "/tmp/")
        ran)
    (cl-letf (((symbol-function 'gascity-terminal--ghostel-ready-p)
               (lambda () nil))
              ((symbol-function 'gascity-context-city-root)
               (lambda (&rest _) nil))
              ((symbol-function 'gascity-terminal-run)
               (lambda (argv name dir)
                 (setq ran (list argv name dir))
                 'shell-buffer)))
      (should (eq (gascity-shell) 'shell-buffer))
      (should (equal (car ran)
                     (list (or (getenv "SHELL") shell-file-name "/bin/sh"))))
      (should (equal (nth 2 ran) "/tmp/")))))

(provide 'gascity-terminal-remote-shell-test)
;;; gascity-terminal-remote-shell-test.el ends here
