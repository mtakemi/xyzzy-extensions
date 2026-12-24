;;; -*- Mode: Lisp; Package: EDITOR; Encoding: utf-8 -*-
;;;
;;; Copyright (C) 2026 m.takemi
;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; tramp-init.l --- tramp を、リモートのファイルを扱う拡張として登録する
;;;
;;; .xyzzy で (load-library "tramp/tramp-init") とする。本体 (tramp.l など) は、リモートの
;;; ファイルを初めて使うときに読み込む。xyzzy の側の差し込み口は lisp/remote.l にある。

(provide "tramp-init")

(in-package "editor")

(require "remote")

;; 同じフォルダのほかのファイルを、あとから読み込めるようにする
(unless (find-load-path "tramp")
  (pushnew (directory-namestring *load-pathname*) *load-path* :test #'string-equal))

;; tramp.l などが公開する名前は、すべてここで公開しておく。そうしないと、読み込む前に
;; .xyzzy で (setq *tramp-...* ...) などと書いたとき、user パッケージに同じ名前ができて、
;; tramp.l を読み込めなくなる
(export '(tramp-cleanup-connections tramp-list-connections tramp-clear-password-cache
	  tramp-file-name-p tramp-dissect-file-name tramp-make-file-name
	  tramp-buffer-remote-file-name tramp-revert-buffer
	  *tramp-ssh-program* *tramp-ssh-arguments* *tramp-cache-directory*
	  *tramp-plink-program* *tramp-plink-arguments* *tramp-docker-program*
	  *tramp-default-fileio-encoding*
	  *tramp-password-cache* *tramp-password-cache-expiry*
	  *tramp-use-pseudo-console* *tramp-connection-timeout*
	  *tramp-filer-chunk-size* *tramp-filer-stop-on-error*
	  *tramp-grep-confirm-size*))
(autoload 'tramp-cleanup-connections "tramp" t)
(autoload 'tramp-list-connections "tramp" t)
(autoload 'tramp-clear-password-cache "tramp" t)
(autoload 'tramp-revert-buffer "tramp" t)
(autoload 'tramp-file-name-p "tramp")
(autoload 'tramp-dissect-file-name "tramp")
(autoload 'tramp-make-file-name "tramp")
(autoload 'tramp-buffer-remote-file-name "tramp")

(defvar *tramp-operations*
  '((:find-file "tramp" tramp-find-file-hook)
    (:write-file "tramp" tramp-write-file)
    (:save-buffer-as "tramp" tramp-save-buffer-as)
    (:call-with-local-copy "tramp" tramp-call-with-temporary-copy)
    (:file-exist-p "tramp" tramp-name-exist-p)
    (:connected-p "tramp" tramp-name-connected-p)
    (:expand-file-name "tramp" tramp-expand-file-name)
    (:complete "tramp" tramp-do-completion)
    (:minibuffer-directory "tramp-filer" tramp-filer-minibuffer-directory)
    (:filer-set-directory "tramp-filer" tramp-filer-set-directory)
    (:filer-list-directory "tramp-filer" tramp-filer-list-directory)
    (:filer-connected-p "tramp-filer" tramp-filer-connected-p)
    (:filer-directory-p "tramp-filer" tramp-filer-directory-p)
    (:filer-merge-pathnames "tramp-filer" tramp-filer-expand)
    (:filer-copy "tramp-filer" tramp-filer-copy)
    (:filer-copy-as "tramp-filer" tramp-filer-copy-as)
    (:filer-rename "tramp-filer" tramp-filer-rename)
    (:filer-delete "tramp-filer" tramp-filer-delete)
    (:filer-make-directory "tramp-filer" tramp-filer-make-directory)
    (:filer-modify-attributes "tramp-filer" tramp-filer-modify-mode)
    (:filer-find-files "tramp-grep" tramp-grep-find-files)
    (:grep-source "tramp-grep" tramp-grep-source)
    (:grep-matching-files "tramp-grep" tramp-grep-matching-files)
    (:shell "tramp-shell" tramp-shell-directory)
    (:wsl-shell "tramp-shell" tramp-shell-wsl)
    (:terminal-command "tramp-terminal" tramp-terminal-command)
    ;; 読み込んでいなければ、関係ない
    (:buffer-directory nil tramp-buffer-directory-name)
    (:shell-buffer-p nil tramp-shell-buffer-p)
    (:shell-answer-prompt nil tramp-shell-answer-prompt)
    (:shell-note-input nil tramp-shell-note-input)
    (:shell-interrupt nil tramp-shell-send-interrupt))
  "((操作 読み込むライブラリ 関数) ...)")

(defun tramp-file-handler (operation &rest args)
  "lisp/remote.l から呼ばれて、OPERATION を実行する。"
  (let ((x (or (cdr (assoc operation *tramp-operations*))
	       (error "tramp では使えない操作です: ~S" operation))))
    (when (first x)
      (require (first x)))
    (and (or (first x) (fboundp (second x)))
	 (apply (second x) args))))

(register-remote-file-handler '("ssh" "scp" "plink" "docker") 'tramp-file-handler)
