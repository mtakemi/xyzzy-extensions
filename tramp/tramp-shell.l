;;; -*- Mode: Lisp; Package: EDITOR; Encoding: utf-8 -*-
;;;
;;; Copyright (C) 2026 m.takemi
;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; tramp-shell.l --- リモートのホストでシェルを動かす (Emacs の M-x shell 風)
;;;
;;; リモートのファイルのバッファで M-x shell を実行すると、そのファイルの
;;; ディレクトリでリモートのログインシェルを起動する (lisp/shell.l の shell が
;;; tramp-shell を呼ぶ)。
;;;
;;; - ファイルの読み書きとは別に ssh / plink をもう 1 つ起動する。認証は
;;;   tramp.l と同じで、覚えているパスワードも使う。
;;; - C-c でコマンドを止めたり sudo を使ったりできるように、リモートに端末を
;;;   割り当てる。入力した行はバッファにあるので、端末のエコーは止める。
;;;   カーソルを動かす出力は扱えないので TERM=dumb にし、シェルの行編集を切る。
;;;   行編集を切れないシェル (fish など) では、代わりに sh を起動する。
;;; - コンテナ (/docker:) では docker exec -it を使う。docker は標準入力が端末でないと
;;;   端末を割り当てないので、疑似コンソールを標準入力にして起動する (make-process の
;;;   :pseudo-console :input)。docker を終わらせてもコンテナの中のシェルは残るので、
;;;   バッファを削除したときや xyzzy を終了したときに、別の docker exec で止める。
;;; - WSL のファイル (//wsl.localhost/DISTRO/PATH など) のバッファでは、wsl.exe で同じ
;;;   ようにシェルを起動する。ファイルは Windows から直接読み書きするので、tramp.l の
;;;   ファイル用の接続は使わない。残ったシェルは WSL が止める。
;;; - パスワードを求めるプロンプトが出たら、ミニバッファで入力する。C-g で
;;;   やめたあと、プロンプトで RET を押すと、もう一度入力できる。リモートの
;;;   プログラムはどんな文面でも出せるので、覚えたパスワードは送らず、
;;;   入力したものも覚えない。

(provide "tramp-shell")

(in-package "editor")

(require "tramp")
(require "shell")

(defvar *tramp-shell-password-prompt-regexp*
  "\\(password\\|passphrase\\|passcode\\|\\bPIN\\b\\|verification code\\|パスワード\\|パスフレーズ\\)[^\n]*[:：] *$"
  "リモートのシェルで、秘密の入力を求めるプロンプト (最後の行) の正規表現。
大文字と小文字は区別しない。")

(defvar *tramp-shell-watch-interval* 0.3
  "パスワードのプロンプトが出たかどうかを調べる間隔 (秒)。")

;; パスワードを入力しているところなら t
(defvar *tramp-shell-reading* nil)

(defun tramp-shell-buffer-name (vec)
  (format nil "*Shell: ~A*" (tramp-connection-id vec)))

;; コンテナのシェルの (プロセス ファイル名の要素 (プロセス番号 . 目印)) のリスト
(defvar *tramp-docker-shells* nil)

(defun tramp-shell-running-p (buffer)
  (and (not (deleted-buffer-p buffer))
       (let ((process (buffer-process buffer)))
	 (and process (eq (process-status process) :run)))))

(defun tramp-shell (vec)
  "VEC のホストのシェルのバッファを選ぶ。動いていなければ、VEC のディレクトリで
起動する。"
  (let* ((name (tramp-shell-buffer-name vec))
	 (old (find-buffer name)))
    (if (and old (tramp-shell-running-p old))
	(set-buffer old)
      (let* ((conn (tramp-open-connection vec t))
	     (buffer (tramp-connection-buffer conn)))
	(when (tramp-connection-docker-shell conn)
	  (push (list (tramp-connection-process conn) vec
		      (tramp-connection-docker-shell conn))
		*tramp-docker-shells*))
	(set-buffer buffer)
	;; 前に使ったバッファの内容を引き継ぐ
	(when old
	  (let ((text (save-excursion
			(set-buffer old)
			(goto-char (point-max))
			(unless (bolp)
			  (insert "\n"))
			(buffer-substring (point-min) (point-max)))))
	    (goto-char (point-min))
	    (insert text)
	    (set-buffer-modified-p nil old)
	    (delete-buffer old)))
	(rename-buffer name buffer)
	(setf (gethash buffer *tramp-shells*) vec)
	;; 作業用コピーのフォルダを引き継がない。WSL なら元のバッファのディレクトリの
	;; ままにする (確かめに行くと、権限がないときにパスワードを聞かれることがある)
	(unless (tramp-wsl-p vec)
	  (set-default-directory (user-homedir-pathname) buffer))
	(shell-mode)
	(goto-char (point-max))
	(tramp-shell-start-watching)))
    t))

(defun tramp-shell-directory (dir)
  "リモートのディレクトリ DIR でシェルを開く。"
  (tramp-shell (tramp-dissect-file-name dir)))

(defun tramp-shell-wsl (dir)
  "WSL のディレクトリ DIR (//wsl.localhost/DISTRO/PATH など) でシェルを開く。"
  (tramp-shell (tramp-wsl-vec dir)))

;;; コンテナに残ったシェルの後始末

(defun tramp-docker-sweep-shells (&optional all)
  "docker が終了したシェルを、コンテナの中でも終わらせる (exit で終わっていれば何も
起きない)。ALL が non-nil なら、動いているものも終わらせる。"
  (dolist (x (copy-list *tramp-docker-shells*))
    (when (or all (not (eq (process-status (first x)) :run)))
      (setq *tramp-docker-shells* (delete x *tramp-docker-shells*))
      (tramp-docker-kill-shell (second x) (third x)))))

(defun tramp-docker-end-shells ()
  "xyzzy を終了するときに呼ばれる。"
  (tramp-docker-sweep-shells t))

(add-hook '*kill-xyzzy-hook* 'tramp-docker-end-shells)

;;; パスワードの入力

(defun tramp-shell-password-prompt (buffer)
  "BUFFER でパスワードのプロンプトが出ていて、まだ何も入力していなければ、
プロンプトの行を返す。"
  (when (tramp-shell-running-p buffer)
    (let ((marker (process-marker (buffer-process buffer))))
      (save-excursion
	(set-buffer buffer)
	(goto-char (point-max))
	(when (eql (marker-point marker) (point))
	  (let ((line (buffer-substring (progn (goto-bol) (point)) (point-max))))
	    (and (string-matchp *tramp-shell-password-prompt-regexp* line)
		 line)))))))

(defun tramp-shell-send-password (buffer prompt)
  "PROMPT を表示して、入力した文字を表示せずに読み、BUFFER のシェルに送る。"
  (let ((*tramp-shell-reading* t))
    (let ((password (tramp-read-password
		     (format nil "~A: ~A"
			     (tramp-connection-id (gethash buffer *tramp-shells*))
			     (string-trim " " prompt)))))
      (when (tramp-shell-running-p buffer)
	(process-send-string (buffer-process buffer) (concat password "\n"))))))

;; キーボードマクロからシェルに送った入力の (バッファ . 時刻)。プロンプトは、マクロの
;; 実行が終わってから出ることが多い
(defvar *tramp-shell-macro-input* nil)

(defun tramp-shell-note-input ()
  "シェルに 1 行送ったときに、lisp/shell.l から呼ばれる。"
  (setq *tramp-shell-macro-input*
	(and (si:kbd-macro-running-p)
	     (cons (selected-buffer) (get-internal-real-time)))))

(defun tramp-shell-macro-input-p (buffer)
  "BUFFER の、いま出ているプロンプトが、直前 (10 秒以内) のキーボードマクロの入力による
ものなら t を返す。1 回だけ使う (パスワードが間違っていて、もう一度聞かれたら nil)。"
  (let ((input *tramp-shell-macro-input*))
    (setq *tramp-shell-macro-input* nil)
    (and input
	 (eq (car input) buffer)
	 (< (- (get-internal-real-time) (cdr input))
	    (* 10 internal-time-units-per-second)))))

;; 入力を求めたプロンプトの (バッファ . 位置)。C-g でやめたあとに聞き直さない
(defvar *tramp-shell-asked* nil)

(defun tramp-shell-watch ()
  "選んでいるリモートのシェルにパスワードのプロンプトが出ていたら、入力させる。"
  (tramp-docker-sweep-shells)
  (let ((running nil))
    (maphash #'(lambda (buffer vec)
		 (declare (ignore vec))
		 (cond ((tramp-shell-running-p buffer)
			(setq running t))
		       ((deleted-buffer-p buffer)
			(remhash buffer *tramp-shells*))))
	     *tramp-shells*)
    (if running
	(let ((buffer (selected-buffer)))
	  (when (and (not *tramp-shell-reading*)
		     (gethash buffer *tramp-shells*)
		     (not (minibuffer-window-p (selected-window)))
		     (not (tramp-filer-open-p)))
	    (let ((prompt (tramp-shell-password-prompt buffer)))
	      (when prompt
		(let ((asked (cons buffer (marker-point
					   (process-marker (buffer-process buffer))))))
		  (unless (equal asked *tramp-shell-asked*)
		    (setq *tramp-shell-asked* asked)
		    (handler-case
			(let ((*tramp-macro-replay* (tramp-shell-macro-input-p buffer)))
			  (declare (special *tramp-macro-replay*))
			  (tramp-shell-send-password buffer prompt))
		      (quit (c)
			(si:*print-condition c)))))))))
      (stop-timer 'tramp-shell-watch))))

(defun tramp-shell-start-watching ()
  (stop-timer 'tramp-shell-watch)
  (start-timer *tramp-shell-watch-interval* 'tramp-shell-watch))

;;; lisp/shell.l から (tramp-init.l を通して) 呼ばれる

(defun tramp-shell-answer-prompt ()
  "パスワードのプロンプトが出ていたら、入力させて送り、t を返す。"
  (let* ((buffer (selected-buffer))
	 (prompt (tramp-shell-password-prompt buffer)))
    (when prompt
      (tramp-shell-send-password buffer prompt)
      t)))

(defun tramp-shell-send-interrupt ()
  "リモートで動いているコマンドを Ctrl+C で止める。"
  (let ((buffer (selected-buffer)))
    (unless (tramp-shell-running-p buffer)
      (error "サブプロセスはないで"))
    (process-send-string (buffer-process buffer) (string (code-char 3)))))
