;;; -*- Mode: Lisp; Package: EDITOR; Encoding: utf-8 -*-
;;;
;;; Copyright (C) 2026 m.takemi
;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; tramp-grep.l --- リモートのファイルの Grep、置換、ファイル名の検索
;;;
;;; Grep と Gresreg のダイアログで、ディレクトリがリモート (/ssh:HOST:DIR/ など) のときに
;;; lisp/grepd.l と lisp/gresregd.l が、ファイラーの「検索」で lisp/filer.l が使う。
;;;
;;; - リモートの find でファイルを探し、必ず含まれる文字列 (tramp-grep-seed) があれば、
;;;   grep で候補を絞る。残ったファイルの中身をまとめて取り寄せ、最後の検索は xyzzy で
;;;   行うので、正規表現や大文字と小文字の扱いはローカルと同じになる。
;;; - 候補を絞るところでは、見落とさないことを優先する。確実でなければ絞らない。
;;;   ただし、UTF-16 のファイルは絞り込みで外れる。
;;; - シンボリックリンクはたどらない (直接選んだものは除く)。名前に改行を含むファイルと
;;;   ディレクトリは飛ばす。
;;; - 取り寄せた中身は一時ファイルに書いて読み込み、すぐに消す。サーバーが返した名前を
;;;   ローカルのファイルの名前に使うことはない。

(provide "tramp-grep")

(require "tramp-filer")

(in-package "editor")

(export '(*tramp-grep-confirm-size*))

(defvar *tramp-grep-confirm-size* (* 20 1024 1024)
  "リモートの Grep と置換で、取り寄せるファイルの合計がこのバイト数を超えたら、続けるかを
確認する。nil なら確認しない。")

(defvar *tramp-grep-batch-size* (* 2 1024 1024)
  "1 回で取り寄せるバイト数の目安。C-g や画面の更新は、その合間に効く。")

(defvar *tramp-grep-batch-files* 200
  "1 回で取り寄せるファイルの数の上限。")

;;; 必ず含まれる文字列

(defun tramp-grep-seed-char-p (c)
  "候補を絞る文字列に使える文字なら t を返す。文字コードの変換で別の文字になることが
あるもの (記号や半角カナなど) と、大文字と小文字の区別がある全角の文字は使わない。"
  (let ((code (char-code c)))
    (if (< code 128)
	(or (<= 32 code 126) (char= c #\TAB))
      (let ((u (char-unicode c)))
	(and u
	     (or (<= #x3041 u #x3093)
		 (<= #x30a1 u #x30f6)
		 (<= #x4e00 u #x9fa0)))))))

(defun tramp-grep-longest-seed (strings)
  "STRINGS の中で、使える文字が最も長く続くところを返す。なければ nil。"
  (let ((best nil))
    (dolist (s strings)
      (let ((start 0))
	(dotimes (i (1+ (length s)))
	  (unless (and (< i (length s))
		       (tramp-grep-seed-char-p (char s i)))
	    (when (> (- i start) (length best))
	      (setq best (subseq s start i)))
	    (setq start (1+ i))))))
    best))

(defun tramp-grep-regexp-literals (regexp)
  "REGEXP に一致する文字列に必ず含まれる文字列のリストを返す。分からなければ nil。"
  (let ((literals nil)
	(run nil)
	(depth 0)
	(i 0)
	(len (length regexp)))
    (labels ((next () (and (< i len) (prog1 (char regexp i) (incf i))))
	     (end-run ()
	       (when run
		 (push (coerce (reverse run) 'string) literals)
		 (setq run nil)))
	     ;; 直前の文字は、ないかもしれない
	     (optional () (pop run) (end-run))
	     (add (c) (when (= depth 0) (push c run)))
	     (skip-class ()
	       (when (and (< i len) (char= (char regexp i) #\^))
		 (incf i))
	       (when (and (< i len) (char= (char regexp i) #\]))
		 (incf i))
	       (loop
		 (let ((c (next)))
		   (cond ((null c)
			  (return-from tramp-grep-regexp-literals nil))
			 ((char= c #\]) (return))
			 ((and (char= c #\[) (< i len) (char= (char regexp i) #\:))
			  (let ((end (string-match ":\\]" regexp i)))
			    (unless end
			      (return-from tramp-grep-regexp-literals nil))
			    (setq i (match-end 0)))))))))
      (loop
	(let ((c (next)))
	  (case c
	    ((nil) (return))
	    ((#\* #\+ #\?) (optional))
	    ((#\. #\^ #\$) (end-run))
	    (#\[ (end-run) (skip-class))
	    (#\\
	     (let ((e (next)))
	       (cond ((or (null e) (char= e #\|))
		      (return-from tramp-grep-regexp-literals nil))
		     ((char= e #\()
		      (end-run)
		      ;; \(?:...\)
		      (when (and (< (1+ i) len) (string= (subseq regexp i (+ i 2)) "?:"))
			(incf i 2))
		      (incf depth))
		     ((char= e #\))
		      (end-run)
		      (decf depth))
		     ((char= e #\{)
		      (optional)
		      (let ((end (string-match "\\\\}" regexp i)))
			(unless end
			  (return-from tramp-grep-regexp-literals nil))
			(setq i (match-end 0))))
		     ((find e "wWbB<>`'0123456789")
		      (end-run))
		     ((find e "sScC")
		      (end-run)
		      (next))
		     ((find e ".*+?[]^$\\/-\"#%&,:;=@~!")
		      (add e))
		     (t
		      (return-from tramp-grep-regexp-literals nil)))))
	    (t (add c)))))
      (end-run)
      (and (= depth 0) literals))))

(defun tramp-grep-seed (pattern regexpp)
  "PATTERN に一致する行に必ず含まれる文字列を返す。分からなければ nil。"
  (tramp-grep-longest-seed (if regexpp
			       (tramp-grep-regexp-literals pattern)
			     (list pattern))))

(defun tramp-grep-string-bytes (string encoding)
  "STRING を ENCODING にしたバイトのリストを返す。"
  (let ((bytes nil)
	(s (convert-encoding-from-internal encoding string)))
    (dotimes (i (length s))
      (let ((code (char-code (char s i))))
	(when (> code 255)
	  (push (ash code -8) bytes))
	(push (logand code 255) bytes)))
    (nreverse bytes)))

(defun tramp-grep-seed-options (seed fold)
  "リモートの grep に渡す引数の文字列を返す。日本語を含めば、よく使われる文字コードの
どれかで書かれたものを探す。"
  (let ((patterns nil))
    (if (every #'(lambda (c) (< (char-code c) 128)) seed)
	(push (map 'list #'char-code seed) patterns)
      (progn
	(dolist (encoding (list *encoding-utf8n* *encoding-sjis* *encoding-euc-jp*))
	  (pushnew (tramp-grep-string-bytes seed encoding) patterns :test #'equal))
	;; ISO-2022-JP は、途中のどこにでも切り替えの記号が入るので、文字列では探さず、
	;; 記号 (ESC $) のあるファイルをすべて候補にする
	(push (list 27 36) patterns)))
    ;; printf の書式に書くと、% の扱いがシェルによって違う
    (format nil "-lF~:[~;i~]~{ -e \"$(printf %b '~{\\0~3,'0O~}')\"~}"
	    fold patterns)))

;;; ファイルの一覧

(defun tramp-grep-masks (masks)
  "ファイル名のパターンのリスト MASKS を、find の引数にする。find では同じ意味に書けない
ものがあれば \"\" (あとで pathname-match-p で調べる)。"
  (if (every #'(lambda (m) (string-match "^[-A-Za-z0-9_.*?]*[-A-Za-z0-9_*?]$" m)) masks)
      (format nil "\\( ~{-iname ~A~^ -o ~} \\)"
	      ;; ? はバイトの数で数えることがある
	      (mapcar #'(lambda (m) (tramp-shell-quote (substitute #\* #\? m))) masks))
    ""))

(defun tramp-grep-match-p (name masks)
  "リモートの NAME のファイル名が MASKS のどれかに一致すれば t を返す。"
  (let* ((path (string-right-trim "/" name))
	 (pos (position #\/ path :from-end t))
	 (file (if pos (subseq path (1+ pos)) path)))
    (some #'(lambda (m) (pathname-match-p file m)) masks)))

(defvar *tramp-grep-find-names*
  ;; 改行を含む名前は、別のファイルの名前に見えてしまうので飛ばす
  "find . -name '*\n*' -prune -o")

(defun tramp-grep-list-script (recursive masks seed fold files)
  "ファイルの \"大きさ 名前\" の一覧を出力するスクリプトを返す。FILES が nil なら $1 の
ディレクトリから探し、nil でなければ引数のファイルだけを調べる。"
  (concat
   "if stat -c %s / >/dev/null 2>&1; then o=-c F='%s %n'; else o=-f F='%z %N'; fi\n"
   (if files
       "names () { for f do [ -f \"$f\" ] && printf '%s\\0' \"$f\"; done; }\n"
     (concat
      "cd -- \"$1\" 2>/dev/null || { [ -d \"$1\" ] && exit 45; exit 44; }\n"
      "names () { " *tramp-grep-find-names*
      (if recursive
	  (format nil " -type d \\( ~{-iname ~A~^ -o ~} \\) -prune -o"
		  (mapcar #'tramp-shell-quote *grep-ignored-directories*))
	" ! -name . -type d -prune -o")
      " -type f " (tramp-grep-masks masks) " -print0; }\n"))
   "names \"$@\" 2>/dev/null"
   (if seed
       (concat " | LC_ALL=C xargs -0 grep " (tramp-grep-seed-options seed fold)
	       " -- /dev/null 2>/dev/null | tr '\\n' '\\0'")
     "")
   " | xargs -0 stat $o \"$F\" -- 2>/dev/null\nexit 0"))

(defun tramp-grep-join (dir name)
  (concat dir (if (or (string= dir "") (string-match "/$" dir)) "" "/") name))

(defun tramp-grep-list-1 (vec script args base masks)
  "SCRIPT の出力を (名前 . 大きさ) のリストにする。BASE は一覧の名前の前に付けるパス。"
  (multiple-value-bind (code output)
      (tramp-send-command vec script args)
    (tramp-filer-check-code vec code output)
    (let ((files nil))
      (dolist (line (split-string output #\LFD))
	(when (string-match "^\\([0-9]+\\) \\(.+\\)$" line)
	  (let ((size (parse-integer (match-string 1)))
		(path (match-string 2)))
	    (when base
	      (setq path (if (string-match "^\\./" path)
			     (tramp-grep-join base (subseq path 2))
			   nil)))
	    (when (and path
		       (or (null masks) (tramp-grep-match-p path masks)))
	      (push (cons (tramp-make-file-name (tramp-vec-with-path vec path)) size)
		    files)))))
      files)))

(defun tramp-grep-modified-buffers (vec recursive masks)
  "VEC のディレクトリにあるファイルのうち、変更して保存していないバッファの名前のリストを
返す。リモートの grep では、変更した内容を調べられない。"
  (let ((dir (tramp-make-file-name (tramp-vec-with-path vec (tramp-grep-join (fifth vec) ""))))
	(names nil))
    (maphash #'(lambda (buffer info)
		 (declare (ignore info))
		 (let ((name (tramp-buffer-remote-file-name buffer)))
		   (when (and name
			      (buffer-modified-p buffer)
			      (eql (string/= dir name) (length dir)))
		     (let ((parts (split-string (subseq name (length dir)) "/")))
		       (when (and (or recursive (null (cdr parts)))
				  (tramp-grep-match-p name masks)
				  (notany #'(lambda (d)
					      (member d *grep-ignored-directories*
						      :test #'string-equal))
					  (butlast parts)))
			 (push name names))))))
	     *tramp-buffers*)
    names))

(defun tramp-grep-list (dir masks recursive seed fold)
  "検索するファイルの (名前 . 大きさ) のリストを、名前の順に返す。DIR はリモートの
ディレクトリの名前か、同じ接続の、ファイルとディレクトリ (/ で終わる) のリスト。"
  (let ((files nil)
	(plain nil)
	(vec nil))
    (dolist (name (if (consp dir) dir (list dir)))
      (setq vec (or (tramp-dissect-file-name name)
		    (error "~A~%リモートの名前ではありません" name)))
      (if (and (consp dir) (not (filer-directory-name-p name)))
	  (push name plain)
	(progn
	  (message "~A を調べています..." name)
	  (setq files (nconc files
			     (tramp-grep-list-1
			      vec (tramp-grep-list-script recursive masks seed fold nil)
			      (list (tramp-remote-path vec)) (fifth vec) masks)))
	  (dolist (n (tramp-grep-modified-buffers vec recursive masks))
	    (pushnew (cons n 0) files :key #'car :test #'string=)))))
    (when plain
      (setq files (nconc files
			 (tramp-grep-list-1
			  vec (tramp-grep-list-script nil nil seed fold t)
			  (mapcar #'(lambda (name)
				      (tramp-remote-path (tramp-dissect-file-name name)))
				  plain)
			  nil nil)))
      (dolist (n plain)
	(let ((buffer (tramp-find-buffer n)))
	  (when (and buffer (buffer-modified-p buffer))
	    (pushnew (cons n 0) files :key #'car :test #'string=)))))
    (sort files #'string< :key #'car)))

;;; 中身の取り寄せ

(defvar *tramp-grep-fetch-script*
  (concat
   "send () {\n"
   "  for f do\n"
   "    echo XYZZY-FILE\n"
   "    if [ -f \"$f\" ] && [ -r \"$f\" ]; then base64 < \"$f\"; else echo XYZZY-ERROR; fi\n"
   "  done\n"
   "}\n"
   "if command -v gzip >/dev/null 2>&1; then\n"
   "  echo XYZZY-GZIP\n"
   "  send \"$@\" 2>/dev/null | gzip -1 | base64\n"
   "else\n"
   "  send \"$@\" 2>/dev/null\n"
   "fi"))

(defun tramp-grep-split-contents (output)
  "スクリプトの出力を、ファイルごとの base64 の文字列 (読めなければ nil) のリストにする。"
  (when (string-match "^XYZZY-GZIP\n" output)
    (setq output (si:inflate-stream (si:base64-decode (subseq output (match-end 0)))
				    nil
				    ;; おかしなサーバーが、際限なく大きいものを返せないようにする
				    (* 512 1024 1024))))
  (let ((contents nil)
	(start (string-match "XYZZY-FILE\n" output)))
    (while start
      (let* ((from (match-end 0))
	     (next (string-match "XYZZY-FILE\n" output from))
	     (text (subseq output from (or next (length output)))))
	(push (if (string-match "XYZZY-ERROR" text) nil text) contents)
	(when next
	  (string-match "XYZZY-FILE\n" output next))
	(setq start next)))
    (nreverse contents)))

(defun tramp-grep-fetch (names)
  "同じ接続のファイル NAMES の中身を、base64 の文字列のリストで返す。"
  (let ((vecs (mapcar #'tramp-dissect-file-name names)))
    (multiple-value-bind (code output)
	(tramp-send-command (car vecs) *tramp-grep-fetch-script*
			    (mapcar #'tramp-remote-path vecs))
      (tramp-filer-check-code (car vecs) code output)
      (let ((contents (tramp-grep-split-contents output)))
	(unless (= (length contents) (length names))
	  (error "~A~%ファイルを正しく受け取れませんでした" (car names)))
	contents))))

(defun tramp-grep-insert-contents (data)
  "base64 の文字列 DATA のファイルを、カレントバッファに読み込む。"
  (let ((temp (make-temp-file-name)))
    (unwind-protect
	(progn
	  (with-open-file (s temp :direction :output :if-exists :supersede
			     :encoding :binary)
	    (si:base64-decode data s))
	  (insert-file-contents temp))
      (tramp-delete-file temp))))

(defun tramp-grep-connection-busy-p (name)
  (let ((conn (find (tramp-connection-id (tramp-dissect-file-name name)) *tramp-connections*
		    :key #'tramp-connection-key :test #'equal)))
    (and conn (tramp-connection-busy conn))))

(defun tramp-grep-confirm (files)
  (let ((size (reduce #'+ (mapcar #'cdr files))))
    (when (and *tramp-grep-confirm-size*
	       (> size *tramp-grep-confirm-size*)
	       (not (yes-or-no-p "~D 個のファイル (合計 ~D MB) を取り寄せて検索します。続けますか?"
				 (length files) (ceiling size (* 1024 1024)))))
      (quit))))

(defun tramp-grep-make-source (files)
  "FILES ((名前 . 大きさ) のリスト) を順に返す関数を返す。その関数は呼ばれるたびに、
名前と、開いているバッファか、カレントバッファに中身を読み込む関数を、多値で返す。
終われば nil、いまは接続をほかの処理が使っていれば t を返す。"
  (let ((ready nil))
    #'(lambda ()
	(block nil
	  (loop
	    (when ready
	      (let* ((x (pop ready))
		     (data (cdr x)))
		(return (values (car x)
				(if (stringp data)
				    #'(lambda () (tramp-grep-insert-contents data))
				  data)))))
	    (unless files
	      (return nil))
	    (when (tramp-grep-connection-busy-p (caar files))
	      (return t))
	    (let ((names nil)
		  (batch nil)
		  (size 0))
	      (while (and files
			  (< (length names) *tramp-grep-batch-files*)
			  (or (null names)
			      (<= (+ size (cdar files)) *tramp-grep-batch-size*)))
		(let* ((x (pop files))
		       (buffer (tramp-find-buffer (car x))))
		  (if buffer
		      (push (cons (car x) buffer) batch)
		    (progn
		      (incf size (cdr x))
		      (push (car x) names)
		      (push (cons (car x) :fetch) batch)))))
	      (setq names (nreverse names)
		    batch (nreverse batch))
	      (when names
		(let ((contents (tramp-grep-fetch names)))
		  (dolist (x batch)
		    (when (eq (cdr x) :fetch)
		      (setf (cdr x) (pop contents))))))
	      ;; 読めなかったファイルは飛ばす
	      (setq ready (remove nil batch :key #'cdr))))))))

(defun tramp-grep-source (pattern regexpp fold masks dir recursive)
  "PATTERN を含むかもしれないファイルを順に返す関数を返す。"
  (let ((files (tramp-grep-list dir masks recursive (tramp-grep-seed pattern regexpp) fold)))
    (tramp-grep-confirm files)
    (tramp-grep-make-source files)))

(defun tramp-grep-matching-files (source scanner)
  "SOURCE が返すファイルのうち、SCANNER で見つかるものの名前のリストを返す。"
  (let ((temp (create-new-buffer " *tramp-grep*"))
	(names nil))
    (unwind-protect
	(save-excursion
	  (loop
	    (multiple-value-bind (name contents)
		(funcall source)
	      (cond ((null name)
		     (return (nreverse names)))
		    ((stringp name)
		     (message "scanning (~A)" name)
		     (when (scan-files-found-p contents temp scanner)
		       (push name names))
		     (do-events))
		    (t
		     (sleep-for 0.1)
		     (do-events))))))
      (delete-buffer temp))))

;;; ファイル名の検索 (ファイラーの filer-search)

(defun tramp-grep-find-files (dir masks)
  "リモートの DIR の下から、名前が MASKS のどれかに一致するファイルとディレクトリの名前の
リストを返す。ディレクトリは / で終わる。"
  (let ((vec (or (tramp-dissect-file-name dir)
		 (error "~A~%リモートの名前ではありません" dir)))
	(find (concat *tramp-grep-find-names* " ! -name . " (tramp-grep-masks masks)))
	(names nil))
    (multiple-value-bind (code output)
	(tramp-send-command
	 vec
	 (concat "cd -- \"$1\" 2>/dev/null || { [ -d \"$1\" ] && exit 45; exit 44; }\n"
		 find " -type d -print 2>/dev/null | sed 's|$|/|'\n"
		 find " ! -type d -print 2>/dev/null\nexit 0")
	 (list (tramp-remote-path vec)))
      (tramp-filer-check-code vec code output)
      (dolist (line (split-string output #\LFD))
	(when (string-match "^\\./\\(.+\\)$" line)
	  (let ((path (tramp-grep-join (fifth vec) (match-string 1))))
	    (when (tramp-grep-match-p path masks)
	      (push (tramp-make-file-name (tramp-vec-with-path vec path)) names))))))
    (sort names #'string<)))
