;;; -*- Mode: Lisp; Package: EDITOR; Encoding: utf-8 -*-
;;;
;;; Copyright (C) 2026 m.takemi
;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; tramp-terminal.l --- リモートのシェルを端末で開くコマンド
;;;
;;; リモートのファイル (/ssh:・/plink:・/docker:) のバッファで M-x open-terminal を実行
;;; したときに、端末で動かすコマンドを作る (lisp/terminal.l が使う)。

(provide "tramp-terminal")

(in-package "editor")

(require "tramp")

;; ディレクトリに移ってログインシェルを起動する (移れなければホームディレクトリの
;; まま)。wt.exe は引用符を組み立て直すので、" を使わない
(defun tramp-terminal-shell-script (path &optional find-shell)
  "FIND-SHELL なら、SHELL が設定されていないとき /etc/passwd から探す。"
  (concat "cd 2>/dev/null; cd -- " (tramp-shell-quote path) "; "
	  (if find-shell
	      (concat ": ${SHELL:=$(sed -n s/^$(id -un 2>/dev/null):.*://p /etc/passwd 2>/dev/null)}; "
		      "[ -x ${SHELL:-/none} ] || SHELL=sh; "
		      "case $SHELL in */nologin|*/false) SHELL=sh;; esac; export SHELL; ")
	    "")
	  "exec ${SHELL:-sh} -l"))

(defun tramp-terminal-remote-command (vec)
  "ssh や plink で、リモートに実行させるコマンドを返す。"
  (let ((script (tramp-terminal-shell-script (tramp-remote-path vec)))
	(sudo-user (sixth vec)))
    (concat "exec "
	    (if sudo-user
		(format nil "sudo -H -u ~A -- " (tramp-shell-quote sudo-user))
	      "")
	    "sh -c " (tramp-shell-quote script))))

(defun tramp-terminal-vec-command (vec)
  "VEC の接続先で端末を使うコマンドを、引数のリストで返す。"
  (multiple-value-bind (method user host port path) (values-list vec)
    (when (string-match "^-" host)
      (error "~A~%- で始まるホスト名は使えません" (tramp-make-file-name vec)))
    (cond ((tramp-docker-p vec)
	   (append (list (tramp-docker-program) "exec" "-it" "-e" "TERM=xterm-256color")
		   (and user (list "-u" user))
		   (list host "sh" "-c"
			 (tramp-terminal-shell-script (tramp-remote-path vec) t))))
	  ((tramp-plink-p vec)
	   (append (list (tramp-plink-program) "-ssh")
		   *tramp-plink-arguments*
		   (list "-t")
		   (and user (list "-l" user))
		   (and port (list "-P" (format nil "~D" port)))
		   (list host (tramp-terminal-remote-command vec))))
	  (t
	   (append (list (tramp-ssh-program))
		   *tramp-ssh-arguments*
		   (list "-t")
		   (and user (list "-l" user))
		   (and port (list "-p" (format nil "~D" port)))
		   (list "--" host (tramp-terminal-remote-command vec)))))))

(defun tramp-terminal-command (dir)
  "リモートのディレクトリ DIR のシェルを端末で使うコマンドを、引数のリストで返す。"
  (tramp-terminal-vec-command (tramp-dissect-file-name dir)))
