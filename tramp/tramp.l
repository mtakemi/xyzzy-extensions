;;; -*- Mode: Lisp; Package: EDITOR; Encoding: utf-8 -*-
;;;
;;; Copyright (C) 2026 m.takemi
;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; tramp.l --- ssh でリモートのファイルを編集する (Emacs の TRAMP 風)
;;;
;;; /ssh:[USER@]HOST[#PORT]:PATH という名前のファイルを開くと、ssh で
;;; ファイルをローカルの作業用コピーに読み込み、保存すると ssh で書き戻す。
;;; PATH が / で始まらなければ、リモートのホームディレクトリからの相対パス。
;;; ミニバッファで既定のディレクトリのあとに続けて入力してもよい
;;; (C:/foo//ssh:host:/etc/hosts は /ssh:host:/etc/hosts と同じ。これを
;;; namestring した C:/ssh:host:/etc/hosts も同じ)。
;;; tramp-init.l が登録するハンドラーが、この形の名前を初めて使うときに
;;; このファイルを読み込む。
;;;
;;; - /ssh:[USER@]HOST[#PORT]|sudo:[USER@][HOST]:PATH と書くと、ssh で接続
;;;   したあと sudo して (USER を省くと root) ファイルを読み書きする (Emacs の
;;;   TRAMP のマルチホップと同じ書き方。sudo の HOST は省くか ssh の HOST と
;;;   同じにする)。sudo は -S でパスワードを標準入力から読ませるので、リモートに
;;;   端末は要らない。パスワードを求められたらミニバッファで入力する
;;;   (NOPASSWD なら聞かない)。sudoers に requiretty があると使えない。
;;;   普通の接続とは別の接続になる。
;;; - ホストごとに ssh でリモートの sh を 1 つ起動したままにして、以後の操作は
;;;   そのシェルにコマンドを送って行う (2 回目からは接続しない)。ファイルの
;;;   中身は base64 で送るので、リモートに base64 コマンドが必要。
;;;   M-x tramp-cleanup-connections ですべての接続を閉じる。
;;;   M-x tramp-list-connections で接続の一覧を表示し、1 つずつ閉じられる。
;;; - 入力したパスワードは、*tramp-password-cache-expiry* 秒 (既定は 2 時間) の間、
;;;   同じ接続先の同じ相手 (踏み台とその先は区別する) から聞かれたときにも使う。
;;;   相手が分からないとき (古い ssh の keyboard-interactive) は覚えない。sudo が
;;;   聞くのはログインしたユーザーのパスワードなので、ログインと同じものを使う。
;;;   鍵のパスフレーズは、公開鍵認証だけの接続でだけ使う (サーバーが同じ文面で
;;;   質問できるため。踏み台を通るときは毎回聞く)。PIN や確認コードなど 1 回限りの
;;;   ものは覚えない。認証が済んでから覚え、覚えたものを送ってもう一度聞かれたら
;;;   忘れて聞き直す。ファイルには保存せず、xyzzy を終了すると消える
;;;   (*tramp-password-cache* を nil にすると覚えない。
;;;   M-x tramp-clear-password-cache ですべて忘れる)。
;;; - ssh は Windows 10 以降に付属する OpenSSH クライアントを使う
;;;   (*tramp-ssh-program*)。疑似コンソール (make-process の :pseudo-console、
;;;   Windows 10 1809 以降) で起動するので、パスワードやパスフレーズ、
;;;   ホスト鍵の確認を求められたら、ミニバッファで入力・確認する。
;;;   疑似コンソールを使えなければ (*tramp-use-pseudo-console* が nil のときも)
;;;   BatchMode=yes で起動するので、公開鍵認証 (ssh-agent など) で
;;;   パスワードなしでログインでき、ホスト鍵が known_hosts に登録されている
;;;   必要がある。
;;; - /plink:[USER@]HOST[#PORT]:PATH と書くと、ssh の代わりに PuTTY の plink を
;;;   使う (Emacs の TRAMP の plink 方式と同じ。|sudo: も使える)。HOST には
;;;   PuTTY の保存したセッションの名前も使える。plink は *tramp-plink-program*
;;;   (nil なら PATH と %ProgramFiles%\PuTTY から plink.exe を探す)。
;;;   plink はプロンプトを標準エラー出力に出して標準入力から答えを読むので、
;;;   リモートのシェルが始まるまで (印の行が出るまで) は、出力の最後の行が
;;;   プロンプトならミニバッファで入力して標準入力に送る。ホスト鍵の確認で
;;;   「いいえ」と答えると接続をやめる (PuTTY の「保存せずに今回だけ接続する」は
;;;   選べない)。*tramp-plink-arguments* の既定値には -share を入れているので、
;;;   同じホスト・ユーザー・ポートの 2 つ目の接続 (|sudo: など) は、PuTTY の
;;;   接続の共有で 1 つ目の接続を使い、認証し直さない。/plink: のあとの
;;;   ホスト名は補完しない (保存したセッションはレジストリにあり、xyzzy からは
;;;   一覧を取れない)。
;;; - /docker:[USER@]CONTAINER:PATH と書くと、動いているコンテナの中のファイルを扱う
;;;   (Emacs の TRAMP の docker 方式と同じ)。ssh の代わりに docker exec -i で sh を
;;;   起動する。コンテナに sh と base64 が必要。USER は docker exec の -u に渡す。
;;;   #PORT と |sudo: は使えない。docker は *tramp-docker-program*。
;;;   コンテナの名前は docker ps の一覧で補完する。
;;; - リモートのログインシェルで sh が使えることが前提。
;;; - 作業用コピーを置いたあとは、普通のファイルと同じように開く。文字コードや
;;;   モードの判定もそのまま働く。ただし、find-file の文字コードの指定と、
;;;   find-file-read-only の読み取り専用の指定は使われない
;;;   (必要なら revert-buffer で文字コードを指定して読み直す)。
;;;   文字コードを判定できないファイル (ASCII だけ) と新しいファイルは、
;;;   ローカルのファイルの既定値 (*find-file-default-encoding*) ではなく
;;;   *tramp-default-fileio-encoding* (既定は BOM なしの UTF-8) にする。
;;;   改行コードはファイルのとおりで、新しいファイルと改行のないファイルは
;;;   *remote-default-eol-code* (既定は LF) にする。ファイルのないバッファを
;;;   リモートに保存するときの文字コードと改行コードも、同じようにする。
;;;   改行コードの処理は lisp/files.l にあり、WSL のファイルでも使う。
;;; - 作業用コピーは *tramp-cache-directory* (既定は %TEMP%\xyzzy-tramp) に
;;;   xyzzy ごとのフォルダを作って置く。バッファの get-buffer-file-name は
;;;   この作業用コピーの名前になる。バッファを閉じたときと xyzzy を終了したときに、
;;;   同じフォルダのバックアップと自動セーブファイルも含めて消す。リモートに保存
;;;   できていないものは残す。異常終了で残ったものは、次に tramp を使ったときに消す。
;;;   モードライン・ステータスバー・タイトルバー・バッファの一覧などには
;;;   set-buffer-display-file-name でリモートの名前を表示する。Emacs と同じく
;;;   モードラインの %* のあとに @ を付け、Emacs の tramp-theme と同じく %b
;;;   (バッファ名) の前にホスト名 (ドメイン名を除く) を付ける
;;;   (*tramp-identification-format*)。tramp-theme は root のときにホスト名を
;;;   反転するが、xyzzy のモードラインは一部の色を変えられないので、root
;;;   (sudo したユーザーか ssh のユーザーが root) のときは root@HOST: にする
;;;   (*tramp-root-identification-format*)。
;;; - 保存するときに、開いた後でリモートのファイルが変更されていたら、
;;;   上書きするかどうかを確認する。
;;; - revert-buffer はリモートのファイルを読み直す (revert-buffer-function の
;;;   既定値を、リモートでないバッファでは revert-buffer-normal と同じ
;;;   tramp-revert-buffer にする)。
;;; - ミニバッファでファイル名を補完 (TAB / SPC) すると、リモートで ls して
;;;   補完する (lisp/complete.l の do-completion-internal から
;;;   tramp-do-completion を呼ぶ)。まだ接続していなければ、補完しようとした
;;;   ときに接続する。/ssh: のあとのホスト名は ~/.ssh/config の Host で
;;;   補完する。find-file などでリモートのディレクトリを入力して RET を押すと、
;;;   ファイラーで選べる (lisp/minibuf.l の minibuffer-exit-check)。
;;; - ファイラーでは tramp-filer.l がリモートのディレクトリを扱う。
;;; - リモートのファイルのバッファで M-x shell を実行すると、リモートのシェルを開く
;;;   (tramp-shell.l)。
;;; - write-file、emacs-write-file、save-as-dialog でリモートの名前に保存できる。
;;;   insert-file と read-file でリモートの名前のファイルを読める。append-file には
;;;   対応していない。

(provide "tramp")

(in-package "editor")

(export '(*tramp-ssh-program* *tramp-ssh-arguments* *tramp-cache-directory*
	  *tramp-plink-program* *tramp-plink-arguments* *tramp-docker-program*
	  *tramp-default-fileio-encoding*
	  *tramp-password-cache* *tramp-password-cache-expiry* tramp-clear-password-cache
	  *tramp-use-pseudo-console* *tramp-connection-timeout*
	  tramp-file-name-p tramp-dissect-file-name tramp-make-file-name
	  tramp-buffer-remote-file-name tramp-revert-buffer
	  tramp-cleanup-connections tramp-list-connections))

(defvar *tramp-ssh-program* nil
  "ssh の実行ファイル。nil なら Windows の OpenSSH クライアントを探す。")

(defvar *tramp-ssh-arguments* '("-o" "ConnectTimeout=10" "-o" "ServerAliveInterval=30")
  "ssh に渡すオプション。")

(defvar *tramp-plink-program* nil
  "/plink: で使う PuTTY の plink の実行ファイル。nil なら PATH と
%ProgramFiles%\\PuTTY から plink.exe を探す。")

(defvar *tramp-plink-arguments* '("-share" "-no-antispoof")
  "plink に渡すオプション。-share は PuTTY の接続の共有 (同じホスト・ユーザー・
ポートの 2 つ目からは認証しない)、-no-antispoof は認証のあとの
「Press Return to begin session」を出さない (PuTTY 0.71 以降)。")

(defvar *tramp-docker-program* nil
  "/docker: で使う docker の実行ファイル。nil なら PATH と Docker Desktop のフォルダから
docker を探す。\"podman\" のように、コマンドラインの書き方が同じプログラムも指定できる。")

(defvar *tramp-use-pseudo-console* t
  "non-nil なら疑似コンソールで ssh を起動して、パスワードの入力やホスト鍵の
確認をミニバッファで受け付ける。nil なら BatchMode=yes で起動する。")

(defvar *tramp-connection-timeout* 60
  "接続してからリモートのシェルが応答するまで待つ秒数。
パスワードなどを入力している間は数えない。")

(defvar *tramp-docker-list-timeout* 10
  "コンテナの名前を補完するときに、docker ps を待つ秒数。")

(defvar *tramp-default-fileio-encoding* *encoding-utf8n*
  "リモートのファイルで、文字コードを判定できないとき (ASCII だけのファイル) と
新しいファイルに使う文字コード (ローカルの *find-file-default-encoding* の代わり)。
nil なら、ローカルのファイルと同じ (*find-file-default-encoding*)。")

(defvar *tramp-cache-directory* nil
  "リモートのファイルの作業用コピーを置くディレクトリ。nil なら %TEMP%\\xyzzy-tramp。")

(defvar *tramp-password-prompt-regexp*
  "\\([Pp]assword\\|[Pp]assphrase\\|PIN\\|[Vv]erification code\\|[Pp]asscode\\)[^\n]*: *$"
  "ssh が疑似コンソールに出す、秘密の入力を求めるプロンプト (最後の行) の正規表現。")

(defvar *tramp-yes-no-prompt-regexp* "(yes/no[^)\n]*)\\? *$"
  "ssh が疑似コンソールに出す、yes / no を求めるプロンプト (最後の行) の正規表現。")

(defvar *tramp-y-n-prompt-regexp* "(y/n[^)\n]*) *$"
  "plink が出す、y / n を求めるプロンプト (ホスト鍵の確認など) の正規表現。")

(defvar *tramp-login-prompt-regexp* "^login as: *$"
  "plink が出す、ユーザー名を求めるプロンプトの正規表現。")

(defvar *tramp-return-prompt-regexp* "Press Return to begin session\\. *$"
  "plink が認証のあとに出す、Return を求めるプロンプトの正規表現。")

;; /ssh:[USER@]HOST[#PORT][|sudo:[USER@][HOST]]:PATH (/scp:・/plink:・/docker: も)
;; (xyzzy の正規表現のグループは 9 個までなので、|sudo: の中は別に分ける)
;; 1: 前の部分  2: ssh / scp / plink / docker  3: USER@  4: HOST  5: #PORT  6: |sudo:...  7: PATH
(defvar *tramp-file-name-regexp*
  (concat "\\(^\\|^[A-Za-z]:\\|/\\)/\\(ssh\\|scp\\|plink\\|docker\\):"
	  "\\([^@:/#|]+@\\)?\\([^@:/#|]+\\)\\(#[0-9]+\\)?"
	  "\\(|sudo:[^@:/#|]*@?[^@:/#|]*\\)?"
	  ":\\(.*\\)$"))

;; |sudo:[USER@][HOST] を分ける。2: USER  3: HOST
(defvar *tramp-sudo-hop-regexp* "^|sudo:\\(\\([^@]*\\)@\\)?\\(.*\\)$")

(defvar *tramp-default-sudo-user* "root"
  "|sudo: でユーザーを省いたときに sudo するユーザー。")

;; バッファ → (リモートの名前 ファイル名の要素 作業用コピーの名前 リモートの更新時刻)
(defvar *tramp-buffers* (make-hash-table :test #'eq))

;; リモートのシェル (tramp-shell.l) のバッファ → ファイル名の要素 (パスは
;; 起動したディレクトリ)
(defvar *tramp-shells* (make-hash-table :test #'eq))

;; 接続の一覧
(defvar *tramp-connections* nil)

;; リモートで実行するスクリプトが出力する、更新時刻の行の印
(defvar *tramp-mtime-marker* "XYZZY-TRAMP-MTIME:")

;; コマンドの終わりの印に付ける番号
(defvar *tramp-command-count* 0)

;;; ファイル名

(defun tramp-dissect-file-name (filename)
  "FILENAME が /ssh:[USER@]HOST[#PORT][|sudo:[USER@][HOST]]:PATH の形なら、
(METHOD USER HOST PORT PATH SUDO-USER) を返す。METHOD は \"ssh\" (/scp: も) か
\"plink\" か \"docker\"。SUDO-USER は |sudo: がなければ nil。
\"docker\" の HOST はコンテナの名前か ID で、#PORT と |sudo: は使えない。
|sudo: の HOST は省くか、ssh の HOST と同じにする (違えばエラー)。"
  (when (and (stringp filename)
	     (string-match *tramp-file-name-regexp* filename))
    (let* ((method (let ((m (match-string 2)))
		     (if (member m '("plink" "docker") :test #'string=) m "ssh")))
	   (user (match-string 3))
	   (host (match-string 4))
	   (port (match-string 5))
	   (sudo (match-string 6))
	   (path (match-string 7))
	   (sudo-user nil)
	   (sudo-host nil))
      (when (and (string= method "docker") (or port sudo))
	(error "~A~%コンテナの名前には、#ポートと |sudo: は使えません。~%ユーザーは /docker:ユーザー@コンテナ: のように指定してください"
	       filename))
      (when sudo
	(string-match *tramp-sudo-hop-regexp* sudo)
	(setq sudo-user (match-string 2)
	      sudo-host (match-string 3))
	(when (and (plusp (length sudo-host)) (string/= sudo-host host))
	  (error "~A~%|sudo: のホスト名は、ssh のホスト名と同じにするか省いてください" filename)))
      (list method
	    (and user (subseq user 0 (1- (length user))))
	    host
	    (and port (parse-integer (subseq port 1)))
	    path
	    (and sudo
		 (if (plusp (length sudo-user)) sudo-user *tramp-default-sudo-user*))))))

(defun tramp-file-name-p (filename)
  (and (tramp-dissect-file-name filename) t))

(defun tramp-vec-with-path (vec path)
  "VEC のパスを PATH にしたものを返す。"
  (let ((v (copy-list vec)))
    (setf (fifth v) path)
    v))

(defun tramp-make-file-name (vec)
  (when (tramp-wsl-p vec)
    (return-from tramp-make-file-name
      (concat "//" (seventh vec) "/" (third vec) (fifth vec))))
  (multiple-value-bind (method user host port path sudo-user) (values-list vec)
    (format nil "/~A:~@[~A@~]~A~@[#~D~]~A:~A"
	    method user host port
	    (if sudo-user (format nil "|sudo:~A@~A" sudo-user host) "")
	    path)))

(defun tramp-cache-directory ()
  (or *tramp-cache-directory*
      (merge-pathnames "xyzzy-tramp/"
		       (or (si:getenv "TEMP") (si:getenv "TMP") (user-config-path)))))

(defun tramp-encode-char (c)
  (if (< (char-code c) 256)
      (string-upcase (format nil "%~2,'0X" (char-code c)))
    (string-upcase (format nil "%u~4,'0X" (or (char-unicode c) (char-code c))))))

(defun tramp-split-path (path)
  (remove "" (split-string path "/") :test #'string=))

(defun tramp-encode-file-name-component (name)
  "NAME を Windows のファイル名に使えるようにする。使えない文字は %XX に、
Shift_JIS にない文字は %uXXXX にする。"
  (let ((s (with-output-to-string (o)
	     (dotimes (i (length name))
	       (let ((c (char name i)))
		 (if (or (< (char-code c) 32)
			 (find c "<>:\"|?*\\%")
			 (not (si:shift-jis-string-p (string c))))
		     (princ (tramp-encode-char c) o)
		   (write-char c o)))))))
    ;; 末尾のピリオドと空白は Windows では消されるので、それも %XX にする
    ;; ~ だけの名前は、パスの途中にあっても xyzzy がホームディレクトリと解釈する
    (let ((last (and (plusp (length s)) (char s (1- (length s))))))
      (cond ((string= s "~")
	     (tramp-encode-char #\~))
	    ((member last '(#\. #\SPC))
	     (concat (subseq s 0 (1- (length s))) (tramp-encode-char last)))
	    (t s)))))

(defun tramp-local-file-name (vec &optional (dir (tramp-session-directory (tramp-session))))
  "VEC のリモートのファイルの作業用コピーの、フォルダ DIR での名前を返す。"
  (multiple-value-bind (method user host port path) (values-list vec)
    (declare (ignore method))
    (let ((parts (if (and (plusp (length path))
			  (char= (char path 0) #\/))
		     (cons "root" (tramp-split-path path))
		   (cons "home" (tramp-split-path (if (string-match "^~/" path)
						     (subseq path 2)
						   path))))))
      (merge-pathnames
       (format nil "~{~A~^/~}"
	       (mapcar #'tramp-encode-file-name-component
		       (cons (tramp-connection-id vec) parts)))
       dir))))

;;; ssh の実行

(defun tramp-shell-quote (string)
  "STRING を sh の単一引用符で囲む。"
  (with-output-to-string (o)
    (write-char #\' o)
    (dotimes (i (length string))
      (let ((c (char string i)))
	(if (char= c #\')
	    (princ "'\\''" o)
	  (write-char c o))))
    (write-char #\' o)))

(defun tramp-windows-quote (string)
  "STRING を、コマンドラインの 1 つの引数になるように囲む。"
  (quote-command-argument string))

(defun tramp-ssh-program ()
  (or *tramp-ssh-program*
      ;; 32bit 版の xyzzy からは System32 が SysWOW64 に見えるので Sysnative を探す
      (dolist (dir (list (merge-pathnames "Sysnative/" (get-windows-directory))
			 (get-system-directory))
		   (or (find-program "ssh") "ssh"))
	(let ((file (merge-pathnames "OpenSSH/ssh.exe" dir)))
	  (when (file-exist-p file)
	    (return (map-slash-to-backslash file)))))))

(defun tramp-connection-id (vec)
  "接続を見分ける名前 (USER@HOST#PORT、sudo なら |sudo:USER を付ける) を返す。
plink なら先頭に plink: を付ける。作業用コピーのディレクトリの名前にも使う。"
  (multiple-value-bind (method user host port path sudo-user) (values-list vec)
    (declare (ignore path))
    (format nil "~@[~A:~]~@[~A@~]~A~@[#~D~]~@[|sudo:~A~]"
	    (and (string/= method "ssh") method) user host port sudo-user)))

(defun tramp-plink-p (vec)
  (equal (first vec) "plink"))

(defun tramp-docker-p (vec)
  (equal (first vec) "docker"))

;; WSL のシェル (tramp-shell.l) だけで使う要素。ファイルは //wsl.localhost/... を
;; そのまま読み書きするので、ファイル名からは作らない
(defun tramp-wsl-vec (directory)
  "DIRECTORY が WSL のディレクトリ (//wsl.localhost/DISTRO/PATH か //wsl$/DISTRO/PATH)
なら、(\"wsl\" nil DISTRO nil PATH nil 最初の名前) を返す。"
  (when (and (stringp directory)
	     (string-matchp "^//\\(wsl\\.localhost\\|wsl\\$\\)/\\([^/]+\\)\\(/.*\\)?$" directory))
    (list "wsl" nil (match-string 2) nil (or (match-string 3) "/") nil (match-string 1))))

(defun tramp-wsl-p (vec)
  (equal (first vec) "wsl"))

(defun tramp-plink-program ()
  (or *tramp-plink-program*
      (let ((dirs (append (split-string (or (si:getenv "PATH") "") #\;)
			  (mapcar #'(lambda (dir) (merge-pathnames "PuTTY" dir))
				  (remove nil (list (si:getenv "ProgramFiles")
						    (si:getenv "ProgramFiles(x86)")))))))
	(dolist (dir dirs "plink")
	  (let ((dir (string-trim " \"" dir)))
	    (when (plusp (length dir))
	      (let ((file (merge-pathnames "plink.exe" dir)))
		(when (file-exist-p file)
		  (return (map-slash-to-backslash file))))))))))

(defun tramp-docker-program ()
  (let ((name (or *tramp-docker-program* "docker")))
    (if (string-match "[/\\]" name)
	(map-slash-to-backslash name)
      (map-slash-to-backslash
       (or (find-program name)
	   (and (null *tramp-docker-program*)
		(find-program-in
		 name
		 (mapcar #'(lambda (x) (merge-pathnames (cdr x) (car x)))
			 (remove nil
				 (list (cons (si:getenv "ProgramFiles")
					     "Docker/Docker/resources/bin")
				       (cons (si:getenv "LOCALAPPDATA")
					     "Programs/DockerDesktop/resources/bin"))
				 :key #'car))))
	   (error "~A が見つかりません。~%PATH に追加するか、*tramp-docker-program* にフルパスを設定してください"
		  name))))))

;; sudo のパスワードのプロンプトと、sudo できたことの印
(defvar *tramp-sudo-prompt* "XYZZY-TRAMP-SUDO-PASSWORD:")
(defvar *tramp-sudo-ok* "XYZZY-TRAMP-SUDO-OK")

;; リモートの対話用のシェル (tramp-shell) を起動するスクリプト。標準入力から読んだ
;; ディレクトリに移ってから、行編集を切ってログインシェルを起動する
(defvar *tramp-shell-script*
  (concat "IFS= read -r d; echo XYZZY-TRAMP-READY:0; cd -- \"$d\"; "
	  "TERM=dumb PAGER=cat; export TERM PAGER; s=${SHELL:-sh}; case ${s##*/} in "
	  "bash) exec \"$s\" --noediting $XYZZY_TRAMP_LOGIN -i;; "
	  "zsh) exec \"$s\" +Z -o nopromptsp $XYZZY_TRAMP_LOGIN -i;; "
	  "sh|ash|dash|ksh|mksh) exec \"$s\" $XYZZY_TRAMP_LOGIN -i;; "
	  "csh|tcsh) exec \"$s\" -i;; "
	  "*) exec sh -i;; esac"))

(defun tramp-remote-shell-command (vec &optional shell)
  "ssh でリモートに実行させるコマンドを返す。sudo なら、sudo -S でパスワードを
標準入力から読ませ (プロンプトは標準エラー出力に出る)、ユーザーのホーム
ディレクトリに移って印を出してから sh を起動する。SHELL が non-nil なら、対話用の
シェルを起動する。入力した行が 2 重に表示されないように、端末のエコーを止める。"
  (let ((sudo-user (sixth vec))
	(stty (if shell "stty -echo -onlcr; " ""))
	(command (if shell *tramp-shell-script* "exec sh")))
    (if sudo-user
	(format nil "~Aexec sudo -S -H -p ~A -u ~A -- sh -c ~A"
		stty
		(tramp-shell-quote *tramp-sudo-prompt*)
		(tramp-shell-quote sudo-user)
		(tramp-shell-quote (format nil "cd; echo ~A; ~A" *tramp-sudo-ok* command)))
      (if shell
	  (format nil "~Aexec sh -c ~A" stty (tramp-shell-quote command))
	command))))

;; plink で接続したとき、リモートのシェルが始まったことの印
(defvar *tramp-start-marker* "XYZZY-TRAMP-START")

(defun tramp-plink-command-line (vec &optional shell)
  "VEC のホストでリモートの sh を起動する plink のコマンドラインを返す。
リモートのコマンドは、認証が済んだことが分かるように、最初に印の行を出す。"
  (multiple-value-bind (method user host port) (values-list vec)
    (declare (ignore method))
    ;; plink には -- がないので、- で始まるホスト名はオプションとして解釈される
    (when (string-match "^-" host)
      (error "~A~%- で始まるホスト名は plink では使えません" (tramp-make-file-name vec)))
    (format nil "~{~A~^ ~}"
	    (mapcar #'tramp-windows-quote
		    (append (list (tramp-plink-program) "-ssh")
			    *tramp-plink-arguments*
			    ;; 端末は対話用のシェルのときだけ割り当てる
			    (list (if shell "-t" "-T"))
			    (and user (list "-l" user))
			    (and port (list "-P" (format nil "~D" port)))
			    (list host
				  (format nil "echo ~A; ~A" *tramp-start-marker*
					  (tramp-remote-shell-command vec shell))))))))

(defun tramp-ssh-command-line (vec pseudo-console &optional publickey-only config shell)
  "VEC のホストでリモートの sh を起動する ssh のコマンドラインを返す。
PSEUDO-CONSOLE が nil なら、入力を求めないように BatchMode=yes を付ける。
PUBLICKEY-ONLY なら、公開鍵認証だけを使う。CONFIG なら、接続せずに設定を表示する。
SHELL なら、端末を割り当てて対話用のシェルを起動する。"
  (multiple-value-bind (method user host port) (values-list vec)
    (declare (ignore method))
    (format nil "~{~A~^ ~}"
	    (mapcar #'tramp-windows-quote
		    (append (list (tramp-ssh-program))
			    (and (not pseudo-console) (list "-o" "BatchMode=yes"))
			    ;; ssh は先に書いたほうを使う
			    (and publickey-only *tramp-publickey-only-arguments*)
			    (and config (list "-G"))
			    *tramp-ssh-arguments*
			    ;; 端末は対話用のシェルのときだけ割り当て、エスケープ文字 (~.) は使わない
			    (list (if shell "-tt" "-T") "-e" "none")
			    (and user (list "-l" user))
			    (and port (list "-p" (format nil "~D" port)))
			    ;; ホスト名がオプションとして解釈されないように -- を付ける
			    (list "--" host (tramp-remote-shell-command vec shell)))))))

(defun tramp-wsl-program ()
  (wsl-program))

;; 対話用のシェルの環境変数に入れる目印の名前。値は起動するたびに変える
(defvar *tramp-docker-shell-variable* "XYZZY_TRAMP_SHELL")

(defvar *tramp-docker-login-shell-script*
  (concat "[ -n \"$SHELL\" ] || SHELL=$(sed -n \"s/^$(id -un 2>/dev/null):.*://p\" /etc/passwd 2>/dev/null); "
	  "[ -x \"$SHELL\" ] || SHELL=sh; export SHELL; "))

(defun tramp-exec-shell-command ()
  "コンテナや WSL の sh -c に渡す、対話用のシェルを起動するスクリプトを返す。"
  (concat "stty -echo -onlcr; cd 2>/dev/null; "
	  ;; SHELL は、普通は設定されていない
	  *tramp-docker-login-shell-script*
	  "echo XYZZY-TRAMP-PID:$$; " *tramp-shell-script*))

;; wsl.exe は、標準入力がコンソールでも、標準出力がパイプなら Linux 側でもパイプに
;; する。そのままでは sudo などのプロンプトが届かず、標準エラー出力との順序も乱れる
;; ので、script コマンド (util-linux) でもう 1 つ端末を作り、その中でシェルを動かす。
;; script がなければ、出力を 1 つにまとめる。$1 は中で実行するスクリプト。
;; script は SHELL でコマンドを実行するので、SHELL を sh にしておき、中で元に戻す
(defvar *tramp-wsl-script*
  (concat "stty -echo -onlcr; "
	  "if script -qc true /dev/null </dev/null >/dev/null 2>&1; then "
	  "XYZZY_TRAMP_SCRIPT=$1 SHELL=/bin/sh; export XYZZY_TRAMP_SCRIPT SHELL; "
	  "exec script -qc 'eval \"$XYZZY_TRAMP_SCRIPT\"' /dev/null; "
	  "else exec 2>&1; eval \"$1\"; fi"))

(defun tramp-wsl-command-line (vec)
  "VEC の WSL のディストリビューションで対話用のシェルを起動するコマンドラインを返す。
--exec なので、引数は途中でシェルに解釈されない。wsl.exe だけで起動したときと
同じように、ログインシェルにする。"
  (format nil "~{~A~^ ~}"
	  (mapcar #'tramp-windows-quote
		  (list (tramp-wsl-program) "-d" (third vec) "--exec" "sh" "-c"
			*tramp-wsl-script* "sh"
			(concat "unset XYZZY_TRAMP_SCRIPT SHELL; XYZZY_TRAMP_LOGIN=-l; "
				(tramp-exec-shell-command))))))

(defun tramp-docker-command-line (vec &optional shell-id)
  "VEC のコンテナで sh を起動する docker exec のコマンドラインを返す。
イメージの作業ディレクトリで始まるので、ssh と同じようにホームディレクトリに移る。
SHELL-ID (目印の文字列) があれば、端末を割り当てて対話用のシェルを起動する。シェルの
プロセス番号と目印は、あとで残ったシェルを止めるのに使う (tramp-docker-kill-shell)。"
  (let ((user (second vec))
	(container (third vec)))
    (when (string-match "^-" container)
      (error "~A~%コンテナの名前が正しくありません" (tramp-make-file-name vec)))
    (format nil "~{~A~^ ~}"
	    (mapcar #'tramp-windows-quote
		    (append (list (tramp-docker-program) "exec" (if shell-id "-it" "-i"))
			    (and shell-id
				 (list "-e" (concat *tramp-docker-shell-variable* "=" shell-id)))
			    (and user (list "-u" user))
			    (list container "sh" "-c"
				  (if shell-id
				      (tramp-exec-shell-command)
				    "cd 2>/dev/null; exec sh")))))))

(defun tramp-command-string (script args marker)
  "リモートのシェルに送る文字列を返す。SCRIPT を、位置引数を ARGS にした
サブシェルで実行し、終わったら MARKER と終了コードの行を出力する。"
  (format nil "( set --~{ ~A~}~%~A~%) </dev/null 2>&1; printf '\\n~A%s\\n' $?~%"
	  (mapcar #'tramp-shell-quote args) script marker))

;;; 疑似コンソール

(defun tramp-strip-escape-sequences (string)
  "疑似コンソールの出力から、エスケープシーケンスと CR を取り除く。"
  (let* ((esc (string (code-char 27)))
	 (bel (string (code-char 7)))
	 ;; OSC (ESC ] ... BEL か ESC \)、CSI (ESC [ ... 終端文字)、その他の ESC x
	 (s (substitute-string string
			       (concat esc "\\][^" bel esc "]*\\(" bel "\\|" esc "\\\\\\)")
			       "")))
    (setq s (substitute-string s (concat esc "\\[[0-9;?]*[ -/]*[@-~]") ""))
    (setq s (substitute-string s (concat esc "[@-_]") ""))
    (remove #\RET s)))

(defun tramp-console-prompt (text)
  "疑似コンソールの出力 TEXT の最後の行がプロンプトなら、プロンプトの種類
(:yes-no :y-n :password :login :return のどれか) とその行を多値で返す。"
  (let* ((s (tramp-strip-escape-sequences text))
	 (pos (position #\LFD s :from-end t))
	 (line (string-trim " " (subseq s (if pos (1+ pos) 0)))))
    (cond ((string-match *tramp-yes-no-prompt-regexp* line)
	   (values :yes-no line))
	  ((string-match *tramp-y-n-prompt-regexp* line)
	   (values :y-n line))
	  ((string-match *tramp-password-prompt-regexp* line)
	   (values :password line))
	  ((string-match *tramp-login-prompt-regexp* line)
	   (values :login line))
	  ((string-match *tramp-return-prompt-regexp* line)
	   (values :return line))
	  (t nil))))

;;; キーボードマクロの記録中に入力したパスワード
;;;
;;; パスワードの文字は、マクロには残さない (マクロはファイルに保存でき、中身も見られる)。
;;; 代わりに、プロンプトごとにメモリにだけ覚えておき、マクロの実行中に同じプロンプトが
;;; 出たら使う。覚える時間と、覚えるかどうかの設定は、ほかのパスワードと同じ。

;; プロンプト → (パスワード . 覚えた時刻)
(defvar *tramp-macro-passwords* (make-hash-table :test #'equal))

;; 1 回限りのものと、鍵のパスフレーズ (サーバーが同じ文面で質問できる) は覚えない
(defvar *tramp-macro-password-exclude-regexp*
  "passphrase\\|パスフレーズ\\|\\bPIN\\b\\|verification\\|passcode\\|one-time\\|\\bOTP\\b")

;; t なら、覚えたパスワードが間違っていたので使わない
(defvar *tramp-password-retry* nil)

;; t なら、キーボードマクロの実行が終わっていても、マクロからの入力として扱う
(defvar *tramp-macro-replay* nil)

(defun tramp-macro-password (prompt)
  "キーボードマクロの実行中なら、PROMPT に対して覚えているパスワードを返す。"
  (when *tramp-password-retry*
    (remhash prompt *tramp-macro-passwords*))
  (when (and *tramp-password-cache*
	     (or *tramp-macro-replay* (si:kbd-macro-running-p)))
    (tramp-password-cache-get prompt *tramp-macro-passwords*)))

(defun tramp-read-password (prompt)
  "PROMPT を表示して、入力した文字を表示せずに文字列を読む。キーボードマクロの実行中は、
記録したときに入力したパスワードを覚えていれば、それを返す。"
  (or (tramp-macro-password prompt)
      (let ((password (tramp-read-line prompt t)))
	(when (and *tramp-password-cache*
		   (or *tramp-macro-replay* (kbd-macro-saving-p) (si:kbd-macro-running-p))
		   (not (string-matchp *tramp-macro-password-exclude-regexp* prompt)))
	  (setf (gethash prompt *tramp-macro-passwords*)
		(cons password (get-universal-time))))
	password)))

(defun tramp-read-login (prompt)
  "PROMPT を表示して、ユーザー名を読む (入力した文字を表示する)。"
  (tramp-read-line prompt nil))

(defvar *tramp-no-prompt* nil
  "non-nil なら、パスワードなどの入力が必要になったらエラーにする。")

(defun tramp-filer-open-p ()
  "ファイラーが開いていれば t を返す。"
  (ignore-errors (filer-modal-p) t))

(defun tramp-read-line-dialog (prompt secret)
  "ファイラーから接続するときは、キーボードから読めないのでダイアログで入力する。"
  (multiple-value-bind (result data)
      (dialog-box `(dialog 0 0 235 57
		    (:caption "リモートへの接続")
		    (:font 9 "MS UI Gothic")
		    (:control
		     (:static nil ,prompt #x50020000 7 7 165 24)
		     ;; ES_PASSWORD は #x20
		     (:edit text nil ,(if secret #x508100a0 #x50810080) 7 34 165 14)
		     (:button IDOK "OK" #x50010001 178 7 50 14)
		     (:button IDCANCEL "キャンセル" #x50010000 178 24 50 14)))
		  nil nil)
    (unless result
      (quit))
    (or (cdr (assoc 'text data)) "")))

(defun tramp-read-line (prompt secret)
  "PROMPT を表示して文字列を読む。SECRET が non-nil なら入力した文字を * で表示する。
補完の途中 (ミニバッファの中) からも呼ばれるので、read-string ではなく
read-char で読む。"
  (when *tramp-no-prompt*
    (error "~A~%入力が必要なので、接続しません" prompt))
  (when (tramp-filer-open-p)
    (return-from tramp-read-line (tramp-read-line-dialog prompt secret)))
  (let ((chars nil)
	;; 秘密の文字は、記録中のキーボードマクロにも最近のキーにも残さない
	(old-mode (and secret (si:set-kbd-secret-mode t))))
    (unwind-protect
	(loop
	  (minibuffer-prompt "~A ~A" prompt
			     (if secret
				 (make-sequence 'string (length chars) :initial-element #\*)
			       (coerce (reverse chars) 'string)))
	  (let ((c (read-char *keyboard*)))
	    (case c
	      ((#\RET #\LFD)
	       (return (coerce (reverse chars) 'string)))
	      (#\C-g
	       (quit))
	      ((#\C-h #\DEL)
	       (pop chars))
	      (#\C-u
	       (setq chars nil))
	      (t
	       (when (graphic-char-p c)
		 (push c chars))))))
      (when secret
	(si:set-kbd-secret-mode old-mode))
      (clear-minibuffer-message))))

;;; 接続

(defstruct tramp-connection
  key
  process
  ;; コマンドの終わりを待っていれば t
  (busy nil)
  buffer
  (console "")
  (pseudo-console nil)
  ;; コンテナの対話用のシェルの (プロセス番号 . 目印)
  (docker-shell nil)
  ;; ファイル名の要素 (パスワードを覚えるときのユーザーとホスト)
  (vec nil)
  ;; 公開鍵認証だけを使うように起動したなら t (サーバーは質問を出せない)
  (publickey-only nil)
  ;; 送ったパスワードの ((認証の段階 . キー) ...)。:login (ssh / plink) か :sudo
  (sent-passwords nil)
  ;; 入力したが、まだ認証が済んでいないパスワードの ((認証の段階 キー . パスワード) ...)
  (pending-passwords nil))

;;; パスワードを覚える

(defvar *tramp-password-cache* t
  "non-nil なら、入力したパスワードを覚えて、同じユーザーとホストの次の接続
(ssh / plink / sudo のどれでも) に使う。ファイルには保存せず、xyzzy を
終了すると消える。")

(defvar *tramp-password-cache-expiry* 7200
  "入力したパスワードを覚えておく秒数 (既定は 2 時間)。nil なら xyzzy を
終了するまで覚えておく。")

;; キー → (パスワード . 覚えた時刻)
(defvar *tramp-password-cache-table* (make-hash-table :test #'equal))

;; 公開鍵認証だけでは接続できなかった接続先 (パスワードなども必要なサーバー)
(defvar *tramp-publickey-only-failed* nil)

(defun tramp-clear-password-cache ()
  "覚えているパスワードをすべて忘れる。"
  (interactive)
  (clrhash *tramp-password-cache-table*)
  (clrhash *tramp-macro-passwords*)
  (setq *tramp-publickey-only-failed* nil)
  t)

(defun tramp-password-user-host (vec)
  "パスワードを覚えるときのキー USER@HOST#PORT を返す (USER や PORT は省くことがある)。
同じホストでもポートが違えば別のマシン (コンテナやポートの転送) のことがあるので、
ポートも含める。"
  (format nil "~@[~A~]@~A~@[#~D~]" (second vec) (third vec) (fourth vec)))

(defun tramp-prompt-target (conn line text)
  "パスワードを聞いている相手 USER@HOST を返す。分からなければ nil。
踏み台 (ProxyJump) を通ると、1 つの接続の中で違うホストから聞かれる。
サーバーが文面を決められる質問 (keyboard-interactive) には、ssh が先頭に
(USER@HOST) を付けるので、TEXT (前に答えてからの出力) の最初にあるものを使う。
最後の行 LINE だけを見ると、改行を含む質問で、ほかのホストからの質問に見せかけられる。"
  (let ((vec (tramp-connection-vec conn)))
    (cond ((string-match "^(\\([^() @\n]+@[^() \n]+\\)) " text)
	   (match-string 1))
	  ((string-match "\\([^ @]+@[^ ]+\\)'s password" line)
	   (match-string 1))
	  ;; plink は相手の名前を出さない
	  ((tramp-plink-p vec)
	   (format nil "~A@~A" (or (second vec) "") (third vec)))
	  (t nil))))

(defun tramp-password-cache-key (conn source line &optional (text line))
  "覚えるときのキーを返す。覚えないプロンプトなら nil。
ログインのパスワードは、接続先と、聞いている相手 (tramp-prompt-target) の両方で
覚える。相手が分からなければ覚えない。sudo が聞くのは ssh でログインしたユーザーの
パスワードなので、接続先だけで覚える (ログインのパスワードも使う。
tramp-commit-passwords)。
鍵のパスフレーズは、接続先とプロンプトの行 (鍵のファイル名が入る) で覚え、公開鍵
認証だけの接続でだけ使う (tramp-open-connection)。plink では覚えない。
PIN や確認コードなど、1 回限りのものも覚えない。"
  (let ((vec (tramp-connection-vec conn)))
    (cond ((null vec) nil)
	  ((eq source :sudo)
	   (tramp-password-user-host vec))
	  ((string-matchp "passphrase" line)
	   (and (not (tramp-plink-p vec))
		(concat (tramp-passphrase-key-prefix vec) line)))
	  ((and (string-matchp "password" line)
		(not (string-matchp "PIN\\|verification\\|passcode\\|one-time\\|OTP"
				    line)))
	   (let ((target (tramp-prompt-target conn line text)))
	     (and target
		  (concat (tramp-password-user-host vec) "|" (string-downcase target)))))
	  (t nil))))

(defun tramp-login-key-of-host-p (vec key)
  "KEY が、VEC のホスト自身 (踏み台ではない) のログインのパスワードなら t を返す。"
  (let ((pos (position #\@ key :from-end t)))
    (and pos (string-equal (subseq key (1+ pos)) (third vec)))))

(defun tramp-password-cache-get (key &optional (table *tramp-password-cache-table*))
  (let ((entry (gethash key table)))
    (when entry
      (if (or (null *tramp-password-cache-expiry*)
	      (< (- (get-universal-time) (cdr entry)) *tramp-password-cache-expiry*))
	  (car entry)
	(progn
	  (remhash key table)
	  nil)))))

(defun tramp-password (conn source line prompt &optional (text line))
  "パスワードのプロンプトに送るパスワードを返す。覚えていればそれを、
なければ PROMPT を表示して読む。SOURCE は認証の段階 (:login か :sudo)。
同じ段階で同じキーのパスワードをもう一度聞かれたら (間違っていたら)、
覚えたものを忘れて読み直す。読んだパスワードは、認証が済んでから覚える
(tramp-commit-passwords)。"
  (let* ((key (and *tramp-password-cache* (tramp-password-cache-key conn source line text)))
	 (sent (assoc source (tramp-connection-sent-passwords conn)))
	 (retry (and key sent (equal (cdr sent) key)))
	 (cached nil))
    (when retry
      (remhash key *tramp-password-cache-table*)
      ;; ログインのパスワードは sudo 用にも覚えている
      (when (eq source :login)
	(remhash (tramp-password-user-host (tramp-connection-vec conn))
		 *tramp-password-cache-table*)))
    (setq cached (and key (not retry)
		      (or (tramp-connection-publickey-only conn)
			  (not (string-matchp "passphrase" line)))
		      (tramp-password-cache-get key)))
    (let ((password (or cached
			(let ((*tramp-password-retry* (and sent (equal (cdr sent) key))))
			  (tramp-read-password prompt)))))
      (if sent
	  (setf (cdr sent) key)
	(push (cons source key) (tramp-connection-sent-passwords conn)))
      (when (and key (not cached))
	(setf (tramp-connection-pending-passwords conn)
	      (cons (list* source key password)
		    (remove-if #'(lambda (x) (and (eq (car x) source) (equal (cadr x) key)))
			       (tramp-connection-pending-passwords conn)))))
      password)))

(defun tramp-commit-passwords (conn source)
  "認証の段階 SOURCE (:login か :sudo、nil ならすべて) が済んだので、その段階で
入力したパスワードを覚える。"
  (let ((rest nil)
	(vec (tramp-connection-vec conn)))
    (dolist (x (tramp-connection-pending-passwords conn))
      (if (or (null source) (eq (car x) source))
	  (when *tramp-password-cache*
	    (setf (gethash (cadr x) *tramp-password-cache-table*)
		  (cons (cddr x) (get-universal-time)))
	    ;; sudo が聞くのは、ログインしたユーザーのパスワード
	    (when (and (eq (car x) :login) (tramp-login-key-of-host-p vec (cadr x)))
	      (setf (gethash (tramp-password-user-host vec) *tramp-password-cache-table*)
		    (cons (cddr x) (get-universal-time)))))
	(push x rest)))
    (setf (tramp-connection-pending-passwords conn) (nreverse rest))))

(defun tramp-find-connection-by-process (process)
  (find process *tramp-connections* :key #'tramp-connection-process))

(defun tramp-console-filter (process string)
  (let ((conn (tramp-find-connection-by-process process)))
    (when conn
      (setf (tramp-connection-console conn)
	    (concat (tramp-connection-console conn) string)))))

(defun tramp-connection-alive-p (conn)
  (let ((process (tramp-connection-process conn)))
    (and process (eq (process-status process) :run))))

(defun tramp-answer-console-prompt (conn)
  "疑似コンソールにプロンプトが出ていたら、ミニバッファで入力させて答える。
答えたら t を返す。"
  (multiple-value-bind (kind line)
      (tramp-console-prompt (tramp-connection-console conn))
    (when kind
      (let ((text (tramp-strip-escape-sequences (tramp-connection-console conn)))
	    (process (tramp-connection-process conn)))
	(setf (tramp-connection-console conn) "")
	(process-send-console-string
	 process
	 (concat (tramp-prompt-answer conn kind line text) "\r"))
	t))))

(defun tramp-wait (conn pred timeout)
  "PRED が non-nil を返すまで、プロセスの出力を受け取りながら待つ。
TIMEOUT 秒 (nil なら無制限) たつか、ssh が終了したら nil を返す。
疑似コンソールのプロンプトには答え、答えたら待つ時間を数え直す。"
  (let ((limit (and timeout (* timeout internal-time-units-per-second)))
	(start (get-internal-real-time)))
    (loop
      (do-events)
      (when (funcall pred)
	(return t))
      (unless (tramp-connection-alive-p conn)
	(do-events)
	(return (and (funcall pred) t)))
      (when (and (tramp-connection-pseudo-console conn)
		 (tramp-answer-console-prompt conn))
	(setq start (get-internal-real-time)))
      (when (and limit (> (- (get-internal-real-time) start) limit))
	(return nil))
      (sleep-for 0.02))))

(defun tramp-buffer-search-backward (buffer regexp &optional (limit 200))
  "BUFFER の末尾の LIMIT 文字に REGEXP があれば、一致した位置と 1 番目の
グループの文字列を cons で返す。"
  (save-excursion
    (set-buffer buffer)
    (goto-char (point-max))
    (and (scan-buffer regexp :regexp t :reverse t
		      :limit (max (point-min) (- (point-max) limit)))
	 (cons (match-beginning 0) (match-string 1)))))

(defun tramp-error-text (output)
  "切れた接続の出力 OUTPUT から、エラーメッセージに出す最後の数行を取り出す。受け取っている
途中のファイルの中身 (base64) は除く。"
  (let* ((max 2000)
	 (cut (> (length output) max))
	 (lines (split-string (if cut (subseq output (- (length output) max)) output)
			      #\LFD))
	 (data nil)
	 (result nil))
    ;; 途中から始まる行
    (when cut
      (pop lines))
    (dolist (line lines)
      (setq data (string-match (if data
				   "^[A-Za-z0-9+/=]+$"
				 "^[A-Za-z0-9+/]\\{60,\\}=*$\\|^XYZZY-[A-Z]+$")
			       line))
      (unless data
	(push line result)))
    (format nil "~{~A~^~%~}"
	    (nreverse (subseq result 0 (min 10 (length result)))))))

(defun tramp-connection-error (vec conn message)
  (let ((text (string-trim
	       '(#\LFD #\SPC)
	       (concat (tramp-error-text
			(save-excursion
			  (set-buffer (tramp-connection-buffer conn))
			  (buffer-substring (point-min) (point-max))))
		       (string #\LFD)
		       (tramp-strip-escape-sequences (tramp-connection-console conn))))))
    (tramp-close-connection conn)
    (error "~A~%~A~@[~%~A~]" (tramp-make-file-name vec) message
	   (and (plusp (length text)) text))))

(defun tramp-sudo-authenticate (vec conn)
  "sudo -S のパスワードのプロンプトが出たら、ミニバッファで入力させて標準入力に
送る。sudo できたら (印の行が出たら) 戻る。パスワードを間違えれば sudo が
もう一度聞くので、もう一度入力させる。sudo が終了したらエラーにする。"
  (let ((buffer (tramp-connection-buffer conn))
	(ok (concat (regexp-quote *tramp-sudo-ok*) "\n"))
	(prompt (concat (regexp-quote *tramp-sudo-prompt*) "$"))
	(state nil))
    (loop
      (unless (tramp-wait conn
			  #'(lambda ()
			      (setq state
				    (cond ((tramp-buffer-search-backward buffer ok) :ok)
					  ((tramp-buffer-search-backward buffer prompt) :password))))
			  *tramp-connection-timeout*)
	(tramp-connection-error vec conn "sudo できませんでした"))
      (when (eq state :ok)
	(return))
      ;; sudo のプロンプトが出たなら、ssh のログインは済んでいる
      (tramp-commit-passwords conn :login)
      ;; 次のプロンプトと見分けるため、出力を消してからパスワードを送る
      (save-excursion
	(set-buffer buffer)
	(erase-buffer buffer))
      (process-send-string
       (tramp-connection-process conn)
       (concat (tramp-password
		conn :sudo *tramp-sudo-prompt*
		(format nil "~A: sudo のパスワード:" (tramp-connection-key conn)))
	       "\n")))
    (tramp-commit-passwords conn :sudo)
    (save-excursion
      (set-buffer buffer)
      (erase-buffer buffer))))

(defun tramp-password-prompt (key line text)
  "パスワードを聞くときに表示する文字列を返す。サーバーが文面を決めた質問で、
最後の行 LINE だけでは ssh からの質問と区別できなければ、そのことを付ける。"
  (format nil "~A: ~:[~;(サーバーからの質問) ~]~A" key
	  (and (string-match "^([^() @\n]+@[^() \n]+) " text)
	       (not (string-match "^([^() @\n]+@[^() \n]+) " line)))
	  line))

(defun tramp-prompt-answer (conn kind line text)
  "プロンプトの種類 KIND に、ミニバッファで答えさせて、送る文字列 (改行を除く) を
返す。LINE はプロンプトの行、TEXT はそれまでの出力。"
  (when (and *tramp-no-prompt* (member kind '(:yes-no :y-n)))
    (error "~A" text))
  (let ((key (tramp-connection-key conn)))
    (case kind
      (:yes-no
       (if (yes-or-no-p "~A~%~A" key (string-trim '(#\LFD #\SPC) text)) "yes" "no"))
      (:y-n
       ;; PuTTY の n は「保存せずに今回だけ接続する」なので、いいえは空行
       ;; (接続をやめる) にする
       (if (yes-or-no-p "~A~%~A" key (string-trim '(#\LFD #\SPC) text)) "y" ""))
      (:password
       (tramp-password conn :login line (tramp-password-prompt key line text) text))
      (:login
       (tramp-read-login (format nil "~A: ~A" key line)))
      (:return
       ""))))

(defun tramp-plink-authenticate (vec conn)
  "plink のプロンプト (標準エラー出力に出る) に、ミニバッファで答えさせて
標準入力に送る。リモートのシェルが始まったら (印の行が出たら) 戻る。"
  (let* ((buffer (tramp-connection-buffer conn))
	 (start (concat (regexp-quote *tramp-start-marker*) (string #\RET) "?\n"))
	 (state nil)
	 (start-end nil))
    (flet ((find-start ()
	     ;; 印のあとにはすぐリモートの出力 (sudo のプロンプトなど) が続くことが
	     ;; あるので、先頭から探して、印の行の終わりを覚える
	     (save-excursion
	       (set-buffer buffer)
	       (goto-char (point-min))
	       (when (scan-buffer start :regexp t)
		 (setq start-end (match-end 0))))))
      (loop
	(unless (tramp-wait conn
			    #'(lambda ()
				(setq state
				      (cond ((find-start) :start)
					    ((tramp-console-prompt
					      (save-excursion
						(set-buffer buffer)
						(buffer-substring (max (point-min) (- (point-max) 2000))
								  (point-max))))
					     :prompt))))
			    *tramp-connection-timeout*)
	  (tramp-connection-error vec conn "plink で接続できませんでした"))
	(when (eq state :start)
	  (tramp-commit-passwords conn :login)
	  (return))
	(let ((text (save-excursion
		      (set-buffer buffer)
		      (prog1
			  (buffer-substring (point-min) (point-max))
			;; 次のプロンプトと見分けるため、出力を消してから答える
			(erase-buffer buffer)))))
	  (multiple-value-bind (kind line)
	      (tramp-console-prompt text)
	    (process-send-string
	     (tramp-connection-process conn)
	     (concat (tramp-prompt-answer conn kind line (tramp-strip-escape-sequences text))
		     "\n"))))))
    ;; 印の行までを消す (そのあとの出力は残す)
    (save-excursion
      (set-buffer buffer)
      (delete-region (point-min) start-end))))

(defun tramp-connection-key-name (vec shell)
  "接続の名前を返す。SHELL (対話用のシェル) なら、ファイル用の接続と区別する。"
  (concat (tramp-connection-id vec) (if shell " (shell)" "")))

(defun tramp-docker-shell-id ()
  (format nil "~D-~D" (get-universal-time) (random 1000000000)))

(defun tramp-open-connection-1 (vec publickey-only shell)
  (let* ((key (tramp-connection-key-name vec shell))
	 (dir (tramp-cache-directory))
	 (buffer (create-new-buffer (format nil " *tramp ~A*" key)))
	 (conn (make-tramp-connection :key key :buffer buffer :vec vec :busy t
				      :publickey-only publickey-only))
	 (process nil)
	 (shell-id (and shell (tramp-docker-p vec) (tramp-docker-shell-id)))
	 ;; docker と wsl は、標準入力がコンソールでないと端末を割り当てない
	 (console-input (and shell (or shell-id (tramp-wsl-p vec)))))
    (when shell-id
      (setf (tramp-connection-docker-shell conn) (cons nil shell-id)))
    (save-excursion
      (set-buffer buffer)
      (setq kept-undo-information nil)
      (setq need-not-save t)
      (setq auto-save nil))
    (create-directory dir :if-exists :skip)
    (message "~A に接続しています..." key)
    (flet ((start (pseudo-console)
	     (let ((*xyzzyenv-show-flag* :hide))
	       (declare (special *xyzzyenv-show-flag*))
	       (make-process (cond ((tramp-plink-p vec)
				    (tramp-plink-command-line vec shell))
				   ((tramp-docker-p vec)
				    (tramp-docker-command-line vec shell-id))
				   ((tramp-wsl-p vec)
				    (tramp-wsl-command-line vec))
				   (t
				    (tramp-ssh-command-line vec pseudo-console publickey-only nil shell)))
			     :environ (cond ((tramp-docker-p vec)
					     ;; エラーのあとに表示される宣伝を止める
					     '(("DOCKER_CLI_HINTS" . "false")))
					    ((tramp-wsl-p vec)
					     ;; wsl.exe のメッセージを UTF-16 でなく UTF-8 にする
					     '(("WSL_UTF8" . "1"))))
			     :output buffer :exec-directory dir :show :hide
			     :pseudo-console (if console-input :input pseudo-console)
			     :incode *encoding-utf8n* :outcode *encoding-utf8n*
			     :eol-code *eol-lf*))))
      (let ((ok nil))
	(unwind-protect
	    (progn
	      ;; plink はプロンプトを標準エラー出力に出すので、疑似コンソールは使わない
	      ;; docker と wsl は何も聞かない (対話用のシェルでは、疑似コンソールが必ず要る)
	      (when (and *tramp-use-pseudo-console*
			 (not (tramp-plink-p vec))
			 (not (tramp-docker-p vec))
			 (not (tramp-wsl-p vec)))
		;; 疑似コンソールを使えない Windows では、BatchMode=yes で起動し直す
		(setq process (ignore-errors (start t)))
		(when process
		  (setf (tramp-connection-pseudo-console conn) t)))
	      (unless process
		(setq process (start nil)))
	      (when console-input
		(setf (tramp-connection-pseudo-console conn) t))
	      (setq ok t))
	  (unless ok
	    (delete-buffer buffer)))))
    (setf (tramp-connection-process conn) process)
    ;; xyzzy を終了するときに、動いていても確認しない
    (set-process-query-on-exit-flag process nil)
    (when (tramp-connection-pseudo-console conn)
      (set-process-console-filter process #'tramp-console-filter))
    (push conn *tramp-connections*)
    (when (tramp-plink-p vec)
      (tramp-plink-authenticate vec conn))
    (when (sixth vec)
      (tramp-sudo-authenticate vec conn))
    (process-send-string
     process
     (if shell
	 ;; *tramp-shell-script* が読むディレクトリ
	 (concat (tramp-remote-path vec) "\n")
       "command -v base64 >/dev/null 2>&1; echo XYZZY-TRAMP-READY:$?\n"))
    (let* ((ready "XYZZY-TRAMP-READY:\\([0-9]+\\)\r?\n")
	   (found nil))
      (unless (tramp-wait conn #'(lambda ()
				   (setq found (tramp-buffer-search-backward
						buffer ready
						;; シェルの出力がすぐに続く
						(if shell 100000 200))))
			  *tramp-connection-timeout*)
	(tramp-connection-error vec conn
				(cond ((tramp-docker-p vec)
				       "コンテナに接続できませんでした")
				      ((tramp-wsl-p vec)
				       "WSL のシェルを起動できませんでした")
				      (t
				       "ssh で接続できませんでした"))))
      (unless (equal (cdr found) "0")
	(tramp-connection-error vec conn "リモートに base64 コマンドがありません"))
      (save-excursion
	(set-buffer buffer)
	(when shell-id
	  (let ((pid (tramp-buffer-search-backward
		      buffer "XYZZY-TRAMP-PID:\\([0-9]+\\)\r?\n" 100000)))
	    (when pid
	      (setf (tramp-connection-docker-shell conn) (cons (cdr pid) shell-id)))))
	;; 対話用のシェルなら、印の行のあとの出力 (プロンプトなど) は残す
	(goto-char (car found))
	(delete-region (point-min) (if shell (progn (forward-line 1) (point)) (point-max)))))
    ;; 接続できたので、入力したパスワードを覚える
    (tramp-commit-passwords conn nil)
    (setf (tramp-connection-console conn) "")
    (setf (tramp-connection-busy conn) nil)
    (message "~A に接続しました" key)
    (when shell
      ;; ここからは普通のサブプロセスとして扱う
      (setq *tramp-connections* (delete conn *tramp-connections*))
      (when (tramp-connection-pseudo-console conn)
	(set-process-console-filter process nil))
      (set-process-query-on-exit-flag process t))
    conn))

(defun tramp-open-connection-2 (vec publickey-only shell)
  (let ((done nil))
    (unwind-protect
	(prog1
	    (tramp-open-connection-1 vec publickey-only shell)
	  (setq done t))
      (unless done
	(let ((conn (find (tramp-connection-key-name vec shell) *tramp-connections*
			  :key #'tramp-connection-key :test #'equal)))
	  (when conn
	    (tramp-close-connection conn)
	    ;; 接続の途中でも、コンテナの中ではシェルが動き始めていることがある
	    (when (tramp-connection-docker-shell conn)
	      (tramp-docker-kill-shell vec (tramp-connection-docker-shell conn)))))))))

;;; 覚えたパスフレーズを使う接続
;;;
;;; サーバーは keyboard-interactive の質問で、ssh がパスフレーズを聞くときと同じ
;;; 文面を表示できる。そこで、覚えたパスフレーズを送るのは、公開鍵認証だけを使う
;;; ように ssh を起動したとき (サーバーが質問を出せないとき) に限る。

(defvar *tramp-publickey-only-arguments* '("-o" "PreferredAuthentications=publickey"))

(defun tramp-passphrase-key-prefix (vec)
  (concat (tramp-password-user-host vec) "|passphrase:"))

(defun tramp-cached-passphrase-p (vec)
  "VEC に接続したときに入力した鍵のパスフレーズを覚えていれば t を返す。"
  (let ((prefix (tramp-passphrase-key-prefix vec))
	(keys nil))
    (maphash #'(lambda (key entry)
		 (when (and (> (length key) (length prefix))
			    (string= key prefix :end1 (length prefix)))
		   (push key keys)))
	     *tramp-password-cache-table*)
    (and (some #'tramp-password-cache-get keys) t)))

(defun tramp-ssh-config-publickey-only-p (output)
  "ssh -G の OUTPUT で、公開鍵認証だけを使い、踏み台などを通らないなら t を返す。
踏み台に接続する ssh には -o の指定が伝わらず、質問を出せてしまう。"
  (and (string-matchp "^preferredauthentications publickey\r?$" output)
       (not (string-matchp "^proxy\\(jump\\|command\\) +[^ \r\n]" 
			   (substitute-string output "^proxy\\(jump\\|command\\) none\r?$" ""
					      :case-fold t)))))

(defun tramp-ssh-config-output (vec)
  "VEC に接続するときの ssh の設定 (ssh -G の出力) を返す。分からなければ空文字列。"
  (let ((file (make-temp-file-name)))
    (unwind-protect
	(or (ignore-errors
	     (when (eql 0 (call-process (tramp-ssh-command-line vec t t t)
					:output file :wait t :show :hide))
	       (with-open-file (s file)
		 (let ((lines nil) line)
		   (while (setq line (read-line s nil))
		     (push line lines))
		   (format nil "~{~A~%~}" (nreverse lines))))))
	    "")
      (delete-file file :if-does-not-exist :skip))))

(defun tramp-use-publickey-only-p (vec)
  (and *tramp-password-cache*
       *tramp-use-pseudo-console*
       (not (tramp-plink-p vec))
       (not (tramp-docker-p vec))
       (not (tramp-wsl-p vec))
       (not (member (tramp-password-user-host vec) *tramp-publickey-only-failed*
		    :test #'string=))
       (tramp-cached-passphrase-p vec)
       (tramp-ssh-config-publickey-only-p (tramp-ssh-config-output vec))))

(defun tramp-open-connection (vec &optional shell)
  "VEC のホストに接続する。途中でやめたら (C-g など)、接続を残さない。
SHELL が non-nil なら、ファイル用の接続ではなく、対話用のシェルを起動する。"
  (if (tramp-use-publickey-only-p vec)
      (handler-case (tramp-open-connection-2 vec t shell)
	(error (e)
	  (let ((message (si:*condition-string e)))
	    ;; パスワードなども必要なサーバーなら、普通に接続し直す
	    ;; (パスフレーズはもう一度聞く)
	    (unless (string-match "Permission denied\\|Too many authentication" message)
	      (error "~A" message))
	    (push (tramp-password-user-host vec) *tramp-publickey-only-failed*)
	    (tramp-open-connection-2 vec nil shell))))
    (tramp-open-connection-2 vec nil shell)))

(defun tramp-get-connection (vec)
  (let* ((key (tramp-connection-id vec))
	 (conn (find key *tramp-connections* :key #'tramp-connection-key :test #'equal)))
    (cond ((null conn)
	   (tramp-open-connection vec))
	  ((tramp-connection-alive-p conn)
	   conn)
	  (t
	   (tramp-close-connection conn)
	   (tramp-open-connection vec)))))

(defun tramp-close-connection (conn &optional keep-buffer)
  "接続を閉じる。KEEP-BUFFER が nil ならその接続のバッファも削除する。"
  (setq *tramp-connections* (delete conn *tramp-connections*))
  (let ((process (tramp-connection-process conn))
	(buffer (tramp-connection-buffer conn)))
    (when (and process (eq (process-status process) :run))
      (ignore-errors (process-send-string process "exit\n"))
      (unless (tramp-wait conn #'(lambda () nil) 2)
	(when (eq (process-status process) :run)
	  (ignore-errors (kill-process process))
	  (tramp-wait conn #'(lambda () nil) 2))))
    (when (and (not keep-buffer) buffer (not (deleted-buffer-p buffer)))
      (set-buffer-modified-p nil buffer)
      (delete-buffer buffer))))

(defun tramp-cleanup-connections ()
  "tramp の接続をすべて閉じる。"
  (interactive)
  ;; tramp-close-connection が *tramp-connections* から delete するので、
  ;; 写しをたどる (そのままたどると、閉じない接続が残ることがある)
  (dolist (conn (copy-list *tramp-connections*))
    (tramp-close-connection conn))
  t)

;;; 接続の一覧

(defvar *tramp-connection-list-buffer-name* "*TRAMP Connections*")

(defvar *tramp-connection-list-map* nil)
(unless *tramp-connection-list-map*
  (setq *tramp-connection-list-map* (make-sparse-keymap))
  (define-key *tramp-connection-list-map* #\d 'tramp-disconnect-this-line)
  (define-key *tramp-connection-list-map* #\k 'tramp-disconnect-this-line)
  (define-key *tramp-connection-list-map* #\g 'tramp-list-connections)
  (define-key *tramp-connection-list-map* #\q 'tramp-quit-connection-list)
  (define-key *tramp-connection-list-map* #\n 'next-line)
  (define-key *tramp-connection-list-map* #\p 'previous-line)
  (define-key *tramp-connection-list-map* #\SPC 'next-line))

;; 一覧の各行の接続
(defvar-local *tramp-connection-list* nil)

(defconstant *tramp-connection-list-header*
  "d: 切断  g: 更新  q: 閉じる\n\n状態      ファイル  接続先\n")
(defconstant *tramp-connection-list-header-lines* 3)

(defun tramp-connection-file-count (conn)
  "接続 CONN を使うファイルを開いているバッファの数を返す。"
  (let ((n 0))
    (maphash #'(lambda (buffer info)
		 (when (and (tramp-buffer-remote-file-name buffer)
			    (string= (tramp-connection-id (second info))
				     (tramp-connection-key conn)))
		   (incf n)))
	     *tramp-buffers*)
    n))

(defun tramp-list-connections ()
  "tramp の接続の一覧を表示する。d で、その行の接続だけを切断できる (ファイルを
保存したり開いたりすれば、自動でつなぎ直す)。"
  (interactive)
  (let ((line (and (string= (buffer-name (selected-buffer))
			    *tramp-connection-list-buffer-name*)
		   (current-line-number)))
	(conns (sort (copy-list *tramp-connections*) #'string<
		     :key #'tramp-connection-key)))
    (pop-to-buffer (get-buffer-create *tramp-connection-list-buffer-name*) t)
    (setq buffer-read-only nil)
    (erase-buffer (selected-buffer))
    (kill-all-local-variables)
    (insert *tramp-connection-list-header*)
    (if conns
	(dolist (conn conns)
	  (insert (format nil "~A~10T~5D     ~A~%"
			  (cond ((tramp-connection-busy conn) "通信中")
				((tramp-connection-alive-p conn) "接続中")
				(t "切断"))
			  (tramp-connection-file-count conn)
			  (tramp-connection-key conn))))
      (insert "(接続はありません)\n"))
    (setq *tramp-connection-list* conns)
    (setq buffer-mode 'tramp-connection-list-mode)
    (setq mode-name "TRAMP Connections")
    (use-keymap *tramp-connection-list-map*)
    (make-local-variable 'need-not-save)
    (setq need-not-save t)
    (make-local-variable 'auto-save)
    (setq auto-save nil)
    (set-buffer-fold-width nil)
    (set-buffer-modified-p nil)
    (setq buffer-read-only t)
    (goto-line (max (1+ *tramp-connection-list-header-lines*)
		    (min (or line 0)
			 (+ *tramp-connection-list-header-lines* (length conns)))))
    t))

(defun tramp-disconnect-this-line ()
  "tramp-list-connections の一覧で、カーソルのある行の接続を切断する。"
  (interactive)
  (let* ((n (- (current-line-number) *tramp-connection-list-header-lines* 1))
	 (conn (and (>= n 0) (nth n *tramp-connection-list*))))
    (unless conn
      (plain-error "接続の行ではありません"))
    (when (tramp-connection-busy conn)
      (error "~A~%通信中なので切断できません" (tramp-connection-key conn)))
    (when (member conn *tramp-connections*)
      (message "~A を切断しています..." (tramp-connection-key conn))
      (tramp-close-connection conn))
    (tramp-list-connections)
    (message "~A を切断しました" (tramp-connection-key conn))))

(defun tramp-quit-connection-list ()
  "tramp-list-connections の一覧を閉じる。"
  (interactive)
  (let ((buffer (selected-buffer)))
    (unless (= (count-windows 'arg) 1)
      (delete-window))
    (delete-buffer buffer)))

(defun tramp-before-delete-buffer (buffer)
  ;; 接続のバッファを削除するとき (xyzzy を終了するときも呼ばれる) は、
  ;; 「サブプロセスが動いています」と聞かれないように先に接続を閉じる
  (let ((conn (find buffer *tramp-connections* :key #'tramp-connection-buffer)))
    (when conn
      (tramp-close-connection conn t)))
  ;; あとのフックが削除を取り消すことがあるので、削除が終わってから確かめて消す
  (when (gethash buffer *tramp-buffers*)
    (start-timer 0.1 'tramp-sweep-copies t))
  t)

(add-hook '*before-delete-buffer-hook* 'tramp-before-delete-buffer)

(defun tramp-send-command (vec script args)
  "VEC のホストのリモートのシェルで SCRIPT を実行する。
終了コードと出力 (標準出力と標準エラー出力) を多値で返す。"
  (let* ((conn (tramp-get-connection vec))
	 (buffer (tramp-connection-buffer conn))
	 (marker (format nil "XYZZY-TRAMP-END-~D:" (incf *tramp-command-count*)))
	 (regexp (concat "\n" (regexp-quote marker) "\\([0-9]+\\)\n"))
	 (found nil)
	 (done nil))
    ;; 待つ間に動いたほかの処理が、同じ接続を使わないようにする
    (when (tramp-connection-busy conn)
      (error "~A~%ほかの処理が終わるまで待ってください" (tramp-make-file-name vec)))
    (setf (tramp-connection-busy conn) t)
    (save-excursion
      (set-buffer buffer)
      (erase-buffer buffer))
    (unwind-protect
	(progn
	  (process-send-string (tramp-connection-process conn)
			       (tramp-command-string script args marker))
	  (unless (tramp-wait conn #'(lambda ()
				       (setq found (tramp-buffer-search-backward buffer regexp)))
			      nil)
	    (tramp-connection-error vec conn "接続が切れました"))
	  (let ((code (parse-integer (cdr found)))
		(end (car found)))
	    (setq done t)
	    (values code (save-excursion
			   (set-buffer buffer)
			   (prog1
			       (buffer-substring (point-min) end)
			     (erase-buffer buffer))))))
      (setf (tramp-connection-busy conn) nil)
      ;; C-g などで中断したら、残りの出力と区別できなくなるので接続を閉じる
      (unless done
	(when (member conn *tramp-connections*)
	  (tramp-close-connection conn))))))

;;; リモートで実行するスクリプト ($1 はリモートのパス)

(defvar *tramp-stat-script*
  "m=$(stat -c %Y \"$1\" 2>/dev/null || stat -f %m \"$1\" 2>/dev/null)")

(defvar *tramp-download-script*
  (concat "if [ -d \"$1\" ]; then exit 46; fi\n"
	  "if [ ! -e \"$1\" ]; then exit 44; fi\n"
	  *tramp-stat-script* "\n"
	  "echo \"" *tramp-mtime-marker* "$m\"\n"
	  "base64 < \"$1\" || exit 1"))

;; $2 は開いたときの更新時刻
(defvar *tramp-check-script*
  (concat "if [ -e \"$1\" ]; then " *tramp-stat-script* "; "
	  "[ \"$m\" = \"$2\" ] || exit 45; fi"))

(defun tramp-upload-script (data)
  (concat "base64 -d > \"$1\" <<'XYZZY_TRAMP_EOF' || exit 1\n"
	  data
	  (if (and (plusp (length data))
		   (char/= (char data (1- (length data))) #\LFD))
	      (string #\LFD) "")
	  "XYZZY_TRAMP_EOF\n"
	  *tramp-stat-script* "\n"
	  "echo \"" *tramp-mtime-marker* "$m\""))

(defun tramp-signal-error (vec code text)
  (setq text (string-trim '(#\LFD #\SPC) (tramp-error-text text)))
  (error "~A~%~A"
	 (tramp-make-file-name vec)
	 (cond ((= code 46)
		"ディレクトリです")
	       ((plusp (length text))
		text)
	       (t
		(format nil "終了コード ~D で失敗しました" code)))))

(defun tramp-download (vec local)
  "リモートのファイルを LOCAL に読み込む。
ファイルがあれば :ok と更新時刻を、なければ :not-found を多値で返す。"
  (message "~A を読み込んでいます..." (tramp-make-file-name vec))
  (multiple-value-bind (code output)
      (tramp-send-command vec *tramp-download-script* (list (tramp-remote-path vec)))
    (case code
      (0
       (let* ((pos (or (position #\LFD output) (length output)))
	      (head (subseq output 0 pos))
	      (data (subseq output (min (length output) (1+ pos)))))
	 (unless (string-match (concat "^" (regexp-quote *tramp-mtime-marker*) "\\([0-9]*\\)$")
			       head)
	   (tramp-signal-error vec 1 output))
	 (let ((mtime (match-string 1)))
	   (with-open-file (s local :direction :output :if-exists :supersede
			      :encoding :binary)
	     (si:base64-decode data s))
	   (values :ok mtime))))
      (44 (values :not-found nil))
      (t (tramp-signal-error vec code output)))))

(defun tramp-upload (vec local mtime)
  "LOCAL をリモートのファイルに書き込む。
MTIME が nil でなく、リモートのファイルの更新時刻がそれと違えば書き込まずに
:conflict を返す。書き込んだら :ok と新しい更新時刻を多値で返す。"
  (message "~A に書き込んでいます..." (tramp-make-file-name vec))
  (let ((path (tramp-remote-path vec)))
    (when mtime
      (multiple-value-bind (code output)
	  (tramp-send-command vec *tramp-check-script* (list path mtime))
	(case code
	  (0)
	  (45 (return-from tramp-upload (values :conflict nil)))
	  (t (tramp-signal-error vec code output)))))
    (let ((data (with-open-file (s local :encoding :binary)
		  (with-output-to-string (o)
		    (si:base64-encode s o)))))
      (multiple-value-bind (code output)
	  (tramp-send-command vec (tramp-upload-script data) (list path))
	(unless (= code 0)
	  (tramp-signal-error vec code output))
	(values :ok (and (string-match (concat (regexp-quote *tramp-mtime-marker*) "\\([0-9]*\\)")
				       output)
			 (match-string 1)))))))

;;; 補完

(defun tramp-remote-path (vec)
  "リモートのシェルに渡すパスを返す。リモートのシェルはホームディレクトリで
動くので、~/ で始まるパスはホームディレクトリからの相対パスにする
(引数は引用符で囲んで渡すので、~ は展開されない)。"
  (let ((path (fifth vec)))
    (cond ((or (string= path "") (string= path "~"))
	   ".")
	  ((string-match "^~/" path)
	   (let ((rest (subseq path 2)))
	     (if (string= rest "") "." rest)))
	  (t path))))

(defvar *tramp-list-directory-script*
  ;; -L でシンボリックリンクの先がディレクトリなら / を付ける。
  ;; 先がないリンク (Emacs のロックファイルなど) があると、ls は一覧を出しても失敗を返す
  ;; ので、終了コードは見ない。エラーの文面は、一覧に混ざらないように捨てる
  (concat "cd -- \"$1\" 2>/dev/null || { [ -d \"$1\" ] && exit 45; exit 44; }\n"
	  "[ -r . ] || exit 45\n"
	  "ls -1apL 2>/dev/null\nexit 0"))

(defun tramp-directory-entries (vec)
  "VEC のディレクトリにあるファイルの名前の一覧を返す。ディレクトリは / で
終わる。. と .. は含まない。ディレクトリがなければ nil を返す。"
  (multiple-value-bind (code output)
      (tramp-send-command vec *tramp-list-directory-script* (list (tramp-remote-path vec)))
    (case code
      (0 (remove-if #'(lambda (name) (member name '("" "./" "../") :test #'string=))
		    (split-string output #\LFD)))
      (44 nil)
      (45 (error "~A~%アクセスが拒否されました" (tramp-make-file-name vec)))
      (t (tramp-signal-error vec code output)))))

(defun tramp-ssh-config-hosts ()
  "~/.ssh/config の Host に書いたホスト名 (* などのパターンを除く) の一覧を返す。"
  (let ((file (merge-pathnames ".ssh/config"
			       (or (si:getenv "USERPROFILE") (si:getenv "HOME") "")))
	(hosts nil))
    (when (file-exist-p file)
      (with-open-file (s file :encoding :text)
	(loop
	  (let ((line (read-line s nil)))
	    (unless line
	      (return))
	    (when (string-matchp "^[ \t]*Host[ \t=]+\\(.*\\)$" line)
	      (dolist (h (remove "" (split-string (substitute-string (match-string 1) "\t" " ")
						  #\SPC)
				 :test #'string=))
		(unless (find-if #'(lambda (c) (find c "*?!")) h)
		  (pushnew h hosts :test #'string=))))))))
    (nreverse hosts)))

(defun tramp-docker-run (args timeout)
  "引数 ARGS で docker を実行し、終わるまで TIMEOUT 秒待つ。終了コード (待っても
終わらなければ nil) と出力を多値で返す。"
  (let* ((buffer (create-new-buffer " *tramp docker*"))
	 (conn (make-tramp-connection :key "docker" :buffer buffer)))
    (save-excursion
      (set-buffer buffer)
      (setq kept-undo-information nil)
      (setq need-not-save t)
      (setq auto-save nil))
    (unwind-protect
	(let ((process (let ((*xyzzyenv-show-flag* :hide))
			 (declare (special *xyzzyenv-show-flag*))
			 (make-process (format nil "~{~A~^ ~}"
					       (mapcar #'tramp-windows-quote
						       (cons (tramp-docker-program) args)))
				       :output buffer :show :hide
				       :exec-directory (get-system-directory)
				       :environ '(("DOCKER_CLI_HINTS" . "false"))
				       :incode *encoding-utf8n* :eol-code *eol-lf*))))
	  (setf (tramp-connection-process conn) process)
	  (set-process-query-on-exit-flag process nil)
	  (tramp-wait conn #'(lambda () nil) timeout)
	  (values (if (tramp-connection-alive-p conn) nil (process-exit-code process))
		  (save-excursion
		    (set-buffer buffer)
		    (buffer-substring (point-min) (point-max)))))
      (tramp-close-connection conn))))

;; docker exec の端末は、docker を終わらせてもシェルとその中のコマンドが残る。シェルを
;; 止めると、端末を使っているコマンドも SIGHUP で終わる (nohup などで切り離したものは
;; 残る)。プロセス番号が使い回されていることがあるので、環境変数の目印を確かめる。
;; $1 は目印、$2 はプロセス番号 (空なら、目印のあるものをすべて止める)
(defvar *tramp-docker-kill-script*
  (concat "k () { grep -q \"$id\" \"/proc/$1/environ\" 2>/dev/null && kill \"-$2\" \"$1\"; }; id=$1; "
	  "if [ -n \"$2\" ]; then k \"$2\" HUP || exit 0; sleep 1; k \"$2\" KILL; "
	  "else for d in /proc/[0-9]*; do k \"${d#/proc/}\" KILL; done; fi"))

(defun tramp-docker-kill-shell (vec shell)
  "VEC のコンテナに残っている対話用のシェルを止める。SHELL は (プロセス番号 . 目印)。
終わるのは待たない (docker が応答しなくても、xyzzy を止めないため)。"
  (ignore-errors
   (call-process (format nil "~{~A~^ ~}"
			 (mapcar #'tramp-windows-quote
				 (append (list (tramp-docker-program) "exec")
					 (and (second vec) (list "-u" (second vec)))
					 (list (third vec) "sh" "-c" *tramp-docker-kill-script*
					       "sh"
					       (concat *tramp-docker-shell-variable* "=" (cdr shell))
					       (or (car shell) "")))))
		 :exec-directory (get-system-directory) :show :hide)))

(defun tramp-docker-containers ()
  "動いているコンテナの名前の一覧を返す。"
  (multiple-value-bind (code output)
      (tramp-docker-run '("ps" "--format" "{{.Names}}") *tramp-docker-list-timeout*)
    (cond ((null code)
	   (error "コンテナの一覧を取得できません~%docker が応答しません"))
	  ((/= code 0)
	   (error "コンテナの一覧を取得できません~%~A"
		  (string-trim '(#\LFD #\RET #\SPC) output))))
    ;; podman は、名前が 2 つ以上あれば , で区切る
    (remove-if-not #'(lambda (name)
		       (string-match "^[A-Za-z0-9][A-Za-z0-9_.-]*$" name))
		   (split-string output "\r\n,"))))

(defun tramp-complete-component (string prefix component names word)
  "STRING の末尾の COMPONENT を NAMES で補完する。do-completion-internal が
*do-completion の代わりに使う形 (結果、候補の一覧、前の部分) で返す。"
  (multiple-value-bind (result list)
      (*do-completion component :list word names)
    (values (if (and (stringp result) (string/= result component))
		(concat prefix result)
	      ;; 補完できなかったとき (一覧を出すとき) は、元の文字列そのものを返す
	      (if (stringp result) string result))
	    list
	    prefix)))

(defun tramp-do-completion (string type word)
  "/ssh:HOST:PATH のファイル名を補完する。lisp/complete.l の
do-completion-internal から呼ばれる。HOST の途中なら ~/.ssh/config の
ホスト名 (/docker: なら動いているコンテナの名前) で、PATH ならリモートの
ファイル名で補完する。まだ接続していなければ、
ここで接続する (パスワードなどを聞かれることがある)。"
  ;; ミニバッファから呼ばれるので、接続のバッファを set-buffer できるように
  ;; ミニバッファ以外のウィンドウに移ってから行う
  ;; (ミニバッファのウィンドウでは set-buffer がエラーになる)
  ;; 入力の途中なので、エラーはダイアログではなくステータスバーに出して、入力を続けられる
  ;; ようにする
  (handler-case
      (with-set-buffer
	(tramp-do-completion-1 string type word))
    (error (c)
      (message "補完できません: ~A"
	       (format nil "~{~A~^ / ~}"
		       (split-string (format nil "~A" c) #\LFD)))
      :error)))

(defun tramp-do-completion-1 (string type word)
  (cond ((string-match "/\\(ssh\\|scp\\|plink\\|docker\\):\\([^@:/]*@\\)?\\([^@:/]*\\)$" string)
	 ;; ホスト名の途中 (USER@ のあとも)。plink は ~/.ssh/config を読まないので
	 ;; 候補はない (PuTTY の保存したセッションはレジストリにあり、xyzzy からは
	 ;; 一覧を取れない)
	 (let ((component (match-string 3))
	       (hosts (let ((method (match-string 1)))
			(cond ((string= method "plink") nil)
			      ((string= method "docker") (tramp-docker-containers))
			      (t (tramp-ssh-config-hosts))))))
	   (tramp-complete-component string
				     (subseq string 0 (- (length string) (length component)))
				     component
				     (mapcar #'(lambda (h) (concat h ":")) hosts)
				     word)))
	(t
	 (let ((vec (tramp-dissect-file-name string)))
	   (unless vec
	     (return-from tramp-do-completion-1 :no-match))
	   (let* ((path (fifth vec))
		  (pos (position #\/ path :from-end t))
		  (dir (if pos (subseq path 0 (1+ pos)) ""))
		  (component (if pos (subseq path (1+ pos)) path))
		  (names (tramp-directory-entries
			  (tramp-vec-with-path vec dir))))
	     ;; . で始まる名前は、. から入力したときだけ候補にする
	     (unless (and (plusp (length component))
			  (char= (char component 0) #\.))
	       (setq names (remove-if #'(lambda (name) (char= (char name 0) #\.)) names)))
	     (when (eq type :directory-name)
	       (setq names (remove-if-not #'(lambda (name)
					      (char= (char name (1- (length name))) #\/))
					  names)))
	     (tramp-complete-component string
				       (subseq string 0 (- (length string) (length component)))
				       component names word))))))

;;; 作業用コピーの後始末
;;;
;;; 作業用コピーは、*tramp-cache-directory* の下の、xyzzy ごとに分けたフォルダ
;;; (セッション) に置く。その中の記録ファイル (%files) を排他で開いたままにして、
;;; 作ったコピーの名前を書いておく。xyzzy が異常終了しても記録ファイルは開ける
;;; ようになるので、次に tramp を使った xyzzy が、使われていないフォルダだと分かり、
;;; 記録にあるコピーを消せる。記録にないファイル (シェルのコマンドで作ったものなど)
;;; は消さない。

(defstruct tramp-session
  cache			; *tramp-cache-directory* の値
  directory		; このセッションのフォルダ (末尾は /)
  record		; 記録ファイルのストリーム (:share nil で開いたまま)
  (copies nil)		; tramp-copy のリスト
  (kept nil))		; リモートに保存できず、残したコピーの名前

(defstruct tramp-copy
  file			; 作業用コピーの名前
  buffer		; バッファ。開いている途中なら :opening
  buffer-file		; 開いたときの get-buffer-file-name
  (dirty nil))		; 保存した内容をリモートに書き込めていなければ t

(defvar *tramp-sessions* nil)

;; 接続の名前やファイル名の % は %25 になるので、作業用コピーとは重ならない
(defconstant *tramp-record-file-name* "%files")

(defun tramp-record (session mark file)
  "記録ファイルに書く。MARK は + (作った)、! (リモートに書き込めていない)、
= (リモートと同じ)、- (消した、または消さないことにした)。"
  (let ((s (tramp-session-record session)))
    (format s "~A ~A~%" mark file)
    (finish-output s)))

(defun tramp-session ()
  "今の *tramp-cache-directory* のセッションを返す。なければ作る。"
  (let ((cache (append-trail-slash (tramp-cache-directory))))
    (or (find cache *tramp-sessions* :key #'tramp-session-cache :test #'equal)
	(progn
	  (create-directory cache :if-exists :skip)
	  (ignore-errors (tramp-clean-old-sessions cache))
	  ;; 作られる名前の末尾の . は Windows では消されるので、名前からも除く
	  (let* ((dir (append-trail-slash (namestring (make-temp-file-name "s" "" cache t))))
		 (session (make-tramp-session
			   :cache cache :directory dir
			   :record (open (concat dir *tramp-record-file-name*)
					 :direction :output :if-exists :error
					 :if-does-not-exist :create :share nil))))
	    (push session *tramp-sessions*)
	    session)))))

(defun tramp-delete-file (file)
  "FILE を消す。消せたか、もともとなければ t を返す。"
  (ignore-errors (delete-file file :if-does-not-exist :skip :if-access-denied :force))
  (not (file-exist-p file)))

(defun tramp-auto-save-file-name (file)
  (concat (directory-namestring file) "#" (file-namestring file) "#"))

(defun tramp-backup-files (file)
  "FILE と同じフォルダにある、FILE のバックアップファイル (NAME~ と NAME.N~) を返す。"
  (let ((name (file-namestring file)))
    (remove-if-not
     #'(lambda (f)
	 (let ((n (file-namestring f)))
	   (and (> (length n) (length name))
		(string-equal n name :end1 (length name))
		(string-match "^\\(\\.[0-9]+\\)?~$" (subseq n (length name))))))
     (ignore-errors (directory (directory-namestring file) :absolute t :file-only t)))))

(defun tramp-delete-copy-files (file &optional in-use)
  "作業用コピー FILE と、そのバックアップと自動セーブファイルを消す。
IN-USE (ほかのバッファが使っているコピー) にあるものは消さない。"
  (dolist (f (append (tramp-backup-files file)
		     (list (tramp-auto-save-file-name file) file)))
    (unless (member f in-use :test #'string-equal)
      (tramp-delete-file f)))
  (not (file-exist-p file)))

(defun tramp-copy-in-use-p (copy)
  (let ((buffer (tramp-copy-buffer copy)))
    (or (eq buffer :opening)
	(and buffer
	     (not (deleted-buffer-p buffer))
	     (equal (get-buffer-file-name buffer) (tramp-copy-buffer-file copy))))))

(defun tramp-sweep-session (session &optional all)
  "SESSION の、バッファが閉じられた作業用コピーを消す。ALL が non-nil なら、開いて
いるものも消す (xyzzy を終了するとき)。リモートに保存できていないものは残す。"
  (let* ((used (if all nil
		 (remove-if-not #'tramp-copy-in-use-p (tramp-session-copies session))))
	 (files (mapcar #'tramp-copy-file used)))
    (dolist (copy (copy-list (tramp-session-copies session)))
      (unless (member copy used)
	(let ((file (tramp-copy-file copy)))
	  (cond ((and (tramp-copy-dirty copy) (file-exist-p file))
		 (push file (tramp-session-kept session))
		 (tramp-record session "-" file)
		 (setf (tramp-session-copies session)
		       (delete copy (tramp-session-copies session)))
		 (message "リモートに保存できていない内容を残しました: ~A" file))
		;; ほかのプログラムが開いていて消せなければ、次の機会に消す
		((tramp-delete-copy-files file files)
		 (tramp-record session "-" file)
		 (setf (tramp-session-copies session)
		       (delete copy (tramp-session-copies session))))))))))

(defun tramp-sweep-copies ()
  "バッファが閉じられた作業用コピーを消す。"
  (dolist (session *tramp-sessions*)
    (ignore-errors (tramp-sweep-session session))))

(defun tramp-delete-empty-directories (dir)
  "DIR と、その下の空のフォルダを消す。空でないものは残る。"
  (dolist (d (sort (directory dir :absolute t :recursive t :directory-only t)
		   #'> :key #'length))
    (ignore-errors (delete-directory d)))
  (ignore-errors (delete-directory dir)))

(defun tramp-end-sessions ()
  "作業用コピーをすべて消す。xyzzy を終了するときに呼ばれる。"
  (dolist (session *tramp-sessions*)
    (ignore-errors
     (let ((record (concat (tramp-session-directory session) *tramp-record-file-name*)))
       (tramp-sweep-session session t)
       (close (tramp-session-record session))
       ;; 消せなかったものがあれば、次に tramp を使ったときに消せるように記録を残す
       (unless (tramp-session-copies session)
	 (tramp-delete-file record)
	 (tramp-delete-empty-directories (tramp-session-directory session))))))
  (setq *tramp-sessions* nil)
  t)

(add-hook '*kill-xyzzy-hook* 'tramp-end-sessions)

(defun tramp-read-record (stream)
  "記録ファイルから、残っているはずの作業用コピーを (名前 . 書き込めていないか) の
リストにして返す。"
  (let ((files nil)
	line)
    (while (setq line (read-line stream nil nil))
      (when (> (length line) 2)
	(let* ((mark (char line 0))
	       (file (subseq line 2))
	       (entry (assoc file files :test #'string-equal)))
	  (case mark
	    (#\- (setq files (delete entry files)))
	    (t
	     (unless entry
	       (setq entry (cons file nil))
	       (push entry files))
	     (setf (cdr entry) (char= mark #\!)))))))
    files))

(defun tramp-clean-old-session (dir)
  "使われていないセッションのフォルダ DIR の作業用コピーを消す。リモートに保存できて
いないものと、自動セーブファイルがあるもの (異常終了したときに編集中だったもの) は
残して、その名前のリストを返す。"
  (let ((record (concat dir *tramp-record-file-name*))
	(kept nil)
	(failed nil))
    ;; 動いている xyzzy のものは、排他で開かれているのでここでエラーになる
    (with-open-file (s record :direction :input :share nil)
      (dolist (entry (tramp-read-record s))
	(let ((file (merge-pathnames (car entry))))	; .. などを解決する
	  (cond ((not (and (> (length file) (length dir))
			   (string-equal file dir :end1 (length dir)))))
		((file-exist-p (tramp-auto-save-file-name file))
		 (push (tramp-auto-save-file-name file) kept))
		((and (cdr entry) (file-exist-p file))
		 (push file kept))
		((not (tramp-delete-copy-files file))
		 (setq failed t))))))
    (unless (or kept failed)
      (tramp-delete-file record)
      (tramp-delete-empty-directories dir))
    kept))

(defun tramp-clean-old-sessions (cache)
  "異常終了した xyzzy が CACHE に残した作業用コピーを消す。"
  (let ((kept nil))
    (dolist (d (directory cache :absolute t :directory-only t))
      (let ((dir (append-trail-slash d)))
	(when (file-exist-p (concat dir *tramp-record-file-name*))
	  (setq kept (append (ignore-errors (tramp-clean-old-session dir)) kept)))))
    (when kept
      (message "リモートに保存できていない内容が残っています: ~{~A~^, ~}" kept))
    kept))

(defun tramp-find-copy (buffer)
  "BUFFER の作業用コピーとそのセッションを多値で返す。"
  (dolist (session *tramp-sessions*)
    (let ((copy (find buffer (tramp-session-copies session) :key #'tramp-copy-buffer)))
      (when copy
	(return (values copy session))))))

(defun tramp-set-copy-dirty (buffer dirty)
  "BUFFER の作業用コピーの内容を、リモートに書き込めていないかどうかを記録する。"
  (multiple-value-bind (copy session)
      (tramp-find-copy buffer)
    (when (and copy (not (eq (tramp-copy-dirty copy) dirty)))
      (setf (tramp-copy-dirty copy) dirty)
      (tramp-record session (if dirty "!" "=") (tramp-copy-file copy)))))

(defun tramp-copy-file-name (vec)
  "VEC の作業用コピーの名前を返す。Windows のファイル名は大文字と小文字を区別しない
ので、README と readme のように、使っているコピーと同じファイルになるときは、別の
フォルダの名前にする。"
  (tramp-sweep-copies)
  (let* ((session (tramp-session))
	 (dir (tramp-session-directory session))
	 (used (mapcar #'tramp-copy-file (tramp-session-copies session)))
	 (local (tramp-local-file-name vec dir))
	 (n 0))
    (while (or (file-directory-p local)
	       (some #'(lambda (file)
			 (or (string-equal file local)
			     ;; 途中のフォルダの名前が、開いているファイルと同じ
			     (let ((parent (concat file "/")))
			       (and (> (length local) (length parent))
				    (string-equal parent local :end2 (length parent))))))
		     used))
      (incf n)
      ;; リモートの名前の % は %25 になるので、接続の名前とは重ならない
      (setq local (tramp-local-file-name vec (format nil "~A%other-~D/" dir n))))
    ;; リモートの名前で、フォルダの外を指すことがないようにする
    (let ((base (append-trail-slash (namestring dir))))
      (unless (and (> (length local) (length base))
		   (string-equal base local :end2 (length base)))
	(error "~A~%作業用コピーを作れない名前です" (tramp-make-file-name vec))))
    local))

(defun tramp-prepare-copy (local)
  "作業用コピー LOCAL を作る準備をして、tramp-copy を返す。"
  (tramp-sweep-copies)
  (let ((session (tramp-session)))
    (create-directory (directory-namestring local) :if-exists :skip)
    (when (file-exist-p local)
      (if (member local (tramp-session-kept session) :test #'string-equal)
	  ;; 前に開いたときにリモートに保存できなかったものは、名前を変えて残す
	  (let ((n 1))
	    (while (file-exist-p (format nil "~A%unsaved-~D" local n))
	      (incf n))
	    (rename-file local (format nil "~A%unsaved-~D" local n))
	    (setf (tramp-session-kept session)
		  (delete local (tramp-session-kept session) :test #'string-equal)))
	(delete-file local)))
    (let ((copy (make-tramp-copy :file local :buffer :opening)))
      (push copy (tramp-session-copies session))
      (tramp-record session "+" local)
      copy)))

;;; バッファ

(defun tramp-buffer-info (&optional (buffer (selected-buffer)))
  (let ((info (gethash buffer *tramp-buffers*)))
    (when info
      ;; write-file でローカルの別のファイルにしたら、リモートのファイルではなくなる
      (if (and (not (deleted-buffer-p buffer))
	       (equal (get-buffer-file-name buffer) (third info)))
	  info
	(progn
	  (remhash buffer *tramp-buffers*)
	  nil)))))

(defun tramp-buffer-remote-file-name (&optional (buffer (selected-buffer)))
  "BUFFER がリモートのファイルのバッファなら、その /ssh:... の名前を返す。"
  (car (tramp-buffer-info buffer)))

(defun tramp-shell-buffer-p (buffer)
  (and (gethash buffer *tramp-shells*) t))

(defun tramp-buffer-directory-vec (buffer)
  "BUFFER がリモートのファイルかシェルのバッファなら、そのディレクトリの、ファイル名の
要素を返す。シェルでは起動したディレクトリになる (cd しても変わらない)。"
  (or (gethash buffer *tramp-shells*)
      (let ((vec (second (tramp-buffer-info buffer))))
	(when vec
	  (let* ((path (fifth vec))
		 (pos (position #\/ path :from-end t)))
	    (tramp-vec-with-path vec (if pos (subseq path 0 (1+ pos)) "")))))))

(defun tramp-buffer-directory-name (buffer)
  "BUFFER がリモートのファイルかシェル (WSL のシェルも) のバッファなら、そのディレクトリの
名前を返す。"
  (let ((vec (tramp-buffer-directory-vec buffer)))
    (and vec (tramp-make-file-name vec))))

(defun tramp-expand-file-name (name)
  "NAME から、前に付いた余分なもの (C:/foo//ssh:... の C:/foo/) を除く。"
  (tramp-make-file-name (tramp-dissect-file-name name)))

(defun tramp-find-buffer (name)
  (let ((result nil))
    (maphash #'(lambda (buffer info)
		 (declare (ignore info))
		 (when (equal (tramp-buffer-remote-file-name buffer) name)
		   (setq result buffer)))
	     *tramp-buffers*)
    result))

(defun tramp-set-default-encoding (buffer local)
  "BUFFER の中身が ASCII だけ (新しいファイルも) で、文字コードがローカルの
*default-fileio-encoding* のままなら、*tramp-default-fileio-encoding* にする。
文字コードを判定できるファイル (日本語を含むもの) と、ファイルの中で文字コードを
指定しているもの (find-file-auto-encoding) はそのまま。
(*default-fileio-encoding* を let で束縛しても、バッファを作る C++ の側は
大域の値を読むので効かない)"
  (when (and *tramp-default-fileio-encoding*
	     (eq (buffer-fileio-encoding buffer) *default-fileio-encoding*)
	     (save-excursion
	       (set-buffer buffer)
	       ;; カーソルの位置を戻す (外側の save-excursion は元のバッファの位置だけを戻す)
	       (save-excursion
	       (save-restriction
		 (widen)
		 (goto-char (point-min))
		 (skip-chars-forward (format nil "~C-~C" (code-char 0) (code-char 127)))
		 (= (point) (point-max)))))
	     (not (tramp-auto-encoding local)))
    (set-buffer-fileio-encoding *tramp-default-fileio-encoding* buffer)))

(defun tramp-new-buffer-codes ()
  "カレントバッファをリモートに保存するときの、文字コードと改行コードを多値で返す。
ファイルのない (まだ保存していない) バッファで、ローカルの既定値のままなら、リモートの
新しいファイルと同じものにする。変えなくてよければ nil。"
  (if (get-buffer-file-name)
      (values nil nil)
    (values (and (buffer-default-encoding-p)
		 *tramp-default-fileio-encoding*)
	    (new-buffer-linux-eol-code))))

(defun tramp-auto-encoding (local)
  "LOCAL のファイルの中で文字コードを指定していれば (find-file-auto-encoding)、
その文字コードを返す。find-file-auto-encoding はカレントバッファに読み込んで
消すので、一時的なバッファで呼ぶ。"
  (unless (or *find-file-no-auto-encoding* (not (file-exist-p local)))
    (let ((tmp (create-new-buffer " *tramp-auto-encoding*")))
      (unwind-protect
	  (save-excursion
	    (set-buffer tmp)
	    (find-file-auto-encoding local))
	(delete-buffer tmp)))))

(defun tramp-setup-buffer (buffer copy vec mtime)
  "作業用コピー COPY を開いている BUFFER を、リモートの VEC のファイルのバッファにする。"
  (let ((name (tramp-make-file-name vec)))
    (setf (gethash buffer *tramp-buffers*)
	  (list name vec (get-buffer-file-name buffer) mtime))
    (save-excursion
      (set-buffer buffer)
      (setq revert-buffer-function #'tramp-revert-buffer))
    ;; モードライン・タイトルバーなどには作業用コピーではなくリモートの名前を
    ;; 表示し、バッファ名の前にホスト名を付ける
    (set-buffer-display-file-name name buffer (tramp-buffer-identification vec))
    (setf (tramp-copy-buffer copy) buffer
	  (tramp-copy-buffer-file copy) (get-buffer-file-name buffer))))

(defun tramp-find-file-internal (vec)
  (let ((name (tramp-make-file-name vec))
	(path (fifth vec)))
    (when (or (string= path "")
	      (string-match "/$" path))
      (error "~A~%ディレクトリは開けません" name))
    (or (tramp-find-buffer name)
	(let* ((local (tramp-copy-file-name vec))
	       (copy (tramp-prepare-copy local))
	       (done nil))
	  (unwind-protect
	      (multiple-value-bind (status mtime)
		  (tramp-download vec local)
		(let ((buffer (let ((*find-file-default-encoding*
				     (and (null *tramp-default-fileio-encoding*)
					  *find-file-default-encoding*)))
				(find-file-internal local))))
		  (tramp-set-default-encoding buffer local)
		  (set-linux-default-eol-code buffer)
		  (tramp-setup-buffer buffer copy vec mtime)
		  (when (eq status :not-found)
		    (message "~A: 新しいファイルです" name))
		  (setq done t)
		  buffer))
	    ;; 開けなかったら、途中まで作ったコピーを消す
	    (unless done
	      (setf (tramp-copy-buffer copy) nil)
	      (tramp-sweep-copies)))))))

(defvar *tramp-identification-format* "~A: "
  "リモートのファイルのバッファで、モードラインの %b (バッファ名) の前に付ける文字列。
~A はホスト名 (ドメイン名を除く)。nil なら付けない。")

(defvar *tramp-root-identification-format* "root@~A: "
  "root (sudo したユーザーか ssh のユーザーが root) でリモートのファイルを開いた
バッファで、%b の前に付ける文字列。nil なら *tramp-identification-format* を使う。")

(defun tramp-short-host-name (host)
  "HOST からドメイン名を除く (IP アドレスはそのまま)。"
  (if (string-match "^[^0-9][^.]*\\(\\..*\\)" host)
      (subseq host 0 (match-beginning 1))
    host))

(defun tramp-root-p (vec)
  "VEC のファイルを root の権限で読み書きするなら t を返す。"
  (equal (or (sixth vec) (second vec)) "root"))

(defun tramp-buffer-identification (vec)
  "モードラインの %b の前に付ける文字列を返す (Emacs の tramp-theme と同じく、
ホスト名を付ける。root なら root と分かるようにする)。"
  (let ((fmt (or (and (tramp-root-p vec) *tramp-root-identification-format*)
		 *tramp-identification-format*)))
    (and fmt
	 (format nil fmt
		 ;; コンテナの名前の . はドメイン名の区切りではない
		 (if (tramp-docker-p vec) (third vec) (tramp-short-host-name (third vec)))))))

(defun tramp-find-file-hook (filename)
  "*before-find-file-hook* に入れる関数。リモートのファイルならそのバッファを返す。"
  (let ((vec (tramp-dissect-file-name filename)))
    (and vec (tramp-find-file-internal vec))))

;;; 名前を付けてリモートに保存

(defvar *tramp-exist-script*
  "if [ -d \"$1\" ]; then exit 46; fi\nif [ ! -e \"$1\" ]; then exit 44; fi")

(defun tramp-file-exist-p (vec)
  "リモートに VEC のファイルがあれば t を返す。ディレクトリならエラーにする。"
  (multiple-value-bind (code output)
      (tramp-send-command vec *tramp-exist-script* (list (tramp-remote-path vec)))
    (case code
      (0 t)
      (44 nil)
      (t (tramp-signal-error vec code output)))))

(defun tramp-name-exist-p (name)
  "リモートの名前 NAME のファイルがあれば t を返す。lisp/session.l が使う。"
  (let ((vec (tramp-dissect-file-name name)))
    (and vec (tramp-file-exist-p vec))))

(defun tramp-name-connected-p (name)
  "リモートの名前 NAME のホストに、いま接続していれば t を返す。lisp/session.l が使う。"
  (let* ((vec (tramp-dissect-file-name name))
	 (conn (and vec (find (tramp-connection-id vec) *tramp-connections*
			      :key #'tramp-connection-key :test #'equal))))
    (and conn (tramp-connection-alive-p conn) t)))

(defun tramp-dissect-remote-file (filename)
  "リモートの FILENAME を分解する。ファイルの名前でなければエラーにする。"
  (let ((vec (tramp-dissect-file-name filename)))
    (unless vec
      (error "~A~%リモートのファイル名ではありません" filename))
    (when (string-match "\\(^\\|/\\)$" (fifth vec))
      (error "~A~%ファイル名を指定してください" (tramp-make-file-name vec)))
    vec))

(defun tramp-call-with-temporary-copy (filename fn)
  "リモートの FILENAME を一時ファイルに読み込み、その名前を引数にして FN を呼ぶ。
一時ファイルは FN から戻ったら消す。insert-file と read-file が使う。"
  (let ((vec (tramp-dissect-remote-file filename))
	(temp (make-temp-file-name)))
    (unwind-protect
	(progn
	  (when (eq (tramp-download vec temp) :not-found)
	    (error "~A~%ファイルまたはディレクトリが見つかりません" (tramp-make-file-name vec)))
	  (funcall fn temp))
      (tramp-delete-file temp))))

(defun tramp-confirm-overwrite (vec)
  "リモートに VEC のファイルがなければ t を、あれば上書きしてよいかを確認して返す。"
  (or (not (tramp-file-exist-p vec))
      (yes-or-no-p "~A~%はすでに存在します。上書きしますか?" (tramp-make-file-name vec))))

(defun tramp-write-buffer-region (local &optional encoding eol-code)
  "バッファ全体を LOCAL に書き出す。"
  (save-restriction
    (widen)
    (write-region (point-min) (point-max) local nil encoding eol-code)))

(defun tramp-write-file (filename &optional nomsg append encoding eol-code)
  "write-file のリモート版。バッファの内容をリモートの FILENAME に書き込む。
バッファに関連付けられたファイルは変えない。"
  (when append
    (error "~A~%リモートのファイルへの追加には対応していません" filename))
  (let ((vec (tramp-dissect-remote-file filename)))
    (when (or nomsg (tramp-confirm-overwrite vec))
      (let ((temp (make-temp-file-name)))
	(unwind-protect
	    (progn
	      (multiple-value-bind (default-encoding default-eol-code)
		  (tramp-new-buffer-codes)
		(tramp-write-buffer-region temp (or encoding default-encoding)
					   (or eol-code default-eol-code)))
	      (tramp-upload vec temp nil))
	  (tramp-delete-file temp)))
      (unless nomsg
	(message "~A に書き込みました" (tramp-make-file-name vec)))
      t)))

;; tramp-save-buffer-as が *after-save-buffer-hook* を呼んでいる間は t
;; (もう書き込んだので、tramp-after-save-buffer は何もしない)
(defvar *tramp-already-uploaded* nil)

(defun tramp-save-buffer-as (filename)
  "emacs-write-file のリモート版。カレントバッファをリモートの FILENAME に保存して、
以後はそのファイルのバッファにする。保存したら t を返す。リモートに書き込めなければ
エラーになり、バッファは元のファイルのままになる。"
  (let* ((vec (tramp-dissect-remote-file filename))
	 (name (tramp-make-file-name vec))
	 (buffer (selected-buffer)))
    (when (equal name (tramp-buffer-remote-file-name buffer))
      (set-buffer-modified-p t)
      (return-from tramp-save-buffer-as (save-buffer)))
    (when (tramp-find-buffer name)
      (error "~A~%は別のバッファで開いています" name))
    (unless (tramp-confirm-overwrite vec)
      (return-from tramp-save-buffer-as nil))
    (let ((r (run-hook-with-args-until-success '*before-save-buffer-hook*)))
      (when r
	(return-from tramp-save-buffer-as r)))
    (let* ((local (tramp-copy-file-name vec))
	   (copy (tramp-prepare-copy local))
	   (done nil)
	   (codes (multiple-value-list (tramp-new-buffer-codes))))
      (unwind-protect
	  (progn
	    (tramp-write-buffer-region local (first codes) (second codes))
	    (multiple-value-bind (status mtime)
		(tramp-upload vec local nil)
	      (declare (ignore status))
	      (delete-auto-save-file buffer)
	      (set-buffer-file-name local)
	      (rename-buffer (file-namestring local))
	      (when need-not-save
		(kill-local-variable 'need-not-save))
	      (when (first codes)
		(set-buffer-fileio-encoding (first codes)))
	      (when (second codes)
		(set-buffer-eol-code (second codes)))
	      (update-visited-file-modtime)
	      (set-buffer-modified-p nil)
	      (tramp-setup-buffer buffer copy vec mtime)
	      (setq done t)))
	(unless done
	  (setf (tramp-copy-buffer copy) nil))
	;; 失敗したときの新しいコピーか、使わなくなった元のコピーを消す
	(tramp-sweep-copies)))
    (let ((*tramp-already-uploaded* t))
      (run-hooks '*after-save-buffer-hook*))
    (message "~A に書き込みました" name)
    t))

(defun tramp-after-save-buffer ()
  (let ((info (and (not *tramp-already-uploaded*) (tramp-buffer-info))))
    (when info
      (let ((done nil)
	    (mtime (fourth info)))
	;; 書き戻せるまでは、作業用コピーを消さないようにする
	(tramp-set-copy-dirty (selected-buffer) t)
	(unwind-protect
	    (loop
	      (multiple-value-bind (status new-mtime)
		  (tramp-upload (second info) (third info) mtime)
		(when (eq status :ok)
		  (setf (fourth info) new-mtime)
		  (tramp-set-copy-dirty (selected-buffer) nil)
		  (setq done t)
		  (message "~A に書き込みました" (first info))
		  (return t))
		(unless (yes-or-no-p "~A~%は開いた後にリモートで変更されています。上書きしますか?"
				     (first info))
		  (return nil))
		(setq mtime nil)))
	  ;; 書き戻せなかったら、変更したままにしておく
	  (unless done
	    (set-buffer-modified-p t)))))))

(defun tramp-revert-buffer ()
  "リモートのファイルのバッファなら、リモートのファイルを読み直す。
そうでなければ revert-buffer-normal と同じ。"
  (interactive)
  (let ((info (tramp-buffer-info)))
    (when info
      (multiple-value-bind (status mtime)
	  (tramp-download (second info) (third info))
	(when (eq status :not-found)
	  (error "~A~%ファイルまたはディレクトリが見つかりません" (first info)))
	(setf (fourth info) mtime)
	(tramp-set-copy-dirty (selected-buffer) nil)))
    (revert-buffer-normal)))

(add-hook '*after-save-buffer-hook* 'tramp-after-save-buffer)

(defun tramp-minibuffer-default-directory (buffer type)
  "リモートのファイルのバッファで find-file などを使うと、ミニバッファの既定の
ディレクトリを、作業用コピーのディレクトリではなく /ssh:HOST:DIR/ にする。
*minibuffer-default-directory-function* に入れる。"
  ;; :exist-file-name は diff などリモートの名前に対応していないコマンドも使うので、
  ;; 対応しているコマンドのときだけ変える
  (when (or (member type '(:file-name-list :file-name))
	    (and (eq type :exist-file-name)
		 (member *this-command* '(insert-file read-file))))
    (let ((vec (tramp-buffer-directory-vec buffer)))
      (and vec (tramp-make-file-name vec)))))

;; ほかの関数が設定されていなければ使う
(unless *minibuffer-default-directory-function*
  (setq *minibuffer-default-directory-function* 'tramp-minibuffer-default-directory))

;; メジャーモードを変えるとバッファローカルの revert-buffer-function は既定値に
;; 戻るので、既定値が revert-buffer-normal のままなら tramp-revert-buffer にする
(let ((default (default-value 'revert-buffer-function)))
  (when (or (eq default 'revert-buffer-normal)
	    (eq default (symbol-function 'revert-buffer-normal)))
    (setq-default revert-buffer-function #'tramp-revert-buffer)))
