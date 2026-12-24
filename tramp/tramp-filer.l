;;; -*- Mode: Lisp; Package: EDITOR; Encoding: utf-8 -*-
;;;
;;; Copyright (C) 2026 m.takemi
;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; tramp-filer.l --- ファイラーでリモートのディレクトリを扱う
;;;
;;; ファイラーのディレクトリに /ssh:HOST:DIR/ (/scp:・/plink:・/docker:・|sudo: も) を
;;; 指定すると、lisp/filer.l が tramp-init.l を通してこのファイルを使う。接続・認証と、
;;; リモートのシェルでのコマンドの実行は tramp.l のものを使う。
;;;
;;; - 使える操作は、一覧・移動・並べ替え・マスク・検索・Grep・ファイルを開く・コピー・移動・
;;;   別名でコピー・名前の変更・削除・ディレクトリの作成・パーミッションの変更。
;;;   ほかの操作はエラーになる (filer-check-local)。
;;; - ディレクトリの名前は / で終わる (ファイラーと同じ)。シンボリックリンクの先が
;;;   ディレクトリなら、リンクの名前も / で終わる。
;;; - 同じ接続どうしのコピーと移動は、リモートの cp / mv で行う。ほかは
;;;   *tramp-filer-chunk-size* バイトずつ base64 で送受信する。
;;; - ローカルとの間や、違うホストの間でコピーするときは、シンボリックリンクの先の
;;;   ファイルをコピーする。ディレクトリへのリンクは、循環することがあるので、
;;;   直接選んだものだけをたどる。デバイスなどの普通のファイルでないものは飛ばす。
;;; - リモートの一覧には stat と xargs -0 を使う (GNU coreutils・BusyBox。BSD の
;;;   stat にも対応したつもりだが、確かめていない)。

(provide "tramp-filer")

(require "tramp")

(in-package "editor")

(export '(*tramp-filer-chunk-size* *tramp-filer-stop-on-error*))

(defvar *tramp-filer-chunk-size* (* 768 1024)
  "ファイラーでローカルとリモートの間をコピーするときに、1 回で送受信するバイト数。
C-g はその途中でも効く。")

;; コピーしなかったファイルの名前
(defvar *tramp-filer-skipped* nil)

;; 1970/1/1 の universal-time
(defconstant *tramp-unix-epoch* 2208988800)

;; ファイルの種類。link-p でも、mode・size・mtime はリンクの先のもの
;; (先がなければリンクそのもの)
(defstruct tramp-file
  name mode size mtime (link-p nil))

(defun tramp-file-type (file)
  (logand (tramp-file-mode file) #o170000))

(defun tramp-file-directory-p (file)
  (= (tramp-file-type file) #o040000))

(defun tramp-file-regular-p (file)
  (= (tramp-file-type file) #o100000))

;;; 名前

(defun tramp-filer-local-absolute-p (name)
  (string-match "^\\([A-Za-z]:\\|//\\|\\\\\\\\\\)" name))

(defun tramp-filer-normalize-path (path)
  "リモートの絶対パスの . と .. と重なった / をなくす。"
  (let ((parts nil))
    (dolist (part (tramp-split-path path))
      (cond ((string= part "."))
	    ((string= part "..") (pop parts))
	    (t (push part parts))))
    (format nil "/~{~A~^/~}~A" (reverse parts)
	    (if (and parts (string-match "/\\(\\.\\.?\\)?$" path)) "/" ""))))

(defun tramp-filer-expand (name base)
  "ファイラーのディレクトリ BASE で NAME と書いたときの名前を返す。
BASE がリモートなら、NAME が C:/ などで始まらなければリモートの名前にする。"
  (let ((vec (tramp-dissect-file-name name))
	(base-vec (and (stringp base) (tramp-dissect-file-name base))))
    (cond (vec
	   (tramp-make-file-name vec))
	  ((or (null base-vec) (tramp-filer-local-absolute-p name))
	   (if base-vec name (merge-pathnames name base)))
	  (t
	   (tramp-make-file-name
	    (tramp-vec-with-path
	     base-vec
	     (cond ((string-match "^~" name) name)
		   ((string-match "^/" name) (tramp-filer-normalize-path name))
		   (t (tramp-filer-normalize-path
		       (concat (append-trail-slash (fifth base-vec)) name))))))))))

(defun tramp-filer-vec (file)
  "ファイラーのファイルの名前 FILE の要素を返す。ディレクトリの最後の / は除く
(リンクの先ではなく、リンクそのものを操作するため)。"
  (let* ((vec (or (tramp-dissect-file-name file)
		  (error "~A~%リモートの名前ではありません" file)))
	 (path (fifth vec)))
    (if (and (> (length path) 1)
	     (char= (char path (1- (length path))) #\/))
	(tramp-vec-with-path vec (string-right-trim "/" path))
      vec)))

(defun tramp-filer-same-connection-p (file1 file2)
  (and (filer-remote-name-p file1)
       (filer-remote-name-p file2)
       (equal (tramp-connection-id (tramp-dissect-file-name file1))
	      (tramp-connection-id (tramp-dissect-file-name file2)))))

;;; リモートのコマンド

(defun tramp-filer-run (file script &rest args)
  "FILE のホストで SCRIPT を実行する。$1 は FILE のパスで、ARGS は $2 から。
失敗したらエラーにし、成功したら出力を返す。"
  (let ((vec (tramp-filer-vec file)))
    (multiple-value-bind (code output)
	(tramp-send-command vec script (cons (tramp-remote-path vec) args))
      (tramp-filer-check-code vec code output)
      output)))

(defun tramp-filer-check-code (vec code output)
  (case code
    (0)
    (44 (error "~A~%ファイルまたはディレクトリが見つかりません" (tramp-make-file-name vec)))
    (45 (error "~A~%アクセスが拒否されました" (tramp-make-file-name vec)))
    (48 (error "~A~%ファイルはすでに存在します" (tramp-make-file-name vec)))
    (50 (error "~A~%同じ名前のディレクトリとファイルは置き換えられません"
	       (tramp-make-file-name vec)))
    (t (tramp-signal-error vec code output))))

(defvar *tramp-filer-stat-options*
  (concat "if stat -c %f / >/dev/null 2>&1; then o=-c F='%f %s %Y'; "
	  "else o=-f F='%Xp %z %m'; fi\n"))

;; 改行を含む名前は、別のファイルの名前に見えてしまうので出さない
(defvar *tramp-filer-list-script*
  (concat
   *tramp-filer-stat-options*
   "cd -- \"$1\" 2>/dev/null || { [ -d \"$1\" ] && exit 45; exit 44; }\n"
   "[ -r . ] || exit 45\n"
   "if [ $o = -c ]; then F=\"$F %n\"; else F=\"$F %N\"; fi\n"
   "nl='\n'\n"
   "names () {\n"
   "  for f in .* *; do\n"
   "    case $f in .|..|*\"$nl\"*) continue;; esac\n"
   "    if [ -L \"$f\" ]; then [ \"$1\" = all ] || [ -e \"$f\" ] || continue\n"
   "    else [ \"$1\" = all ] && [ -e \"$f\" ] || continue; fi\n"
   "    printf '%s\\0' \"./$f\"\n"
   "  done\n"
   "}\n"
   "stat $o \"$F\" . || exit 1\n"
   "names all | xargs -0 stat $o \"$F\" 2>/dev/null\n"
   "echo XYZZY-LINKS\n"
   "names links | xargs -0 stat -L $o \"$F\" 2>/dev/null\n"
   "exit 0"))

(defvar *tramp-filer-stat-script*
  (concat
   *tramp-filer-stat-options*
   "if [ -L \"$1\" ]; then echo link; [ -e \"$1\" ] && { stat -L $o \"$F\" \"$1\"; exit; }\n"
   "elif [ -e \"$1\" ]; then echo file; else exit 44; fi\n"
   "stat $o \"$F\" \"$1\""))

(defun tramp-filer-check-name (name)
  "サーバーが返したファイル名 NAME を確かめて返す。一覧に / を含む名前や .. が
あることはなく、信用してローカルにコピーすると、コピー先の外に書いてしまう。"
  (when (or (find #\/ name)
	    (member name '("" "..") :test #'string=))
    (error "~A~%サーバーが正しくないファイル名を返したので、中止しました" name))
  name)

(defun tramp-filer-parse-line (line)
  "stat の出力の 1 行を tramp-file にする。"
  (when (string-match "^\\([0-9A-Fa-f]+\\) \\([0-9]+\\) \\(-?[0-9]+\\)\\( \\(.*\\)\\)?$" line)
    (let ((mode (match-string 1))
	  (size (match-string 2))
	  (mtime (match-string 3))
	  (named (match-string 4))
	  (name (or (match-string 5) "")))
      (make-tramp-file :name (cond ((not named) "")
				   ((string-match "^\\./" name)
				    (tramp-filer-check-name (subseq name 2)))
				   (t (tramp-filer-check-name name)))
		       :mode (parse-integer mode :radix 16)
		       :size (parse-integer size)
		       :mtime (parse-integer mtime)))))

(defun tramp-filer-parse-list (output)
  (let ((files nil)
	(table (make-hash-table :test #'equal))
	(links nil))
    (dolist (line (split-string output #\LFD))
      (if (string= line "XYZZY-LINKS")
	  (setq links t)
	(let ((file (tramp-filer-parse-line line)))
	  (cond ((null file))
		(links
		 (let ((link (gethash (tramp-file-name file) table)))
		   (when link
		     (setf (tramp-file-mode link) (tramp-file-mode file)
			   (tramp-file-size link) (tramp-file-size file)
			   (tramp-file-mtime link) (tramp-file-mtime file)))))
		(t
		 (when (= (tramp-file-type file) #o120000)
		   (setf (tramp-file-link-p file) t)
		   (setf (gethash (tramp-file-name file) table) file))
		 (push file files))))))
    (nreverse files)))

(defun tramp-filer-list (dir)
  "リモートのディレクトリ DIR のファイル (tramp-file) のリストを返す。最初は .。"
  (tramp-filer-parse-list (tramp-filer-run dir *tramp-filer-list-script*)))

(defun tramp-filer-stat (file)
  "リモートの FILE の tramp-file を返す。"
  (let* ((lines (split-string (tramp-filer-run file *tramp-filer-stat-script*) #\LFD))
	 (stat (some #'tramp-filer-parse-line lines)))
    (unless stat
      (error "~A~%ファイルの情報を取得できません" file))
    (setf (tramp-file-link-p stat) (and (member "link" lines :test #'string=) t))
    stat))

(defun tramp-filer-unicode-name-p (name)
  "Shift_JIS で表せないので、ローカルのファイルの普通の関数で扱えない名前なら t を返す。"
  (not (si:shift-jis-string-p name)))

(defun tramp-filer-local-directory-p (file)
  (if (tramp-filer-unicode-name-p file)
      (let ((info (si:unicode-file-information file)))
	(and info (logtest (car info) *file-attribute-directory*)))
    (file-directory-p file)))

(defun tramp-filer-local-exist-p (file)
  (if (tramp-filer-unicode-name-p file)
      (and (si:unicode-file-information file) t)
    (file-exist-p file)))

(defun tramp-filer-local-stat (file)
  (if (tramp-filer-unicode-name-p file)
      (let ((info (or (si:unicode-file-information file)
		      (error "~A~%ファイルが見つかりません" file))))
	(make-tramp-file :name file
			 :mode (if (logtest (car info) *file-attribute-directory*)
				   #o040000 #o100000)
			 :size (second info)
			 :mtime (- (third info) *tramp-unix-epoch*)))
    (make-tramp-file :name file
		   :mode (if (file-directory-p file) #o040000 #o100000)
		   :size (if (file-directory-p file) 0 (file-length file))
		   :mtime (- (file-write-time file) *tramp-unix-epoch*))))

(defun tramp-filer-any-stat (file)
  (if (filer-remote-name-p file)
      (tramp-filer-stat file)
    (tramp-filer-local-stat file)))

;;; 一覧と移動 (src/filer.cc から、lisp/filer.l を通して呼ばれる)

(defun tramp-filer-list-directory (dir)
  "FilerView::load_remote_contents が使う形 (名前 属性 モード サイズ 更新時刻) の
リストを返す。"
  (message "~A を読み込んでいます..." dir)
  (let ((files (tramp-filer-list dir))
	(root (string= (fifth (tramp-filer-vec dir)) "/"))
	(result nil))
    (dolist (f files)
      (let ((name (tramp-file-name f))
	    (attr (if (tramp-file-directory-p f) *file-attribute-directory* 0)))
	(unless (and root (string= name "."))
	  (when (and (string/= name ".") (char= (char name 0) #\.))
	    (setq attr (logior attr *file-attribute-hidden*)))
	  (push (list (if (string= name ".") "" name)
		      attr
		      (if (tramp-file-link-p f)
			  (logior #o120000 (logand (tramp-file-mode f) #o7777))
			(tramp-file-mode f))
		      (tramp-file-size f)
		      (tramp-file-mtime f))
		result))))
    (nreverse result)))

(defun tramp-filer-set-directory (dir base)
  "BASE にいるファイラーで DIR に移ったときのディレクトリの名前を返す。
リモートなら、移れることを確かめて、絶対パスの名前にする。"
  (let ((name (tramp-filer-expand dir base)))
    (if (not (filer-remote-name-p name))
	name
      (let ((vec (tramp-filer-vec name)))
	(multiple-value-bind (code output)
	    (tramp-send-command vec
				(concat "cd -- \"$1\" 2>/dev/null || "
					"{ [ -d \"$1\" ] && exit 45; exit 44; }\npwd")
				(list (tramp-remote-path vec)))
	  (tramp-filer-check-code vec code output)
	  (tramp-make-file-name
	   (tramp-vec-with-path
	    vec (append-trail-slash (string-right-trim '(#\LFD) output)))))))))

(defun tramp-filer-minibuffer-directory (string)
  "STRING がリモートのディレクトリなら、絶対パスにした名前を返す。/ で終わって
いなければ、ディレクトリかどうかをリモートで確かめる。"
  (let ((name (tramp-make-file-name (tramp-dissect-file-name string))))
    ;; ミニバッファのウィンドウでは set-buffer がエラーになる
    (with-set-buffer
      (when (or (remote-directory-name-p name)
		;; 開いているファイルなら、接続が切れていてもそのまま開ける
		(and (not (tramp-find-buffer name))
		     (tramp-filer-directory-p name)))
	(tramp-filer-set-directory name nil)))))

(defun tramp-filer-connected-p (dir)
  "DIR のホストに接続しているなら t を返す。"
  (let ((vec (tramp-dissect-file-name dir)))
    (and vec
	 (let ((conn (find (tramp-connection-id vec) *tramp-connections*
			   :key #'tramp-connection-key :test #'equal)))
	   (and conn (tramp-connection-alive-p conn) t)))))

(defun tramp-filer-directory-p (file)
  "FILE がリモートのディレクトリなら t を返す。"
  (let ((vec (tramp-filer-vec file)))
    (multiple-value-bind (code output)
	(tramp-send-command vec "[ -d \"$1\" ] || exit 44" (list (tramp-remote-path vec)))
      (case code
	(0 t)
	(44 nil)
	(t (tramp-signal-error vec code output))))))

;;; 操作

;;; エラーになったファイル

(defvar *tramp-filer-stop-on-error* nil
  "nil なら、リモートのファイルの操作でエラーになったファイルは飛ばして続け、最後に
ステータスバーで知らせる (一覧は *tramp-filer-error-buffer-name* のバッファに出す)。
non-nil なら、ローカルのファイルと同じように、そのたびにダイアログで聞く。")

(defvar *tramp-filer-error-buffer-name* "*Filer Errors*")

;; エラーになったファイルのエラーメッセージ
(defvar *tramp-filer-failures* nil)

;; 操作に使っているリモートの名前
(defvar *tramp-filer-operands* nil)

(defun tramp-filer-one-line (string)
  (substitute-string string "[\r\n]+" " "))

(defun tramp-filer-short-message (string)
  "エラーメッセージ STRING (1 行目は名前) を、ファイル名と理由だけにする。"
  (let ((pos (position #\LFD string)))
    (if (and pos (filer-remote-name-p string))
	(let ((reason (tramp-filer-one-line (subseq string (1+ pos)))))
	  (format nil "~A: ~A"
		  (filer-file-name-part (string-right-trim "/" (subseq string 0 pos)))
		  (if (string-match ": \\([^:]+\\)$" reason) (match-string 1) reason)))
      (tramp-filer-one-line string))))

(defun tramp-filer-report ()
  "飛ばしたファイルがあれば、それを知らせる 1 行の文字列を返す。"
  (let ((failures (reverse *tramp-filer-failures*))
	(skipped (reverse *tramp-filer-skipped*)))
    (when (or failures skipped)
      (save-excursion
	(set-buffer (get-buffer-create *tramp-filer-error-buffer-name*))
	(erase-buffer (selected-buffer))
	(make-local-variable 'need-not-save)
	(setq need-not-save t)
	(dolist (f failures)
	  (insert (tramp-filer-one-line f) "\n"))
	(dolist (f skipped)
	  (insert f " コピーできない種類のファイルなので、飛ばしました\n"))
	(goto-char (point-min)))
      (format nil "~@[エラー ~D 個 (~A)~]~:[~; ~]~@[コピーできない種類 ~D 個~]"
	      (and failures (length failures))
	      (and failures (tramp-filer-short-message (car failures)))
	      (and failures skipped)
	      (and skipped (length skipped))))))

(defmacro with-tramp-filer-operation ((&rest names) &body body)
  "BODY でエラーになったファイルを集めて、*filer-remote-result* に入れる。
NAMES は操作に使うファイルの名前で、リモートなら先に接続しておく。"
  `(let ((*tramp-filer-skipped* nil)
	 (*tramp-filer-failures* nil)
	 (*tramp-filer-operands* (remove-if-not #'filer-remote-name-p (list ,@names))))
     (dolist (name *tramp-filer-operands*)
       (tramp-get-connection (tramp-dissect-file-name name)))
     (prog1
	 (progn ,@body)
       (setq *filer-remote-result* (tramp-filer-report)))))

(defun tramp-filer-retry (fn)
  "FN を呼び、その値を返す。エラーになったら記録して nil を返す
(*tramp-filer-stop-on-error* なら、中止・再試行・無視を選ばせる)。
FN の中で tramp-filer-retry を呼ぶと、中止しても外側でもう一度聞かれるので、
1 つのファイルの操作だけを囲む。"
  (loop
    (handler-case (return (funcall fn))
      (error (e)
	;; 接続が切れたら、残りのファイルも失敗するのでやめる
	(unless (every #'tramp-filer-connected-p *tramp-filer-operands*)
	  (error "~A" (si:*condition-string e)))
	(unless (and *tramp-filer-stop-on-error*
		     (ask-file-error e))
	  (unless *tramp-filer-stop-on-error*
	    (push (si:*condition-string e) *tramp-filer-failures*))
	  (return nil))))))

(defun tramp-filer-make-directory (dir &optional (if-exists :error))
  (if (filer-remote-name-p dir)
      (tramp-filer-run dir
		       (concat (if (eq if-exists :skip)
				   "[ -d \"$1\" ] && exit 0\n"
				 "if [ -e \"$1\" ] || [ -L \"$1\" ]; then exit 48; fi\n")
			       "mkdir -p -- \"$1\""))
    (progn
      (tramp-filer-check-local-name dir)
      (cond ((not (tramp-filer-unicode-name-p dir))
	     (create-directory dir :if-exists if-exists))
	    ((not (and (eq if-exists :skip)
		       (tramp-filer-local-directory-p dir)))
	     (si:unicode-create-directory dir)))))
  t)

(defun tramp-filer-remove (file &optional recursive)
  "リモートの FILE を消す。RECURSIVE ならディレクトリの中も消す。リンクなら、
リンクだけを消す。"
  (when (member (tramp-remote-path (tramp-filer-vec file)) '("" "/" ".") :test #'string=)
    (error "~A~%削除できません" file))
  (tramp-filer-run file (if recursive "rm -rf -- \"$1\"" "rm -f -- \"$1\""))
  t)

(defun tramp-filer-remove-empty-directory (dir)
  "中に何か残っていれば消さない。"
  (if (filer-remote-name-p dir)
      (tramp-filer-run dir "rmdir -- \"$1\"")
    (delete-directory dir :if-access-denied :force)))

(defun tramp-filer-rename (from to)
  (unless (tramp-filer-same-connection-p from to)
    (error "~A~%~A~%ほかのホストの名前には変更できません" from to))
  (let ((vec (tramp-filer-vec from)))
    (multiple-value-bind (code output)
	(tramp-send-command vec
			    (concat "if [ -e \"$2\" ] || [ -L \"$2\" ]; then exit 48; fi\n"
				    "mv -- \"$1\" \"$2\"")
			    (list (tramp-remote-path vec)
				  (tramp-remote-path (tramp-filer-vec to))))
      ;; あるのは新しい名前のほう
      (tramp-filer-check-code (if (= code 48) (tramp-filer-vec to) vec) code output))))

(defun tramp-filer-chmod (file mode recursive)
  (tramp-filer-run file
		   (if recursive "chmod -R -- \"$2\" \"$1\"" "chmod -- \"$2\" \"$1\"")
		   mode))

;;; 削除

(defun tramp-filer-delete (files)
  "filer-do-delete のリモート版。delete-non-empty-directory と
*filer-delete-mask* も同じように働く。"
  (with-tramp-filer-operation ((car files))
    (dolist (file files)
      (tramp-filer-delete-1 file nil))))

(defun tramp-filer-delete-1 (file info)
  (cond ((not (filer-directory-name-p file))
	 (when (or (null *filer-delete-mask*)
		   (find-if #'(lambda (mask)
				(pathname-match-p (filer-file-name-part file) mask))
			    *filer-delete-mask*))
	   (message "~A を削除中..." file)
	   (tramp-filer-retry #'(lambda () (tramp-filer-remove file)))))
	((and (null *filer-delete-mask*)
	      (eq delete-non-empty-directory :force))
	 (message "~A を削除中..." file)
	 (tramp-filer-retry #'(lambda () (tramp-filer-remove file t))))
	(t
	 (unless info
	   (setq info (tramp-filer-retry #'(lambda () (tramp-filer-stat file)))))
	 (cond ((null info))
	       ;; リンクの先のディレクトリの中は消さない
	       ((tramp-file-link-p info)
		(unless *filer-delete-mask*
		  (tramp-filer-retry #'(lambda () (tramp-filer-remove file)))))
	       (t
		(let* ((ok nil)
		       (files (tramp-filer-retry
			       #'(lambda ()
				   (prog1
				       (tramp-filer-children file)
				     (setq ok t))))))
		  (cond ((not ok))
			((null files)
			 (tramp-filer-delete-directory file))
			((eq delete-non-empty-directory 'never))
			((or (eq delete-non-empty-directory :force)
			     (yes-or-no-p "ディレクトリ~%~A~%を削除しますか?" file))
			 (when (eq delete-non-empty-directory :first-time)
			   (setq delete-non-empty-directory :force))
			 (dolist (f files)
			   (tramp-filer-delete-1 (car f) (cdr f)))
			 (tramp-filer-delete-directory file))
			(t
			 (when (eq delete-non-empty-directory :first-time)
			   (setq delete-non-empty-directory 'never))))))))))

(defun tramp-filer-delete-directory (dir)
  (or *filer-delete-mask*
      (tramp-filer-retry #'(lambda () (tramp-filer-remove-empty-directory dir) t))))

(defun tramp-filer-children (dir)
  "DIR にあるファイルの (名前 . tramp-file) のリストを返す。ローカルなら tramp-file は nil。"
  (if (filer-remote-name-p dir)
      (mapcar #'(lambda (f)
		  (cons (concat dir (tramp-file-name f)
				(if (tramp-file-directory-p f) "/" ""))
			f))
	      (remove "." (tramp-filer-list dir) :key #'tramp-file-name :test #'string=))
    (mapcar #'(lambda (f)
		(cons (if (file-directory-p f) (append-trail-slash f) f) nil))
	    (directory dir :absolute t))))

;;; コピーと移動

(defun tramp-filer-copy (files to-dir dirl move)
  "filer-do-copy / filer-do-move の、コピー元かコピー先がリモートのときの版。"
  (with-tramp-filer-operation ((car files) to-dir)
    (dolist (file files)
      (tramp-filer-copy-1 file (concat to-dir (substring file dirl)) move nil))))

(defun tramp-filer-copy-as (from to)
  "filer-copy-as のリモート版。"
  (with-tramp-filer-operation (from to)
    (tramp-filer-copy-1 from to nil nil)))

(defun tramp-filer-op-name (move)
  (if move "移動" "コピー"))

(defun tramp-filer-copy-1 (from to move info)
  (cond ((tramp-filer-same-connection-p from to)
	 (tramp-filer-copy-on-remote from to move))
	((not (filer-directory-name-p from))
	 (tramp-filer-copy-file from to move info))
	((and info (tramp-file-link-p info))
	 (push from *tramp-filer-skipped*))
	((tramp-filer-retry #'(lambda () (tramp-filer-make-directory to :skip)))
	 (tramp-filer-copy-children from to move))))

(defun tramp-filer-copy-children (from to move)
  (dolist (f (tramp-filer-retry #'(lambda () (tramp-filer-children from))))
    (tramp-filer-copy-1 (car f) (concat to (substring (car f) (length from)))
			move (cdr f)))
  ;; 飛ばしたファイルが残っていれば消えない
  (when move
    (ignore-errors (tramp-filer-remove-empty-directory from))))

(defvar *tramp-filer-copy-script*
  (concat
   "if [ -e \"$2\" ] || [ -L \"$2\" ]; then\n"
   "  if [ -d \"$1\" ] && [ ! -L \"$1\" ]; then\n"
   "    if [ -d \"$2\" ]; then exit 49; else exit 50; fi\n"
   "  fi\n"
   "  if [ -d \"$2\" ]; then exit 50; fi\n"
   "  [ \"$4\" = force ] || exit 48\n"
   "fi\n"
   "if [ \"$3\" = move ]; then mv -f -- \"$1\" \"$2\"; else cp -pPR -- \"$1\" \"$2\"; fi"))

(defun tramp-filer-copy-on-remote (from to move)
  "同じ接続の中では、リモートの cp / mv を使う。同じ名前のディレクトリがあれば、
中のファイルを 1 つずつコピーする。"
  (message "~A から ~A へ~A中..." from to (tramp-filer-op-name move))
  (do-events)
  (let ((force "")
	(merge nil))
    (tramp-filer-retry
     #'(lambda ()
	 (loop
	   (let ((vec (tramp-filer-vec from)))
	     (multiple-value-bind (code output)
		 (tramp-send-command vec *tramp-filer-copy-script*
				     (list (tramp-remote-path vec)
					   (tramp-remote-path (tramp-filer-vec to))
					   (if move "move" "copy")
					   force))
	       (case code
		 (48
		  (unless (tramp-filer-overwrite-p from to move nil)
		    (return nil))
		  (setq force "force"))
		 (49
		  (setq merge t)
		  (return nil))
		 (t
		  (tramp-filer-check-code vec code output)
		  (return t))))))))
    (when merge
      (tramp-filer-copy-children from to move))))

(defun tramp-filer-overwrite-p (from to move from-info)
  "同じ名前のファイルがあるので、上書きするかどうかを聞く。"
  (let ((from-info (or from-info (tramp-filer-any-stat from)))
	(to-info (tramp-filer-any-stat to))
	(ie if-exists))
    (when (eq ie :error)
      (multiple-value-bind (result all)
	  (filer-ask-same-name-file from to (tramp-filer-op-name move)
				    (tramp-filer-size-and-date from-info)
				    (tramp-filer-size-and-date to-info))
	(when all
	  (setq if-exists result))
	(setq ie result)))
    (or (eq ie :overwrite)
	(and (eq ie :newer)
	     (> (tramp-file-mtime from-info) (tramp-file-mtime to-info))))))

(defun tramp-filer-size-and-date (info)
  (cons (tramp-file-size info)
	(+ (tramp-file-mtime info) *tramp-unix-epoch*)))

;; マシンの名前と、ファイルのデバイスと inode の番号
(defvar *tramp-filer-file-id-script*
  "uname -n; stat -L -c %d:%i \"$1\" 2>/dev/null || stat -L -f %d:%i \"$1\"")

;; コンテナは同じカーネルで動くので、マシンの名前が違っても、同じファイル (共有している
;; ボリュームなど) ならデバイスと inode の番号が同じになる
(defvar *tramp-filer-inode-script*
  "stat -L -c %d:%i \"$1\" 2>/dev/null || stat -L -f %d:%i \"$1\"")

(defun tramp-filer-same-file-p (from to)
  "接続は違っても (sudo など) 同じホストの同じファイルなら t を返す。そのまま移動
すると、上書きしたあとで元のファイルとして消してしまう。"
  (and (filer-remote-name-p from)
       (filer-remote-name-p to)
       (let* ((from-vec (tramp-filer-vec from))
	      (to-vec (tramp-filer-vec to))
	      (from-docker (tramp-docker-p from-vec))
	      (to-docker (tramp-docker-p to-vec))
	      (same-name (if (and from-docker to-docker)
			     (string= (third from-vec) (third to-vec))
			   (string-equal (third from-vec) (third to-vec)))))
	 (flet ((same-id (script)
		  (flet ((id (vec)
			   (multiple-value-bind (code output)
			       (tramp-send-command vec script
						   (list (tramp-remote-path vec)))
			     (and (zerop code) output))))
		    (let ((id (id from-vec)))
		      (and id (equal id (id to-vec)))))))
	   (and (cond ((and from-docker to-docker (not same-name))
		       (same-id *tramp-filer-inode-script*))
		      ((not same-name) nil)
		      ((and (eq from-docker to-docker)
			    (eql (or (fourth from-vec) 22) (or (fourth to-vec) 22)))
		       ;; 読めないファイルがあるかもしれないので、両方の接続で調べる
		       (some #'(lambda (vec)
				 (zerop (tramp-send-command vec "[ \"$1\" -ef \"$2\" ]"
							    (list (tramp-remote-path from-vec)
								  (tramp-remote-path to-vec)))))
			     (list from-vec to-vec)))
		      ;; ポートが違えば、別のマシン (コンテナやポートの転送) のことが多い。
		      ;; ssh のホストとコンテナの名前が同じでも、普通は別のマシン
		      (t (same-id *tramp-filer-file-id-script*)))
		t)))))

(defun tramp-filer-docker-name-p (file)
  (and (filer-remote-name-p file)
       (tramp-docker-p (tramp-dissect-file-name file))))

(defun tramp-filer-maybe-same-file-p (from to info)
  "コンテナとローカルや ssh のホストの間で、同じ名前のファイルの大きさと更新時刻が
同じなら t を返す。バインドマウントで両方から見える同じファイルかもしれず、確かめる
方法がない (コンテナどうしなら、tramp-filer-same-file-p で確かめられる)。"
  (and (not (eq (tramp-filer-docker-name-p from)
		(tramp-filer-docker-name-p to)))
       (let ((to-info (tramp-filer-any-stat to)))
	 (and (eql (tramp-file-size info) (tramp-file-size to-info))
	      (<= (abs (- (tramp-file-mtime info) (tramp-file-mtime to-info))) 2)))))

(defun tramp-filer-copy-file (from to move info)
  "ローカルとリモートの間か、違うホストの間で、ファイルを 1 つコピーする。"
  (message "~A から ~A へ~A中..." from to (tramp-filer-op-name move))
  (do-events)
  (let ((overwrite nil)
	(iad if-access-denied))
    (when (and (tramp-filer-retry
		#'(lambda ()
		    (unless info
		      (setq info (tramp-filer-any-stat from)))
		    (if (tramp-file-regular-p info)
			(loop
			  (case (tramp-filer-transfer from to info overwrite iad)
			    (:exists
			     (when (tramp-filer-same-file-p from to)
			       (error "~A~%~A~%同じファイルです" from to))
			     (when (and move (tramp-filer-maybe-same-file-p from to info))
			       (error "~A~%~A~%同じファイルの可能性があるので、移動しません (大きさと更新時刻が同じ)"
				      from to))
			     (unless (tramp-filer-overwrite-p from to move info)
			       (return nil))
			     (setq overwrite t))
			    (:read-only
			     (setq iad (filer-ask-read-only-file to (tramp-filer-op-name move)))
			     (case iad
			       (:all
				(setq iad :force)
				(setq if-access-denied :force))
			       (:skip
				(return nil))))
			    (t (return t))))
		      (progn
			(push from *tramp-filer-skipped*)
			nil))))
	       move)
      (tramp-filer-retry
       #'(lambda ()
	   (if (filer-remote-name-p from)
	       (tramp-filer-remove from)
	     (delete-file from :if-access-denied :force))
	   t)))))

(defun tramp-filer-transfer (from to info overwrite iad)
  "FROM を TO にコピーして :ok を返す。TO があって OVERWRITE が nil なら :exists、
書き込み禁止で IAD が :error なら :read-only を返す。"
  (cond ((not (filer-remote-name-p to))
	 (tramp-filer-download from to info overwrite iad))
	((not (filer-remote-name-p from))
	 (tramp-filer-upload from to info overwrite nil))
	(t
	 (let ((tmp (make-temp-file-name)))
	   (unwind-protect
	       (progn
		 (tramp-filer-download from tmp info t :force)
		 (tramp-filer-upload tmp to info overwrite
				     (format nil "~O" (logand (tramp-file-mode info) #o777))))
	     (delete-file tmp :if-does-not-exist :skip :if-access-denied :force))))))

(defun tramp-filer-check-local-name (name)
  "Windows で使えない名前ならエラーにする。: を含む名前は代替データストリームに
なり、最後の . と空白は消されるので、別のファイルになってしまう。"
  (let* ((path (string-right-trim "/" name))
	 (s (subseq path (1+ (or (position #\/ path :from-end t) -1)))))
    ;; ~ は、途中にあってもホームディレクトリと解釈される
    (when (string-match "\\(^\\|/\\)\\(\\.\\.?\\|~\\)\\(/\\|$\\)" path)
      (error "~A~%コピー先の外を指す名前なので、使えません" name))
    (when (or (find-if #'(lambda (c)
			   (or (< (char-code c) 32) (find c "<>:\"|?*\\")))
		       s)
	      (string-match "[. ]$" s)
	      (string-matchp "^\\(con\\|prn\\|aux\\|nul\\|com[0-9]\\|lpt[0-9]\\)\\(\\..*\\)?$" s))
      (error "~A~%Windowsでは使えないファイル名です" name))))

(defun tramp-filer-base64-bytes (data)
  "base64 の DATA のバイト数を返す。"
  (- (* 3 (floor (- (length data) (count #\LFD data)) 4))
     (count #\= data)))

(defun tramp-filer-progress (from to done size)
  (when (and size (> size *tramp-filer-chunk-size*))
    (message "~A から ~A へ転送中... ~D%" from to (min 100 (floor (* 100 done) size)))))

(defun tramp-filer-download (from to info overwrite iad)
  (tramp-filer-check-local-name to)
  (when (tramp-filer-local-directory-p to)
    (error "~A~%同じ名前のディレクトリとファイルは置き換えられません" to))
  (when (and (not overwrite) (tramp-filer-local-exist-p to))
    (return-from tramp-filer-download :exists))
  (let ((size (tramp-file-size info))
	(unicode (tramp-filer-unicode-name-p to))
	(tmp nil)
	(done 0)
	(n 0))
    ;; 同じフォルダに書いてから名前を変える (Unicode の名前のときは別のフォルダ)
    (setq tmp (if unicode
		  (make-temp-file-name "xyz" "tmp")
		(make-temp-file-name "xyz" "tmp" (directory-namestring to))))
    (unwind-protect
	(progn
	  (with-open-file (s tmp :direction :output :if-exists :overwrite
			     :if-does-not-exist :create :encoding :binary)
	    (loop
	      (let* ((data (tramp-filer-run
			    from
			    (concat "exec < \"$1\" || exit 1\n"
				    "dd bs=$2 skip=$3 count=1 2>/dev/null | base64")
			    (format nil "~D" *tramp-filer-chunk-size*)
			    (format nil "~D" n)))
		     (bytes (tramp-filer-base64-bytes data)))
		(si:base64-decode data s)
		(incf n)
		(incf done bytes)
		(tramp-filer-progress from to done size)
		;; 開いてから増えた分は読まない。サーバーが返し続けても止まる
		(when (> bytes *tramp-filer-chunk-size*)
		  (error "~A~%サーバーが要求より多いデータを返しました" from))
		(when (< bytes *tramp-filer-chunk-size*)
		  (return))
		(when (>= done size)
		  (when (zerop size)
		    (error "~A~%大きさが分からないファイルなので、コピーできません" from))
		  (return)))))
	  (when (or (< done size) (/= (file-length tmp) done))
	    (error "~A~%途中までしか読み込めませんでした" from))
	  (ignore-errors
	   (set-file-write-time tmp (+ (tramp-file-mtime info) *tramp-unix-epoch*)))
	  (when unicode
	    (let ((old (si:unicode-file-information to)))
	      (when (and old overwrite (not (eq iad :force))
			 (logtest (car old) *file-attribute-readonly*))
		(return-from tramp-filer-download :read-only)))
	    (si:unicode-move-file tmp to overwrite)
	    (return-from tramp-filer-download :ok))
	  (handler-case
	      (rename-file tmp to :if-exists :overwrite :if-access-denied iad)
	    (access-denied (e)
	      (if (and overwrite (not (eq iad :force)) (file-exist-p to))
		  (return-from tramp-filer-download :read-only)
		(error "~A" (si:*condition-string e)))))
	  (ignore-errors
	   (set-file-write-time to (+ (tramp-file-mtime info) *tramp-unix-epoch*)))
	  :ok)
      (delete-file tmp :if-does-not-exist :skip :if-access-denied :force))))

;; $2: 上書きするなら force
(defvar *tramp-filer-check-target-script*
  (concat
   "if [ -d \"$1\" ]; then exit 50; fi\n"
   "new=\n"
   "if [ ! -e \"$1\" ] && [ ! -L \"$1\" ]; then new=1\n"
   "elif [ \"$2\" != force ]; then exit 48; fi\n"
   ;; 元のファイルのモードに合わせるまでの間、ほかの利用者に読まれないようにする
   "[ -z \"$5\" ] || { umask 077; [ -n \"$new\" ] || chmod go= -- \"$1\" 2>/dev/null; }\n"))

;; $1: 書き込むファイル  $3: サイズ  $4: 更新時刻  $5: モード (空なら変えない)
(defvar *tramp-filer-finish-script*
  (concat
   "if [ \"$(wc -c < \"$1\")\" -ne \"$3\" ]; then\n"
   "  echo 'size mismatch'; [ -n \"$new\" ] && rm -f -- \"$1\"; exit 1\n"
   "fi\n"
   "[ -z \"$5\" ] || chmod -- \"$5\" \"$1\"\n"
   "touch -d \"@$4\" -- \"$1\" 2>/dev/null\n"
   "exit 0"))

(defun tramp-filer-here-document (data)
  (concat " <<'XYZZY_TRAMP_EOF' || { [ -n \"$new\" ] && rm -f -- \"$1\"; exit 1; }\n"
	  data
	  (if (and (plusp (length data))
		   (char/= (char data (1- (length data))) #\LFD))
	      (string #\LFD) "")
	  "XYZZY_TRAMP_EOF\n"))

(defun tramp-filer-upload (from to info overwrite mode)
  (let* ((vec (tramp-filer-vec to))
	 (path (tramp-remote-path vec))
	 (size (file-length from))
	 (force (if overwrite "force" ""))
	 (finish (list (format nil "~D" size)
		       (format nil "~D" (tramp-file-mtime info))
		       (or mode "")))
	 (buffer (make-vector *tramp-filer-chunk-size* :element-type 'character
			      :fill-pointer 0)))
    (flet ((run (script args)
	     (multiple-value-bind (code output)
		 (tramp-send-command vec script args)
	       (when (= code 48)
		 (return-from tramp-filer-upload :exists))
	       (tramp-filer-check-code vec code output)
	       output))
	   (chunk (s)
	     (setf (fill-pointer buffer) 0)
	     (read-into buffer s nil nil)
	     (si:base64-encode buffer)))
      (with-open-file (s from :direction :input :encoding :binary)
	(if (<= size *tramp-filer-chunk-size*)
	    ;; 小さいファイルは 1 回で書き込む
	    (run (concat *tramp-filer-check-target-script*
			 "base64 -d > \"$1\"" (tramp-filer-here-document (chunk s))
			 *tramp-filer-finish-script*)
		 (list* path force finish))
	  ;; 大きいファイルは、一時ファイルに分けて送ってから書き込む
	  (let ((tmp (string-right-trim
		      '(#\LFD)
		      (run (concat *tramp-filer-check-target-script*
				   "umask 077; mktemp \"${TMPDIR:-/tmp}/xyzzy.XXXXXX\"")
			   (list path force))))
		(done 0))
	    (unwind-protect
		(progn
		  (while (< done size)
		    (let ((data (chunk s)))
		      (when (zerop (length buffer))
			(error "~A~%読み込み中にファイルの大きさが変わりました" from))
		      (run (concat "base64 -d >> \"$1\"" (tramp-filer-here-document data))
			   (list tmp))
		      (incf done (length buffer))
		      (tramp-filer-progress from to done size)))
		  (run (concat *tramp-filer-check-target-script*
			       "cat < \"$6\" > \"$1\" || { [ -n \"$new\" ] && rm -f -- \"$1\"; exit 1; }\n"
			       *tramp-filer-finish-script*)
		       (append (list path force) finish (list tmp))))
	      ;; C-g で中断すると接続が閉じているので、覚えているパスワードか鍵だけで
	      ;; 接続し直して消す
	      (let ((*tramp-no-prompt* t)
		    (*tramp-connection-timeout* 10))
		(declare (special *tramp-no-prompt* *tramp-connection-timeout*))
		(ignore-errors
		 (tramp-send-command vec "rm -f -- \"$1\"" (list tmp)))))))))
    :ok))

;;; パーミッション

(defvar *tramp-filer-mode-bits*
  '((ur "u" "r" #o400) (uw "u" "w" #o200) (ux "u" "x" #o100)
    (gr "g" "r" #o040) (gw "g" "w" #o020) (gx "g" "x" #o010)
    (or "o" "r" #o004) (ow "o" "w" #o002) (ox "o" "x" #o001)))

(defvar *tramp-filer-mode-dialog-template*
  '(dialog 0 0 235 119
    (:caption "パーミッションの変更")
    (:font 9 "MS UI Gothic")
    (:control
     (:button nil "所有者" #x50000007 7 7 50 58)
     (:button ur "読み取り" #x50010006 13 19 42 10)
     (:button uw "書き込み" #x50010006 13 33 42 10)
     (:button ux "実行" #x50010006 13 47 42 10)
     (:button nil "グループ" #x50000007 62 7 50 58)
     (:button gr "読み取り" #x50010006 68 19 42 10)
     (:button gw "書き込み" #x50010006 68 33 42 10)
     (:button gx "実行" #x50010006 68 47 42 10)
     (:button nil "その他" #x50000007 117 7 50 58)
     (:button or "読み取り" #x50010006 123 19 42 10)
     (:button ow "書き込み" #x50010006 123 33 42 10)
     (:button ox "実行" #x50010006 123 47 42 10)
     (:static nil "8進数で指定(&O):" #x50020000 7 74 60 8)
     (:edit octal nil #x50810080 68 71 44 14)
     (:static nil "(入力すると上の指定は使わない)" #x50020000 117 74 112 8)
     (:button subdir "ディレクトリの中も変更する(&D)" #x50010003 7 91 160 10)
     (:static nil "(付ける実行の権限は、ディレクトリと実行できるファイルだけ)"
      #x50020000 17 103 212 8)
     (:button IDOK "OK" #x50010001 178 7 50 14)
     (:button IDCANCEL "キャンセル" #x50010000 178 24 50 14))))

(defun tramp-filer-mode-string (data recursive)
  "ダイアログの結果 DATA を chmod に渡す文字列にする。変えないところは含めない。"
  (format nil "~{~A~^,~}"
	  (mapcan #'(lambda (x)
		      (let ((value (cdr (assoc (car x) data))))
			(if (eq value :disable)
			    nil
			  (list (concat (second x) (if value "+" "-")
					(if (and value recursive (string= (third x) "x"))
					    "X" (third x)))))))
		  *tramp-filer-mode-bits*)))

(defun tramp-filer-read-mode (stats)
  "パーミッションをダイアログで聞いて、chmod に渡す文字列と、ディレクトリの中も
変更するかどうかを返す。"
  (let ((and (reduce #'logand (mapcar #'tramp-file-mode stats)))
	(ior (reduce #'logior (mapcar #'tramp-file-mode stats))))
    (multiple-value-bind (result data)
	(dialog-box *tramp-filer-mode-dialog-template*
		    (append
		     (mapcar #'(lambda (x)
				 (cons (car x)
				       (cond ((logtest and (fourth x)) t)
					     ((logtest ior (fourth x)) :disable)
					     (t nil))))
			     *tramp-filer-mode-bits*)
		     (if (cdr stats) nil
		       (list (cons 'octal ""))))
		    (if (some #'tramp-file-directory-p stats) nil
		      '((subdir :disable :disable))))
      (when result
	(let ((octal (string-trim " " (or (cdr (assoc 'octal data)) "")))
	      (recursive (cdr (assoc 'subdir data))))
	  (cond ((string= octal "")
		 (values (tramp-filer-mode-string data recursive) recursive))
		((string-match "^[0-7][0-7][0-7][0-7]?$" octal)
		 (values octal recursive))
		(t
		 (error "~A~%8進数の3桁か4桁で指定してください" octal))))))))

(defun tramp-filer-modify-mode (files)
  (let ((stats (long-operation (mapcar #'tramp-filer-stat files))))
    (multiple-value-bind (mode recursive)
	(tramp-filer-read-mode stats)
      (when (and mode (string/= mode ""))
	(long-operation
	  (with-tramp-filer-operation ((car files))
	    (mapc #'(lambda (file stat)
		    (message "~A..." file)
		    (tramp-filer-retry
		     #'(lambda ()
			 (tramp-filer-chmod file mode
					    (and recursive (tramp-file-directory-p stat)))
			 t)))
		files stats)))
	t))))
