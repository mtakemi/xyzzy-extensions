;;; -*- Mode: Lisp; Package: user; Encoding: utf-8 -*-
;;;
;;; Copyright (C) 2026 m.takemi
;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; tramp-filer-tests.l
;;;
;;; ファイラーのリモートのディレクトリ (tramp-filer.l) と、同じコマンドを
;;; ローカルのディレクトリで使ったときのテスト。ssh は実行せず、
;;; tramp-send-command を差し替えて確かめる。

(load (merge-pathnames "../tramp-init.l" (directory-namestring *load-pathname*)))
(require "tramp-filer")

(defvar *tramp-filer-tests-commands* nil)

(defmacro with-tramp-filer-tests-command ((code output) &body body)
  "リモートで実行するコマンドの代わりに、終了コード CODE と OUTPUT を返す。
渡された引数は *tramp-filer-tests-commands* に入れる。"
  `(let ((*tramp-filer-tests-commands* nil))
     (with-fake-functions
	 ((ed::tramp-send-command (vec script &optional args)
	    (push args *tramp-filer-tests-commands*)
	    (values ,code ,output)))
       ,@body)))

(defun tramp-filer-tests--write (file string)
  (with-open-file (s file :direction :output :if-exists :supersede
		     :if-does-not-exist :create)
    (princ string s)))

(defun tramp-filer-tests--read (file)
  (with-open-file (s file)
    (read-line s nil)))

(defun tramp-filer-tests--delete-tree (dir)
  (dolist (f (directory dir :absolute t :recursive t :file-only t))
    (delete-file f :if-does-not-exist :skip :if-access-denied :force))
  (dolist (d (sort (directory dir :absolute t :recursive t :directory-only t)
		   #'> :key #'length))
    (delete-directory d :if-does-not-exist :skip))
  (delete-directory dir :if-does-not-exist :skip))

(defmacro with-tramp-filer-tests-dirs ((from to marks) &body body)
  "a.txt と sub/b.txt のある FROM と、空の TO を作り、ファイラーの左右の窓で開いて
MARKS にマークを付けたことにして BODY を実行する。"
  (let ((base (gensym)))
    `(let* ((,base (append-trail-slash (make-temp-file-name "tfl" nil nil t)))
	    (,from (concat ,base "from/"))
	    (,to (concat ,base "to/"))
	    (ed::*filer-use-shell-file-operation* nil)
	    (ed::*filer-use-recycle-bin* nil)
	    (ed::*filer-query-before-process* nil)
	    (ed::*filer-query-delete-precisely* nil)
	    (ed::*filer-delete-non-empty-directory* :force))
       (declare (special ed::*filer-use-shell-file-operation*
			 ed::*filer-use-recycle-bin*
			 ed::*filer-query-before-process*
			 ed::*filer-query-delete-precisely*
			 ed::*filer-delete-non-empty-directory*))
       (unwind-protect
	   (progn
	     (create-directory ,from)
	     (create-directory ,to)
	     (create-directory (concat ,from "sub"))
	     (tramp-filer-tests--write (concat ,from "a.txt") "a")
	     (tramp-filer-tests--write (concat ,from "sub/b.txt") "b")
	     (with-fake-functions
		 ((ed::filer-get-directory (&optional other) (if other ,to ,from))
		  (ed::filer-get-mark-files (&optional x) ,marks)
		  (ed::filer-subscribe-to-reload (&rest x) nil)
		  (ed::filer-clear-all-marks (&rest x) nil)
		  (ed::yes-or-no-p (&rest x) t))
	       ,@body))
	 (tramp-filer-tests--delete-tree ,base)))))

(defun tramp-filer-tests--list (dir)
  (sort (directory dir :recursive t) #'string<))

;;; ローカルのディレクトリ

(deftest filer-local-copy ()
  "ローカルのファイルとディレクトリをコピーする"
  (with-tramp-filer-tests-dirs (from to (list (concat from "a.txt") (concat from "sub/")))
    (ed::filer-copy)
    (list (tramp-filer-tests--list from)
	  (tramp-filer-tests--list to)
	  (tramp-filer-tests--read (concat to "sub/b.txt"))))
  => (("a.txt" "sub/" "sub/b.txt") ("a.txt" "sub/" "sub/b.txt") "b"))

(deftest filer-local-move ()
  "ローカルのファイルとディレクトリを移動する"
  (with-tramp-filer-tests-dirs (from to (list (concat from "a.txt") (concat from "sub/")))
    (ed::filer-move)
    (list (tramp-filer-tests--list from)
	  (tramp-filer-tests--list to)))
  => (nil ("a.txt" "sub/" "sub/b.txt")))

(deftest filer-local-delete ()
  "ローカルのファイルとディレクトリを削除する"
  (with-tramp-filer-tests-dirs (from to (list (concat from "sub/")))
    (ed::filer-delete)
    (tramp-filer-tests--list from))
  => ("a.txt"))

(deftest filer-local-rename ()
  "ローカルのファイルの名前を変える"
  (with-tramp-filer-tests-dirs (from to (list (concat from "a.txt")))
    (with-fake-functions ((ed::filer-get-rename-file (name) (concat "new-" name)))
      (ed::filer-rename))
    (tramp-filer-tests--list from))
  => ("new-a.txt" "sub/" "sub/b.txt"))

(deftest filer-local-same-name-dialog ()
  "ローカルのファイルの上書きの確認には、ファイルの大きさを表示する"
  (with-tramp-filer-tests-dirs (from to (list (concat from "a.txt")))
    (tramp-filer-tests--write (concat to "a.txt") "xyz")
    (let ((sizes nil))
      (with-fake-functions
	  ((dialog-box (template init handlers)
	     (setq sizes (list (cdr (assoc 'ed::fromsize init))
			       (cdr (assoc 'ed::tosize init))))
	     (values 'IDOK '((ed::yes . t)))))
	(ed::filer-ask-same-name-file (concat from "a.txt") (concat to "a.txt") "コピー"))
      sizes))
  => ("1byte" "3bytes"))

;;; 名前

(deftest filer-remote-name-p ()
  (mapcar #'ed::filer-remote-name-p
	  '("/ssh:h:/a" "/ssh:u@h#22:" "/scp:h:/a" "/plink:h:a" "c:/ssh:h:/a"
	    "//server/share" "/ssh/a" "/ssh:h" nil))
  => (t t t t nil nil nil nil nil))

(deftest tramp-filer-expand ()
  "ファイラーで入力した名前を、今のディレクトリからの名前にする"
  (mapcar #'(lambda (name)
	      (ed::tramp-filer-expand name "/ssh:u@h:/home/u/"))
	  '("a.txt" "sub/" "../x" "/etc/passwd" "/ssh:o:/y"))
  => ("/ssh:u@h:/home/u/a.txt" "/ssh:u@h:/home/u/sub/" "/ssh:u@h:/home/x"
      "/ssh:u@h:/etc/passwd" "/ssh:o:/y"))

(deftest filer-remote-name-parts ()
  (list (ed::filer-directory-part "/ssh:h:/a/b.txt")
	(ed::filer-file-name-part "/ssh:h:/a/b.txt")
	(ed::filer-directory-part "/ssh:h:b.txt")
	(ed::filer-file-name-part "/ssh:h:b.txt"))
  => ("/ssh:h:/a/" "b.txt" "/ssh:h:" "b.txt"))

(deftest tramp-filer-check-local-name ()
  "Windows で使えない名前ではダウンロードしない"
  (mapcar #'(lambda (name)
	      (handler-case
		  (progn (ed::tramp-filer-check-local-name (concat "c:/tmp/" name)) t)
		(error (c) nil)))
	  '("a.txt" "日本語 名.txt" "sub/" "a:b" "a?" "end." "con" "NUL.txt" "console"))
  => (t t t nil nil nil nil nil t))

;;; リモートの操作

(deftest filer-remote-rename ()
  "リモートの名前の変更には、2 つのパスをそのまま渡す"
  (with-tramp-filer-tests-command (0 "")
    (ed::tramp-filer-rename "/ssh:h:/a/b c" "/ssh:h:/a/$x")
    (car *tramp-filer-tests-commands*))
  => ("/a/b c" "/a/$x"))

(deftest filer-remote-rename-exists ()
  "新しい名前のファイルがあれば、その名前でエラーにする"
  (handler-case
      (with-tramp-filer-tests-command (48 "")
	(ed::tramp-filer-rename "/ssh:h:/a/old" "/ssh:h:/a/new"))
    (error (c)
      (let ((s (si:*condition-string c)))
	(list (and (string-match "/a/new" s) t)
	      (and (string-match "/a/old" s) t)))))
  => (t nil))

(deftest tramp-filer-mode-string ()
  "変えないところは chmod に渡さず、中も変えるときの実行の権限は X にする"
  (let ((data '((ed::ur . t) (ed::uw . :disable) (ed::ux . t)
		(ed::gr . :disable) (ed::gw) (ed::gx . :disable)
		(ed::or . :disable) (ed::ow . :disable) (ed::ox))))
    (list (ed::tramp-filer-mode-string data nil)
	  (ed::tramp-filer-mode-string data t)))
  => ("u+r,u+x,g-w,o-x" "u+r,u+X,g-w,o-x"))

(deftest filer-check-local ()
  "リモートのディレクトリでは使えないコマンドはエラーにする"
  (with-fake-functions ((ed::filer-get-directory (&optional other) "/ssh:h:/a/"))
    (mapcar #'(lambda (fn)
		(handler-case (progn (funcall fn) 'ok)
		  (error (c)
		    (and (string-match "リモート" (si:*condition-string c)) t))))
	    '(ed::filer-shell-execute ed::filer-create-archive
	      ed::filer-create-shortcut ed::filer-byte-compile)))
  => (t t t t))

(deftest tramp-filer-same-file-p ()
  "接続が違っても、同じホストの同じファイルなら移動しない"
  (with-tramp-filer-tests-command (0 "")
    (list (ed::tramp-filer-same-file-p "/ssh:h:/a" "/ssh:h|sudo::/a")
	  (ed::tramp-filer-same-file-p "/ssh:h:/a" "/ssh:other:/a")
	  (ed::tramp-filer-same-file-p "/ssh:h:/a" "c:/a")))
  => (t nil nil))

;;; エラーと Shift_JIS にない文字

(deftest tramp-filer-continue-on-error ()
  "エラーになったファイルは飛ばして続け、最後にまとめて知らせる"
  (let ((deleted nil)
	(ed::*filer-delete-mask* nil)
	(ed::*filer-remote-result* nil)
	(ed::delete-non-empty-directory :force))
    (declare (special ed::*filer-delete-mask* ed::delete-non-empty-directory))
    (with-fake-functions
	((ed::tramp-get-connection (vec) nil)
	 (ed::tramp-filer-connected-p (dir) t)
	 (ed::tramp-filer-remove (file &optional recursive)
	   (when (string-match "bad" file)
	     (error "~A~%rm: cannot remove 'bad': Permission denied" file))
	   (push file deleted)))
      (ed::tramp-filer-delete '("/ssh:h:/a" "/ssh:h:/bad" "/ssh:h:/b")))
    (list (reverse deleted) ed::*filer-remote-result*))
  => (("/ssh:h:/a" "/ssh:h:/b") "エラー 1 個 (bad: Permission denied)"))

(deftest tramp-filer-stop-when-disconnected ()
  "接続が切れたら、残りのファイルを試さずにやめる"
  (let ((n 0)
	(ed::*filer-delete-mask* nil)
	(ed::delete-non-empty-directory :force))
    (declare (special ed::*filer-delete-mask* ed::delete-non-empty-directory))
    (with-fake-functions
	((ed::tramp-get-connection (vec) nil)
	 (ed::tramp-filer-connected-p (dir) nil)
	 (ed::tramp-filer-remove (file &optional recursive)
	   (incf n)
	   (error "切れました")))
      (handler-case
	  (ed::tramp-filer-delete '("/ssh:h:/a" "/ssh:h:/b"))
	(error (c) (list n (si:*condition-string c))))))
  => (1 "切れました"))

(defvar *tramp-filer-tests-hangul*
  (coerce (mapcar #'unicode-char '(#xd55c #xad6d #xc5b4)) 'string))

(deftest shift-jis-string-p ()
  (list (si:shift-jis-string-p "日本語 abc ｱ")
	(si:shift-jis-string-p *tramp-filer-tests-hangul*)
	(si:shift-jis-string-p (string (unicode-char #xe9))))
  => (t nil nil))

(deftest filer-escape-name ()
  "ダイアログで入力できない文字は \\u{...} で表し、元に戻せる"
  (let ((name (concat *tramp-filer-tests-hangul* " a.txt")))
    (list (ed::filer-escape-name name)
	  (string= name (ed::filer-unescape-name (ed::filer-escape-name name)))
	  (ed::filer-read-name #'(lambda (s) (concat "x" s)) "a\\u{41}")))
  => ("\\u{d55c}\\u{ad6d}\\u{c5b4} a.txt" t "xa\\u{41}"))

(deftest tramp-encode-unicode-name ()
  "作業用コピーの名前では、Shift_JIS にない文字を %uXXXX にする"
  (string-equal "%uD55C%uAD6D%uC5B4.txt"
		(ed::tramp-encode-file-name-component
		 (concat *tramp-filer-tests-hangul* ".txt")))
  => t)

(deftest unicode-file-functions ()
  "Shift_JIS にない名前のフォルダとファイルを作れる"
  (let* ((base (append-trail-slash (make-temp-file-name "tfu" nil nil t)))
	 (dir (concat base *tramp-filer-tests-hangul* "/"))
	 (file (concat dir *tramp-filer-tests-hangul* ".txt"))
	 (tmp (concat base "tmp"))
	 (back (concat base "back")))
    (unwind-protect
	(progn
	  (si:unicode-create-directory dir)
	  (tramp-filer-tests--write tmp "abc")
	  (si:unicode-move-file tmp file)
	  (tramp-filer-tests--write tmp "abcd")
	  (list (handler-case (progn (si:unicode-move-file tmp file) 'moved)
		  (error (c) 'exists))
		(progn (si:unicode-move-file tmp file t)
		  (second (si:unicode-file-information file)))
		(ed::tramp-filer-local-directory-p dir)
		(ed::tramp-filer-local-exist-p (concat dir "none"))
		(progn (si:unicode-move-file file back)
		  (tramp-filer-tests--read back))))
      ;; 普通の関数では消せないので、Shift_JIS の名前に戻してから消す
      (when (si:unicode-file-information dir)
	(si:unicode-move-file (remove-trail-slash dir) (concat base "d")))
      (tramp-filer-tests--delete-tree base)))
  => (exists 4 t nil "abcd"))

(deftest dialog-is-not-shown-in-batch ()
  "XYZZY_DIALOG_LOG があれば、ダイアログを出さずに、いちばん安全な答えを返す"
  (if (si:getenv "XYZZY_DIALOG_LOG")
      (list (yes-or-no-p "(テスト)")
	    (message-box "(テスト)" nil '(:ok))
	    (message-box "(テスト)" nil '(:abort-retry-ignore)))
    '(nil :ok :abort))
  => (nil :ok :abort))

;;; 信用できないサーバー

(defun tramp-filer-tests--error-p (fn)
  (handler-case (progn (funcall fn) nil)
    (error (c) t)))

(deftest tramp-filer-parse-line-rejects-paths ()
  "一覧にあるはずのない名前 (/ や ..) はエラーにする"
  (values
   (mapcar #'(lambda (name)
	       (tramp-filer-tests--error-p
		#'(lambda () (ed::tramp-filer-parse-line (concat "81a4 5 1700000000 " name)))))
	   '("./../../x" "/etc/x" "./a/b" ".." "./.." "./"))
   (mapcar #'(lambda (name)
	       (ed::tramp-file-name
		(ed::tramp-filer-parse-line (concat "81a4 5 1700000000" name))))
	   '(" ./a b" " ." " ./..." " ./.x" "")))
  => (t t t t t t)
  => ("a b" "." "..." ".x" ""))

(deftest tramp-filer-check-local-name-rejects-dot-dot ()
  (mapcar #'(lambda (name)
	      (tramp-filer-tests--error-p
	       #'(lambda () (ed::tramp-filer-check-local-name name))))
	  '("c:/a/../x" "c:/a/../../x/" "c:/a/./x" "c:/a/.x" "c:/a/..x/y"))
  => (t t t nil nil))

(deftest tramp-filer-copy-does-not-escape ()
  "サーバーが ../ を含む名前を返しても、コピー先の外に書かない"
  (with-tramp-filer-tests-dirs (from to nil)
    (let ((ed::*filer-remote-result* nil)
	  (ed::if-exists :error)
	  (ed::if-access-denied :error))
      (declare (special ed::if-exists ed::if-access-denied))
      (with-fake-functions
	  ((ed::tramp-get-connection (vec) nil)
	   (ed::tramp-filer-connected-p (dir) t)
	   (ed::tramp-send-command (vec script &optional args)
	     (values 0 (cond ((string-match "XYZZY-LINKS" script)
			      "41ed 4096 1700000000 .\n81a4 5 1700000000 ./../../escaped\nXYZZY-LINKS\n")
			     ((string-match "^exec <" script) "aGVsbG8=\n")
			     (t "")))))
	(ed::tramp-filer-copy '("/ssh:h:/dir/") to (length "/ssh:h:/") nil))
      (list (file-exist-p (merge-pathnames "../escaped" to))
	    (file-exist-p (concat to "escaped"))
	    (and ed::*filer-remote-result* t))))
  => (nil nil t))

(deftest tramp-filer-download-stops-at-size ()
  "サーバーが送り続けても、申告した大きさで止まる"
  (let ((n 0)
	(ed::*tramp-filer-chunk-size* 3)
	(file (make-temp-file-name "tfs")))
    (delete-file file)
    (unwind-protect
	(flet ((download (size data)
		 (setq n 0)
		 (with-fake-functions
		     ((ed::tramp-filer-run (f script &rest args)
			(when (> (incf n) 20)
			  (error "止まらない"))
			data))
		   (ed::tramp-filer-download "/ssh:h:/x" file
					     (ed::make-tramp-file :mode #o100644 :size size :mtime 0)
					     t :force))))
	  (list (download 10 "YWJj\n") n (file-length file)
		(tramp-filer-tests--error-p #'(lambda () (download 0 "YWJj\n"))) n
		;; 1 回に要求より多く送ってきた
		(tramp-filer-tests--error-p #'(lambda () (download 10 "YWJjZGVm\n"))) n))
      (delete-file file :if-does-not-exist :skip)))
  => (:ok 4 12 t 1 t 1))

(deftest tramp-filer-same-file-p-ports ()
  "同じ名前のホストでもポートが違えば、マシンの名前と inode で比べる"
  (flet ((same (id1 id2)
	   (with-fake-functions
	       ((ed::tramp-send-command (vec script &optional args)
		  (cond ((string-match "-ef" script) (values 0 ""))
			((eql (fourth vec) 2222) (values (if id2 0 1) (or id2 "")))
			(t (values 0 id1)))))
	     (ed::tramp-filer-same-file-p "/ssh:h:/a" "/ssh:h#2222:/a"))))
    (list (same "m1\n1:2\n" "m1\n1:2\n")
	  (same "m1\n1:2\n" "m2\n1:2\n")
	  (same "m1\n1:2\n" nil)
	  (with-tramp-filer-tests-command (0 "")
	    (ed::tramp-filer-same-file-p "/ssh:h:/a" "/ssh:h#22:/a"))))
  => (t nil nil t))

;;; コンテナ (/docker:)

(deftest tramp-filer-same-file-p-docker ()
  "コンテナどうしは inode で比べ、同じ名前の ssh のホストとはマシンの名前でも比べる"
  (flet ((same (from to id1 id2)
	   (let ((scripts nil) (ids (list id1 id2)))
	     (with-fake-functions
		 ((ed::tramp-send-command (vec script &optional args)
		    (pushnew (cond ((string-match "-ef" script) :ef)
				   ((string-match "uname" script) :uname)
				   (t :inode))
			     scripts)
		    (values 0 (pop ids))))
	       (list (ed::tramp-filer-same-file-p from to) scripts)))))
    (list (same "/docker:a:/x" "/docker:b:/y" "1:2" "1:2")
	  (same "/docker:a:/x" "/docker:b:/y" "1:2" "1:3")
	  ;; コンテナの名前は大文字と小文字を区別する
	  (same "/docker:a:/x" "/docker:A:/x" "1:2" "1:3")
	  (same "/docker:a:/x" "/docker:root@a:/x" "" "")
	  (same "/ssh:a:/x" "/docker:a:/x" "m1 1:2" "m2 1:2")
	  (same "/ssh:a:/x" "/docker:b:/x" "1:2" "1:2")
	  (same "c:/x" "/docker:b:/x" "1:2" "1:2")))
  => ((t (:inode)) (nil (:inode)) (nil (:inode)) (t (:ef)) (nil (:uname)) (nil nil) (nil nil)))

(deftest tramp-filer-maybe-same-file-p ()
  "バインドマウントで両方から見える同じファイルかもしれないものを見分ける"
  (flet ((maybe (from to size mtime)
	   (with-fake-functions
	       ((ed::tramp-filer-any-stat (file)
		  (ed::make-tramp-file :mode #o100644 :size size :mtime mtime)))
	     (and (ed::tramp-filer-maybe-same-file-p
		   from to (ed::make-tramp-file :mode #o100644 :size 10 :mtime 1000))
		  t))))
    (list (maybe "c:/x" "/docker:a:/x" 10 1000)
	  (maybe "/docker:a:/x" "c:/x" 10 1001)
	  (maybe "/ssh:h:/x" "/docker:a:/x" 10 1000)
	  (maybe "c:/x" "/docker:a:/x" 11 1000)
	  (maybe "c:/x" "/docker:a:/x" 10 1010)
	  (maybe "/docker:b:/x" "/docker:a:/x" 10 1000)
	  (maybe "c:/x" "/ssh:h:/x" 10 1000)))
  => (t t t nil nil nil nil))

(deftest tramp-filer-check-local-name-tilde ()
  "サーバーが返した ~ という名前は、ホームディレクトリと解釈されるので使わない"
  (mapcar #'(lambda (name)
	      (tramp-filer-tests--error-p #'(lambda () (ed::tramp-filer-check-local-name name))))
	  '("C:/to/~" "C:/to/~/" "C:/to/~/.xyzzy" "C:/to/~x" "C:/to/a~" "C:/to/~x/~y.txt"))
  => (t t t nil nil nil))

(deftest tramp-filer-copy-tilde-directory ()
  "~ という名前のフォルダは飛ばし、ほかのファイルだけをコピーする"
  (let ((made nil) (copied nil) (ed::*filer-remote-result* nil))
    (with-fake-functions
	((ed::tramp-get-connection (vec) nil)
	 (ed::tramp-filer-connected-p (dir) t)
	 (create-directory (dir &rest args) (push dir made))
	 (ed::tramp-filer-children (dir)
	   (if (string= dir "/ssh:h:/d/")
	       (list (list "/ssh:h:/d/~/") (list "/ssh:h:/d/a"))
	     (list (list (concat dir "evil")))))
	 (ed::tramp-filer-copy-file (from to move info) (push to copied)))
      (ed::tramp-filer-copy '("/ssh:h:/d/") "C:/to/" (length "/ssh:h:/") nil))
    (list made copied (and ed::*filer-remote-result* t)))
  => (("C:/to/d/") ("C:/to/d/a") t))
