;;; -*- Mode: Lisp; Package: user; Encoding: utf-8 -*-
;;;
;;; Copyright (C) 2026 m.takemi
;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; リモートの Grep・置換・ファイル名の検索 (tramp-grep.l) の確認。
;;; リモートの代わりに tramp-send-command を差し替えて、応答を返す。

(load (merge-pathnames "../tramp-init.l" (directory-namestring *load-pathname*)))
(require "tramp-grep")
(require "grepd")
(require "gresregd")
(require "errors")

(deftest tramp-grep-seed-literal ()
  "候補を絞る文字列。別の文字に変換されることがある文字は使わない"
  (mapcar #'(lambda (x) (editor::tramp-grep-seed x nil))
	  '("foo_bar" "foo.*bar" "日本語" "エラー: 漢字" "ＡＢＣ" "ab～cdef" "ﾃｽﾄ" "a
b"))
  => ("foo_bar" "foo.*bar" "日本語" ": 漢字" nil "cdef" nil "a"))

(deftest tramp-grep-seed-regexp ()
  "正規表現では、必ず含まれる文字列だけを使う"
  (mapcar #'(lambda (x) (editor::tramp-grep-seed x t))
	  '("foo_bar" "foo.*barx" "^foo$" "fooo*b" "fooo+b" "colou?r" "a\\|b" "x\\(ab\\|cd\\)"
	    "\\(abc\\)de" "\\(abc\\)*de" "[abc]de" "[]x]de" "[^]x]de" "[[:digit:]]de" "[[:digit:]"
	    "a\\{0,2\\}bc" "a\\.b" "\\bword\\b" "\\sword" "\\w+x" ".*" "" "\\qabc" "[abc" "abc\\"))
  => ("foo_bar" "barx" "foo" "foo" "foo" "colo" nil nil
      "de" "de" "de" "de" "de" "de" nil
      "bc" "a.b" "word" "ord" "x" nil nil nil nil nil))

(deftest tramp-grep-seed-options ()
  (values (editor::tramp-grep-seed-options "a%'" nil)
	  (editor::tramp-grep-seed-options "あ" t))
  => "-lF -e \"$(printf %b '\\0141\\0045\\0047')\""
  => "-lFi -e \"$(printf %b '\\0033\\0044')\" -e \"$(printf %b '\\0244\\0242')\" -e \"$(printf %b '\\0202\\0240')\" -e \"$(printf %b '\\0343\\0201\\0202')\"")

(deftest tramp-grep-masks ()
  "find で同じ意味に書けないパターンがあれば、find では絞らない"
  (mapcar #'editor::tramp-grep-masks '(("*.c" "a?.h") ("*") ("[ab]*") ("*.c" "!x") ("日本*") ("a.") ("*;rm")))
  => ("\\( -iname '*.c' -o -iname 'a*.h' \\)" "\\( -iname '*' \\)" "" "" "" "" ""))

(defmacro with-tramp-grep-tests-server ((files &optional calls) &body body)
  "FILES ((パス 内容) ...) のあるサーバーのふりをする。内容が nil なら読めないファイル。"
  `(let ((sent nil))
     (with-fake-functions
	 ((editor::tramp-send-command (vec script args)
	    (push (list script args) sent)
	    (if (string-match "XYZZY-GZIP" script)
		(values 0 (format nil "~{~A~}"
				  (mapcar #'(lambda (path)
					      (let ((text (cadr (assoc path ,files :test #'string=))))
						(format nil "XYZZY-FILE~%~A~%"
							(if text (string-trim "\n" (si:base64-encode text))
							  "XYZZY-ERROR"))))
					  args)))
	      (values 0 (format nil "~{~A~}"
				(mapcar #'(lambda (f)
					    (format nil "~D .~A~%" (length (cadr f)) (subseq (car f) 2)))
					,files)))))
	  (editor::tramp-find-buffer (name) nil)
	  (editor::tramp-grep-connection-busy-p (name) nil))
       ,@body)))

(defmacro with-tramp-grep-tests-settings (&body body)
  `(let ((editor::*grep-regexp-search* nil) (editor::*grep-case-fold-search* nil)
	 (editor::*grep-word-search* nil) (editor::*grep-subdir* t)
	 (editor::*grep-name-only* nil) (*grepd-hook* nil) (*before-grepd-hook* nil)
	 (editor::*gresreg-regexp-search* nil) (editor::*gresreg-case-fold-search* nil)
	 (editor::*gresreg-word-search* nil) (editor::*gresreg-subdir* t))
     (unwind-protect
	 (save-window-excursion ,@body)
       (when (find-buffer "*grep*")
	 (delete-buffer "*grep*")))))

(deftest tramp-grep-scan-files ()
  "結果には、リモートの名前を出す。読めないファイルは飛ばす"
  (with-tramp-grep-tests-settings
    (with-tramp-grep-tests-server ('(("/t/b.c" "x\nfoo 1\nfoo 2\n") ("/t/a b/c.c" "a foo")
				     ("/t/no.c" nil) ("/t/none.c" "bar") ("/t/x.h" "foo")))
      (editor::scan-files "foo" '("*.c") "/ssh:h:/t" nil)
      (set-buffer "*grep*")
      (list (buffer-substring (point-min) (point-max))
	    (let ((names nil))
	      (maphash #'(lambda (k v) (push k names)) editor::*find-error-remote-files*)
	      (sort names #'string<))
	    (find-buffer "*grep temp*"))))
  => ("/ssh:h:/t/a b/c.c:1:a foo\n/ssh:h:/t/b.c:2:foo 1\n/ssh:h:/t/b.c:3:foo 2\n"
      ("/ssh:h:/t/a b/c.c" "/ssh:h:/t/b.c") nil))

(deftest tramp-grep-batches ()
  "大きいときは、何回かに分けて取り寄せる"
  (let ((editor::*tramp-grep-batch-files* 2) (names nil))
    (with-tramp-grep-tests-server ('(("/t/1" "a") ("/t/2" "a") ("/t/3" "a") ("/t/4" "a") ("/t/5" "a")))
      (let ((source (editor::tramp-grep-source "a" nil nil '("*") "/ssh:h:/t/" t)))
	(loop
	  (let ((name (funcall source)))
	    (unless name (return))
	    (push name names))))
      (list (nreverse names) (length sent))))
  => (("/ssh:h:/t/1" "/ssh:h:/t/2" "/ssh:h:/t/3" "/ssh:h:/t/4" "/ssh:h:/t/5") 4))

(deftest tramp-grep-wrong-response ()
  "頼んだ数と違う応答は、別のファイルの中身と取り違えないようにエラーにする"
  (with-fake-functions ((editor::tramp-send-command (vec script args)
			  (values 0 "XYZZY-FILE\nYQ==\n")))
    (editor::tramp-grep-fetch '("/ssh:h:/a" "/ssh:h:/b")))
  !! simple-error)

(deftest tramp-grep-ignores-strange-names ()
  "一覧にない形の行は使わない"
  (with-fake-functions ((editor::tramp-send-command (vec script args)
			  (values 0 "3 ./ok\n3 /etc/passwd\nfoo\n3 ../x\n")))
    (mapcar #'car (editor::tramp-grep-list "/ssh:h:/t" '("*") t nil nil)))
  => ("/ssh:h:/t/ok"))

(deftest tramp-grep-confirm-size ()
  (let ((*tramp-grep-confirm-size* 10) (asked 0))
    (with-fake-functions ((yes-or-no-p (&rest args) (incf asked) nil))
      (list (handler-case (progn (editor::tramp-grep-confirm '(("a" . 5) ("b" . 5))) :ok) (quit () :quit))
	    (handler-case (progn (editor::tramp-grep-confirm '(("a" . 5) ("b" . 6))) :ok) (quit () :quit))
	    (let ((*tramp-grep-confirm-size* nil))
	      (editor::tramp-grep-confirm '(("a" . 50000000))) :ok)
	    asked)))
  => (:ok :quit :ok 1))

(deftest tramp-grep-jump ()
  "結果の行から、リモートのファイルを開く。検索していない名前は開かない"
  (let ((opened nil))
    (with-temp-buffer
      (setq editor::*find-error-remote-files* (make-hash-table :test #'equal))
      (setf (gethash "/ssh:h#22:/t/a.c" editor::*find-error-remote-files*) t)
      (insert "/ssh:h#22:/t/a.c:3:foo:12: x 5: y\n")
      (goto-char (point-min))
      (setq editor::*last-error* nil)
      (with-fake-functions ((find-file (name &rest args) (push name opened)))
	(let ((marker (editor::find-errors nil)))
	  (list opened (and marker t))))))
  => (("/ssh:h#22:/t/a.c") t))

(deftest grep-directory-name ()
  (with-fake-functions ((editor::tramp-buffer-directory-vec (buffer)
			  '("ssh" nil "h" nil "/home/me/" nil)))
    (list (editor::grep-default-directory)
	  (editor::grep-directory-name nil)
	  (editor::grep-directory-name "/ssh:x:/a b")
	  (editor::grep-directory-name "C:/foo//ssh:x:/a")
	  (editor::grep-directory-name "C:/Windows")))
  => ("/ssh:h:/home/me/" "/ssh:h:/home/me/" "/ssh:x:/a b" "/ssh:x:/a" "C:/Windows"))

(deftest tramp-gresreg-confirms-before-saving ()
  "リモートで「全て置換」と「勝手にセーブ」を選ぶと、確認してから置換する"
  (let ((processed nil) (reply nil))
    (with-tramp-grep-tests-settings
      (with-tramp-grep-tests-server ('(("/t/a" "foo") ("/t/b" "bar") ("/t/c" "foo")))
	(with-fake-functions ((yes-or-no-p (&rest args) reply)
			      (editor::gresreg-file (f &rest args)
				(push f processed)
				(if (string-match "a$" f) (error "だめ") 2)))
	  (list (handler-case (editor::gresreg-process "foo" "x" '("*") "/ssh:h:/t/" nil t)
		  (quit () :quit))
		processed
		;; 失敗したファイルがあっても、残りを続ける
		(progn (setq reply t)
		       (handler-case (editor::gresreg-process "foo" "x" '("*") "/ssh:h:/t/" nil t)
			 (error (c) :error)))
		(reverse processed))))))
  => (:quit nil :error ("/ssh:h:/t/a" "/ssh:h:/t/c")))

(deftest tramp-filer-find-files ()
  "ファイラの検索"
  (with-fake-functions ((editor::tramp-send-command (vec script args)
			  (values 0 "./src/\n./src/a.txt\n./b.TXT\n../x.txt\n./c.c\n")))
    (editor::filer-find-files "/ssh:h:/t/" '("*.txt" "src")))
  => ("/ssh:h:/t/b.TXT" "/ssh:h:/t/src/" "/ssh:h:/t/src/a.txt"))

(deftest tramp-filer-grep-and-gresreg ()
  "ファイラで選んだリモートのファイルを、ダイアログに渡す"
  (let ((passed nil))
    (with-fake-functions
	((filer-get-mark-files (&rest args) '("/ssh:h:/t/a" "/ssh:h:/t/d/"))
	 (filer-get-directory (&rest args) "/ssh:h:/t/")
	 (editor::grep-dialog-1 (template files) (push (cons :grep files) passed))
	 (editor::gresreg-dialog-1 (template files) (push (cons :gresreg files) passed)))
      (editor::filer-grep)
      (editor::filer-gresreg))
    passed)
  => ((:gresreg "/ssh:h:/t/a" "/ssh:h:/t/d/") (:grep "/ssh:h:/t/a" "/ssh:h:/t/d/")))
