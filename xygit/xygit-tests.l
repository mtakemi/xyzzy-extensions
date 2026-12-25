;;; -*- Mode: Lisp; Package: user; Encoding: utf-8 -*-
;;;
;;; Copyright (C) 2026 m.takemi
;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; xygit.l のテスト。実際の git で、一時フォルダにリポジトリを作って確かめる。
;;;
;;; 1 つ上のフォルダで、次のように実行する。
;;;   run-tests.bat xygit\xygit-tests.l

;; tramp は、WSL とリモートのテストだけで使う。なければ、そのテストは飛ばす
(let ((tramp (merge-pathnames "../tramp/tramp-init.l" (directory-namestring *load-pathname*))))
  (when (file-exist-p tramp)
    (load tramp)))
(load (merge-pathnames "xygit.l" (directory-namestring *load-pathname*)))

(defmacro deftest-with-tramp (name args &body body)
  "tramp の関数を使うテスト。tramp がなければ何もしない。"
  (when (ed::modulep "tramp-init")
    `(progn
       (ed::xygit-require-tramp)
       (deftest ,name ,args ,@body))))

(defvar *xygit-tests-dir* nil)

(defun xygit-tests--git (&rest args)
  "テスト用のリポジトリで git を実行し、出力を文字列で返す。失敗したらエラー。"
  (multiple-value-bind (code out err)
      (ed::xygit-run (ed::make-xygit-repo :kind :local :root *xygit-tests-dir*) args)
    (unless (eql code 0)
      (error "git ~S: ~A" args err))
    (string-right-trim "\n" (ed::xygit-decode out))))

(defun xygit-tests--path (name)
  (concat *xygit-tests-dir* "/" name))

(defun xygit-tests--write (name text &optional (encoding *encoding-utf8n*))
  (ed::xygit-write-bytes (xygit-tests--path name)
			 (if (eq encoding :bytes) text
			   (let ((s (convert-encoding-from-internal encoding text)))
			     (with-output-to-string (o)
			       (dotimes (i (length s))
				 (let ((code (char-code (char s i))))
				   (when (> code 255) (write-char (code-char (ash code -8)) o))
				   (write-char (code-char (logand code 255)) o))))))))

(defun xygit-tests--read (name)
  (ed::xygit-read-bytes (xygit-tests--path name)))

(defun xygit-tests--delete-tree (dir)
  (dolist (f (directory dir :absolute t :recursive t :file-only t))
    (delete-file f :if-access-denied :force))
  (dolist (d (sort (directory dir :absolute t :recursive t :directory-only t) #'> :key #'length))
    (delete-directory d))
  (delete-directory dir))

(defmacro with-xygit-tests-repo ((&key (yes t) read ref keys) &body body)
  "一時リポジトリで BODY を実行する。YES は確認の答え、READ は read-string の答えのリスト、
REF は completing-read の答えのリスト、KEYS はメニューで押すキーのリスト。"
  `(let ((*xygit-tests-dir* (string-right-trim "/" (make-temp-file-name nil nil nil t)))
	 (*xygit-save-buffers* nil)
	 (reads ,read) (refs ,ref) (keys ,keys)
	 (buffers (buffer-list)))
     (unwind-protect
	 (save-window-excursion
	   (with-fake-functions
	       ((yes-or-no-p (&rest args) ,yes)
		(read-string (&rest args) (pop reads))
		(completing-read (&rest args) (pop refs))
		(ed::xygit-read-key () (pop keys))
		(ding () nil))
	     (xygit-tests--git "init" "-q" "-b" "main")
	     (dolist (x '(("user.name" "T") ("user.email" "t@example.com")
			  ("core.autocrlf" "false") ("commit.gpgsign" "false")))
	       (apply #'xygit-tests--git "config" x))
	     ,@body))
       (dolist (b (buffer-list))
	 (unless (member b buffers)
	   (set-buffer b)
	   (setq buffer-read-only nil)
	   (set-buffer-modified-p nil)
	   (delete-buffer b)))
       (xygit-tests--delete-tree *xygit-tests-dir*))))

(defun xygit-tests--commit (text &rest files)
  "FILES ((名前 内容) ...) を書いてコミットする。"
  (dolist (f files)
    (apply #'xygit-tests--write f))
  (xygit-tests--git "add" "-A")
  (xygit-tests--git "commit" "-q" "-m" text))

(defun xygit-tests--open ()
  (set-buffer (create-new-buffer "*xygit-tests*"))
  (set-default-directory *xygit-tests-dir*)
  (xygit-status))

(defun xygit-tests--goto (string)
  "画面の STRING のある行へ移る。"
  (goto-char (point-min))
  (unless (scan-buffer string)
    (error "~A がありません~%~A" string (buffer-substring (point-min) (point-max))))
  (goto-bol))

(defun xygit-tests--select (from to)
  "FROM のある行から TO のある行までを選ぶ。"
  (xygit-tests--goto from)
  (start-selection 2 t (point))
  (scan-buffer to)
  (goto-eol)
  (forward-char 1))

(defun xygit-tests--wait ()
  "動いている git が終わるまで待つ。"
  (dotimes (i 200)
    (unless ed::*xygit-running* (return))
    (sleep-for 0.05)
    (do-events)))

(defun xygit-tests--wait-for-file (name)
  "リポジトリに NAME のファイルができるまで待つ。10 秒たってもできなければエラー。"
  (dotimes (i 200 (error "~A ができません" name))
    (when (file-exist-p (xygit-tests--path name)) (return))
    (sleep-for 0.05)
    (do-events)))

(defun xygit-tests--numbers (from to &rest changes)
  "FROM から TO までの数を 1 行ずつ書いた文字列。CHANGES ((番号 文字列) ...) の行は置き換える。"
  (with-output-to-string (o)
    (do ((i from (1+ i))) ((> i to))
      (let ((c (assoc i changes)))
	(if c (princ (cadr c) o) (format o "~D~%" i))))))

(defun xygit-tests--view ()
  (buffer-substring (point-min) (point-max)))

;;; 解析

(deftest xygit-parse-status ()
  (let* ((nul (string (code-char 0)))
	 (s (ed::xygit-parse-status
	     (concat "# branch.oid abc" nul "# branch.head main" nul "# branch.upstream origin/main" nul
		     "# branch.ab +2 -1" nul
		     "1 .M N... 100644 100644 100644 a a b c.txt" nul
		     "2 RM N... 100644 100644 100644 a a R100 new name" nul "old name" nul
		     "u UU N... 1 1 1 1 a a a con flict" nul "? un tracked/" nul))))
    (values (list (ed::xygit-status-head s) (ed::xygit-status-oid s) (ed::xygit-status-upstream s)
		  (ed::xygit-status-ahead s) (ed::xygit-status-behind s))
	    (mapcar #'(lambda (e) (list (ed::xygit-entry-area e) (ed::xygit-entry-code e)
					(ed::xygit-entry-path e) (ed::xygit-entry-orig e)))
		    (ed::xygit-status-entries s))))
  => ("main" "abc" "origin/main" 2 1)
  => ((:unstaged "M" "b c.txt" nil) (:staged "R" "new name" "old name") (:unstaged "M" "new name" nil)
      (:unmerged "UU" "con flict" nil) (:untracked "?" "un tracked/" nil)))

(deftest xygit-unquote ()
  (mapcar #'ed::xygit-unquote '("a/b" "\"a/x\\ty\"" "\"a/q\\\"\\\\z\"" "\"a/\\343\\201\\202\""))
  => ("a/b" "a/x	y" "a/q\"\\z" "a/\X00E3\X0081\X0082"))

(deftest xygit-content-encoding ()
  (mapcar #'(lambda (e) (let ((s (convert-encoding-from-internal e "日本語のテキストです。")))
			  (char-encoding-name
			   (ed::xygit-content-encoding
			    (with-output-to-string (o)
			      (dotimes (i (length s))
				(let ((c (char-code (char s i))))
				  (when (> c 255) (write-char (code-char (ash c -8)) o))
				  (write-char (code-char (logand c 255)) o))))))))
	  (list *encoding-utf8n* *encoding-sjis* *encoding-euc-jp*))
  => ("utf8n" "sjis" "euc-jp"))

(deftest-with-tramp xygit-prefetch ()
  "まとめて実行した結果を分ける。途中で切れていたら、受け取れたところまで使う"
  (let ((repo (ed::make-xygit-repo :kind :remote :root "/r"))
	(output (concat "0 6 0\na\n1 2\n" "128 0 5\nfatal" "0 3 0\nab\n")))
    (with-fake-functions
	((ed::xygit-prefetch-output (repo script) output))
      (values (ed::xygit-prefetch repo '(("a") ("b") ("c")))
	    (progn (setq output (subseq output 0 (- (length output) 1)))
		      (length (ed::xygit-prefetch repo (quote (("a") ("b") ("c"))))))
	      (progn (setq output nil) (ed::xygit-prefetch repo (quote (("a"))))))))
  => ((("a") 0 "a\n1 2\n" "") (("b") 128 "" "fatal") (("c") 0 "ab\n" "")) 
  => 2 => nil)

;;; 状態の画面

(deftest xygit-status-of-empty-repo ()
  (with-xygit-tests-repo ()
    (xygit-tests--write "a.txt" "a\n")
    (xygit-tests--open)
    (let ((a (and (string-match "まだコミットがありません" (xygit-tests--view)) t)))
      (xygit-tests--goto "a.txt")
      (ed::xygit-stage)
      (let ((b (xygit-tests--git "status" "--short")))
	(xygit-tests--goto "a.txt")
	(ed::xygit-unstage)
	(list a b (xygit-tests--git "status" "--short")))))
  => (t "A  a.txt" "?? a.txt"))

(deftest xygit-quit-key ()
  "q で、status は残したまま元のバッファに戻り、ほかの画面は消して status に戻る"
  (with-xygit-tests-repo ()
    (xygit-tests--commit "1" '("a" "a\n"))
    (xygit-tests--open)
    (let ((origin (find-buffer "*xygit-tests*"))
	  (status (selected-buffer))
	  (quit (lookup-keymap ed::*xygit-mode-map* #\q))
	  log r)
      (ed::xygit-show-log ed::xygit-repo "log" '("HEAD"))
      (setq log (selected-buffer))
      (funcall quit)
      (push (list (eq (selected-buffer) status) (deleted-buffer-p log)) r)
      ;; 直前に見ていたバッファの順は、refresh-screen に nil でも t でもない値を
      ;; 渡して描き直したときに決まる
      (set-buffer origin)
      (refresh-screen 0)
      (set-buffer status)
      (refresh-screen 0)
      (funcall quit)
      (push (list (eq (selected-buffer) origin) (deleted-buffer-p status)) r)
      (nreverse r)))
  => ((t t) (t nil)))

(deftest xygit-stage-files-with-strange-names ()
  "空白・日本語・- で始まる名前・パターンの文字があっても、そのファイルだけを扱う"
  (with-xygit-tests-repo ()
    (dolist (n '("sp ace.txt" "-dash.txt" "日本語.txt" "[a].txt" "a.txt"))
      (xygit-tests--write n "x\n"))
    (xygit-tests--open)
    (let ((r nil))
      (dolist (n '("sp ace.txt" "-dash.txt" "日本語.txt" "[a].txt"))
	(xygit-tests--goto n)
	(ed::xygit-stage)
	(push (xygit-tests--git "diff" "--cached" "--name-only") r))
      (nreverse r)))
  => ("sp ace.txt" "-dash.txt
sp ace.txt" "-dash.txt
sp ace.txt
日本語.txt" "-dash.txt
[a].txt
sp ace.txt
日本語.txt"))

(deftest xygit-stage-section-and-selection ()
  (with-xygit-tests-repo ()
    (xygit-tests--commit "1" '("a" "a\n") '("b" "b\n") '("c" "c\n") '("d" "d\n"))
    (dolist (n '("a" "b" "c")) (xygit-tests--write n "x\n"))
    (delete-file (xygit-tests--path "d"))
    (xygit-tests--open)
    (let ((r nil))
      (flet ((note () (push (xygit-tests--git "diff" "--cached" "--name-status") r)))
	(xygit-tests--goto "ステージしていない変更")
	(ed::xygit-stage) (note)
	(ed::xygit-unstage-all) (note)
	(xygit-tests--select "変更 b" "変更 c")
	(ed::xygit-stage) (note)
	(ed::xygit-stage-all) (note)
	(xygit-tests--goto "ステージした変更")
	(ed::xygit-unstage) (note))
      (nreverse r)))
  => ("M	a
M	b
M	c
D	d" "" "M	b
M	c" "M	a
M	b
M	c
D	d" ""))

;;; 差分

(deftest xygit-stage-hunk ()
  "開いた差分のうち、カーソルのある 1 つだけをステージし、外す"
  (with-xygit-tests-repo ()
    (xygit-tests--commit "1" (list "a" (xygit-tests--numbers 1 40)))
    (xygit-tests--write "a" (xygit-tests--numbers 1 40 '(3 "three\n") '(35 "x\ny\n")))
    (xygit-tests--open)
    (xygit-tests--goto "変更 a")
    (ed::xygit-toggle)
    (xygit-tests--goto "+x")
    (ed::xygit-stage)
    (let ((staged (xygit-tests--git "show" ":a")))
      (xygit-tests--goto "ステージした変更")
      (ed::xygit-next-item)
      (ed::xygit-toggle)
      (xygit-tests--goto "@@")
      (scan-buffer "+x")
      (values (string= staged (string-right-trim "\n" (xygit-tests--numbers 1 40 '(35 "x\ny\n"))))
	      (progn (goto-char (point-max)) (scan-buffer "@@" :reverse t)
		     (ed::xygit-item-area (ed::xygit-current-item)))
	      (progn (ed::xygit-unstage) (xygit-tests--git "diff" "--cached" "--stat"))
	      (string= (xygit-tests--read "a") (xygit-tests--numbers 1 40 '(3 "three\n") '(35 "x\ny\n"))))))
  => t => :staged => "" => t)

(deftest xygit-stage-lines ()
  "差分の中で選んだ行だけをステージし、選んだ行だけを外す"
  (with-xygit-tests-repo ()
    (xygit-tests--commit "1" (list "a" (xygit-tests--numbers 1 9)))
    (xygit-tests--write "a" (xygit-tests--numbers 1 9 '(4 "four\n") '(5 "five\nadd1\nadd2\n")))
    (xygit-tests--open)
    (xygit-tests--goto "変更 a")
    (ed::xygit-toggle)
    (xygit-tests--select "+add1" "+add1")
    (ed::xygit-stage)
    (let ((one (xygit-tests--git "show" ":a")))
      (xygit-tests--select "-4" "-4")
      (ed::xygit-stage)
      (let ((two (xygit-tests--git "show" ":a")))
	(xygit-tests--goto "ステージした変更")
	(ed::xygit-next-item)
	(ed::xygit-toggle)
	(goto-char (point-max))
	(scan-buffer "+add1" :reverse t)
	(goto-bol)
	(start-selection 2 t (point))
	(goto-eol) (forward-char 1)
	(ed::xygit-unstage)
	(list one two (xygit-tests--git "show" ":a")
	      (string= (xygit-tests--read "a")
		       (xygit-tests--numbers 1 9 '(4 "four\n") '(5 "five\nadd1\nadd2\n")))))))
  => ("1
2
3
4
5
add1
6
7
8
9" "1
2
3
5
add1
6
7
8
9" "1
2
3
5
6
7
8
9" t))

(deftest xygit-unstage-lines-of-new-file ()
  "追加したファイルの一部の行だけを、ステージから外す"
  (with-xygit-tests-repo ()
    (xygit-tests--commit "1" '("z" "z\n"))
    (xygit-tests--write "新 規" "one\ntwo\nthree\n")
    (xygit-tests--open)
    (xygit-tests--goto "新 規")
    (ed::xygit-stage)
    (xygit-tests--goto "追加 新 規")
    (ed::xygit-toggle)
    (xygit-tests--select "+two" "+two")
    (ed::xygit-unstage)
    (list (xygit-tests--git "show" ":新 規") (xygit-tests--git "status" "--short" "-z")))
  => ("one
three" "AM 新 規\X0000"))

(deftest xygit-keeps-bytes-of-sjis-file ()
  "Shift_JIS・CRLF・最後に改行のないファイルでも、文字化けさせずに表示し、壊さずに適用する"
  (with-xygit-tests-repo ()
    (xygit-tests--write "s.txt" "一行目\r\n二行目\r\n三行目" *encoding-sjis*)
    (xygit-tests--git "add" "-A") (xygit-tests--git "commit" "-qm" "1")
    (xygit-tests--write "s.txt" "変更した表示\r\n二行目\r\n三行目の能力" *encoding-sjis*)
    (let ((after (xygit-tests--read "s.txt")))
      (xygit-tests--open)
      (xygit-tests--goto "s.txt")
      (ed::xygit-toggle)
      (let ((shown (and (string-match "\\+変更した表示\n" (xygit-tests--view))
			(string-match "\\+三行目の能力\n" (xygit-tests--view)) t)))
	(xygit-tests--goto "+変更した表示")
	(ed::xygit-stage)
	(multiple-value-bind (code out)
	    (ed::xygit-run ed::xygit-repo '("show" ":s.txt"))
	  (list shown (string= out after) (string= (xygit-tests--read "s.txt") after)
		(xygit-tests--git "status" "--short"))))))
  => (t t t "M  s.txt"))

;;; 捨てる

(deftest xygit-discard-with-backup ()
  "変更を捨てる前に控えを作り、そこから戻せる"
  (with-xygit-tests-repo ()
    (xygit-tests--commit "1" '("a" "a\n") '("b" "b\n"))
    (xygit-tests--write "a" "大事な変更\n")
    (xygit-tests--write "b" "x\n")
    (xygit-tests--open)
    (let ((modified (xygit-tests--read "a")))
      (xygit-tests--goto "変更 a")
      (ed::xygit-discard)
      (let ((discarded (list (xygit-tests--read "a") (xygit-tests--read "b")))
	    (hash (save-excursion
		    (set-buffer ed::*xygit-process-buffer*)
		    (goto-char (point-max))
		    (scan-buffer "git stash apply \\([0-9a-f]+\\)" :regexp t :reverse t)
		    (match-string 1))))
	(xygit-tests--git "checkout" "b")
	(xygit-tests--git "stash" "apply" hash)
	(list discarded (string= (xygit-tests--read "a") modified) (xygit-tests--git "stash" "list")))))
  => (("a
" "x
") t ""))

(deftest xygit-discard-declined ()
  (with-xygit-tests-repo (:yes nil)
    (xygit-tests--commit "1" '("a" "a\n"))
    (xygit-tests--write "a" "x\n")
    (xygit-tests--open)
    (xygit-tests--goto "変更 a")
    (list (handler-case (ed::xygit-discard) (quit () :quit)) (xygit-tests--read "a")))
  => (:quit "x
"))

(deftest xygit-discard-hunk-and-staged ()
  "差分の 1 つだけを捨てる。ステージした変更は捨てない"
  (with-xygit-tests-repo ()
    (xygit-tests--commit "1" (list "a" (xygit-tests--numbers 1 40)))
    (xygit-tests--write "a" (xygit-tests--numbers 1 40 '(3 "three\n") '(35 "x\n")))
    (xygit-tests--open)
    (xygit-tests--goto "変更 a")
    (ed::xygit-toggle)
    (xygit-tests--goto "+x")
    (ed::xygit-discard)
    (let ((ok (string= (xygit-tests--read "a") (xygit-tests--numbers 1 40 '(3 "three\n")))))
      (ed::xygit-stage-all)
      (xygit-tests--goto "変更 a")
      (list ok (handler-case (ed::xygit-discard) (error () :error))
	    (xygit-tests--git "status" "--short"))))
  => (t :error "M  a"))

(deftest xygit-discard-without-backup ()
  "控えを作れないときは、確認で「いいえ」なら捨てない"
  (with-xygit-tests-repo ()
    (xygit-tests--commit "1" '("a" "a\n"))
    (xygit-tests--write "a" "x\n")
    (xygit-tests--git "config" "user.name" "")
    (xygit-tests--git "config" "user.useConfigOnly" "true")
    (xygit-tests--open)
    (xygit-tests--goto "変更 a")
    (let ((asked nil))
      (with-fake-functions
	  ((yes-or-no-p (fmt &rest args)
	     (push fmt asked)
	     (not (string-match "控えを作れません" fmt))))
	(list (handler-case (ed::xygit-discard) (quit () :quit))
	      (length asked) (xygit-tests--read "a")))))
  => (:quit 2 "x\n"))

;;; Shift_JIS にない名前

(defmacro with-xygit-tests-unicode-file ((name) &body body)
  "変更した a と、sub に、追跡していない ..<U+7BD2>victim.txt (NAME) がある状態で BODY を
実行する。NAME を普通の関数に渡すと、追跡している tvictim.txt を指してしまう。"
  `(with-xygit-tests-repo ()
     (create-directory (xygit-tests--path "sub"))
     (xygit-tests--commit "1" '("a" "a\n") '("sub/k" "k\n") '("tvictim.txt" "v\n"))
     (xygit-tests--write "a" "x\n")
     (xygit-tests--write "tmp" "u\n")
     (let* ((,name (concat "sub/.." (string (unicode-char #x7bd2)) "victim.txt"))
	    (path (xygit-tests--path ,name)))
       (si:unicode-move-file (xygit-tests--path "tmp") path)
       (unwind-protect
	   (progn ,@body)
	 ;; 普通の関数では消せないので、Shift_JIS の名前に戻しておく
	 (si:unicode-move-file path (xygit-tests--path "tmp"))))))

(defun xygit-tests--unicode-error (fn)
  "FN が Shift_JIS にない名前のエラーになれば t を返す。"
  (handler-case (progn (funcall fn) nil)
    (error (c) (and (string-match "Shift_JIS にない文字" (si:*condition-string c)) t))))

(deftest xygit-discard-unicode-name ()
  "追跡していないファイルの名前が Shift_JIS になければ、確認もせずにやめて、何も変えない"
  (with-xygit-tests-unicode-file (name)
    (let ((asked 0) (recycled nil) (delete (symbol-function 'delete-file)))
      (xygit-tests--open)
      (with-fake-functions
	  ((yes-or-no-p (&rest args) (incf asked) t)
	   (delete-file (file &rest keys)
	     (if (member :recycle keys)
		 (push file recycled)
	       (apply delete file keys))))
	(xygit-tests--select "victim.txt" "変更 a")
	(list (xygit-tests--unicode-error #'ed::xygit-discard)
	      (xygit-tests--unicode-error
	       #'(lambda () (ed::xygit-delete-untracked ed::xygit-repo (list "tvictim.txt" name))))
	      asked recycled
	      (xygit-tests--read "a") (xygit-tests--read "tvictim.txt")
	      (and (si:unicode-file-information path) t)))))
  => (t t 0 nil "x\n" "v\n" t))

(deftest xygit-visit-unicode-name ()
  "Shift_JIS にない名前のファイルは、別のファイルを開かずにエラーにする"
  (with-xygit-tests-unicode-file (name)
    (xygit-tests--open)
    (xygit-tests--goto "victim.txt")
    (xygit-tests--unicode-error #'ed::xygit-visit))
  => t)

(deftest-with-tramp xygit-check-file-names ()
  "手元と WSL の名前だけを調べる。リモートは tramp が扱える"
  (let ((name (string (unicode-char #x7bd2))))
    (mapcar #'(lambda (repo)
		(list (xygit-tests--unicode-error
		       #'(lambda () (ed::xygit-check-file-names repo (list "日本.txt" "ソ"))))
		      (xygit-tests--unicode-error
		       #'(lambda () (ed::xygit-check-file-names repo (list "a" name))))))
	    (list (ed::make-xygit-repo :kind :local :root "C:/r")
		  (ed::make-xygit-repo :kind :wsl :root "/r"
				       :vec (ed::tramp-wsl-vec "//wsl.localhost/Ubuntu/r/"))
		  (ed::make-xygit-repo :kind :remote :root "/r"
				       :vec (ed::tramp-dissect-file-name "/ssh:h:/r/")))))
  => ((nil t) (nil t) (nil nil)))

(deftest xygit-untracked-warning ()
  (let ((local (ed::make-xygit-repo :kind :local)) (remote (ed::make-xygit-repo :kind :remote)))
    (mapcar #'(lambda (x) (and x (if (string-match "戻せません" x) :lost :recycled)))
	    (list (ed::xygit-untracked-warning local nil)
		  (ed::xygit-untracked-warning local '("a"))
		  (ed::xygit-untracked-warning local '("a" "d/"))
		  (ed::xygit-untracked-warning remote '("a")))))
  => (nil :recycled :lost :lost))

;;; コミット

(deftest xygit-commit ()
  "# で始まる行や日本語を含むメッセージを、そのままコミットする"
  (with-xygit-tests-repo ()
    (xygit-tests--commit "1" '("a" "a\n"))
    (xygit-tests--write "a" "b\n")
    (xygit-tests--open)
    (ed::xygit-stage-all)
    (ed::xygit-commit-start ed::xygit-repo)
    (goto-char (point-min))
    (insert "日本語の件名 \"引用\"\n\n#123 を直す  \n本文 -x\n\n")
    (ed::xygit-commit-finish)
    (xygit-tests--wait)
    (list (xygit-tests--git "log" "-1" "--format=%B") (xygit-tests--git "status" "--short")
	  (count-if #'(lambda (b) (string-match "xygit-message" (buffer-name b))) (buffer-list))))
  => ("日本語の件名 \"引用\"

#123 を直す
本文 -x" "" 0))

(deftest xygit-commit-empty-message-and-failure ()
  "空のメッセージではコミットしない。フックで失敗したら、メッセージを残す"
  (with-xygit-tests-repo ()
    (xygit-tests--commit "1" '("a" "a\n"))
    (xygit-tests--write "a" "b\n")
    (xygit-tests--write ".git/hooks/pre-commit" "#!/bin/sh
echo 'hook says no' >&2
exit 1
")
    (xygit-tests--open)
    (ed::xygit-stage-all)
    (ed::xygit-commit-start ed::xygit-repo)
    (let ((buffer (selected-buffer))
	  (empty (handler-case (ed::xygit-commit-finish) (error () :error))))
      (goto-char (point-min))
      (insert "message")
      (ed::xygit-commit-finish)
      (xygit-tests--wait)
      (list empty (deleted-buffer-p buffer)
	    (save-excursion (set-buffer buffer) (ed::xygit-commit-message-text))
	    (xygit-tests--git "log" "--format=%s")
	    (save-excursion (set-buffer ed::*xygit-process-buffer*)
			    (and (string-match "hook says no" (xygit-tests--view)) t)))))
  => (:error nil "message
" "1" t))

(deftest xygit-commit-amend-and-extend ()
  (with-xygit-tests-repo ()
    (xygit-tests--commit "元のメッセージ" '("a" "a\n"))
    (xygit-tests--write "b" "b\n")
    (xygit-tests--git "add" "b")
    (xygit-tests--open)
    (ed::xygit-commit-extend ed::xygit-repo)
    (xygit-tests--wait)
    (let ((extended (xygit-tests--git "log" "--format=%s" "--name-only"))
	  (repo (save-excursion (set-buffer (ed::xygit-status-buffer
					     (ed::make-xygit-repo :kind :local :root *xygit-tests-dir*)))
				ed::xygit-repo)))
      (ed::xygit-commit-amend repo '("--amend" "--only"))
      (goto-char (point-min))
      (insert "新しい")
      (ed::xygit-commit-finish)
      (xygit-tests--wait)
      (list extended (xygit-tests--git "log" "--format=%s"))))
  => ("元のメッセージ

a
b" "新しい元のメッセージ"))

(deftest xygit-commit-all-when-nothing-staged ()
  (with-xygit-tests-repo ()
    (xygit-tests--commit "1" '("a" "a\n"))
    (xygit-tests--write "a" "b\n")
    (xygit-tests--write "new" "n\n")
    (xygit-tests--open)
    (ed::xygit-commit-start ed::xygit-repo)
    (goto-char (point-min))
    (insert "2")
    (ed::xygit-commit-finish)
    (xygit-tests--wait)
    (list (xygit-tests--git "log" "--format=%s") (xygit-tests--git "status" "--short")))
  => ("2
1" "?? new"))

;;; 質問と中止

(defun xygit-tests--job (alias &optional cancel-after)
  "シェルのコマンド ALIAS を git の別名として実行し、終わるまで待って (成功したか 出力) を返す。
CANCEL-AFTER 秒たったら中止する。"
  (xygit-tests--git "config" "alias.xt" (concat "!" alias))
  (let ((result nil)
	(start (get-internal-real-time)))
    (ed::xygit-start (ed::make-xygit-repo :kind :local :root *xygit-tests-dir*) '("xt")
		     #'(lambda (ok text) (setq result (list ok text))))
    (dotimes (i 200)
      (when result (return))
      (sleep-for 0.05)
      (do-events)
      (when (and cancel-after ed::*xygit-running*
		 (> (- (get-internal-real-time) start)
		    (* cancel-after internal-time-units-per-second)))
	(setq cancel-after nil)
	(ed::xygit-cancel-job (car ed::*xygit-running*))))
    (or result :timeout)))

(defmacro with-xygit-tests-answers (answers &body body)
  "BODY の実行中に入力を求められたら ANSWERS を順に答える。聞かれた文面と、文字を隠すかを
asked に入れる。"
  `(let ((answers ,answers) (asked nil))
     (clear-secrets)
     (unwind-protect
	 (with-fake-functions
	     ((read-secret-string (prompt &key show caption)
		(push (list (substitute-string prompt "^[^:]*: " "") (not show)) asked)
		(or (pop answers) (quit))))
	   ,@body)
       (clear-secrets))))

(deftest xygit-askpass ()
  "記号や日本語や空白のあるパスワードが、そのまま git に渡る"
  (with-xygit-tests-repo ()
    (with-xygit-tests-answers (list "  p%PATH% ^&|<>\"'!$x\\ 日本 " "taro")
      (let ((r (xygit-tests--job "x=$(\"$GIT_ASKPASS\" 'Password for '\\''http://x'\\'': '); echo \"[$x]\"; \"$GIT_ASKPASS\" 'Username for y: '")))
	(values r (reverse asked)))))
  => (t "[  p%PATH% ^&|<>\"'!$x\\ 日本 ]\ntaro\n")
  => (("Password for 'http://x':" t) ("Username for y:" nil)))

(deftest xygit-askpass-remembers-only-good-git-passwords ()
  "成功したときだけ覚える。ssh の質問 (サーバーが文面を決められる) は覚えない"
  (with-xygit-tests-repo ()
    (with-xygit-tests-answers (list "bad" "good" "ssh1" "ssh2")
      (let ((git "x=$(\"$GIT_ASKPASS\" 'Password for x: '); echo $x; [ $x = good ]")
	    (ssh "\"$SSH_ASKPASS\" 'Password for x: '"))
	(list (car (xygit-tests--job git)) (xygit-tests--job git) (xygit-tests--job git)
	      (xygit-tests--job ssh) (xygit-tests--job ssh) (length asked)))))
  => (nil (t "good\n") (t "good\n") (t "ssh1\n") (t "ssh2\n") 4))

(deftest xygit-askpass-asked-again-in-one-command ()
  "1 回のコマンドで同じことをもう一度聞かれたら、覚えた答えは使わない"
  (with-xygit-tests-repo ()
    (with-xygit-tests-answers (list "one" "two" "three")
      (xygit-tests--job "\"$GIT_ASKPASS\" 'Password for x: '")
      (list (xygit-tests--job "\"$GIT_ASKPASS\" 'Password for x: '; \"$GIT_ASKPASS\" 'Password for x: '")
	    (length asked))))
  => ((t "one\ntwo\n") 2))

(deftest xygit-askpass-host-key ()
  (with-xygit-tests-repo (:yes t)
    (xygit-tests--job "\"$SSH_ASKPASS\" 'Are you sure (yes/no/[fingerprint])? '"))
  => (t "yes\n"))

(deftest xygit-askpass-quit ()
  "質問に C-g で答えたら、git を中止する。一時ファイルは残らない"
  (with-xygit-tests-repo ()
    (with-xygit-tests-answers nil
      (let ((r (xygit-tests--job "echo $GIT_ASKPASS; \"$GIT_ASKPASS\" 'Password for x: '")))
	(list (car r) (and (string-match "^中止しました\n\\(.*\\)/git\n" (cadr r)) t)
	      (file-exist-p (match-string 1)) ed::*xygit-running*))))
  => (nil t nil nil))

(deftest xygit-cancel-hook ()
  "コミットのフックで止まっていても中止でき、ロックが残らず、続けて使える"
  (with-xygit-tests-repo ()
    (xygit-tests--commit "1" '("a" "a\n"))
    (xygit-tests--write "a" "b\n")
    (xygit-tests--write ".git/hooks/pre-commit" "#!/bin/sh\nsleep 60\n")
    (let ((r (xygit-tests--job "git commit -a -m 2" 0.8)))
      (list (car r) (and (string-match "^中止しました" (cadr r)) t)
	    (file-exist-p (xygit-tests--path ".git/index.lock"))
	    (xygit-tests--git "log" "--format=%s")
	    (xygit-tests--git "commit" "-q" "-n" "-a" "-m" "3")
	    ed::*xygit-running*)))
  => (nil t nil "1" "" nil))

(deftest xygit-cancel-without-job ()
  (with-xygit-tests-repo ()
    (xygit-tests--open)
    (handler-case (progn (xygit-cancel) :returned) (quit () :quit)))
  => :quit)

(deftest xygit-one-job-per-repository ()
  (with-xygit-tests-repo ()
    (let ((repo (ed::make-xygit-repo :kind :local :root *xygit-tests-dir*)) (done nil))
      (xygit-tests--git "config" "alias.xt" "!touch .git/xt-started; sleep 60")
      (ed::xygit-start repo '("xt") #'(lambda (ok text) (setq done t)))
      (let ((second (handler-case (ed::xygit-start repo '("status") #'list) (error () :error))))
	;; 起動の途中で中止すると、git.exe のエラー (0xc0000142) のダイアログが出ることがある
	(xygit-tests--wait-for-file ".git/xt-started")
	(ed::xygit-cancel-job (car ed::*xygit-running*))
	(xygit-tests--wait)
	(list second done))))
  => (:error t))

;;; ブランチ・マージ・送受信など

(deftest xygit-branches ()
  (with-xygit-tests-repo (:keys '(#\c #\b #\m #\k) :read '("topic" "renamed") :ref '("HEAD" "main" "topic"))
    (xygit-tests--commit "1" '("a" "a\n"))
    (xygit-tests--open)
    (let ((r nil))
      (flet ((note () (xygit-tests--wait) (push (xygit-tests--git "branch" "--format=%(refname:short)") r)
		   (push (xygit-tests--git "symbolic-ref" "--short" "HEAD") r)))
	(ed::xygit-branch-menu) (note)
	(ed::xygit-branch-menu) (note)
	(ed::xygit-branch-menu) (note)
	(ed::xygit-branch-menu) (note))
      (nreverse r)))
  => ("main
topic" "topic" "main
topic" "main" "renamed
topic" "renamed" "renamed" "renamed"))

(deftest xygit-rejects-bad-refs ()
  "オプションと間違えられる名前は使わない"
  (mapcar #'(lambda (n) (handler-case (ed::xygit-check-ref n) (error () :error)))
	  '("main" "--force" "" "a b" nil "feature/#1-日本"))
  => ("main" :error :error :error :error "feature/#1-日本"))

(deftest xygit-push-and-pull ()
  (with-xygit-tests-repo ()
    (let ((remote (string-right-trim "/" (make-temp-file-name nil nil nil t))))
      (unwind-protect
	  (progn
	    (xygit-tests--commit "1" '("a" "a\n"))
	    (xygit-tests--git "init" "-q" "--bare" remote)
	    (xygit-tests--git "remote" "add" "origin" remote)
	    (xygit-tests--open)
	    (ed::xygit-push ed::xygit-repo)
	    (xygit-tests--wait)
	    (let ((pushed (xygit-tests--git "rev-parse" "--abbrev-ref" "@{upstream}")))
	      (xygit-tests--commit "2" '("a" "b\n"))
	      (ed::xygit-refresh)
	      (let ((ahead (and (string-match "まだ送っていないコミット (1)" (xygit-tests--view)) t)))
		(ed::xygit-push ed::xygit-repo)
		(xygit-tests--wait)
		(xygit-tests--git "reset" "-q" "--hard" "HEAD^")
		(ed::xygit-refresh)
		(let ((behind (and (string-match "まだ取り込んでいないコミット (1)" (xygit-tests--view)) t)))
		  (setq keys '(#\p))
		  (ed::xygit-pull-menu)
		  (xygit-tests--wait)
		  (list pushed ahead behind (xygit-tests--git "log" "--format=%s"))))))
	(xygit-tests--delete-tree remote))))
  => ("origin/main" t t "2
1"))

(deftest xygit-merge-conflict ()
  "競合を表示し、解決してコミットするまで"
  (with-xygit-tests-repo (:keys '(#\m) :ref '("topic"))
    (xygit-tests--commit "1" '("a" "a\n"))
    (xygit-tests--git "checkout" "-q" "-b" "topic")
    (xygit-tests--commit "t" '("a" "topic\n"))
    (xygit-tests--git "checkout" "-q" "main")
    (xygit-tests--commit "m" '("a" "main\n"))
    (xygit-tests--open)
    (ed::xygit-merge-menu)
    (xygit-tests--wait)
    (let ((view (xygit-tests--view)))
      (xygit-tests--write "a" "both\n")
      (xygit-tests--goto "競合 a")
      (ed::xygit-stage)
      (ed::xygit-commit-start ed::xygit-repo)
      (let ((text (ed::xygit-commit-message-text)))
	(ed::xygit-commit-finish)
	(xygit-tests--wait)
	(list (and (string-match "途中:     マージ" view) (string-match "競合しているファイル (1)" view) t)
	      text (xygit-tests--git "log" "--format=%s %p" "-1" "--no-abbrev-commit" "--format=%s")
	      (xygit-tests--git "status" "--short")))))
  => (t "Merge branch 'topic'
" "Merge branch 'topic'" ""))

(deftest xygit-stash ()
  (with-xygit-tests-repo (:keys '(#\u #\p) :read '("しまう"))
    (xygit-tests--commit "1" '("a" "a\n"))
    (xygit-tests--write "a" "b\n")
    (xygit-tests--write "new" "n\n")
    (xygit-tests--open)
    (ed::xygit-stash-menu)
    (xygit-tests--wait)
    (let ((s (xygit-tests--git "status" "--short"))
	  (l (xygit-tests--git "stash" "list" "--format=%gs")))
      (ed::xygit-stash-menu)
      (xygit-tests--wait)
      (list s l (xygit-tests--git "status" "--short") (xygit-tests--git "stash" "list"))))
  => ("" "On main: しまう" " M a
?? new" ""))

(deftest xygit-reset-hard-keeps-backup ()
  (with-xygit-tests-repo (:keys '(#\h) :ref '("HEAD"))
    (xygit-tests--commit "1" '("a" "a\n"))
    (xygit-tests--write "a" "x\n")
    (xygit-tests--open)
    (ed::xygit-reset-menu)
    (list (xygit-tests--read "a")
	  (save-excursion (set-buffer ed::*xygit-process-buffer*)
			  (goto-char (point-max))
			  (and (scan-buffer "捨てる前の変更の控え" :reverse t) t))))
  => ("a
" t))

(deftest xygit-cherry-pick-and-revert ()
  (with-xygit-tests-repo (:keys '(#\A #\V))
    (xygit-tests--commit "1" '("a" "a\n"))
    (xygit-tests--git "checkout" "-q" "-b" "topic")
    (xygit-tests--commit "ほしい" '("b" "b\n"))
    (xygit-tests--git "checkout" "-q" "main")
    (xygit-tests--open)
    (ed::xygit-show-log ed::xygit-repo "log" '("topic"))
    (xygit-tests--goto "ほしい")
    (ed::xygit-cherry-pick-menu)
    (xygit-tests--wait)
    (let ((picked (xygit-tests--git "log" "--format=%s")))
      (ed::xygit-show-log ed::xygit-repo "log" '("HEAD"))
      (xygit-tests--goto "ほしい")
      (ed::xygit-revert-menu)
      (xygit-tests--wait)
      (list picked (xygit-tests--git "log" "-1" "--format=%s") (xygit-tests--git "ls-files"))))
  => ("ほしい
1" "Revert \"ほしい\"" "a"))

(deftest xygit-rebase-conflict-and-abort ()
  (with-xygit-tests-repo (:keys '(#\e #\a) :ref '("main"))
    (xygit-tests--commit "1" '("a" "a\n"))
    (xygit-tests--git "checkout" "-q" "-b" "topic")
    (xygit-tests--commit "t" '("a" "topic\n"))
    (xygit-tests--git "checkout" "-q" "main")
    (xygit-tests--commit "m" '("a" "main\n"))
    (xygit-tests--git "checkout" "-q" "topic")
    (xygit-tests--open)
    (ed::xygit-rebase-menu)
    (xygit-tests--wait)
    (let ((during (and (string-match "途中:     リベース" (xygit-tests--view)) t)))
      (ed::xygit-rebase-menu)
      (xygit-tests--wait)
      (list during (xygit-tests--git "log" "--format=%s") (xygit-tests--read "a"))))
  => (t "t
1" "topic
"))

;;; ログとコミットの表示

(deftest xygit-log-and-commit-view ()
  (with-xygit-tests-repo ()
    (xygit-tests--commit "1" '("a" "a\n"))
    (xygit-tests--commit "二つ目" '("a" "b\n") '("日本.txt" "x\n"))
    (xygit-tests--open)
    (ed::xygit-log)
    (let ((log (xygit-tests--view)))
      (xygit-tests--goto "二つ目")
      (ed::xygit-visit)
      (list (length (remove-if-not #'cdr (getf ed::xygit-data :lines)))
	    (and (string-match "^\\* [0-9a-f]+ .*main 二つ目 <T>" log) t)
	    ed::xygit-view
	    (and (string-match "日本.txt  \\+1 -0\n" (xygit-tests--view)) t)
	    (and (string-match "^\\+b\n" (xygit-tests--view)) t))))
  => (0 t :commit t t))

(deftest xygit-merge-commit-view ()
  (with-xygit-tests-repo ()
    (xygit-tests--commit "1" '("a" "a\n"))
    (xygit-tests--git "checkout" "-q" "-b" "topic")
    (xygit-tests--commit "t" '("b" "b\n"))
    (xygit-tests--git "checkout" "-q" "main")
    (xygit-tests--git "merge" "-q" "--no-ff" "-m" "merged" "topic")
    (xygit-tests--open)
    (ed::xygit-show-commit ed::xygit-repo "HEAD")
    (and (string-match "1 番目の親との差分" (xygit-tests--view))
	 (string-match "^b  \\+1 -0" (xygit-tests--view)) t))
  => t)

(deftest xygit-visit-hunk-line ()
  "差分の行から、ファイルのその行を開く"
  (with-xygit-tests-repo ()
    (xygit-tests--commit "1" (list "a" (xygit-tests--numbers 1 40)))
    (xygit-tests--write "a" (xygit-tests--numbers 1 40 '(3 "three\n") '(35 "x\ny\n")))
    (xygit-tests--open)
    (xygit-tests--goto "変更 a")
    (ed::xygit-toggle)
    (xygit-tests--goto "+y")
    (ed::xygit-visit)
    (list (file-namestring (get-buffer-file-name)) (current-line-number)
	  (buffer-substring (point) (progn (goto-eol) (point)))))
  => ("a" 36 "y"))

(deftest xygit-reverts-open-files ()
  "git がファイルを変えたら、開いているバッファを読み直す。変更したバッファはそのまま"
  (with-xygit-tests-repo ()
    (xygit-tests--commit "1" '("a" "a\n") '("b" "b\n"))
    (xygit-tests--write "a" "changed\n")
    (find-file (xygit-tests--path "a"))
    (let ((a (selected-buffer)))
      (xygit-tests--open)
      (sleep-for 0.1)
      (xygit-tests--goto "変更 a")
      (ed::xygit-discard)
      (save-excursion (set-buffer a) (list (buffer-substring (point-min) (point-max)) (buffer-modified-p)))))
  => ("a
" nil))

(deftest xygit-not-a-repository ()
  (let ((dir (make-temp-file-name nil nil nil t)))
    (unwind-protect
	(save-excursion
	  (set-buffer (create-new-buffer "*xygit-tests*"))
	  (set-default-directory dir)
	  (handler-case (progn (ed::xygit-find-repo) :found)
	    (error (c) (and (string-match "Git のリポジトリではありません" (format nil "~A" c)) :error))))
      (delete-directory dir)
      (let ((b (find-buffer "*xygit-tests*"))) (and b (delete-buffer b)))))
  => :error)

(deftest xygit-answer-and-remember ()
  "git の質問の答えは、成功したときだけ覚える。間違い、中止、ssh の質問は覚えない"
  (with-xygit-tests-answers (list "bad" "good" "ssh1" "ssh2" "other")
    (let ((repo (ed::make-xygit-repo :kind :local :root "C:/r")) (ed::*xygit-running* nil))
      (flet ((run (code source text &optional cancelled)
	       (let ((job (ed::make-xygit-job :repo repo :args '("x") :cancelled cancelled
					      :callback #'(lambda (ok text) nil))))
		 (push job ed::*xygit-running*)
		 (prog1 (ed::xygit-answer job source text)
		   (ed::xygit-finish-job job code "")))))
	(list (run 1 "git" "Password for x: ")
	      (run 0 "git" "Password for x: ")
	      (run 1 "git" "Password for x: " 0)	; 中止なら、覚えたものは残す
	      (run 1 "git" "Password for x: ")		; 間違いなら忘れる
	      (secret-keys :xygit)
	      (run 0 "ssh" "Password for x: ")
	      (run 0 "ssh" "Password for x: ")
	      (run 1 "git" "Username for y: ")
	      (reverse (mapcar #'second asked))))))
  => ("bad" "good" "good" "good" nil "ssh1" "ssh2" "other" (t t t t nil)))

;;; tramp との関係

(defmacro without-xygit-tests-tramp (&body body)
  "BODY で tramp の関数が呼ばれたらエラーにする。"
  `(with-fake-functions
       ,(mapcar #'(lambda (f) `(,f (&rest args) (error "tramp が呼ばれた: ~A" ',f)))
		'(ed::xygit-require-tramp ed::tramp-send-command ed::tramp-read-line
		  ed::tramp-error-text ed::tramp-console-prompt))
     ,@body))

(deftest xygit-local-status-does-not-use-tramp ()
  (without-xygit-tests-tramp
    (with-xygit-tests-repo ()
      (xygit-tests--commit "one" '("a.txt" "1\n"))
      (xygit-tests--write "a.txt" "2\n")
      (xygit-tests--open)
      (xygit-tests--goto "変更 a.txt")
      (ed::xygit-stage)
      (list (xygit-tests--git "status" "--short")
	    (handler-case (ed::xygit-do ed::xygit-repo '("no-such-command"))
	      (error (c) (and (string-match "失敗しました" (si:*condition-string c)) t))))))
  => ("M  a.txt" t))

(deftest xygit-local-askpass-does-not-use-tramp ()
  (without-xygit-tests-tramp
    (with-xygit-tests-repo ()
      (with-xygit-tests-answers (list "pw")
	(xygit-tests--job "\"$GIT_ASKPASS\" 'Password for x: '"))))
  => (t "pw\n"))


(deftest xygit-needs-tramp-for-wsl ()
  "tramp がなければ、WSL のリポジトリでは理由の分かるエラーにする"
  (with-fake-functions
      ((ed::modulep (name) nil)
       (find-load-path (name) nil))
    (handler-case (ed::xygit-require-tramp)
      (error (c) (and (string-match "tramp が必要です" (si:*condition-string c)) t))))
  => t)

(deftest xygit-console-prompt ()
  (mapcar #'ed::xygit-console-prompt-p
	  (list "me@h's password: " "x\nEnter passphrase for key 'k': "
		"Are you sure (yes/no/[fingerprint])? " "Receiving objects: 10%" "password: \ndone"))
  => (t t t nil nil))
