;;; -*- Mode: Lisp; Package: user; Encoding: utf-8 -*-
;;;
;;; Copyright (C) 2026 m.takemi
;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; tramp-tests.l
;;;
;;; tramp.l (/ssh:HOST:PATH のファイルを ssh で編集する) のテスト。
;;; ssh は実行せず、tramp-download / tramp-upload を差し替えて確かめる。

(load (merge-pathnames "../tramp-init.l" (directory-namestring *load-pathname*)))
(require "tramp")
;; 差し替えた関数が、あとからの読み込みで元に戻らないように、先に読み込んでおく
(require "tramp-filer")

(defvar *tramp-tests-options*
  (format nil "-l ~S" (merge-pathnames "../tramp-init.l" (directory-namestring *load-pathname*)))
  "eval-in-another-xyzzy で起動する xyzzy に、tramp を登録させるオプション。")

(defvar *tramp-tests-remote* nil
  "差し替えた tramp-download / tramp-upload が使う、リモートのファイルの代わり。
((リモートのパス 内容 更新時刻) ...)")

(defvar *tramp-tests-uploads* nil)

(defun tramp-tests--read (file)
  (with-open-file (s file)
    (let ((lines nil))
      (loop
	(let ((line (read-line s nil)))
	  (unless line
	    (return (format nil "~{~A~^~%~}" (nreverse lines))))
	  (push line lines))))))

(defun tramp-tests--delete-tree (dir)
  (dolist (f (directory dir :absolute t :recursive t :file-only t))
    (delete-file f :if-does-not-exist :skip))
  (dolist (d (sort (directory dir :absolute t :recursive t :directory-only t)
		   #'> :key #'length))
    (delete-directory d :if-does-not-exist :skip))
  (delete-directory dir :if-does-not-exist :skip))

(defmacro with-tramp-tests-env ((&key upload-result) &body body)
  "作業用コピーのディレクトリを一時ディレクトリにし、ssh の代わりに
*tramp-tests-remote* を読み書きして BODY を実行する。"
  `(let* ((ed::*tramp-cache-directory*
	   (make-temp-file-name "trt" nil nil t))
	  (*tramp-tests-uploads* nil)
	  (ed::*tramp-sessions* nil)
	  (buffers (buffer-list)))
     (unwind-protect
	 (with-fake-functions
	     ((ed::tramp-filer-directory-p (file) nil)
	      (ed::tramp-download (vec local)
	        (let ((entry (assoc (fifth vec) *tramp-tests-remote* :test #'equal)))
		  (if entry
		      (progn
			(with-open-file (s local :direction :output :if-exists :supersede)
			  (princ (second entry) s))
			(values :ok (third entry)))
		    (values :not-found nil))))
	      (ed::tramp-upload (vec local mtime)
	        (let ((result ,upload-result))
		  (push (list (fifth vec) (tramp-tests--read local) mtime)
			*tramp-tests-uploads*)
		  (if (functionp result)
		      (funcall result)
		    (values :ok "200")))))
	   ,@body)
       (dolist (buffer (buffer-list))
	 (unless (member buffer buffers)
	   (set-buffer-modified-p nil buffer)
	   (delete-buffer buffer)))
       (ed::tramp-end-sessions)
       (tramp-tests--delete-tree ed::*tramp-cache-directory*))))

;;; ファイル名

(deftest tramp-dissect-file-name ()
  (mapcar #'tramp-dissect-file-name
	  '("/ssh:host:/etc/hosts"
	    "/ssh:user@host#2222:/home/user/a b.txt"
	    "/scp:host:relative/file"
	    "C:/Users/foo//ssh:host:~/x.l"
	    ;; namestring すると C:/Users/foo//ssh:... はこうなる
	    "C:/ssh:host:/tmp/x"
	    "C:/foo/bar.txt"
	    "C:/foo/ssh:host:/tmp/x"
	    "/ssh:host"
	    "/sftp:host:/etc/hosts"))
  => (("ssh" nil "host" nil "/etc/hosts" nil)
      ("ssh" "user" "host" 2222 "/home/user/a b.txt" nil)
      ("ssh" nil "host" nil "relative/file" nil)
      ("ssh" nil "host" nil "~/x.l" nil)
      ("ssh" nil "host" nil "/tmp/x" nil)
      nil nil nil nil))

(deftest tramp-dissect-file-name-sudo ()
  (mapcar #'tramp-dissect-file-name
	  '("/ssh:me@host#22|sudo:root@host:/etc/hosts"
	    "/ssh:host|sudo:host:/etc/hosts"
	    "/ssh:host|sudo::/etc/hosts"
	    "/ssh:host|sudo:www@:x"
	    "C:/foo//ssh:host|sudo:root@host:/"))
  => (("ssh" "me" "host" 22 "/etc/hosts" "root")
      ("ssh" nil "host" nil "/etc/hosts" "root")
      ("ssh" nil "host" nil "/etc/hosts" "root")
      ("ssh" nil "host" nil "x" "www")
      ("ssh" nil "host" nil "/" "root")))

(deftest tramp-dissect-file-name-sudo-other-host ()
  (tramp-dissect-file-name "/ssh:host|sudo:root@other:/etc/hosts")
  !! simple-error)

(deftest tramp-make-file-name ()
  (mapcar #'(lambda (name)
	      (tramp-make-file-name (tramp-dissect-file-name name)))
	  '("/ssh:host:/etc/hosts"
	    "/ssh:user@host#2222:/tmp/x"
	    "C:/foo//scp:host:a.txt"
	    "/ssh:me@host#22|sudo::/etc/hosts"
	    "/ssh:host|sudo:www@host:x"))
  => ("/ssh:host:/etc/hosts"
      "/ssh:user@host#2222:/tmp/x"
      "/ssh:host:a.txt"
      "/ssh:me@host#22|sudo:root@host:/etc/hosts"
      "/ssh:host|sudo:www@host:x"))

(deftest tramp-local-file-name ()
  (mapcar #'(lambda (name)
	      (ed::tramp-local-file-name (tramp-dissect-file-name name) "C:/cache/"))
	  '("/ssh:host:/etc/hosts"
	    "/ssh:user@host#22:~/src/a.l"
	    "/ssh:host:x/y.txt"
	    "/ssh:host:/tmp/a:b?c*.txt"
	    "/ssh:host:/tmp/dot."
	    "/ssh:me@host|sudo:root@host:/etc/hosts"
	    "/plink:host:/etc/hosts"))
  => ("C:/cache/host/root/etc/hosts"
      "C:/cache/user@host#22/home/src/a.l"
      "C:/cache/host/home/x/y.txt"
      "C:/cache/host/root/tmp/a%3Ab%3Fc%2A.txt"
      "C:/cache/host/root/tmp/dot%2E"
      "C:/cache/me@host%7Csudo%3Aroot/root/etc/hosts"
      "C:/cache/plink%3Ahost/root/etc/hosts"))

;;; コマンドライン

(deftest tramp-shell-quote ()
  (mapcar #'ed::tramp-shell-quote '("abc" "a b" "it's" ""))
  => ("'abc'" "'a b'" "'it'\\''s'" "''"))

(deftest tramp-windows-quote ()
  (mapcar #'ed::tramp-windows-quote
	  '("abc" "a b" "a\"b" "a\\b" "a b\\" "a\\\"b" ""))
  => ("abc" "\"a b\"" "\"a\\\"b\"" "a\\b" "\"a b\\\\\"" "\"a\\\\\\\"b\"" "\"\""))

(deftest tramp-ssh-command-line ()
  (let ((*tramp-ssh-program* "ssh")
	(*tramp-ssh-arguments* '("-o" "ConnectTimeout=10")))
    (values
     (ed::tramp-ssh-command-line (tramp-dissect-file-name "/ssh:host:/tmp/x") t)
     (ed::tramp-ssh-command-line (tramp-dissect-file-name "/ssh:me@-oProxyCommand=x#2222:/tmp/x")
				 nil)
     (ed::tramp-ssh-command-line (tramp-dissect-file-name "/ssh:host|sudo:www@host:/tmp/x") t)))
  => "ssh -o ConnectTimeout=10 -T -e none -- host \"exec sh\""
  => "ssh -o BatchMode=yes -o ConnectTimeout=10 -T -e none -l me -p 2222 -- -oProxyCommand=x \"exec sh\""
  => "ssh -o ConnectTimeout=10 -T -e none -- host \"exec sudo -S -H -p 'XYZZY-TRAMP-SUDO-PASSWORD:' -u 'www' -- sh -c 'cd; echo XYZZY-TRAMP-SUDO-OK; exec sh'\"")

(deftest tramp-dissect-file-name-plink ()
  (mapcar #'tramp-dissect-file-name
	  '("/plink:me@host#2222:/etc/hosts"
	    "/plink:My Session:x"
	    "C:/foo//plink:host|sudo::/"))
  => (("plink" "me" "host" 2222 "/etc/hosts" nil)
      ("plink" nil "My Session" nil "x" nil)
      ("plink" nil "host" nil "/" "root")))

(deftest tramp-make-file-name-plink ()
  (mapcar #'(lambda (name) (tramp-make-file-name (tramp-dissect-file-name name)))
	  '("/plink:me@host#2222:/etc/hosts" "C:/foo//plink:host|sudo::/"))
  => ("/plink:me@host#2222:/etc/hosts" "/plink:host|sudo:root@host:/"))

(deftest tramp-plink-command-line ()
  (let ((*tramp-plink-program* "plink")
	(*tramp-plink-arguments* '("-share" "-no-antispoof")))
    (values
     (ed::tramp-plink-command-line (tramp-dissect-file-name "/plink:host:/tmp/x"))
     (ed::tramp-plink-command-line (tramp-dissect-file-name "/plink:me@My Session#2222:/tmp/x"))
     (ed::tramp-plink-command-line (tramp-dissect-file-name "/plink:host|sudo:www@:/tmp/x"))))
  => "plink -ssh -share -no-antispoof -T host \"echo XYZZY-TRAMP-START; exec sh\""
  => "plink -ssh -share -no-antispoof -T -l me -P 2222 \"My Session\" \"echo XYZZY-TRAMP-START; exec sh\""
  => "plink -ssh -share -no-antispoof -T host \"echo XYZZY-TRAMP-START; exec sudo -S -H -p 'XYZZY-TRAMP-SUDO-PASSWORD:' -u 'www' -- sh -c 'cd; echo XYZZY-TRAMP-SUDO-OK; exec sh'\"")

(deftest tramp-plink-command-line-option-host ()
  "plink には -- がないので、- で始まるホスト名はエラーにする"
  (let ((*tramp-plink-program* "plink"))
    (ed::tramp-plink-command-line (tramp-dissect-file-name "/plink:-proxycmd=x:/tmp/x")))
  !! simple-error)

(deftest tramp-plink-program ()
  "PATH から plink.exe を探す"
  (let* ((dir (merge-pathnames "plink-path/" (ed::tramp-cache-directory)))
	 (*tramp-plink-program* nil))
    (unwind-protect
	(progn
	  (create-directory dir :if-exists :skip)
	  (with-open-file (o (merge-pathnames "plink.exe" dir) :direction :output))
	  (with-fake-functions ((si:getenv (name)
				  (if (equal name "PATH")
				      (concat "C:\\no-such-dir;\"" (map-slash-to-backslash dir) "\"")
				    nil)))
	    (values (equal (ed::tramp-plink-program)
			   (map-slash-to-backslash (merge-pathnames "plink.exe" dir)))
		    ;; 見つからなければ、名前だけで起動する
		    (let ((*tramp-plink-program* nil))
		      (delete-file (merge-pathnames "plink.exe" dir))
		      (ed::tramp-plink-program)))))
      (delete-file (merge-pathnames "plink.exe" dir) :if-does-not-exist :skip)
      (delete-directory dir :if-does-not-exist :skip)))
  => t
  => "plink")

(deftest tramp-plink-authenticate ()
  "plink のように標準出力にプロンプトを出して標準入力から読むプロセスに、
ミニバッファで入力した答えを送り、印の行が出たら戻る (cmd の set /p で代用)"
  (let* ((buffer (create-new-buffer " *trt-plink*"))
	 (process (make-process
		   (concat "cmd.exe /d /q /v:on /c \"set /p U=login as: "
			   "& set /p P=me@host's password: "
			   "& echo XYZZY-TRAMP-START& set /p X=& echo !U!-!P!-!X!\"")
		   :output buffer :show :hide
		   :incode *encoding-utf8n* :outcode *encoding-utf8n* :eol-code *eol-lf*))
	 (conn (ed::make-tramp-connection :key "plink:host" :process process :buffer buffer))
	 (prompts nil)
	 (*tramp-connection-timeout* 10))
    (unwind-protect
	(with-fake-functions ((ed::tramp-read-login (prompt) (push prompt prompts) "me")
			      (ed::tramp-read-password (prompt) (push prompt prompts) "secret")
			      ;; ダイアログを出さない
			      (yes-or-no-p (&rest args) (error "yes-or-no-p: ~S" args)))
	  (handler-case
	      (progn
		(ed::tramp-plink-authenticate (tramp-dissect-file-name "/plink:host:/") conn)
		(process-send-string process "go\n")
		(ed::tramp-wait conn #'(lambda () nil) 5)
		(values (reverse prompts)
			(string-trim '(#\LFD #\RET #\SPC)
				     (save-excursion
				       (set-buffer buffer)
				       (buffer-substring (point-min) (point-max))))))
	    (error (c) (values :error (si:*condition-string c)))))
      ;; 動いているプロセスのバッファを消すと確認のダイアログが出るので、終わるまで待つ
      (when (eq (process-status process) :run)
	(kill-process process))
      (dotimes (i 100)
	(unless (eq (process-status process) :run)
	  (return))
	(do-events)
	(sleep-for 0.05))
      (set-buffer-modified-p nil buffer)
      (delete-buffer buffer)))
  => ("plink:host: login as:" "plink:host: me@host's password:")
  => "me-secret-go")

;;; パスワードを覚える

(defmacro with-tramp-password-cache ((&key (expiry 7200) (enable t)) &body body)
  "空のパスワードの表で BODY を実行する。ed::tramp-read-password は *answers* を
順に返し、聞いたプロンプトを *asked* に集める。現在の時刻は *now*。"
  `(let ((ed::*tramp-password-cache-table* (make-hash-table :test #'equal))
	 (*tramp-password-cache* ,enable)
	 (*tramp-password-cache-expiry* ,expiry)
	 (*asked* nil)
	 (*now* 1000))
     (declare (special *asked* *now* *answers*))
     (with-fake-functions ((ed::tramp-read-password (prompt)
			     (push prompt *asked*)
			     (or (pop *answers*) (error "no more answers")))
			   (get-universal-time () *now*))
       ,@body)))

(defun tramp-tests--conn (name)
  (ed::make-tramp-connection :key name :vec (tramp-dissect-file-name name)))

(deftest tramp-password-cache-key ()
  "接続先と、聞いている相手 (パスフレーズなら鍵) の両方で覚える"
  (let ((conn (tramp-tests--conn "/ssh:me@host:/"))
	(conn2 (tramp-tests--conn "/plink:host|sudo::/")))
    (list (ed::tramp-password-cache-key conn :login "me@host's password:")
	  (ed::tramp-password-cache-key conn :login "(me@host) Password:")
	  (ed::tramp-password-cache-key conn :login "Password:")
	  (ed::tramp-password-cache-key conn :sudo "XYZZY-TRAMP-SUDO-PASSWORD:")
	  (ed::tramp-password-cache-key conn2 :sudo "XYZZY-TRAMP-SUDO-PASSWORD:")
	  (ed::tramp-password-cache-key conn2 :login "Password:")
	  (ed::tramp-password-cache-key conn :login "Enter passphrase for key 'C:\\k/id':")
	  (ed::tramp-password-cache-key conn :login "Enter passphrase for key 'C:\\password/id':")
	  (ed::tramp-password-cache-key conn :login "Enter PIN for authenticator:")
	  (ed::tramp-password-cache-key conn :login "(me@host) Verification code:")
	  (ed::tramp-password-cache-key (ed::make-tramp-connection :key "x") :login "Password:")
	  ;; ポートが違えば別のキー。方式 (ssh / plink) は区別しない
	  (ed::tramp-password-cache-key (tramp-tests--conn "/ssh:me@host#2222:/") :login "me@host's password:")
	  (ed::tramp-password-cache-key (tramp-tests--conn "/plink:me@host#2222:/") :login "Password:")))
  => ("me@host|me@host" "me@host|me@host" nil "me@host" "@host" "@host|@host"
      "me@host|passphrase:Enter passphrase for key 'C:\\k/id':"
      "me@host|passphrase:Enter passphrase for key 'C:\\password/id':" nil nil nil
      "me@host#2222|me@host" "me@host#2222|me@host"))

(deftest tramp-password-cache-jump-host ()
  "踏み台とその先のパスワードを取り違えない。踏み台のものを sudo に使わない"
  (let ((*answers* '("jump-pw" "target-pw" "sudo-pw")))
    (declare (special *answers*))
    (with-tramp-password-cache ()
      (flet ((login (conn)
	       (prog1
		   (list (ed::tramp-password conn :login "me@jump's password:" "p-jump")
			 (ed::tramp-password conn :login "me@host's password:" "p-host"))
		 (ed::tramp-commit-passwords conn :login))))
	(let ((first (login (tramp-tests--conn "/ssh:me@host:/")))
	      (second (login (tramp-tests--conn "/ssh:me@host:/"))))
	  (values first second
		  (ed::tramp-password (tramp-tests--conn "/ssh:me@host|sudo::/") :sudo "S" "p-sudo")
		  (reverse *asked*)
		  ;; 踏み台だけにパスワードを入力したときは、sudo には使わない
		  (let ((c (tramp-tests--conn "/ssh:me@other:/")))
		    (setf (gethash "me@other|me@jump" ed::*tramp-password-cache-table*)
			  (cons "jump-pw" 1000))
		    (ed::tramp-password c :login "me@jump's password:" "p")
		    (ed::tramp-commit-passwords c :login)
		    (ed::tramp-password c :sudo "S" "p-sudo")))))))
  => ("jump-pw" "target-pw")
  => ("jump-pw" "target-pw")
  => "target-pw"
  => ("p-jump" "p-host")
  => "sudo-pw")

(deftest tramp-password-cache-spoofed-prompt ()
  "サーバーが、鍵のパスフレーズやほかのホストのパスワードを聞くふりをしても、
覚えているものを送らない"
  (let ((*answers* '("host-pw" "typed1" "typed2")))
    (declare (special *answers*))
    (with-tramp-password-cache ()
      (let ((c1 (tramp-tests--conn "/ssh:me@host:/"))
	    (c2 (tramp-tests--conn "/ssh:me@host:/")))
	(ed::tramp-password c1 :login "me@host's password:" "p")
	(ed::tramp-commit-passwords c1 :login)
	(flet ((ask (text)
		 (multiple-value-bind (kind line)
		     (ed::tramp-console-prompt text)
		   (ed::tramp-prompt-answer c2 kind line text))))
	  (list
	   ;; 踏み台が、その先のホストのパスワードを聞くふりをする
	   (ask "(me@jump) \nme@host's password: ")
	   (ask "(me@jump) \nEnter passphrase for key 'C:\\k/id': "))))))
  => ("typed1" "typed2"))

(deftest tramp-password-cache-after-success ()
  "入力したパスワードは認証が済んでから覚え、次の接続 (sudo も) では聞かない"
  (let ((*answers* '("pw")))
    (declare (special *answers*))
    (with-tramp-password-cache ()
      (let ((c1 (tramp-tests--conn "/ssh:me@host:/"))
	    (c2 (tramp-tests--conn "/plink:me@host|sudo::/")))
	(values (ed::tramp-password c1 :login "me@host's password:" "p1")
		;; 認証が済むまでは覚えない
		(hash-table-count ed::*tramp-password-cache-table*)
		(progn
		  (ed::tramp-commit-passwords c1 nil)
		  (list (ed::tramp-password c2 :login "me@host's password:" "p2")
			(ed::tramp-password c2 :sudo "S" "p3")))
		(reverse *asked*)))))
  => "pw"
  => 0
  => ("pw" "pw")
  => ("p1"))

(deftest tramp-password-cache-retry ()
  "覚えたパスワードを送ってもう一度聞かれたら、忘れて聞き直す"
  (let ((*answers* '("old" "new")))
    (declare (special *answers*))
    (with-tramp-password-cache ()
      (let ((c1 (tramp-tests--conn "/ssh:me@host:/"))
	    (c2 (tramp-tests--conn "/ssh:me@host:/")))
	(ed::tramp-password c1 :login "me@host's password:" "p1")
	(ed::tramp-commit-passwords c1 nil)
	(values (ed::tramp-password c2 :login "me@host's password:" "p2")
		(ed::tramp-password c2 :login "me@host's password:" "p3")
		;; 認証が済むまでは、古いものも新しいものも覚えていない
		(hash-table-count ed::*tramp-password-cache-table*)
		(progn
		  (ed::tramp-commit-passwords c2 :login)
		  (ed::tramp-password-cache-get "me@host"))
		(reverse *asked*)))))
  => "old"
  => "new"
  => 0
  => "new"
  => ("p1" "p3"))

(deftest tramp-password-cache-expiry ()
  "*tramp-password-cache-expiry* 秒たったら忘れる。nil なら忘れない"
  (let ((*answers* '("a" "b")))
    (declare (special *answers* *now*))
    (with-tramp-password-cache (:expiry 7200)
      (let ((c (tramp-tests--conn "/ssh:me@host:/")))
	(ed::tramp-password c :login "me@host's password:" "p")
	(ed::tramp-commit-passwords c nil)
	(values (progn (setq *now* (+ 1000 7199)) (ed::tramp-password-cache-get "me@host"))
		(progn (setq *now* (+ 1000 7200)) (ed::tramp-password-cache-get "me@host"))
		(let ((*tramp-password-cache-expiry* nil))
		  (setf (gethash "x@h" ed::*tramp-password-cache-table*) (cons "z" 0))
		  (ed::tramp-password-cache-get "x@h"))))))
  => "a"
  => nil
  => "z")

(deftest tramp-password-cache-disabled ()
  "*tramp-password-cache* が nil なら覚えない。1 回限りのものは覚えない"
  (let ((*answers* '("a" "b" "1" "2")))
    (declare (special *answers*))
    (values
     (with-tramp-password-cache (:enable nil)
       (let ((c (tramp-tests--conn "/ssh:me@host:/")))
	 (ed::tramp-password c :login "me@host's password:" "p")
	 (ed::tramp-commit-passwords c nil)
	 (list (ed::tramp-password (tramp-tests--conn "/ssh:me@host:/") :login "me@host's password:" "p")
	       (hash-table-count ed::*tramp-password-cache-table*))))
     (with-tramp-password-cache ()
       (let ((c (tramp-tests--conn "/ssh:me@host:/")))
	 (ed::tramp-password c :login "Verification code:" "p")
	 (ed::tramp-commit-passwords c nil)
	 (list (ed::tramp-password (tramp-tests--conn "/ssh:me@host:/") :login "Verification code:" "p")
	       (hash-table-count ed::*tramp-password-cache-table*))))))
  => ("b" 0)
  => ("2" 0))

(deftest tramp-password-prompt ()
  "サーバーが ssh の質問のふりをしたら、サーバーからの質問だと表示する"
  (list (ed::tramp-password-prompt "h" "me@h's password:" "me@h's password:")
	(ed::tramp-password-prompt "h" "(me@h) Password:" "(me@h) Password:")
	(ed::tramp-password-prompt "h" "Enter passphrase for key 'k':"
				   "(me@h) \nEnter passphrase for key 'k':"))
  => ("h: me@h's password:" "h: (me@h) Password:"
      "h: (サーバーからの質問) Enter passphrase for key 'k':"))

(deftest tramp-passphrase-only-with-publickey ()
  "覚えたパスフレーズは、公開鍵認証だけの接続でだけ使う (サーバーが同じ文面で質問できる)"
  (let ((*answers* '("phrase" "typed"))
	(line "Enter passphrase for key 'C:\\k/id':"))
    (declare (special *answers*))
    (with-tramp-password-cache ()
      (let ((c1 (tramp-tests--conn "/ssh:me@host:/"))
	    (normal (tramp-tests--conn "/ssh:me@host:/"))
	    (publickey (tramp-tests--conn "/ssh:me@host|sudo::/"))
	    (other (tramp-dissect-file-name "/ssh:me@other:/")))
	(setf (ed::tramp-connection-publickey-only publickey) t)
	(let ((before (ed::tramp-cached-passphrase-p (ed::tramp-connection-vec c1))))
	  (ed::tramp-password c1 :login line "p1")
	  (ed::tramp-commit-passwords c1 nil)
	  (list before
		(ed::tramp-cached-passphrase-p (ed::tramp-connection-vec publickey))
		(ed::tramp-cached-passphrase-p other)
		(ed::tramp-password publickey :login line "p2")
		(ed::tramp-password normal :login line "p3")
		;; sudo のパスワードにはしない
		(ed::tramp-password-cache-get "me@host")
		(reverse *asked*))))))
  => (nil t nil "phrase" "typed" nil ("p1" "p3")))

(deftest tramp-ssh-config-publickey-only-p ()
  "踏み台などを通るときや、設定が分からないときは使わない"
  (mapcar #'ed::tramp-ssh-config-publickey-only-p
	  '("host h\npreferredauthentications publickey\nport 22\n"
	    "preferredauthentications publickey\nproxyjump none\n"
	    "preferredauthentications publickey\nproxyjump jump\n"
	    "proxycommand C:/nc.exe %h %p\npreferredauthentications publickey\n"
	    "preferredauthentications publickey,password\n"
	    "" ))
  => (t t nil nil nil nil))

(deftest tramp-ssh-command-line-publickey-only ()
  "公開鍵認証だけにする指定は、ほかの引数より前に書く (ssh は先に書いたほうを使う)"
  (let ((*tramp-ssh-program* "ssh") (*tramp-ssh-arguments* '("-F" "x")))
    (list (ed::tramp-ssh-command-line (tramp-dissect-file-name "/ssh:h:/") t t)
	  (ed::tramp-ssh-command-line (tramp-dissect-file-name "/ssh:h:/") t t t)))
  => ("ssh -o PreferredAuthentications=publickey -F x -T -e none -- h \"exec sh\""
      "ssh -o PreferredAuthentications=publickey -G -F x -T -e none -- h \"exec sh\""))

(deftest tramp-publickey-only-fallback ()
  "公開鍵認証だけでは接続できなければ普通に接続し、次からは試さない"
  (let ((calls nil)
	(ed::*tramp-publickey-only-failed* nil)
	(vec (tramp-dissect-file-name "/ssh:me@host:/")))
    (with-tramp-password-cache ()
      (setf (gethash "me@host|passphrase:x" ed::*tramp-password-cache-table*) (cons "p" 1000))
      (with-fake-functions
	  ((ed::tramp-ssh-config-output (vec) "preferredauthentications publickey\n")
	   (ed::tramp-open-connection-2 (vec publickey-only shell)
	     (push publickey-only calls)
	     (when publickey-only
	       (error "me@host: Permission denied (password)."))
	     :connected))
	(list (ed::tramp-open-connection vec)
	      (ed::tramp-open-connection vec)
	      (reverse calls)
	      ;; 接続できなかっただけなら、つなぎ直さない
	      (progn
		(setq ed::*tramp-publickey-only-failed* nil calls nil)
		(with-fake-functions
		    ((ed::tramp-open-connection-2 (vec publickey-only shell)
		       (push publickey-only calls)
		       (error "Connection timed out")))
		  (handler-case (ed::tramp-open-connection vec)
		    (error (c) (si:*condition-string c)))))
	      calls))))
  => (:connected :connected (t nil nil) "Connection timed out" (t)))

(deftest tramp-clear-password-cache ()
  (let ((ed::*tramp-password-cache-table* (make-hash-table :test #'equal)))
    (setf (gethash "me@host" ed::*tramp-password-cache-table*) (cons "pw" 0))
    (tramp-clear-password-cache)
    (hash-table-count ed::*tramp-password-cache-table*))
  => 0)

(deftest tramp-cleanup-connections-closes-all ()
  "接続がいくつあっても、すべて閉じる"
  (let ((ed::*tramp-connections*
	 (list (ed::make-tramp-connection :key "a")
	       (ed::make-tramp-connection :key "b")
	       (ed::make-tramp-connection :key "c")))
	(closed nil))
    (with-fake-functions ((ed::tramp-close-connection (conn &optional keep-buffer)
			    (declare (ignore keep-buffer))
			    (push (ed::tramp-connection-key conn) closed)
			    (setq ed::*tramp-connections* (delete conn ed::*tramp-connections*))))
      (tramp-cleanup-connections)
      (values (sort closed #'string<) ed::*tramp-connections*)))
  => ("a" "b" "c")
  => nil)

(deftest tramp-connection-id ()
  (mapcar #'(lambda (name) (ed::tramp-connection-id (tramp-dissect-file-name name)))
	  '("/ssh:host:/" "/ssh:me@host#22:/" "/ssh:me@host|sudo::/"
	    "/plink:me@host#22:/" "/plink:host|sudo::/"))
  => ("host" "me@host#22" "me@host|sudo:root" "plink:me@host#22" "plink:host|sudo:root"))

(deftest tramp-command-string ()
  (ed::tramp-command-string "cat \"$1\"" '("/tmp/a b" "it's") "END-1:")
  => "( set -- '/tmp/a b' 'it'\\''s'
cat \"$1\"
) </dev/null 2>&1; printf '\\nEND-1:%s\\n' $?
")

(deftest tramp-strip-escape-sequences ()
  (let ((esc (string (code-char 27)))
	(bel (string (code-char 7))))
    (ed::tramp-strip-escape-sequences
     (concat esc "[?9001h" esc "[2J" esc "[m" esc "[H" esc "]0;C:\\ssh.exe" bel
	     esc "[?25hThe host\r\nuser@host's password: " esc "[?25l")))
  => "The host
user@host's password: ")

(deftest tramp-console-prompt ()
  (let ((esc (string (code-char 27))))
    (mapcar #'(lambda (text)
		(multiple-value-list (ed::tramp-console-prompt text)))
	    (list (concat esc "[Hme@host's password: " esc "[?25h")
		  "Enter passphrase for key 'C:\\Users\\me/.ssh/id_ed25519': "
		  "The authenticity of host 'h' can't be established.\r\nAre you sure you want to continue connecting (yes/no/[fingerprint])? "
		  "Permission denied, please try again.\r\n"
		  ""
		  ;; plink
		  "If you do not trust this host, press Return to abandon the\nconnection.\nStore key in cache? (y/n) "
		  "Update cached key? (y/n, Return cancels connection, i for more info) "
		  "login as: "
		  "Access granted. Press Return to begin session. "
		  "Passphrase for key \"rsa-key-20200101\": ")))
  => ((:password "me@host's password:")
      (:password "Enter passphrase for key 'C:\\Users\\me/.ssh/id_ed25519':")
      (:yes-no "Are you sure you want to continue connecting (yes/no/[fingerprint])?")
      (nil)
      (nil)
      (:y-n "Store key in cache? (y/n)")
      (:y-n "Update cached key? (y/n, Return cancels connection, i for more info)")
      (:login "login as:")
      (:return "Access granted. Press Return to begin session.")
      (:password "Passphrase for key \"rsa-key-20200101\":")))

(deftest tramp-read-password ()
  "入力した文字は * で表示し、C-h で 1 文字消し、RET で終わる"
  (let ((keys (list #\a #\b #\C-h #\c #\SPC #\d #\RET))
	(shown nil))
    (with-fake-functions ((read-char (&rest args) (pop keys))
			  (minibuffer-prompt (fmt &rest args)
			    (push (apply #'format nil fmt args) shown)))
      (values (ed::tramp-read-password "host: password:")
	      (reverse shown))))
  => "ac d"
  => ("host: password: " "host: password: *" "host: password: **"
      "host: password: *" "host: password: **" "host: password: ***"
      "host: password: ****"))

(deftest tramp-read-password-quit ()
  (let ((keys (list #\a #\C-g)))
    (with-fake-functions ((read-char (&rest args) (pop keys))
			  (minibuffer-prompt (fmt &rest args) nil))
      ;; quit がテストの外に出るとテストの実行そのものが止まるので、ここで捕まえる
      (handler-case (ed::tramp-read-password "password:")
	(quit () :quit))))
  => :quit)

(deftest tramp-upload-script ()
  (values (ed::tramp-upload-script "QUJD")
	  (ed::tramp-upload-script ""))
  => #.(concat "base64 -d > \"$1\" <<'XYZZY_TRAMP_EOF' || exit 1\nQUJD\nXYZZY_TRAMP_EOF\n"
	       ed::*tramp-stat-script* "\necho \"XYZZY-TRAMP-MTIME:$m\"")
  => #.(concat "base64 -d > \"$1\" <<'XYZZY_TRAMP_EOF' || exit 1\nXYZZY_TRAMP_EOF\n"
	       ed::*tramp-stat-script* "\necho \"XYZZY-TRAMP-MTIME:$m\""))

;;; 補完

(deftest tramp-completion-name-p ()
  (mapcar #'ed::remote-completion-name-p
	  '("/ssh:" "/ssh:pri" "/ssh:user@host:/etc/" "C:/foo//ssh:h" "D:/ssh:host:"
	    "C:/foo/bar" "/sftp:host:" "C:/foo/ssh:h" "/plink:h" "/plink:h:/etc/"))
  => (t t t t t nil nil nil t t))

(deftest tramp-directory-name-p ()
  (mapcar #'ed::remote-directory-name-p
	  '("/ssh:host:" "/ssh:host:/" "/ssh:host:/etc/" "/ssh:host:src/"
	    "/ssh:host:/etc/hosts" "/ssh:host" "C:/foo/"))
  => (t t t t nil nil nil))

(deftest tramp-remote-path ()
  (mapcar #'(lambda (name) (ed::tramp-remote-path (tramp-dissect-file-name name)))
	  '("/ssh:h:/etc/hosts" "/ssh:h:" "/ssh:h:~" "/ssh:h:~/" "/ssh:h:~/a/b" "/ssh:h:a/b"
	    "/ssh:h:~user/x"))
  => ("/etc/hosts" "." "." "." "a/b" "a/b" "~user/x"))

(defmacro with-tramp-completion-fakes ((&key entries hosts) &body body)
  "リモートの一覧を ENTRIES ((ディレクトリ 名前...) ...) に、~/.ssh/config の
ホスト名を HOSTS にして BODY を実行する。"
  `(let ((listed nil))
     (with-fake-functions ((ed::tramp-directory-entries (vec)
			     (push (ed::tramp-remote-path vec) listed)
			     (cdr (assoc (ed::tramp-remote-path vec) ,entries :test #'equal)))
			   (ed::tramp-ssh-config-hosts () ,hosts))
       ,@body)))

(deftest tramp-do-completion-file-name ()
  (with-tramp-completion-fakes (:entries '(("/etc/" "hosts" "hostname" "passwd" ".hidden" "ssh/")
					   ("." "a.txt" "src/" ".bashrc")))
    (mapcar #'(lambda (s)
		(multiple-value-list (ed::tramp-do-completion s :file-name-list nil)))
	    '("/ssh:h:/etc/pa" "/ssh:h:/etc/ho" "/ssh:h:/etc/s" "/ssh:h:sr" "/ssh:h:/etc/x")))
  => (("/ssh:h:/etc/passwd" ("passwd") "/ssh:h:/etc/")
      ("/ssh:h:/etc/host" ("hostname" "hosts") "/ssh:h:/etc/")
      ("/ssh:h:/etc/ssh/" ("ssh/") "/ssh:h:/etc/")
      ("/ssh:h:src/" ("src/") "/ssh:h:")
      (:no-match nil "/ssh:h:/etc/")))

(deftest tramp-do-completion-in-minibuffer-window ()
  "ミニバッファのウィンドウから呼ばれても、接続のバッファを set-buffer できる
(ミニバッファのウィンドウでは set-buffer がエラーになる)"
  (with-fake-functions ((ed::tramp-directory-entries (vec)
			  (let ((b (create-new-buffer " *tramp-tests*")))
			    (unwind-protect
				(save-excursion
				  (set-buffer b)
				  '("passwd"))
			      (delete-buffer b)))))
    (let ((*tramp-tests-remote* '(("/etc/passwd" "root:x:0:0" "1"))))
      (with-tramp-tests-env ()
	;; C-x C-f、既定のディレクトリを消して /ssh:h:/etc/pa、TAB、RET を
	;; キーボードマクロとして実行する
	(command-execute (concat (string #\C-x) (string #\C-f)
				 (string #\C-a) (string #\C-k)
				 "/ssh:h:/etc/pa" (string #\TAB) (string #\RET)))
	(values (tramp-buffer-remote-file-name)
		(buffer-substring (point-min) (point-max))))))
  => "/ssh:h:/etc/passwd"
  => "root:x:0:0")

(deftest tramp-do-completion-not-unique ()
  "これ以上補完できないときは、元の文字列そのもの (eq) と候補を返す"
  (with-tramp-completion-fakes (:entries '(("/etc/" "hosts" "hostname")))
    (let ((s "/ssh:h:/etc/host"))
      (multiple-value-bind (result list prefix)
	  (ed::tramp-do-completion s :file-name-list nil)
	(values (or (eq result s) result) (sort list #'string<) prefix))))
  => t
  => ("hostname" "hosts")
  => "/ssh:h:/etc/")

(deftest tramp-do-completion-dot-files-and-directories ()
  (with-tramp-completion-fakes (:entries '(("." "a.txt" "src/" ".bashrc" ".ssh/")))
    (values (multiple-value-list (ed::tramp-do-completion "/ssh:h:.b" :file-name-list nil))
	    (multiple-value-list (ed::tramp-do-completion "/ssh:h:" :directory-name nil))))
  => ("/ssh:h:.bashrc" (".bashrc") "/ssh:h:")
  => ("/ssh:h:src/" ("src/") "/ssh:h:"))

(deftest tramp-do-completion-host ()
  (with-tramp-completion-fakes (:hosts '("prime.example.net" "pi" "work"))
    (mapcar #'(lambda (s)
		(car (multiple-value-list (ed::tramp-do-completion s :file-name-list nil))))
	    '("/ssh:pr" "/ssh:me@w" "C:/foo//ssh:wo" "/ssh:x"
	      ;; plink は ~/.ssh/config を読まないので候補にしない
	      "/plink:pr")))
  => ("/ssh:prime.example.net:" "/ssh:me@work:" "C:/foo//ssh:work:" :no-match :no-completions))

(deftest tramp-ssh-config-hosts ()
  (let* ((home (make-temp-file-name "trt" nil nil t))
	 (dir (merge-pathnames ".ssh/" home)))
    (unwind-protect
	(progn
	  (create-directory dir)
	  (with-open-file (s (merge-pathnames "config" dir) :direction :output)
	    (format s "Host prime prime.example.net~%  HostName 192.0.2.1~%host *.internal work~%Host=pi~%Match host x~%"))
	  (with-fake-functions ((si:getenv (name) (and (equal name "USERPROFILE") home)))
	    (ed::tramp-ssh-config-hosts)))
      (tramp-tests--delete-tree home)))
  => ("prime" "prime.example.net" "work" "pi"))

(deftest tramp-minibuffer-completion ()
  "do-completion-internal (TAB) でリモートのファイル名を補完する"
  (with-tramp-completion-fakes (:entries '(("/etc/" "passwd" "hosts")))
    (with-temp-buffer
      (insert "C:/Users/foo//ssh:h:/etc/pa")
      (values (do-completion-internal (point-min) (point-max) :file-name-list)
	      (buffer-substring (point-min) (point-max))
	      listed)))
  => t
  => "C:/Users/foo//ssh:h:/etc/passwd"
  => ("/etc/"))

(deftest tramp-minibuffer-exit-on-remote-directory ()
  "write-file などでは、リモートのディレクトリで RET を押すと、終わらずに補完の一覧を表示する"
  (with-tramp-completion-fakes (:entries '(("/etc/" "passwd" "hosts")))
    (with-temp-buffer
      (insert "/ssh:h:/etc/")
      (with-fake-functions ((minibuffer-completion-type (&rest args) :file-name)
			    (print-completion-list (list &rest args)
			      (setq listed (list :shown (sort (copy-list list) #'string<)))))
	(values (ed::minibuffer-exit-check)
		listed
		(buffer-substring (point-min) (point-max))))))
  => nil
  => (:shown ("hosts" "passwd"))
  => "/ssh:h:/etc/")

(defun tramp-tests--exit-check (contents type directory-p &optional (files nil) (result t))
  "ミニバッファに CONTENTS が入っているときに RET を押したときの、
(結果 ファイラーに渡した引数 終わったときの値 ミニバッファの内容) を返す。
FILES と RESULT はファイラーの戻り値。"
  (let ((filer-args nil)
	(exit nil))
    (with-temp-buffer
      (insert contents)
      (with-fake-functions
	  ((minibuffer-completion-type (&rest args) type)
	   (minibuffer-dialog-title (&rest args) "title")
	   (ed::minibuffer-add-history (&rest args) nil)
	   (ed::tramp-filer-directory-p (file) directory-p)
	   (ed::tramp-filer-set-directory (dir base) (append-trail-slash dir))
	   (ed::toggle-ime (&rest args) nil)
	   (ed::filer (&rest args) (setq filer-args args) (values files result))
	   (ed::exit-recursive-edit (&optional value) (throw 'exit-check (setq exit (list :exit value))))
	   (ed::quit-recursive-edit (&rest args) (throw 'exit-check (setq exit '(:quit)))))
	(list (catch 'exit-check (and (ed::minibuffer-exit-check) t))
	      filer-args
	      (buffer-substring (point-min) (point-max)))))))

(deftest minibuffer-exit-on-remote-directory-by-filer ()
  "find-file などでリモートのディレクトリを入力すると、ファイラーで選ばせる"
  (values
   (tramp-tests--exit-check "/ssh:h:/etc/" :file-name-list nil
			    '("/ssh:h:/etc/a" "/ssh:h:/etc/b"))
   ;; / で終わっていなくても、ディレクトリなら同じ
   (tramp-tests--exit-check "/ssh:h:/etc" :file-name-list t '("/ssh:h:/etc/a"))
   ;; 既定のディレクトリに続けて入力したとき
   (tramp-tests--exit-check "C:/foo//ssh:h:" :file-name-list nil '("/ssh:h:a"))
   ;; 選ばなければ中止する
   (tramp-tests--exit-check "/ssh:h:/etc/" :file-name-list nil "/ssh:h:/etc/" nil)
   ;; ファイルなら、ファイラーを開かずに終わる
   (tramp-tests--exit-check "/ssh:h:/etc/hosts" :file-name-list nil))
  => ((:exit ("/ssh:h:/etc/a" "/ssh:h:/etc/b")) ("/ssh:h:/etc/" t "title") "/ssh:h:/etc/a")
  => ((:exit ("/ssh:h:/etc/a")) ("/ssh:h:/etc/" t "title") "/ssh:h:/etc/a")
  => ((:exit ("/ssh:h:a")) ("/ssh:h:/" t "title") "/ssh:h:a")
  => ((:quit) ("/ssh:h:/etc/" t "title") "/ssh:h:/etc/")
  => (t nil "/ssh:h:/etc/hosts"))

(deftest minibuffer-exit-on-visited-remote-file ()
  "開いているファイルなら、リモートに問い合わせずに開ける"
  (let ((*tramp-tests-remote* '(("/etc/hosts" "x" "1"))))
    (with-tramp-tests-env ()
      (find-file "/ssh:h:/etc/hosts")
      ;; 問い合わせると、ディレクトリだという答えになる
      (tramp-tests--exit-check "/ssh:h:/etc/hosts" :file-name-list t)))
  => (t nil "/ssh:h:/etc/hosts"))

(deftest minibuffer-exit-on-local-directory ()
  "ローカルのディレクトリは、これまでどおりファイラーで選ばせる"
  (let ((dir (append-trail-slash (get-windows-directory))))
    (let ((r (tramp-tests--exit-check dir :file-name nil (concat dir "a\\b.txt"))))
      (list (equal (first r) (list :exit (concat dir "a/b.txt")))
	    (equal (second r) (list (remove-trail-slash dir) nil "title"))
	    (equal (third r) (concat dir "a/b.txt")))))
  => (t t t))

;;; 開く・保存する

(deftest tramp-find-file-and-save ()
  (let ((*tramp-tests-remote* '(("/home/me/a.txt" "hello" "100"))))
    (with-tramp-tests-env ()
      (find-file "/ssh:me@host:/home/me/a.txt")
      (values (buffer-substring (point-min) (point-max))
	      (tramp-buffer-remote-file-name)
	      (progn
		(goto-char (point-max))
		(insert " world")
		(save-buffer)
		*tramp-tests-uploads*)
	      (buffer-modified-p)
	      (fourth (ed::tramp-buffer-info)))))
  => "hello"
  => "/ssh:me@host:/home/me/a.txt"
  => (("/home/me/a.txt" "hello world" "100"))
  => nil
  => "200")

(deftest tramp-find-file-after-default-directory ()
  "ミニバッファで既定のディレクトリに続けて入力した名前でも開ける"
  (let ((*tramp-tests-remote* '(("/etc/hosts" "127.0.0.1 localhost" "1"))))
    (with-tramp-tests-env ()
      (find-file "C:/Users/foo//ssh:host:/etc/hosts")
      (values (buffer-substring (point-min) (point-max))
	      (tramp-buffer-remote-file-name))))
  => "127.0.0.1 localhost"
  => "/ssh:host:/etc/hosts")

(deftest tramp-find-file-same-buffer ()
  "同じリモートのファイルを開き直すと、同じバッファを返す"
  (let ((*tramp-tests-remote* '(("/tmp/a" "x" "1"))))
    (with-tramp-tests-env ()
      (let ((b1 (progn (find-file "/ssh:host:/tmp/a") (selected-buffer))))
	(insert "modified ")
	(eq b1 (progn (find-file "/ssh:host:/tmp/a") (selected-buffer))))))
  => t)

(deftest tramp-find-new-file ()
  "リモートにないファイルは新しいファイルとして開き、保存すると作る"
  (let ((*tramp-tests-remote* nil))
    (with-tramp-tests-env ()
      (find-file "/ssh:host:/tmp/new.txt")
      (values (buffer-size)
	      (progn
		(insert "new")
		(save-buffer)
		*tramp-tests-uploads*))))
  => 0
  => (("/tmp/new.txt" "new" nil)))

(deftest tramp-default-fileio-encoding ()
  "文字コードを判定できないファイル (ASCII だけ) と新しいファイルは UTF-8 にする。
判定できるファイル (Shift_JIS の日本語) はそのまま。nil ならローカルのファイルと同じ"
  (let ((*tramp-tests-remote* (list (list "/tmp/ascii.txt" (format nil "abc~%def~%") "1")
				    (list "/tmp/sjis.txt" (format nil "日本語~%") "1")
				    (list "/tmp/cookie.txt" (format nil "-*- Encoding: shift_jis -*-~%") "1")))
	(*default-fileio-encoding* *encoding-sjis*))
    (with-tramp-tests-env ()
      (flet ((visit (name)
	       (find-file name)
	       (list (char-encoding-name (buffer-fileio-encoding))
		     (buffer-eol-code))))
	(values (visit "/ssh:host:/tmp/ascii.txt")
		(visit "/ssh:host:/tmp/new.txt")
		(visit "/ssh:host:/tmp/sjis.txt")
		;; ファイルの中で文字コードを指定していれば、それに従う
		(visit "/ssh:host:/tmp/cookie.txt")
		;; 中身は変わらず、変更したことにもならない
		(progn
		  (find-file "/ssh:host:/tmp/ascii.txt")
		  (list (buffer-substring (point-min) (point-max)) (buffer-modified-p)))
		(let ((local (merge-pathnames "local-ascii.txt" ed::*tramp-cache-directory*)))
		  (with-open-file (o local :direction :output)
		    (princ "abc" o))
		  (visit local))
		(let ((*tramp-default-fileio-encoding* nil))
		  (visit "/ssh:other:/tmp/ascii.txt"))))))
  ;; 差し替えた tramp-download は CRLF で書く。改行のないファイルと新しいファイルは
  ;; LF (*remote-default-eol-code*)
  => ("utf8n" 1)
  => ("utf8n" 0)
  => ("sjis" 1)
  => ("sjis" 1)
  => ("abc\ndef\n" nil)
  => ("utf8n" 1)
  => ("utf8n" 1))

(deftest tramp-new-file-saved-as-utf8 ()
  "リモートの新しいファイルに日本語を入力して保存すると UTF-8 になる"
  (let ((*tramp-tests-remote* nil))
    (with-tramp-tests-env ()
      (find-file "/ssh:host:/tmp/new-ja.txt")
      (insert "あ")
      (save-buffer)
      (with-open-file (s (get-buffer-file-name) :encoding :binary)
	(let ((bytes nil))
	  (loop
	    (let ((c (read-char s nil)))
	      (unless c
		(return (nreverse bytes)))
	      (push (char-code c) bytes)))))))
  => (#xe3 #x81 #x82))

(deftest tramp-save-conflict-cancel ()
  "リモートで変更されていて、上書きしなければ変更したままにする"
  (let ((*tramp-tests-remote* '(("/tmp/a" "x" "1"))))
    (with-tramp-tests-env (:upload-result #'(lambda () (values :conflict nil)))
      (find-file "/ssh:host:/tmp/a")
      (insert "y")
      (with-fake-functions ((yes-or-no-p (&rest args) nil))
	(save-buffer))
      (values (and (buffer-modified-p) t) (length *tramp-tests-uploads*))))
  => t
  => 1)

(deftest tramp-save-conflict-overwrite ()
  "リモートで変更されていても、上書きすると更新時刻を確かめずに書き込む"
  (let ((*tramp-tests-remote* '(("/tmp/a" "x" "1")))
	(count 0))
    (with-tramp-tests-env (:upload-result #'(lambda ()
					      (if (= (incf count) 1)
						  (values :conflict nil)
						(values :ok "300"))))
      (find-file "/ssh:host:/tmp/a")
      (insert "y")
      (with-fake-functions ((yes-or-no-p (&rest args) t))
	(save-buffer))
      (values (buffer-modified-p)
	      (mapcar #'third (reverse *tramp-tests-uploads*))
	      (fourth (ed::tramp-buffer-info)))))
  => nil
  => ("1" nil)
  => "300")

(deftest tramp-save-error-keeps-modified ()
  "書き戻せなかったら、エラーにして変更したままにする"
  (let ((*tramp-tests-remote* '(("/tmp/a" "x" "1"))))
    (with-tramp-tests-env (:upload-result #'(lambda () (error "connection refused")))
      (find-file "/ssh:host:/tmp/a")
      (insert "y")
      (values (handler-case (progn (save-buffer) nil)
		(simple-error (c) (format nil "~A" c)))
	      (and (buffer-modified-p) t))))
  => "connection refused"
  => t)

(deftest tramp-rename-to-local-is-not-remote ()
  "emacs-write-file でローカルのファイルにしたら、リモートには書き戻さない"
  (let ((*tramp-tests-remote* '(("/tmp/a" "x" "1"))))
    (with-tramp-tests-env ()
      (find-file "/ssh:host:/tmp/a")
      (let ((local (merge-pathnames "local.txt" ed::*tramp-cache-directory*)))
	(insert "y")
	(emacs-write-file local)
	(insert "z")
	(save-buffer)
	(values (tramp-buffer-remote-file-name) *tramp-tests-uploads*))))
  => nil
  => nil)

(deftest tramp-revert-buffer ()
  "revert-buffer でリモートのファイルを読み直す"
  (let ((*tramp-tests-remote* (list (list "/tmp/a" "old" "1"))))
    (with-tramp-tests-env ()
      (find-file "/ssh:host:/tmp/a")
      (setf (second (first *tramp-tests-remote*)) "new"
	    (third (first *tramp-tests-remote*)) "2")
      (revert-buffer)
      (values (buffer-substring (point-min) (point-max))
	      (fourth (ed::tramp-buffer-info)))))
  => "new"
  => "2")

(deftest tramp-minibuffer-default-directory ()
  "リモートのファイルのバッファでは、find-file の既定のディレクトリが /ssh:HOST:DIR/ になる"
  (let ((*tramp-tests-remote* '(("/etc/hosts" "x" "1") ("a.txt" "y" "1"))))
    (with-tramp-tests-env ()
      (values
       (progn
	 (find-file "/ssh:me@host#22:/etc/hosts")
	 (list (funcall *minibuffer-default-directory-function* (selected-buffer) :file-name-list)
	       (funcall *minibuffer-default-directory-function* (selected-buffer) :file-name)
	       ;; diff などはリモートの名前に対応していないので、ローカルのまま
	       (funcall *minibuffer-default-directory-function* (selected-buffer) :exist-file-name)))
       (progn
	 (find-file "/ssh:host:a.txt")
	 (funcall *minibuffer-default-directory-function* (selected-buffer) :file-name-list))
       (with-temp-buffer
	 (funcall *minibuffer-default-directory-function* (selected-buffer) :file-name-list)))))
  => ("/ssh:me@host#22:/etc/" "/ssh:me@host#22:/etc/" nil)
  => "/ssh:host:"
  => nil)

(deftest tramp-find-file-prompt-default-directory ()
  "C-x C-f のミニバッファには、作業用コピーのディレクトリではなく /ssh:HOST:DIR/ が入る
(src/minibuf.cc の read_filename が *minibuffer-default-directory-function* を呼ぶ)"
  (let ((*tramp-tests-remote* '(("/etc/hosts" "x" "1") ("/etc/passwd" "root:x" "1"))))
    (with-tramp-tests-env ()
      (find-file "/ssh:host:/etc/hosts")
      ;; 既定のディレクトリのあとに passwd と入力して開く
      (command-execute (concat (string #\C-x) (string #\C-f) (string #\C-e)
			       "passwd" (string #\RET)))
      (values (tramp-buffer-remote-file-name)
	      (buffer-substring (point-min) (point-max)))))
  => "/ssh:host:/etc/passwd"
  => "root:x")

(deftest tramp-buffer-list-shows-remote-name ()
  "C-x C-b の一覧には、作業用コピーではなくリモートの名前を出す"
  (let ((*tramp-tests-remote* '(("/etc/hosts" "x" "1"))))
    (with-tramp-tests-env ()
      (find-file "/ssh:me@host:/etc/hosts")
      (unwind-protect
	  (save-window-excursion
	    (list-buffers)
	    (set-buffer "*Buffer List*")
	    (goto-char (point-min))
	    (let ((line (and (scan-buffer "^....hosts" :regexp t)
			     (scan-buffer "/ssh:" :limit (save-excursion (goto-eol) (point)))
			     (buffer-substring (point) (progn (goto-eol) (point))))))
	      (goto-char (point-min))
	      (list line (scan-buffer ed::*tramp-cache-directory*))))
	(when (find-buffer "*Buffer List*")
	  (delete-buffer "*Buffer List*")))))
  => ("/ssh:me@host:/etc/hosts" nil))

(deftest tramp-list-connections ()
  "接続の一覧を表示し、カーソルのある行の接続だけを切断する"
  (let ((*tramp-tests-remote* '(("/etc/hosts" "x" "1")))
	(ed::*tramp-connections* nil)
	(closed nil))
    (with-tramp-tests-env ()
      (find-file "/ssh:me@host:/etc/hosts")
      (setq ed::*tramp-connections*
	    (mapcar #'(lambda (key)
			(ed::make-tramp-connection :key key :busy (string= key "z")))
		    '("z" "me@host" "a|sudo:root")))
      (with-fake-functions
	  ((ed::tramp-connection-alive-p (conn)
	     (string= (ed::tramp-connection-key conn) "me@host"))
	   (ed::tramp-close-connection (conn &optional keep)
	     (push (ed::tramp-connection-key conn) closed)
	     (setq ed::*tramp-connections* (remove conn ed::*tramp-connections*))))
	(save-window-excursion
	  (tramp-list-connections)
	  (flet ((lines ()
		   (goto-line 4)
		   (split-string (buffer-substring (point) (point-max)) #\LFD)))
	    (unwind-protect
		(values (lines)
			(progn
			  (goto-line 5)
			  (ed::tramp-disconnect-this-line)
			  (list closed (lines)))
			;; 通信中の接続は切断しない
			(progn
			  (goto-line 5)
			  (handler-case (ed::tramp-disconnect-this-line)
			    (error () (list :error closed))))
			;; 接続の行ではない
			(progn
			  (goto-line 1)
			  (handler-case (ed::tramp-disconnect-this-line)
			    (error () (list :error closed))))
			(progn
			  (setq ed::*tramp-connections* nil)
			  (tramp-list-connections)
			  (lines)))
	      (delete-buffer (selected-buffer))))))))
  => ("切断          0     a|sudo:root" "接続中        1     me@host" "通信中        0     z")
  => (("me@host") ("切断          0     a|sudo:root" "通信中        0     z"))
  => (:error ("me@host"))
  => (:error ("me@host"))
  => ("(接続はありません)"))

(deftest tramp-buffer-identification ()
  (mapcar #'(lambda (name) (ed::tramp-buffer-identification (tramp-dissect-file-name name)))
	  '("/ssh:prime.dev7.net:/etc/hosts"
	    "/ssh:me@192.168.0.2#22:/etc/hosts"
	    "/ssh:prime|sudo::/etc/hosts"
	    "/ssh:prime|sudo:www@:/etc/hosts"
	    "/ssh:root@prime.lan:/etc/hosts"))
  => ("prime: " "192.168.0.2: " "root@prime: " "prime: " "root@prime: "))

(deftest tramp-display-file-name ()
  "モードラインやタイトルバーには、作業用コピーではなくリモートの名前を表示する"
  (let ((*tramp-tests-remote* (list (list "/etc/hosts" "x" "1"))))
    (with-tramp-tests-env ()
      (find-file "/ssh:prime.example.net|sudo::/etc/hosts")
      (values (get-buffer-display-file-name)
	      (and (string-match "xyzzy-tramp\\|trt" (get-buffer-file-name)) t)
	      ;; 読み直しても変わらない
	      (progn (revert-buffer) (get-buffer-display-file-name))
	      ;; ローカルの別のファイルにしたら表示しない
	      (progn
		(emacs-write-file (merge-pathnames "local.txt" ed::*tramp-cache-directory*))
		(get-buffer-display-file-name)))))
  => "/ssh:prime.example.net|sudo:root@prime.example.net:/etc/hosts"
  => t
  => "/ssh:prime.example.net|sudo:root@prime.example.net:/etc/hosts"
  => nil)

(deftest set-buffer-display-file-name ()
  (with-temp-buffer
    (values
     (handler-case (set-buffer-display-file-name "x") (error () :no-file-name))
     (progn
       (set-buffer-file-name "C:/tmp/display-test.txt")
       (set-buffer-display-file-name "/ssh:h:/tmp/a" nil "h: ")
       (get-buffer-display-file-name))
     (progn
       (set-buffer-file-name "C:/tmp/other.txt")
       (get-buffer-display-file-name))
     (progn
       (set-buffer-file-name "C:/tmp/display-test.txt")
       (set-buffer-display-file-name "/ssh:h:/tmp/a")
       (set-buffer-display-file-name nil)
       (get-buffer-display-file-name))))
  => :no-file-name
  => "/ssh:h:/tmp/a"
  => nil
  => nil)

(deftest tramp-revert-buffer-after-mode-change ()
  "メジャーモードを変えた後でも、revert-buffer でリモートのファイルを読み直す"
  (let ((*tramp-tests-remote* (list (list "/tmp/a" "old" "1"))))
    (with-tramp-tests-env ()
      (find-file "/ssh:host:/tmp/a")
      (lisp-mode)
      (setf (second (first *tramp-tests-remote*)) "new")
      (revert-buffer)
      (buffer-substring (point-min) (point-max))))
  => "new")

(deftest tramp-find-directory-error ()
  (with-tramp-tests-env ()
    (find-file "/ssh:host:/tmp/"))
  !! simple-error)

;;; 作業用コピーの後始末

(defun tramp-tests--files ()
  "作業用コピーのディレクトリに残っているファイルの名前 (記録ファイルを除く)"
  (sort (remove "%files"
		(mapcar #'file-namestring
			(directory ed::*tramp-cache-directory* :absolute t :recursive t
				   :file-only t))
		:test #'equal)
	#'string<))

(defun tramp-tests--old-session (name lines &rest files)
  "異常終了した xyzzy が残したセッションのフォルダを作る"
  (let ((dir (append-trail-slash (merge-pathnames name ed::*tramp-cache-directory*))))
    (create-directory dir)
    (dolist (f files)
      (with-open-file (s (concat dir f) :direction :output)
	(princ f s)))
    (with-open-file (s (concat dir "%files") :direction :output)
      (dolist (l lines)
	(format s "~A ~A~A~%" (car l) dir (cdr l))))
    dir))

(deftest tramp-copy-deleted-with-buffer ()
  "バッファを閉じると、作業用コピーとバックアップと自動セーブファイルを消す。
記録にないファイルと、ほかのバッファのコピーは消さない"
  (let ((*tramp-tests-remote* '(("/tmp/a" "x" "1") ("/tmp/b" "y" "1"))))
    (with-tramp-tests-env ()
      (find-file "/ssh:host:/tmp/b")
      (find-file "/ssh:host:/tmp/a")
      (let ((buffer (selected-buffer))
	    (dir (directory-namestring (get-buffer-file-name))))
	(dolist (f '("a~" "a.1~" "#a#" "ab~" "a.txt"))
	  (with-open-file (s (concat dir f) :direction :output)
	    (princ f s)))
	(let ((before (tramp-tests--files)))
	  (delete-buffer buffer)
	  (dotimes (i 20)
	    (sleep-for 0.1) (do-events)	; sit-for は、キー入力があると待たない
	    (unless (file-exist-p (concat dir "a"))
	      (return)))
	  (values before (tramp-tests--files))))))
  => ("#a#" "a" "a.1~" "a.txt" "ab~" "a~" "b")
  => ("a.txt" "ab~" "b"))

(defun tramp-tests--cancel-delete (buffer) nil)

(deftest tramp-copy-kept-when-delete-canceled ()
  "あとのフックがバッファの削除を取り消したら、作業用コピーは消さない"
  (let ((*tramp-tests-remote* '(("/tmp/a" "x" "1"))))
    (with-tramp-tests-env ()
      (find-file "/ssh:host:/tmp/a")
      (let ((buffer (selected-buffer)))
	(add-hook 'ed::*delete-buffer-hook* 'tramp-tests--cancel-delete)
	(unwind-protect
	    (delete-buffer buffer)
	  (delete-hook 'ed::*delete-buffer-hook* 'tramp-tests--cancel-delete))
	(sit-for 0.3)
	(values (deleted-buffer-p buffer)
		(tramp-tests--files)
		(tramp-buffer-remote-file-name buffer)))))
  => nil
  => ("a")
  => "/ssh:host:/tmp/a")

(deftest tramp-unsaved-copy-is-kept ()
  "リモートに保存できなかった内容は、閉じても、開き直しても、終了しても残す"
  (let ((*tramp-tests-remote* '(("/tmp/a" "x" "1"))))
    (with-tramp-tests-env (:upload-result #'(lambda () (error "connection refused")))
      (find-file "/ssh:host:/tmp/a")
      (insert "new ")
      (ignore-errors (save-buffer))
      (set-buffer-modified-p nil)
      (delete-buffer (selected-buffer))
      (ed::tramp-sweep-copies)
      (let ((after-close (remove "a.1~" (tramp-tests--files) :test #'equal)))
	(find-file "/ssh:host:/tmp/a")
	(let ((reopened (buffer-substring (point-min) (point-max))))
	  (ed::tramp-end-sessions)
	  (values after-close
		  reopened
		  (remove "a.1~" (tramp-tests--files) :test #'equal)
		  (tramp-tests--read
		   (find "%unsaved-1" (directory ed::*tramp-cache-directory*
						 :absolute t :recursive t :file-only t)
			 :test #'string-match)))))))
  => ("a")
  => "x"
  => ("a%unsaved-1")
  => "new x")

(deftest tramp-copy-deleted-after-retry ()
  "保存に失敗しても、あとで書き戻せれば、閉じたときに消す"
  (let ((*tramp-tests-remote* '(("/tmp/a" "x" "1")))
	(fail t))
    (with-tramp-tests-env (:upload-result #'(lambda ()
					      (if fail
						  (error "connection refused")
						(values :ok "2"))))
      (find-file "/ssh:host:/tmp/a")
      (insert "y")
      (ignore-errors (save-buffer))
      (setq fail nil)
      (save-buffer)
      (delete-buffer (selected-buffer))
      (ed::tramp-sweep-copies)
      (tramp-tests--files)))
  => nil)

(deftest tramp-end-sessions-deletes-all ()
  "xyzzy を終了するときに、開いているファイルの作業用コピーとフォルダを消す"
  (let ((*tramp-tests-remote* '(("/tmp/a" "x" "1") ("/etc/b" "y" "1"))))
    (with-tramp-tests-env ()
      (find-file "/ssh:host:/tmp/a")
      (find-file "/ssh:host:/etc/b")
      (let ((before (tramp-tests--files)))
	(ed::tramp-end-sessions)
	(values before
		(directory ed::*tramp-cache-directory* :recursive t)))))
  => ("a" "b")
  => nil)

(deftest tramp-failed-download-leaves-no-copy ()
  "開けなかったら、途中まで作った作業用コピーを消す"
  (with-tramp-tests-env ()
    (with-fake-functions
	((ed::tramp-download (vec local)
	   (with-open-file (s local :direction :output) (princ "part" s))
	   (error "connection lost")))
      (values (handler-case (progn (find-file "/ssh:host:/tmp/a") nil)
		(simple-error (c) (format nil "~A" c)))
	      (tramp-tests--files))))
  => "connection lost"
  => nil)

(deftest tramp-clean-old-sessions ()
  "異常終了した xyzzy のコピーを消す。リモートに保存できていないものと、
自動セーブファイルがあるものは残す。記録にないファイルやフォルダには触らない"
  (with-tramp-tests-env ()
    (tramp-tests--old-session "s1" '(("+" . "a") ("!" . "a") ("=" . "a")) "a" "a~")
    (tramp-tests--old-session "s2" '(("+" . "b") ("!" . "b") ("+" . "c")) "b" "c")
    (tramp-tests--old-session "s3" '(("+" . "d")) "d" "#d#")
    (tramp-tests--old-session "s4" '(("+" . "e")) "e" "mine")
    (tramp-tests--old-session "s5" '(("+" . "../outside")))
    (create-directory (merge-pathnames "other" ed::*tramp-cache-directory*))
    (with-open-file (s (merge-pathnames "outside" ed::*tramp-cache-directory*)
		       :direction :output)
      (princ "x" s))
    (let ((kept (ed::tramp-clean-old-sessions
		 (append-trail-slash ed::*tramp-cache-directory*))))
      (values (sort (mapcar #'file-namestring kept) #'string<)
	      (sort (directory ed::*tramp-cache-directory* :recursive t :file-only t)
		    #'string<)
	      (sort (directory ed::*tramp-cache-directory* :directory-only t) #'string<))))
  => ("#d#" "b")
  => ("outside" "s2/%files" "s2/b" "s3/#d#" "s3/%files" "s3/d" "s4/mine")
  => ("other/" "s2/" "s3/" "s4/"))

(deftest tramp-clean-old-sessions-skips-running ()
  "ほかの xyzzy が使っているフォルダのコピーは消さない"
  (let ((*tramp-tests-remote* '(("/tmp/a" "x" "1"))))
    (with-tramp-tests-env ()
      (find-file "/ssh:host:/tmp/a")
      (values (ed::tramp-clean-old-sessions
	       (append-trail-slash ed::*tramp-cache-directory*))
	      (tramp-tests--files))))
  => nil
  => ("a"))

;;; 名前を付けて保存

(defun tramp-tests--exist-p (vec)
  (and (assoc (fifth vec) *tramp-tests-remote* :test #'equal) t))

(deftest tramp-emacs-write-file ()
  "リモートの別の名前に保存すると、以後はそのファイルのバッファになる"
  (let ((*tramp-tests-remote* '(("/etc/a" "x" "1") ("/etc/b" "y" "1")))
	(asked nil))
    (with-tramp-tests-env ()
      (with-fake-functions
	  ((ed::tramp-file-exist-p (vec) (tramp-tests--exist-p vec))
	   (yes-or-no-p (&rest args) (push (apply #'format nil args) asked) nil))
	(find-file "/ssh:h:/etc/a")
	(let ((old (get-buffer-file-name)))
	  (values
	   (progn
	     (insert "1")
	     (list (emacs-write-file "/ssh:h:/tmp/new")
		   (ed::buffer-persistent-file-name)
		   (buffer-name (selected-buffer))
		   (buffer-modified-p)
		   (file-exist-p old)
		   *tramp-tests-uploads*))
	   (progn
	     (setq *tramp-tests-uploads* nil)
	     (insert "2")
	     (save-buffer)
	     *tramp-tests-uploads*)
	   ;; すでにあるファイルで「いいえ」と答えたら、何もしない
	   (list (emacs-write-file "/ssh:h:/etc/b")
		 (ed::buffer-persistent-file-name)
		 asked)
	   ;; 同じ名前なら、ふつうの保存
	   (progn
	     (setq *tramp-tests-uploads* nil)
	     (emacs-write-file "/ssh:h:/tmp/new")
	     *tramp-tests-uploads*)
	   (handler-case (rename "/ssh:h:/tmp/z")
	     (error () (ed::buffer-persistent-file-name))))))))
  => (t "/ssh:h:/tmp/new" "new" nil nil (("/tmp/new" "1x" nil)))
  => (("/tmp/new" "12x" "200"))
  => (nil "/ssh:h:/tmp/new" ("/ssh:h:/etc/b\nはすでに存在します。上書きしますか?"))
  => (("/tmp/new" "12x" "200"))
  => "/ssh:h:/tmp/new")

(deftest tramp-emacs-write-file-from-local ()
  "ファイル名のないバッファも、リモートに保存できる"
  (let ((*tramp-tests-remote* nil))
    (with-tramp-tests-env ()
      (with-fake-functions
	  ((ed::tramp-file-exist-p (vec) (tramp-tests--exist-p vec)))
	(set-buffer (create-new-buffer "*untitled*"))
	(insert "abc")
	(list (emacs-write-file "/ssh:h:/tmp/n.txt")
	      (ed::buffer-persistent-file-name)
	      (and (buffer-modified-p) t)
	      *tramp-tests-uploads*))))
  => (t "/ssh:h:/tmp/n.txt" nil (("/tmp/n.txt" "abc" nil))))

(deftest tramp-emacs-write-file-failure ()
  "書き込めなければ、元のファイルのバッファのまま、変更も残る"
  (let ((*tramp-tests-remote* '(("/etc/a" "x" "1"))))
    (with-tramp-tests-env (:upload-result #'(lambda () (error "denied")))
      (with-fake-functions
	  ((ed::tramp-file-exist-p (vec) (tramp-tests--exist-p vec)))
	(find-file "/ssh:h:/etc/a")
	(insert "1")
	(list (handler-case (emacs-write-file "/ssh:h:/root/x")
		(error () :error))
	      (ed::buffer-persistent-file-name)
	      (and (buffer-modified-p) t)
	      (file-exist-p (get-buffer-file-name))
	      (length (ed::tramp-session-copies (car ed::*tramp-sessions*)))))))
  => (:error "/ssh:h:/etc/a" t t 1))

(deftest tramp-write-file ()
  "write-file はリモートに書き込むだけで、バッファのファイルは変えない"
  (let ((*tramp-tests-remote* '(("/etc/a" "x" "1"))))
    (with-tramp-tests-env ()
      (with-fake-functions
	  ((ed::tramp-file-exist-p (vec) (tramp-tests--exist-p vec))
	   (yes-or-no-p (&rest args) nil))
	(find-file "/ssh:h:/etc/a")
	(insert "1")
	(list (write-file "/ssh:h:/tmp/c")
	      (write-file "/ssh:h:/etc/a")	; いいえ
	      (write-file "/ssh:h:/etc/a" t)	; 確認しない
	      *tramp-tests-uploads*
	      (ed::buffer-persistent-file-name)
	      (and (buffer-modified-p) t)
	      (handler-case (append-file "/ssh:h:/etc/a") (error () :error))
	      (handler-case (write-file "/ssh:h:/etc/") (error () :error))))))
  => (t nil t (("/etc/a" "1x" nil) ("/tmp/c" "1x" nil)) "/ssh:h:/etc/a" t :error :error))

(deftest tramp-save-as-dialog ()
  "リモートのファイルでは、Windows のダイアログではなくリモートの名前を初期値にして聞く"
  (let ((*tramp-tests-remote* '(("/etc/a" "x" "1")))
	(default nil)
	(ed::*minibuffer-file-name-history* nil))
    (with-tramp-tests-env ()
      (with-fake-functions
	  ((ed::tramp-file-exist-p (vec) (tramp-tests--exist-p vec))
	   (read-file-name (prompt &rest args)
	     (setq default (getf args :default))
	     "/ssh:h:/tmp/d")
	   (file-name-dialog (&rest args) (error "dialog")))
	(find-file "/ssh:h:/etc/a")
	(list (save-as-dialog) default (ed::buffer-persistent-file-name)))))
  => (t "/ssh:h:/etc/a" "/ssh:h:/tmp/d"))

(deftest tramp-find-other-file-default ()
  "find-other-file の初期値はリモートの名前"
  (let ((*tramp-tests-remote* '(("/etc/a" "x" "1") ("/etc/ab" "y" "1")))
	(ed::*minibuffer-file-name-history* nil)
	(*find-other-file-requires-file-name* t))
    (with-tramp-tests-env ()
      (find-file "/ssh:h:/etc/a")
      (command-execute (concat (string #\C-x) (string #\C-v) "b" (string #\RET)))
      (ed::buffer-persistent-file-name)))
  => "/ssh:h:/etc/ab")

;;; セッション

(defun tramp-tests--session (answer &key fail)
  "リモートのファイル 3 個のセッションを保存して読み込む。"
  (let ((*tramp-tests-remote* '(("/etc/a" "abc" "1") ("/etc/b" "y" "1")))
	(asked nil) (shown nil) (tried nil)
	(ed::*session-unopened-remote-info* nil))
    (with-tramp-tests-env ()
      (with-fake-functions
	  ((ed::tramp-file-exist-p (vec)
	     (push (fifth vec) tried)
	     (when (equal (third vec) fail) (error "timeout"))
	     (tramp-tests--exist-p vec))
	   (message-box (message &optional title styles &rest args)
	     (if (member :question styles)
		 (progn (push message asked) answer)
	       (push message shown))))
	(find-file "/ssh:h1:/etc/a")
	(goto-char 2)
	(find-file "/ssh:h2:/etc/a")
	(find-file "/ssh:h2:/etc/b")
	(flet ((remotes (info)
		 (sort (remove-if-not #'remote-file-name-p (mapcar #'car info))
		       #'string<))
	       (opened ()
		 (sort (remove-if-not #'remote-file-name-p
				      (mapcar #'ed::buffer-persistent-file-name (buffer-list)))
		       #'string<)))
	  (let ((info (remove-if-not #'(lambda (i) (remote-file-name-p (car i)))
				     (ed::list-buffer-info))))
	    (dolist (b (buffer-list))
	      (when (remote-file-name-p (ed::buffer-persistent-file-name b))
		(delete-buffer b)))
	    (ed::restore-buffer-info info)
	    (let ((b (ed::find-persistent-file-buffer "/ssh:h1:/etc/a")))
	      (list (remotes info)
		    (length asked)
		    (opened)
		    (and b (save-excursion (set-buffer b) (point)))
		    shown
		    (length tried)
		    ;; 開かなかったものも、次に保存したときに残る
		    (remotes (ed::list-buffer-info))))))))))

(deftest tramp-session-restore ()
  "セッションにはリモートの名前を記録し、1 回だけ確認して開く"
  (tramp-tests--session :yes)
  => (("/ssh:h1:/etc/a" "/ssh:h2:/etc/a" "/ssh:h2:/etc/b") 1
      ("/ssh:h1:/etc/a" "/ssh:h2:/etc/a" "/ssh:h2:/etc/b") 2 nil 3
      ("/ssh:h1:/etc/a" "/ssh:h2:/etc/a" "/ssh:h2:/etc/b")))

(deftest tramp-session-restore-later ()
  "「あとで」か、ダイアログを閉じたときは、接続しない。次に保存するときに記録を消さない"
  (values (tramp-tests--session :button3) (tramp-tests--session :cancel))
  => (("/ssh:h1:/etc/a" "/ssh:h2:/etc/a" "/ssh:h2:/etc/b") 1 nil nil nil 0
      ("/ssh:h1:/etc/a" "/ssh:h2:/etc/a" "/ssh:h2:/etc/b"))
  => (("/ssh:h1:/etc/a" "/ssh:h2:/etc/a" "/ssh:h2:/etc/b") 1 nil nil nil 0
      ("/ssh:h1:/etc/a" "/ssh:h2:/etc/a" "/ssh:h2:/etc/b")))

(deftest tramp-session-restore-declined ()
  "「いいえ」なら接続せず、次に保存するときに記録から外す"
  (tramp-tests--session :no)
  => (("/ssh:h1:/etc/a" "/ssh:h2:/etc/a" "/ssh:h2:/etc/b") 1 nil nil nil 0 nil))

(deftest tramp-session-restore-unreachable-host ()
  "つながらないホストは 1 回だけ試し、残りは開く"
  (tramp-tests--session :yes :fail "h2")
  => (("/ssh:h1:/etc/a" "/ssh:h2:/etc/a" "/ssh:h2:/etc/b") 1
      ("/ssh:h1:/etc/a") 2
      ("次のリモートのファイルは開けませんでした。\n\n  /ssh:h2:/etc/a\n  /ssh:h2:/etc/b") 2
      ("/ssh:h1:/etc/a" "/ssh:h2:/etc/a" "/ssh:h2:/etc/b")))

(deftest tramp-find-file-point ()
  "開いたときのカーソルはファイルの先頭"
  (let ((*tramp-tests-remote* '(("/etc/a" "abc\ndef\n" "1"))))
    (with-tramp-tests-env ()
      (find-file "/ssh:h:/etc/a")
      (point)))
  => 0)

;;; insert-file / read-file

(deftest tramp-insert-file ()
  "リモートのファイルをカーソルの位置に挿入する。一時ファイルは残さない"
  (let ((*tramp-tests-remote* '(("/etc/a" "abc" "1")))
	(temps nil))
    (with-tramp-tests-env ()
      (with-temp-buffer
	(insert "12")
	(goto-char 1)
	(let ((make (symbol-function 'make-temp-file-name)))
	  (with-fake-functions
	      ((make-temp-file-name (&rest args)
		 (let ((f (apply make args))) (push f temps) f)))
	    (insert-file "/ssh:h:/etc/a")
	    (list (buffer-substring (point-min) (point-max))
		  (get-buffer-file-name)
		  (handler-case (insert-file "/ssh:h:/etc/none") (error () :error))
		  (handler-case (insert-file "/ssh:h:/etc/") (error () :error))
		  (buffer-substring (point-min) (point-max))
		  (plusp (length temps))
		  (some #'file-exist-p temps)))))))
  => ("1abc2" nil :error :error "1abc2" t nil))

(deftest tramp-read-file ()
  "バッファの内容を置き換える。バッファのファイルは変えず、読めなければ内容も変えない"
  (let ((*tramp-tests-remote* '(("/etc/a" "abc" "1") ("/etc/b" "xyz" "1"))))
    (with-tramp-tests-env ()
      (find-file "/ssh:h:/etc/a")
      (list (progn (read-file "/ssh:h:/etc/b")
	      (buffer-substring (point-min) (point-max)))
	    (ed::buffer-persistent-file-name)
	    (handler-case (read-file "/ssh:h:/etc/none") (error () :error))
	    (buffer-substring (point-min) (point-max)))))
  => ("xyz" "/ssh:h:/etc/a" :error "xyz"))

(deftest tramp-insert-file-default-directory ()
  "リモートのファイルのバッファでは、対応しているコマンドだけリモートを初期値にする"
  (let ((*tramp-tests-remote* '(("/etc/a" "abc" "1"))))
    (with-tramp-tests-env ()
      (find-file "/ssh:h:/etc/a")
      (mapcar #'(lambda (command)
		  (let ((*this-command* command))
		    (declare (special *this-command*))
		    (ed::tramp-minibuffer-default-directory (selected-buffer) :exist-file-name)))
	      '(insert-file read-file diff))))
  => ("/ssh:h:/etc/" "/ssh:h:/etc/" nil))

;;; リモートのシェル (tramp-shell.l)

(require "tramp-shell")

(deftest tramp-remote-shell-command-shell ()
  "対話用のシェルでは、端末を割り当て、エコーを止める"
  (let ((*tramp-ssh-program* "ssh")
	(*tramp-ssh-arguments* nil)
	(*tramp-plink-program* "plink")
	(*tramp-plink-arguments* nil)
	(ed::*tramp-shell-script* "exec \"$s\""))
    (values
     (ed::tramp-ssh-command-line (tramp-dissect-file-name "/ssh:h:/") t nil nil t)
     (ed::tramp-remote-shell-command (tramp-dissect-file-name "/ssh:h|sudo:www@:/") t)
     (ed::tramp-plink-command-line (tramp-dissect-file-name "/plink:h:/") t)))
  => "ssh -tt -e none -- h \"stty -echo -onlcr; exec sh -c 'exec \\\"$s\\\"'\""
  => "stty -echo -onlcr; exec sudo -S -H -p 'XYZZY-TRAMP-SUDO-PASSWORD:' -u 'www' -- sh -c 'cd; echo XYZZY-TRAMP-SUDO-OK; exec \"$s\"'"
  => "plink -ssh -t h \"echo XYZZY-TRAMP-START; stty -echo -onlcr; exec sh -c 'exec \\\"$s\\\"'\"")

(deftest tramp-shell-of-remote-buffer ()
  "リモートのファイルのバッファでは、そのディレクトリでリモートのシェルを開く"
  (let ((*tramp-tests-remote* '(("/etc/a" "abc" "1") ("b" "abc" "1")))
	(vecs nil))
    (with-tramp-tests-env ()
      (with-fake-functions ((ed::tramp-shell (vec) (push (tramp-make-file-name vec) vecs) t))
	(find-file "/ssh:h|sudo::/etc/a")
	(shell)
	(find-file "/ssh:h:b")
	(shell)))
    (nreverse vecs))
  => ("/ssh:h|sudo:root@h:/etc/" "/ssh:h:"))

(deftest tramp-shell-local-with-argument ()
  "前置引数を付けるか、リモートのバッファでなければ、ローカルのシェルを開く"
  (let ((*tramp-tests-remote* '(("/etc/a" "abc" "1")))
	(calls nil))
    (with-tramp-tests-env ()
      (with-fake-functions ((ed::tramp-shell (vec) (push :remote calls))
			    (make-process (&rest args) (push (buffer-name (selected-buffer)) calls)))
	(find-file "/ssh:h:/etc/a")
	(shell t)
	(with-temp-buffer
	  (shell))))
    calls)
  => ("*Shell*" "*Shell*"))

(defun tramp-tests--shell-prompt (text input)
  "シェルの出力が TEXT、そのあとに入力した文字列が INPUT のときのプロンプトを返す。"
  (with-temp-buffer
    (insert text)
    (let ((marker (make-marker)))
      (set-marker marker)
      (insert input)
      (with-fake-functions ((ed::tramp-shell-running-p (buffer) t)
			    (buffer-process (&optional buffer) nil)
			    (process-marker (process) marker))
	(ed::tramp-shell-password-prompt (selected-buffer))))))

(deftest tramp-shell-password-prompt ()
  (mapcar #'(lambda (x) (apply #'tramp-tests--shell-prompt x))
	  '(("$ \n[sudo] password for me: " "")
	    ("Password:" "")
	    ("[sudo] me のパスワード: " "")
	    ("Enter PIN: " "")
	    ;; 入力を始めていれば聞かない
	    ("Password:" "x")
	    ;; プロンプトではない
	    ("password: \n$ " "")
	    ("shipping address: " "")
	    ("$ " "")))
  => ("[sudo] password for me: " "Password:" "[sudo] me のパスワード: " "Enter PIN: "
      nil nil nil nil))

(deftest tramp-shell-default-directory ()
  "リモートのシェルのバッファでは、起動したディレクトリを find-file などの既定にする"
  (with-temp-buffer
    (let ((ed::*tramp-shells* (make-hash-table :test #'eq)))
      (setf (gethash (selected-buffer) ed::*tramp-shells*)
	    (tramp-dissect-file-name "/ssh:h:/etc/"))
      (ed::tramp-minibuffer-default-directory (selected-buffer) :file-name)))
  => "/ssh:h:/etc/")

(deftest tramp-shell-local-directory ()
  "リモートのバッファから開いたローカルのシェルは、作業用コピーのフォルダで始めない"
  (let ((*tramp-tests-remote* '(("/etc/a" "abc" "1")))
	(dir nil))
    (with-tramp-tests-env ()
      (with-fake-functions ((make-process (&rest args) (setq dir (default-directory))))
	(find-file "/ssh:h:/etc/a")
	(shell t)))
    (path-equal dir (user-homedir-pathname)))
  => t)

;;; コンテナ (/docker:)

(deftest tramp-dissect-file-name-docker ()
  (values
   (mapcar #'tramp-dissect-file-name
	   '("/docker:web:/etc/hosts" "/docker:me@my_app.1-a:x" "C:/foo//docker:web:/"))
   (mapcar #'(lambda (name) (tramp-make-file-name (tramp-dissect-file-name name)))
	   '("/docker:web:/etc/hosts" "C:/foo//docker:me@web:"))
   (mapcar #'(lambda (name) (ed::tramp-connection-id (tramp-dissect-file-name name)))
	   '("/docker:web:/" "/docker:me@web:/" "/ssh:web:/")))
  => (("docker" nil "web" nil "/etc/hosts" nil)
      ("docker" "me" "my_app.1-a" nil "x" nil)
      ("docker" nil "web" nil "/" nil))
  => ("/docker:web:/etc/hosts" "/docker:me@web:")
  => ("docker:web" "docker:me@web" "web"))

(deftest tramp-dissect-file-name-docker-port ()
  (tramp-dissect-file-name "/docker:web#22:/etc/hosts")
  !! simple-error)

(deftest tramp-dissect-file-name-docker-sudo ()
  (tramp-dissect-file-name "/docker:web|sudo::/etc/hosts")
  !! simple-error)

(deftest tramp-docker-command-line ()
  (let ((*tramp-docker-program* "C:/Program Files/x/docker.exe"))
    (values
     (ed::tramp-docker-command-line (tramp-dissect-file-name "/docker:web:/etc/hosts"))
     (ed::tramp-docker-command-line (tramp-dissect-file-name "/docker:-x@web:"))))
  => "\"C:\\Program Files\\x\\docker.exe\" exec -i web sh -c \"cd 2>/dev/null; exec sh\""
  => "\"C:\\Program Files\\x\\docker.exe\" exec -i -u -x web sh -c \"cd 2>/dev/null; exec sh\"")

(deftest tramp-docker-command-line-option ()
  "- で始まるコンテナの名前は、オプションとして解釈されるのでエラーにする"
  (let ((*tramp-docker-program* "C:/docker.exe"))
    (ed::tramp-docker-command-line (tramp-dissect-file-name "/docker:--privileged:/")))
  !! simple-error)

(deftest tramp-docker-program-not-found ()
  (let ((*tramp-docker-program* "xyzzy-no-such-program"))
    (ed::tramp-docker-program))
  !! simple-error)

(deftest tramp-docker-remote-name ()
  "読み込み前の判定でも、コンテナの名前をリモートとして扱う"
  (mapcar #'(lambda (fn)
	      (mapcar #'(lambda (name) (and (funcall fn name) t))
		      '("/docker:web:/etc/a" "/docker:web:/etc/" "/docker:we")))
	  '(remote-file-name-p ed::remote-completion-name-p ed::remote-directory-name-p
	    ed::filer-remote-name-p))
  => ((t t nil) (t t t) (nil t nil) (t t nil)))

(deftest tramp-docker-complete-container ()
  (with-fake-functions ((ed::tramp-docker-containers () '("web" "web-db" "app")))
    (mapcar #'(lambda (s)
		(multiple-value-list (ed::tramp-do-completion s :file-name nil)))
	    '("/docker:a" "/docker:me@a" "/docker:web-")))
  => (("/docker:app:" ("app:") "/docker:")
      ("/docker:me@app:" ("app:") "/docker:me@")
      ("/docker:web-db:" ("web-db:") "/docker:")))

(deftest tramp-docker-buffer-identification ()
  "コンテナの名前の . から後ろを、ドメイン名として省かない"
  (mapcar #'(lambda (name)
	      (ed::tramp-buffer-identification (tramp-dissect-file-name name)))
	  '("/docker:my.app:/a" "/docker:root@my.app:/a" "/ssh:my.app:/a"))
  => ("my.app: " "root@my.app: " "my: "))

(deftest tramp-docker-no-publickey ()
  (let ((*tramp-password-cache* t) (*tramp-use-pseudo-console* t))
    (with-fake-functions ((ed::tramp-cached-passphrase-p (vec) (error "called")))
      (ed::tramp-use-publickey-only-p (tramp-dissect-file-name "/docker:web:/"))))
  => nil)

(deftest tramp-docker-shell-command-line ()
  "対話用のシェルでは端末を割り当て、目印の環境変数を付ける"
  (let ((*tramp-docker-program* "C:/docker.exe")
	(ed::*tramp-docker-login-shell-script* "")
	(ed::*tramp-shell-script* "exec \"$s\""))
    (ed::tramp-docker-command-line (tramp-dissect-file-name "/docker:me@web:/") "1-2"))
  => "C:\\docker.exe exec -it -e XYZZY_TRAMP_SHELL=1-2 -u me web sh -c \"stty -echo -onlcr; cd 2>/dev/null; echo XYZZY-TRAMP-PID:$$; exec \\\"$s\\\"\"")

(deftest tramp-docker-sweep-shells ()
  "docker が終わったシェルだけをコンテナの中でも止め、終了するときはすべて止める"
  (let ((ed::*tramp-docker-shells* (list (list :p1 :v1 :s1) (list :p2 :v2 :s2) (list :p3 :v3 :s3)))
	(killed nil))
    (with-fake-functions
	((process-status (p) (if (eq p :p2) :exit :run))
	 (ed::tramp-docker-kill-shell (vec shell) (push (list vec shell) killed)))
      (list (progn (ed::tramp-docker-sweep-shells) (prog1 killed (setq killed nil)))
	    (mapcar #'car ed::*tramp-docker-shells*)
	    (progn (ed::tramp-docker-end-shells) (reverse killed))
	    ed::*tramp-docker-shells*)))
  => (((:v2 :s2)) (:p1 :p3) ((:v1 :s1) (:v3 :s3)) nil))

(deftest tramp-docker-kill-shell ()
  (let ((*tramp-docker-program* "C:/docker.exe")
	(ed::*tramp-docker-kill-script* "SCRIPT")
	(commands nil))
    (with-fake-functions ((call-process (command &rest args) (push command commands)))
      (ed::tramp-docker-kill-shell (tramp-dissect-file-name "/docker:me@web:/") '("12" . "1-2"))
      (ed::tramp-docker-kill-shell (tramp-dissect-file-name "/docker:web:/") '(nil . "1-2")))
    (reverse commands))
  => ("C:\\docker.exe exec -u me web sh -c SCRIPT sh XYZZY_TRAMP_SHELL=1-2 12"
      "C:\\docker.exe exec web sh -c SCRIPT sh XYZZY_TRAMP_SHELL=1-2 \"\""))

(deftest tramp-find-file-case ()
  "大文字と小文字だけが違う名前のファイルを、別のファイルとして開いて保存する"
  (let ((*tramp-tests-remote* '(("/d/README" "upper" "1") ("/d/readme" "lower" "2")
				("/d/Sub" "file" "3") ("/d/sub/x" "inner" "4"))))
    (with-tramp-tests-env ()
      (flet ((text (path)
	       (find-file (concat "/ssh:h:" path))
	       (buffer-substring (point-min) (point-max))))
	(list (text "/d/README") (text "/d/readme") (text "/d/README")
	      (text "/d/Sub") (text "/d/sub/x")
	      (progn (find-file "/ssh:h:/d/readme")
		(insert "+")
		(save-buffer)
		(mapcar #'(lambda (x) (list (first x) (second x))) *tramp-tests-uploads*))
	      (text "/d/README")))))
  => ("upper" "lower" "upper" "file" "inner" (("/d/readme" "+lower")) "upper"))

;;; WSL のシェル

(deftest tramp-wsl-vec ()
  (mapcar #'(lambda (dir)
	      (let ((vec (ed::tramp-wsl-vec dir)))
		(and vec (list (third vec) (fifth vec) (tramp-make-file-name vec)
			       (ed::tramp-connection-id vec)))))
	  '("//wsl.localhost/Ubuntu-24.04/home/me/" "//wsl$/Ubuntu/" "//WSL.LOCALHOST/Ubuntu"
	    "//wsl.localhost/" "//wslx/Ubuntu/" "//server/wsl$/Ubuntu/" "C:/wsl$/Ubuntu/" nil))
  => (("Ubuntu-24.04" "/home/me/" "//wsl.localhost/Ubuntu-24.04/home/me/" "wsl:Ubuntu-24.04")
      ("Ubuntu" "/" "//wsl$/Ubuntu/" "wsl:Ubuntu")
      ("Ubuntu" "/" "//WSL.LOCALHOST/Ubuntu/" "wsl:Ubuntu")
      nil nil nil nil nil))

(deftest tramp-wsl-command-line ()
  (let ((ed::*tramp-wsl-script* "OUTER") (ed::*tramp-shell-script* "INNER")
	(ed::*tramp-docker-login-shell-script* ""))
    (with-fake-functions ((ed::tramp-wsl-program () "C:\\w\\wsl.exe"))
      (ed::tramp-wsl-command-line (ed::tramp-wsl-vec "//wsl$/My Distro/tmp/"))))
  => "C:\\w\\wsl.exe -d \"My Distro\" --exec sh -c OUTER sh \"unset XYZZY_TRAMP_SCRIPT SHELL; XYZZY_TRAMP_LOGIN=-l; stty -echo -onlcr; cd 2>/dev/null; echo XYZZY-TRAMP-PID:$$; INNER\"")

(deftest shell-of-wsl-directory ()
  "WSL のディレクトリでは WSL のシェルを開く。前置引数を付けるか、ローカルのシェルの
バッファなら、ローカルのシェルを開く"
  (let ((calls nil) (dir "//wsl.localhost/Ubuntu/home/me/"))
    (with-fake-functions ((default-directory (&optional buffer) dir)
			  (ed::tramp-shell (vec) (push (tramp-make-file-name vec) calls))
			  (make-process (&rest args) (push :local calls)))
      (with-temp-buffer (shell))
      (with-temp-buffer (shell t))
      (with-temp-buffer (setq buffer-mode 'ed::shell-mode) (shell))
      (setq dir "C:/")
      (with-temp-buffer (shell)))
    (nreverse calls))
  => ("//wsl.localhost/Ubuntu/home/me/" :local :local :local))

(deftest tramp-local-file-name-tilde ()
  "リモートの ~ という名前で、作業用のフォルダの外 (ホームディレクトリ) を指さない"
  (mapcar #'(lambda (name)
	      (ed::tramp-local-file-name (tramp-dissect-file-name name) "C:/cache/"))
	  '("/ssh:h:/srv/~/.xyzzy" "/ssh:h:/~" "/ssh:h:a/~/~x/b~" "/ssh:~:/~/~/x"))
  => ("C:/cache/h/root/srv/%7E/.xyzzy" "C:/cache/h/root/%7E" "C:/cache/h/home/a/%7E/~x/b~"
      "C:/cache/%7E/root/%7E/%7E/x"))

(deftest tramp-open-tilde-directory ()
  "~ という名前のフォルダのファイルを開いても、ホームディレクトリの同じ名前のファイルを
書き換えない"
  (let* ((*tramp-tests-remote* '(("/srv/~/tramp-tests-tilde.txt" "remote" "1")))
	 (home (merge-pathnames "tramp-tests-tilde.txt" (user-homedir-pathname))))
    (with-tramp-tests-env ()
      (find-file "/ssh:h:/srv/~/tramp-tests-tilde.txt")
      (let ((local (get-buffer-file-name)))
	(list (buffer-substring (point-min) (point-max))
	      (file-exist-p home)
	      (string-equal local ed::*tramp-cache-directory*
			    :end1 (length ed::*tramp-cache-directory*))))))
  => ("remote" nil t))

;;; キーボードマクロの記録中と実行中のパスワード

(defmacro with-tramp-macro-tests ((&key saving running input) &body body)
  `(let ((ed::*tramp-macro-passwords* (make-hash-table :test #'equal))
	 (*tramp-password-cache* t)
	 (*tramp-password-cache-expiry* 7200)
	 (saving ,saving) (running ,running) (typed ,input) (asked 0))
     (with-fake-functions
	 ((kbd-macro-saving-p () saving)
	  (si:kbd-macro-running-p () running)
	  (ed::tramp-read-line (prompt secret) (incf asked) (pop typed)))
       ,@body)))

(deftest tramp-macro-password-replay ()
  "記録中に入力したパスワードを、実行中に同じプロンプトが出たときだけ使う"
  (with-tramp-macro-tests (:saving t :input '("pw" "other" "manual"))
    (list (ed::tramp-read-password "a: Password:")
	  (progn (setq saving nil running t)
	    (ed::tramp-read-password "a: Password:"))
	  (ed::tramp-read-password "b: Password:")
	  ;; マクロの外では、いつもどおり聞く
	  (progn (setq running nil)
	    (ed::tramp-read-password "a: Password:"))
	  asked))
  => ("pw" "pw" "other" "manual" 3))

(deftest tramp-macro-password-retry ()
  "覚えたパスワードが間違っていたら、忘れて聞き直す"
  (with-tramp-macro-tests (:running t :input '("old" "new"))
    (list (ed::tramp-read-password "a: Password:")
	  (let ((ed::*tramp-password-retry* t))
	    (ed::tramp-read-password "a: Password:"))
	  (ed::tramp-read-password "a: Password:")
	  asked))
  => ("old" "new" "new" 2))

(deftest tramp-macro-password-not-stored ()
  "1 回限りのもの、パスフレーズ、覚えない設定、期限切れ、忘れさせたあとは使わない"
  (with-tramp-macro-tests (:running t :input '("1" "2" "3" "4" "5" "6" "7" "8" "9" "10"))
    (flet ((again (prompt)
	     (ed::tramp-read-password prompt)
	     (let ((n asked))
	       (ed::tramp-read-password prompt)
	       (> asked n))))
      (list (again "a: Verification code:")
	    (again "a: Enter passphrase for key 'x':")
	    (let ((*tramp-password-cache* nil)) (again "b: Password:"))
	    (let ((*tramp-password-cache-expiry* -1)) (again "c: Password:"))
	    (progn (ed::tramp-read-password "d: Password:")
	      (tramp-clear-password-cache)
	      (hash-table-count ed::*tramp-macro-passwords*)))))
  => (t t t t 0))

(deftest tramp-read-line-secret-mode ()
  "秘密の文字を読む間だけ記録を止め、途中でやめても元に戻す"
  (let ((modes nil) (keys nil))
    (with-fake-functions ((si:set-kbd-secret-mode (flag) (push flag modes) nil)
			  (read-char (&rest args) (pop keys)))
      (setq keys (list #\a #\RET))
      (ed::tramp-read-line "Password:" t)
      (setq keys (list #\a #\C-g))
      (handler-case (ed::tramp-read-line "Password:" t) (quit () nil))
      (setq keys (list #\a #\RET))
      (ed::tramp-read-line "login:" nil))
    (reverse modes))
  => (t nil t nil))

(deftest tramp-shell-macro-input ()
  "マクロの入力の直後に出たプロンプトだけを、1 回だけマクロによるものとして扱う"
  (with-temp-buffer
    (let ((ed::*tramp-shell-macro-input* nil) (running t) (b (selected-buffer)))
      (with-fake-functions ((si:kbd-macro-running-p () running))
	(list (progn (ed::tramp-shell-note-input) (ed::tramp-shell-macro-input-p b))
	      (ed::tramp-shell-macro-input-p b)
	      (progn (ed::tramp-shell-note-input) (setq running nil)
		(ed::tramp-shell-note-input) (ed::tramp-shell-macro-input-p b))
	      (progn (setq ed::*tramp-shell-macro-input*
			   (cons b (- (get-internal-real-time) 20000)))
		(ed::tramp-shell-macro-input-p b))))))
  => (t nil nil nil))

(deftest tramp-settings-before-loading ()
  "tramp などを読み込む前に、.xyzzy (user パッケージ) で設定しても読み込める"
  (eval-in-another-xyzzy
   '(let ((*package* (find-package "user")))
      (dolist (s '("(setq *tramp-password-cache-expiry* 3600)"
		   "(setq *tramp-filer-stop-on-error* t)"
		   "(setq *open-terminal-use-windows-terminal* nil)"
		   "(require \"tramp-filer\")"
		   "(require \"terminal\")"))
	(eval (read-from-string s)))
      (eval (read-from-string
	     "(list *tramp-password-cache-expiry* *tramp-filer-stop-on-error* *open-terminal-use-windows-terminal*)")))
   :options *tramp-tests-options*)
  => (3600 t nil))

(deftest tramp-names-are-exported-at-startup ()
  "tramp などが公開する名前は、読み込む前から tramp-init.l で公開しておく"
  (let ((names nil))
    (require "tramp-filer")
    (require "tramp-grep")
    (require "terminal")
    (do-external-symbols (sym "editor")
      (when (string-match "^\\*?\\(open-terminal\\|tramp-\\)" (symbol-name sym))
	(push (symbol-name sym) names)))
    (values (> (length names) 20)
	    (eval-in-another-xyzzy
	     `(remove-if #'(lambda (name)
			     (multiple-value-bind (sym status) (find-symbol name "editor")
			       (eq status :external)))
			 ',names)
	     :options *tramp-tests-options*)))
  => t
  => nil)

(deftest tramp-is-not-loaded-by-filer ()
  "ローカルのファイラの準備では、tramp.l を読み込まない"
  (eval-in-another-xyzzy
   '(progn
      (editor::filer-buffer-remote-directory)
      (fboundp 'editor::tramp-buffer-info))
   :options *tramp-tests-options*)
  => nil)

(defun tramp-tests--bytes (file)
  (with-open-file (s file :encoding :binary)
    (let ((bytes nil) c)
      (while (setq c (read-char s nil nil))
	(push (char-code c) bytes))
      (nreverse bytes))))

(deftest tramp-default-eol-code ()
  "新しいファイルと改行のないファイルは LF にし、改行のあるファイルとローカルは変えない"
  (let ((*tramp-tests-remote* (list (list "/tmp/one-line" "abc" "1")
				    (list "/tmp/empty" "" "1")
				    (list "/tmp/crlf" (format nil "a~%b~%") "1"))))
    (with-tramp-tests-env ()
      (flet ((visit (name)
	       (find-file name)
	       (list (buffer-eol-code) (buffer-modified-p) (point))))
	(values (visit "/ssh:host:/tmp/new")
		(progn
		  (insert "a\nb\n")
		  (save-buffer)
		  (tramp-tests--bytes (get-buffer-file-name)))
		(visit "/ssh:host:/tmp/one-line")
		(visit "/ssh:host:/tmp/empty")
		(visit "/ssh:host:/tmp/crlf")
		(visit (merge-pathnames "local-new" ed::*tramp-cache-directory*))
		(let ((*remote-default-eol-code* nil))
		  (visit "/ssh:other:/tmp/new"))
		;; docker も同じ
		(visit "/docker:web:/tmp/new")))))
  => (0 nil 0)
  => (97 10 98 10)
  => (0 nil 0)
  => (0 nil 0)
  => (1 nil 0)
  => (1 nil 0)
  => (1 nil 0)
  => (0 nil 0))

(deftest tramp-save-new-buffer-codes ()
  "ファイルのないバッファをリモートに保存すると、LF と UTF-8 にする。設定を変えた
バッファと、ローカルのファイルのバッファはそのまま"
  (let ((*tramp-tests-remote* nil)
	(*default-fileio-encoding* *encoding-sjis*)
	(written nil))
    (with-tramp-tests-env ()
      (with-fake-functions
	  ((editor::tramp-upload (vec local mtime)
	     (push (tramp-tests--bytes local) written)
	     (values :ok "1"))
	   (editor::tramp-file-exist-p (vec) nil))
	(flet ((new (text)
		 (set-buffer (create-new-buffer "*tramp-tests-new*"))
		 (set-buffer-fileio-encoding *encoding-sjis*)
		 (insert text))
	       (codes ()
		 (list (char-encoding-name (buffer-fileio-encoding)) (buffer-eol-code))))
	  (let ((buffers nil))
	    (unwind-protect
		(values
		 ;; C-x C-w。バッファは変えない
		 (progn
		   (new "あ\n")
		   (push (selected-buffer) buffers)
		   (write-file "/ssh:host:/tmp/w1" t)
		   (list (pop written) (codes)))
		 (progn
		   (emacs-write-file "/ssh:host:/tmp/w2")
		   (list (pop written) (codes) (buffer-modified-p)))
		 ;; 自分で選んだものは変えない
		 (progn
		   (new "あ\n")
		   (push (selected-buffer) buffers)
		   (set-buffer-fileio-encoding *encoding-euc-jp*)
		   (set-buffer-eol-code *eol-cr*)
		   (write-file "/ssh:host:/tmp/w3" t)
		   (pop written))
		 ;; ローカルのファイルをリモートに保存しても変えない
		 (let ((local (merge-pathnames "local-file" ed::*tramp-cache-directory*)))
		   (with-open-file (o local :direction :output)
		     (princ "a\n" o))
		   (find-file local)
		   (write-file "/ssh:host:/tmp/w4" t)
		   (pop written)))
	      (dolist (b buffers)
		(unless (deleted-buffer-p b)
		  (set-buffer b)
		  (set-buffer-modified-p nil)
		  (delete-buffer b)))))))))
  => ((227 129 130 10) ("sjis" 1))
  => ((227 129 130 10) ("utf8n" 0) nil)
  => (164 162 13)
  => (97 13 10))

(deftest tramp-error-text ()
  "接続が切れたときのメッセージに、受け取っている途中のファイルの中身を出さない"
  (let ((data (format nil "~A~%~A~%" (make-sequence 'string 76 :initial-element #\A)
		      (make-sequence 'string 76 :initial-element #\B))))
    (list (editor::tramp-error-text "")
	  (editor::tramp-error-text (format nil "Connection closed by host~%"))
	  (editor::tramp-error-text (concat "XYZZY-GZIP
" data "QUJD"))
	  (editor::tramp-error-text (concat data data data data data data data data data data
					    data data data data data data data data data data
					    "client_loop: send disconnect: Connection reset"))
	  (length (split-string (editor::tramp-error-text
				 (format nil "~{x y ~D~%~}" '(1 2 3 4 5 6 7 8 9 10 11 12)))
				#\LFD))))
  => ("" "Connection closed by host" "" "client_loop: send disconnect: Connection reset" 10))

(deftest tramp-completion-error-in-status-bar ()
  "補完中のエラーは、ダイアログ (エラー) にせずステータスバーに出す。C-g はそのまま伝える"
  (let ((shown nil))
    (flet ((complete (fn)
	     (with-fake-functions ((ed::tramp-send-command (vec script args) (funcall fn))
				   (message (fmt &rest args)
				     (push (apply #'format nil fmt args) shown)))
	       (handler-case (ed::tramp-do-completion "/ssh:h:/t/a" :file-name nil)
		 (error () :signaled)
		 (quit () :quit)))))
      (values (complete #'(lambda () (error "/ssh:h:/~%接続できませんでした~%timeout")))
	      (car shown)
	      (complete #'(lambda () (values 45 "")))
	      (car shown)
	      (complete #'(lambda () (quit)))
	      (complete #'(lambda () (values 0 "./\n../\nabc\n")))
	      (length shown))))
  => :error
  => "補完できません: /ssh:h:/ / 接続できませんでした / timeout"
  => :error
  => "補完できません: /ssh:h:/t/ / アクセスが拒否されました"
  => :quit
  => "/ssh:h:/t/abc"
  => 2)

(deftest tramp-signal-error-is-short ()
  "サーバーの長い出力を、そのままエラーにしない"
  (handler-case
      (ed::tramp-signal-error '("ssh" nil "h" nil "/t" nil) 1
			      (format nil "~{line~D~%~}" '(1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20)))
    (error (c)
      (length (split-string (format nil "~A" c) #\LFD))))
  => 11)
