;;; -*- Mode: Lisp; Package: EDITOR; Encoding: utf-8 -*-
;;;
;;; Copyright (C) 2026 m.takemi
;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; xygit.l --- xyzzy で Git を操作する画面
;;;
;;; Emacs の Magit (https://magit.vc/) を参考にした。画面の構成とキー操作は Magit に合わせて
;;; いるが、Magit のコードは使わずに新しく書いたもの。使い方は README.md を参照。
;;;
;;; 構成
;;; - git の実行 (xygit-run / xygit-start)。リポジトリの場所によって、ローカルの git、
;;;   WSL の中の git、リモートの git を使う。WSL とリモートでは、拡張の tramp が要る。
;;; - git の出力の解析 (xygit-parse-status / xygit-parse-diff)。
;;; - 画面 (xygit-render)。バッファの内容は、覚えているデータから毎回作り直す。どこに何が
;;;   あるかは xygit-items (xygit-item のリスト) で調べる。
;;; - コマンド。
;;;
;;; 注意していること
;;; - ファイル名やコミットメッセージは、コマンドラインではなく標準入力で渡す。
;;; - 差分は、元のバイト列のまま持っておいて git apply に渡す。画面に出すときだけ文字に
;;;   変換する (Shift_JIS のファイルなどを壊さないように)。

(provide "xygit")

(in-package "editor")

(require "secret")

(export '(xygit-status magit-status xygit-log xygit-log-buffer-file xygit-dispatch xygit-cancel
	  xygit-mode xygit-commit-mode *xygit-mode-hook* *xygit-commit-mode-hook*
	  *xygit-git-program* *xygit-git-arguments* *xygit-log-count* *xygit-recent-count*
	  *xygit-faces* *xygit-save-buffers* *xygit-mode-map* *xygit-commit-mode-map*))

;;; 設定

(defvar *xygit-git-program* nil
  "ローカルのリポジトリで使う git。nil なら PATH から探す。")

(defvar *xygit-git-arguments* nil
  "git に必ず付けるオプションのリスト。例: '(\"-c\" \"diff.algorithm=histogram\")")

(defvar *xygit-log-count* 200
  "ログに最初に表示するコミットの数。+ で増やせる。")

(defvar *xygit-recent-count* 10
  "状態の画面に表示する、最近のコミットの数。")

(defvar *xygit-save-buffers* :ask
  "状態の画面を開くときに、リポジトリの保存していないファイルをどうするか。
:ask なら確認し、t なら保存し、nil なら何もしない。")

(defvar *xygit-mode-hook* nil)
(defvar *xygit-commit-mode-hook* nil)

(defvar *xygit-faces*
  '((:section :bold t :foreground 11)
    (:branch :bold t :foreground 14)
    (:remote :bold t :foreground 10)
    (:tag :bold t :foreground 13)
    (:hash :foreground 15)
    (:date :foreground 15)
    (:author :foreground 14)
    (:file :bold t)
    (:hunk :foreground 14 :bold t)
    (:added :foreground 10)
    (:removed :foreground 1)
    (:warning :foreground 1 :bold t)
    (:key :foreground 14 :bold t))
  "画面の色。値は set-text-attribute に渡す引数。色の番号は、共通設定のフォントの表示色。")

;;; 環境

(defvar *xygit-environment*
  ;; 端末では聞かずに、askpass を使わせる (xygit-start を参照)
  '(("GIT_TERMINAL_PROMPT" . "0")
    ("GIT_EDITOR" . "true")
    ("GIT_SEQUENCE_EDITOR" . "true")
    ("GIT_MERGE_AUTOEDIT" . "no")
    ("GIT_PAGER" . "cat")))

(defvar *xygit-default-arguments*
  '("-c" "core.quotepath=false" "-c" "color.ui=false"
    "-c" "i18n.logOutputEncoding=utf-8" "-c" "i18n.commitEncoding=utf-8"))

(defvar *xygit-diff-options*
  '("--no-ext-diff" "--no-color" "--src-prefix=a/" "--dst-prefix=b/" "-M"))

;;; バイト列と文字列

(defun xygit-encode (string)
  "STRING を UTF-8 のバイト列 (文字コードが 0〜255 の文字の文字列) にする。"
  (let ((s (convert-encoding-from-internal *encoding-utf8n* string)))
    (if (every #'(lambda (c) (< (char-code c) 256)) s)
	s
      (with-output-to-string (o)
	(dotimes (i (length s))
	  (let ((code (char-code (char s i))))
	    (when (> code 255)
	      (write-char (code-char (ash code -8)) o))
	    (write-char (code-char (logand code 255)) o)))))))

(defun xygit-utf8-p (bytes)
  "BYTES が UTF-8 として正しければ t を返す (ASCII だけのときも)。"
  (let ((i 0) (len (length bytes)))
    (loop
      (setq i (position-if #'(lambda (c) (> (char-code c) 127)) bytes :start i))
      (unless i
	(return t))
      (let* ((c (char-code (char bytes i)))
	     (trail (cond ((<= #xc2 c #xdf) 1)
			  ((<= #xe0 c #xef) 2)
			  ((<= #xf0 c #xf4) 3)
			  (t (return nil)))))
	(when (> (+ i trail 1) len)
	  (return nil))
	(dotimes (k trail)
	  (unless (= (logand (char-code (char bytes (+ i k 1))) #xc0) #x80)
	    (return-from xygit-utf8-p nil)))
	(incf i (1+ trail))))))

(defun xygit-decode (bytes)
  "git の出力 (UTF-8) を文字列にする。"
  (convert-encoding-to-internal *encoding-utf8n* bytes))

(defun xygit-content-encoding (bytes)
  "ファイルの中身 BYTES の文字コードを推測する。"
  (if (xygit-utf8-p bytes)
      *encoding-utf8n*
    (let ((encoding (detect-char-encoding bytes)))
      (if (and (char-encoding-p encoding)
	       (not (eq (char-encoding-type encoding) :auto-detect)))
	  encoding
	*encoding-sjis*))))

(defun xygit-read-bytes (file)
  (with-open-file (s file :encoding :binary)
    (with-output-to-string (o)
      (let ((chunk (make-vector 65536 :element-type 'character :fill-pointer 0)))
	(loop
	  (setf (fill-pointer chunk) 0)
	  (unless (read-into chunk s nil nil)
	    (return))
	  (princ chunk o))))))

(defun xygit-write-bytes (file bytes)
  (with-open-file (s file :direction :output :if-exists :supersede
		     :if-does-not-exist :create :encoding :binary)
    (princ bytes s)))

(defun xygit-lines (string)
  "STRING を行に分ける。最後の改行のあとの空の行は含まない。"
  (let ((lines (split-string string #\LFD t)))
    (if (and lines (string= (car (last lines)) ""))
	(butlast lines)
      lines)))

(defun xygit-first-line (string)
  (or (find-if #'(lambda (l) (string-match "[^ \t\r]" l)) (xygit-lines string)) ""))

;;; tramp
;;;
;;; tramp が要るのは、リモートと WSL のリポジトリだけ。使うときに読み込む。手元のリポジトリの
;;; 処理では、tramp の関数を呼ばないこと。

(defun xygit-require-tramp ()
  "tramp を読み込む。入っていなければエラーにする。"
  (unless (modulep "tramp")
    (cond ((modulep "tramp-init"))
	  ((find-load-path "tramp/tramp-init")
	   (require "tramp-init" "tramp/tramp-init"))
	  (t
	   (error "WSL とリモートのリポジトリを扱うには、拡張の tramp が必要です")))
    (require "tramp")))

;;; 疑似コンソールの出力

(defun xygit-strip-escape-sequences (string)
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

(defvar *xygit-console-prompt-regexp*
  "(yes/no[^)\n]*)\\? *$\\|\\([Pp]assword\\|[Pp]assphrase\\|PIN\\|[Vv]erification code\\|[Pp]asscode\\)[^\n]*: *$"
  "Windows の ssh が疑似コンソールに出す質問 (最後の行) の正規表現。")

(defun xygit-console-prompt-p (text)
  "疑似コンソールの出力 TEXT の最後の行が質問なら t を返す。"
  (let* ((s (xygit-strip-escape-sequences text))
	 (pos (position #\LFD s :from-end t)))
    (and (string-match *xygit-console-prompt-regexp*
		       (string-trim " " (subseq s (if pos (1+ pos) 0))))
	 t)))

(defun xygit-error-text (output)
  "OUTPUT から、エラーメッセージに出す最後の数行を取り出す。"
  (let* ((max 2000)
	 (cut (> (length output) max))
	 (lines (split-string (if cut (subseq output (- (length output) max)) output)
			      #\LFD)))
    ;; 途中から始まる行
    (when cut
      (pop lines))
    (format nil "~{~A~^~%~}" (last lines 10))))

;;; リポジトリ

(defstruct xygit-repo
  kind		; :local :wsl :remote
  root		; git から見たルートのディレクトリ (末尾の / はなし)
  (git-dir nil)	; :local で、.git のディレクトリ
  vec)		; :wsl と :remote では、tramp のファイル名の要素

(defun xygit-git-program ()
  (or *xygit-git-program*
      (let ((file (find-program "git")))
	(unless file
	  (error "git が見つかりません。Git for Windows を入れるか、*xygit-git-program* を設定してください"))
	(map-slash-to-backslash file))))

(defun xygit-repo-file-name (repo path)
  "REPO のファイル PATH を、find-file に渡せる名前にする。"
  (let ((full (concat (string-right-trim "/" (xygit-repo-root repo)) "/" path)))
    (if (eq (xygit-repo-kind repo) :local)
	full
      (tramp-make-file-name (tramp-vec-with-path (xygit-repo-vec repo) full)))))

(defun xygit-check-file-names (repo paths)
  "手元か WSL の PATHS に、Shift_JIS にない文字を含む名前があればエラーにする。xyzzy の
ファイルの関数に渡すと名前が化けて (U+7BD2 は /t になる)、リポジトリの外のものも含む、
別のファイルを指すため。リモートのファイルは tramp が扱う。"
  (unless (eq (xygit-repo-kind repo) :remote)
    (dolist (path paths)
      (unless (si:shift-jis-string-p (xygit-repo-file-name repo path))
	(error "Shift_JIS にない文字を含む名前のファイルは、ここでは扱えません~%~A" path)))))

(defun xygit-repo-name (repo)
  (let ((name (file-namestring (string-right-trim "/" (xygit-repo-root repo)))))
    (if (eq (xygit-repo-kind repo) :local)
	name
      (concat (third (xygit-repo-vec repo)) ":" name))))

(defun xygit-repo-equal (a b)
  (and a b (string= (xygit-repo-file-name a "") (xygit-repo-file-name b ""))))

;;; git の実行

(defun xygit-command-line (args)
  (let ((line (format nil "~{~A~^ ~}" (mapcar #'quote-command-argument args))))
    (unless (si:shift-jis-string-p line)
      (error "Shift_JIS にない文字を含むので、git に渡せません~%~A" line))
    line))

(defun xygit-full-arguments (args)
  "git の ARGS に、必ず付けるオプションを足す。"
  (append (list "--no-pager")
	  ;; ファイル名の * や [ をパターンとして扱わせない。stash などは、中でパターンを
	  ;; 使うので付けられない
	  (and (or (member "--pathspec-from-file=-" args :test #'equal)
		   (member (car args) '("clean" "log") :test #'equal))
	       '("--literal-pathspecs"))
	  *xygit-default-arguments* *xygit-git-arguments* args))

(defun xygit-program-arguments (repo args)
  "REPO で git を ARGS で実行するプログラムと引数のリストを返す。"
  (let ((git-args (xygit-full-arguments args)))
    (if (eq (xygit-repo-kind repo) :wsl)
	(append (list (wsl-program) "-d" (third (xygit-repo-vec repo))
		      "--cd" (xygit-repo-root repo) "--exec" "env")
		(mapcar #'(lambda (x) (concat (car x) "=" (cdr x))) *xygit-environment*)
		(cons "git" git-args))
      (cons (xygit-git-program) git-args))))

(defun xygit-exec-directory (repo)
  (if (eq (xygit-repo-kind repo) :local)
      (xygit-repo-root repo)
    (user-homedir-pathname)))

(defun xygit-run-process (repo args input &optional (program (xygit-program-arguments repo args)))
  (let ((in (make-temp-file-name))
	(out (make-temp-file-name))
	(err (make-temp-file-name)))
    (unwind-protect
	(progn
	  (xygit-write-bytes in (or input ""))
	  (let ((code (call-process (xygit-command-line program)
				    :input in :output out :error err
				    :environ *xygit-environment*
				    :exec-directory (xygit-exec-directory repo)
				    :show :hide :wait t)))
	    (values code (xygit-read-bytes out) (xygit-decode (xygit-read-bytes err)))))
      (dolist (f (list in out err))
	(delete-file f :if-does-not-exist :skip :if-access-denied :skip)))))

(defvar *xygit-remote-script*
  (concat "t=$(mktemp -d) || exit 1\n"
	  "trap 'rm -rf \"$t\"' EXIT\n"
	  "cd -- \"$1\" || exit 1\n"
	  "shift\n"
	  "base64 -d > \"$t/i\" <<'XYGIT_EOF' || exit 1\n~A\nXYGIT_EOF\n"
	  "~{export ~A\n~}"
	  "command -v git >/dev/null 2>&1 || { echo 'git がありません'; exit 1; }\n"
	  "git \"$@\" < \"$t/i\" > \"$t/o\" 2> \"$t/e\"\n"
	  "echo \"XYGIT-CODE $?\"\n"
	  "base64 < \"$t/o\"\n"
	  "echo XYGIT-ERROR\n"
	  "base64 < \"$t/e\"\n"
	  "exit 0"))

(defun xygit-run-remote (repo args input)
  (multiple-value-bind (code output)
      (tramp-send-command
       (xygit-repo-vec repo)
       (format nil *xygit-remote-script*
	       (string-right-trim "\n" (si:base64-encode (or input "")))
	       (mapcar #'(lambda (x) (concat (car x) "=" (tramp-shell-quote (cdr x))))
		       *xygit-environment*))
       (cons (tramp-remote-path (tramp-vec-with-path (xygit-repo-vec repo)
						     (xygit-repo-root repo)))
	     (xygit-full-arguments args)))
    (unless (and (eql code 0)
		 (string-match "^XYGIT-CODE \\([0-9]+\\)\n" output))
      (error "~A~%~A" (xygit-repo-file-name repo "") (tramp-error-text output)))
    (let* ((status (parse-integer (match-string 1)))
	   (start (match-end 0))
	   (middle (string-match "^XYGIT-ERROR\n" output start)))
      (unless middle
	(error "~A~%git の出力を正しく受け取れませんでした" (xygit-repo-file-name repo "")))
      (let ((after (match-end 0)))
	(values status
		(si:base64-decode (subseq output start middle))
		(xygit-decode (si:base64-decode (subseq output after))))))))

(defvar *xygit-prefetched* nil
  "先にまとめて実行した git の結果。((引数 終了コード 標準出力 標準エラー出力) ...)")

(defvar *xygit-prefetch-script*
  (concat "t=$(mktemp -d) || exit 1\n"
	  "trap 'rm -rf \"$t\"' EXIT\n"
	  "~{export ~A\n~}"
	  "f() {\n"
	  "git \"$@\" < /dev/null > \"$t/o\" 2> \"$t/e\"\n"
	  "c=$?\n"
	  "echo \"$c $(($(wc -c < \"$t/o\"))) $(($(wc -c < \"$t/e\")))\"\n"
	  "cat \"$t/o\" \"$t/e\"\n"
	  "}\n"
	  "~{f~{ ~A~}\n~}"))

(defun xygit-prefetch-output (repo script)
  "SCRIPT を REPO で実行した標準出力 (バイト列) を返す。失敗したら nil。"
  (if (eq (xygit-repo-kind repo) :remote)
      (multiple-value-bind (code output)
	  (with-set-buffer
	    (tramp-send-command (xygit-repo-vec repo)
				(concat "cd -- \"$1\" || exit 1\n(\n" script ") | base64\n")
				(list (tramp-remote-path
				       (tramp-vec-with-path (xygit-repo-vec repo)
							    (xygit-repo-root repo))))))
	(and (eql code 0)
	     (si:base64-decode output)))
    (multiple-value-bind (code output)
	(xygit-run-process repo nil (xygit-encode script)
			   (list (wsl-program) "-d" (third (xygit-repo-vec repo))
				 "--cd" (xygit-repo-root repo) "--exec" "sh"))
      (and (eql code 0)
	   output))))

(defun xygit-prefetch (repo commands)
  "COMMANDS (引数のリストのリスト) をまとめて実行し、*xygit-prefetched* に入れる形で返す。
離れたところの git を 1 つずつ動かすと、そのたびに待たされるため。手元の git では何もしない。"
  (unless (eq (xygit-repo-kind repo) :local)
    (let ((output (xygit-prefetch-output
		   repo
		   (format nil *xygit-prefetch-script*
			   (mapcar #'(lambda (x) (concat (car x) "=" (tramp-shell-quote (cdr x))))
				   *xygit-environment*)
			   (mapcar #'(lambda (args)
				       (mapcar #'tramp-shell-quote (xygit-full-arguments args)))
				   commands))))
	  (start 0)
	  (result nil))
      ;; うまく受け取れなかったものは、あとで 1 つずつ実行する
      (dolist (args commands (nreverse result))
	(unless (and output
		     (eql (string-match "\\([0-9]+\\) \\([0-9]+\\) \\([0-9]+\\)\n" output start)
			  start))
	  (return (nreverse result)))
	(let* ((code (parse-integer (match-string 1)))
	       (middle (+ (match-end 0) (parse-integer (match-string 2))))
	       (end (+ middle (parse-integer (match-string 3)))))
	  (when (> end (length output))
	    (return (nreverse result)))
	  (push (list args code (subseq output (match-end 0) middle)
		      (xygit-decode (subseq output middle end)))
		result)
	  (setq start end))))))

(defun xygit-run (repo args &optional input)
  "REPO で git を ARGS で実行し、終わるまで待つ。INPUT (バイト列) は標準入力に渡す。
終了コード、標準出力 (バイト列)、標準エラー出力 (文字列) を多値で返す。"
  (let ((fetched (and (null input)
		      (assoc args *xygit-prefetched* :test #'equal))))
    (cond (fetched
	   (values-list (cdr fetched)))
	  ((eq (xygit-repo-kind repo) :remote)
	   (with-set-buffer
	     (xygit-run-remote repo args input)))
	  (t
	   (xygit-run-process repo args input)))))

(defun xygit-output (repo args)
  "git の標準出力を文字列で返す。失敗したら nil。"
  (multiple-value-bind (code out)
      (xygit-run repo args)
    (and (eql code 0)
	 (xygit-decode out))))

(defun xygit-output-line (repo args)
  (let ((out (xygit-output repo args)))
    (and out (string-right-trim "\r\n" out))))

(defun xygit-paths-input (paths)
  "PATHS を、--pathspec-from-file=- --pathspec-file-nul で渡す形にする。"
  (xygit-encode (format nil "~{~A~^~C~}"
			(mapcan #'(lambda (p) (list p (code-char 0))) paths))))

(defvar *xygit-paths-options* '("--pathspec-from-file=-" "--pathspec-file-nul"))

;;; 実行の記録

(defvar *xygit-process-buffer* "*xygit-process*")

(defun xygit-log-command (args code text)
  (save-excursion
    (set-buffer (get-buffer-create *xygit-process-buffer*))
    (setq need-not-save t)
    (setq buffer-read-only nil)
    (goto-char (point-max))
    (insert (format nil "$ git ~{~A~^ ~}~%" (mapcar #'quote-command-argument args)))
    (let ((text (string-right-trim "\r\n" (substitute-string text "\r" "\n"))))
      (unless (string= text "")
	(insert text "\n")))
    (unless (eql code 0)
      (insert (format nil "(終了コード ~A)~%" code)))
    (insert "\n")
    (setq buffer-read-only t)
    (set-buffer-modified-p nil)))

(defun xygit-show-process ()
  "実行した git のコマンドと出力を表示する。"
  (interactive)
  (pop-to-buffer (get-buffer-create *xygit-process-buffer*) t)
  (goto-char (point-max)))

(defun xygit-failed (args text)
  (error "git ~A に失敗しました~%~A~%~%くわしくは $ で確認できます"
	 (or (find-if #'(lambda (a) (not (string-match "^-" a))) args) "")
	 (xygit-error-text text)))

(defun xygit-do (repo args &optional input)
  "変更を加える git のコマンドを実行する。記録に残し、失敗したらエラーにする。"
  (multiple-value-bind (code out err)
      (xygit-run repo args input)
    (let ((text (concat (xygit-decode out) err)))
      (xygit-log-command args code text)
      (unless (eql code 0)
	(xygit-failed args text))
      text)))

;; 動いている (プロセス . リポジトリ)
;;; 時間のかかるコマンド (コミット、プッシュなど)
;;;
;;; 終わるのを待たずに git を動かし、タイマー (xygit-poll-jobs) で様子を見る。
;;;
;;; パスワードなどの入力
;;; - git と ssh は、端末がないと askpass (GIT_ASKPASS と SSH_ASKPASS のプログラム) を呼ぶ。
;;;   askpass のスクリプトは質問をファイル q に書いて、答えを待つ。答えはファイルに書かない。
;;; - ローカルでは、git を疑似コンソールで動かし、答えはそこから askpass に渡す。Windows の
;;;   OpenSSH は askpass を使わずに、疑似コンソールに直接質問する。
;;; - WSL とリモートでは、tramp の接続のシェルから git を裏で動かし、答えは名前つきパイプで
;;;   渡す。接続のシェルの中 (組み込みの printf) で書くので、ps などにも出ない。
;;; - 質問したのが git なら文面を信用できるので、答えを覚える。ssh の質問は、サーバーが
;;;   文面を決められるので、覚えない。

(defstruct xygit-job
  repo args callback
  (process nil)		; ローカルの git
  (buffer nil)		; ローカルの git の出力
  (directory nil)	; askpass などを置く一時ディレクトリ (リモートではリモートのパス)
  (console "")		; 疑似コンソールの出力のうち、まだ調べていないもの
  (askpass-used nil)	; askpass で質問されたら t
  (question nil)	; まだ答えていない質問 (質問したもの . 文面)
  (passwords nil)	; 答えた秘密の文字列 ((キー . 答え) ...)
  (cancelled nil)	; 中止した時刻 (get-internal-real-time)
  (killed nil)		; 強制的に止めた時刻
  (mark nil)		; ローカルの git を探すための目印
  (keep-connection nil)
  (next 0))		; 次に様子を見る時刻

(defvar *xygit-running* nil)	; 動いている xygit-job のリスト

(defvar *xygit-reading* nil)	; メニューのキーを待っている間は t

(defvar *xygit-polling* nil)

(defvar *xygit-poll-interval* 0.2)

;; $0 の名前 (git か ssh) で、質問したものを区別する
(defvar *xygit-local-askpass-script*
  (concat "#!/bin/sh\n"
	  "d=${0%/*}\n"
	  "{ echo \"${0##*/}\"; printf '%s' \"$1\"; } > \"$d/q.tmp\" && mv \"$d/q.tmp\" \"$d/q\" || exit 1\n"
	  ;; msys のプログラムは疑似コンソールから読めないので、cmd.exe で読む
	  "r=$(MSYS_NO_PATHCONV=1 \"$COMSPEC\" /d /v:off /c "
	  "'chcp 65001>nul&set XYGIT_ANSWER=&set /p XYGIT_ANSWER=<con&set XYGIT_ANSWER 2>nul' | tr -d '\\r')\n"
	  ;; 答えは 16 進数で受け取る。cmd.exe は、日本語や一部の記号をそのまま渡せない
	  "case $r in XYGIT_ANSWER=?*) printf \"$(printf '%s' \"${r#XYGIT_ANSWER=}\" | sed 's/../\\\\x&/g')\"; echo;; *) exit 1;; esac\n"))

(defun xygit-find-job (repo)
  (find repo *xygit-running* :key #'xygit-job-repo :test #'xygit-repo-equal))

(defun xygit-start (repo args callback &optional message-text)
  "git を ARGS で実行し、終わるのを待たずに戻る。終わったら CALLBACK を (成功したか 出力)
で呼ぶ。MESSAGE-TEXT は、標準入力 (-F -) で渡すコミットメッセージ。"
  (when (xygit-find-job repo)
    (error "このリポジトリでは、まだ git が動いています (C-g で中止)"))
  (let ((job (make-xygit-job :repo repo :args args :callback callback)))
    (if (eq (xygit-repo-kind repo) :local)
	(xygit-start-local job message-text)
      (xygit-start-remote job message-text))
    (push job *xygit-running*)
    (message "git ~A... (C-g で中止)" (car args))
    (xygit-schedule-poll)
    job))

(defun xygit-schedule-poll ()
  (stop-timer 'xygit-poll-jobs)
  (when *xygit-running*
    (start-timer *xygit-poll-interval* 'xygit-poll-jobs t)))

(defun xygit-poll-jobs ()
  "動いている git の様子を見る。タイマーから呼ばれる。"
  (unless *xygit-polling*
    (let ((*xygit-polling* t))
      (dolist (job (copy-list *xygit-running*))
	(when (and (member job *xygit-running*)
		   (>= (get-internal-real-time) (xygit-job-next job)))
	  (handler-case
	      (save-excursion
		(if (eq (xygit-repo-kind (xygit-job-repo job)) :local)
		    (xygit-poll-local job)
		  (xygit-poll-remote job)))
	    (quit (c)
	      (xygit-cancel-job job))
	    (error (c)
	      (xygit-job-failed job (format nil "~A" c)))))))
    (xygit-schedule-poll)))

(defun xygit-job-failed (job text)
  "様子を見られなくなった JOB を終わらせる。"
  (when (member job *xygit-running*)
    (let ((process (xygit-job-process job)))
      (if (and process (eq (process-status process) :run))
	  (xygit-kill-local job)
	(xygit-finish-job job nil text)))))

(defun xygit-finish-job (job code text)
  "終わった JOB の後始末をして、CALLBACK を呼ぶ。"
  (when (member job *xygit-running*)
    (setq *xygit-running* (delete job *xygit-running*))
    (let ((repo (xygit-job-repo job))
	  (ok (eql code 0))
	  (cancelled (xygit-job-cancelled job)))
      (when (and cancelled (not ok))
	(setq text (concat "中止しました\n" text)))
      ;; 間違えたパスワードを使い続けないように、成功したときだけ覚える
      (dolist (x (xygit-job-passwords job))
	(if ok
	    (secret-put :xygit (car x) (cdr x))
	  (unless cancelled
	    (secret-forget :xygit (car x)))))
      (setf (xygit-job-passwords job) nil)
      (setf (xygit-job-console job) "")
      (when (and (eq (xygit-repo-kind repo) :wsl)
		 (not (xygit-job-keep-connection job)))
	;; 接続が残っていると、WSL が止まらない
	(ignore-errors (xygit-close-connection repo)))
      (xygit-log-command (xygit-job-args job) code text)
      (funcall (xygit-job-callback job) ok text))))

(defun xygit-cancel-job (job)
  "JOB の git を止める。もう一度呼ぶか、止まらないまま数秒たったら強制的に止める。"
  (when (member job *xygit-running*)
    (let ((force (xygit-job-cancelled job)))
      (unless force
	(setf (xygit-job-cancelled job) (get-internal-real-time)))
      (setf (xygit-job-question job) nil)
      (setf (xygit-job-next job) 0)
      (message "git ~A を中止しています..." (car (xygit-job-args job)))
      (cond ((not (eq (xygit-repo-kind (xygit-job-repo job)) :local))
	     (xygit-signal-remote job (if force "KILL" "TERM")))
	    ((or force (not (xygit-job-directory job)))
	     (xygit-kill-local job))
	    (t
	     ;; Ctrl+Break。質問の答えを待っている askpass には、Ctrl+C も送る
	     (ignore-errors (signal-process (xygit-job-process job)))
	     (ignore-errors
	      (process-send-console-string (xygit-job-process job)
					   (string (code-char 3)))))))))

(defun xygit-overdue-p (job seconds)
  "中止してから SECONDS 秒たっても止まっていなければ t を返す。"
  (and (xygit-job-cancelled job)
       (not (xygit-job-killed job))
       (> (- (get-internal-real-time) (xygit-job-cancelled job))
	  (* seconds internal-time-units-per-second))))

(defun xygit-cancel ()
  "いまのリポジトリで動いている git を中止する。動いていなければ、普通の C-g。"
  (interactive)
  (let ((job (and xygit-repo (xygit-find-job xygit-repo))))
    (if job
	(xygit-cancel-job job)
      (quit))))

;;; 質問に答える

(defvar *xygit-yes-no-regexp* "(yes/no\\(/\\[fingerprint\\]\\)?)")

(defun xygit-can-ask-p ()
  "いま利用者に質問してよければ t を返す。ミニバッファなどの入力の途中には割り込まない。"
  (not (or *xygit-reading*
	   (minibuffer-window-p (selected-window))
	   (si:kbd-macro-running-p))))

(defun xygit-clean-question (text)
  "質問の文面から、改行以外の制御文字を取り除き、長すぎれば切る。"
  (let ((s (string-trim " \n" (remove-if #'(lambda (c)
					     (and (char< c #\SPC) (char/= c #\LFD)))
					 text))))
    (if (> (length s) 2000) (subseq s 0 2000) s)))

(defun xygit-answer (job source text)
  "SOURCE (\"git\" か \"ssh\") の質問 TEXT に答える文字列を返す。やめるときは quit する。"
  (let* ((text (xygit-clean-question text))
	 (name (xygit-repo-name (xygit-job-repo job)))
	 (prompt (format nil "~A: ~A" name (substitute-string text "\n" " "))))
    (cond ((and (string/= source "git")
		(string-match *xygit-yes-no-regexp* text))
	   (if (yes-or-no-p "~A~%~A" name text) "yes" "no"))
	  ((string/= source "git")
	   (read-secret-string prompt :caption "xygit"))
	  (t
	   (let* ((key (format nil "xygit ~A: ~A"
			       (xygit-repo-file-name (xygit-job-repo job) "") text))
		  ;; 同じことをもう一度聞かれたら、前の答えは間違い
		  (again (assoc key (xygit-job-passwords job) :test #'equal))
		  (answer (or (and (not again) (secret-get :xygit key))
			      (read-secret-string prompt :show (string-match "^Username " text)
						  :caption "xygit"))))
	     (setf (xygit-job-passwords job)
		   (cons (cons key answer) (delete again (xygit-job-passwords job))))
	     answer)))))

(defun xygit-answer-question (job sender)
  "JOB に質問があって、いま聞けるなら、答えを SENDER に渡す。"
  (let ((question (xygit-job-question job)))
    (when (and question
	       (not (xygit-job-cancelled job))
	       (xygit-can-ask-p))
      (setf (xygit-job-question job) nil)
      (let ((answer (xygit-answer job (car question) (cdr question))))
	(message "git ~A... (C-g で中止)" (car (xygit-job-args job)))
	(funcall sender answer)))))

(defun xygit-parse-question (bytes)
  "askpass が書いた「質問したもの、改行、文面」を分ける。"
  (let* ((text (xygit-decode bytes))
	 (pos (or (position #\LFD text) (length text))))
    (cons (if (string= (subseq text 0 pos) "git") "git" "ssh")
	  (subseq text (min (length text) (1+ pos))))))

;;; ローカル

(defun xygit-start-local (job message-text)
  (let* ((repo (xygit-job-repo job))
	 (args (xygit-job-args job))
	 (dir (string-right-trim "/" (map-backslash-to-slash
				      (make-temp-file-name "xygit" nil nil t))))
	 (buffer (create-new-buffer " *xygit-run*"))
	 (process nil))
    (setf (xygit-job-directory job) dir)
    (setf (xygit-job-mark job) (pathname-name dir))
    (setf (xygit-job-buffer job) buffer)
    (save-excursion
      (set-buffer buffer)
      (setq need-not-save t))
    (handler-case
	(progn
	  (when message-text
	    (xygit-write-bytes (concat dir "/message") (xygit-encode message-text))
	    (setq args (substitute (concat dir "/message") "-" args :test #'equal)))
	  (dolist (name '("git" "ssh"))
	    (xygit-write-bytes (concat dir "/" name) *xygit-local-askpass-script*))
	  (flet ((start (console)
		   (make-process
		    (xygit-command-line
		     (xygit-program-arguments
		      repo (append (list "-c" (concat "xygit.job=" (xygit-job-mark job))) args)))
		    :output buffer
		    :environ (append (and console
					  `(("GIT_ASKPASS" . ,(concat dir "/git"))
					    ("SSH_ASKPASS" . ,(concat dir "/ssh"))
					    ("DISPLAY" . ,(or (si:getenv "DISPLAY") ":0"))))
				     *xygit-environment*)
		    :exec-directory (xygit-exec-directory repo)
		    :incode *encoding-utf8n* :outcode *encoding-utf8n*
		    :eol-code *eol-lf* :show :hide :pseudo-console console)))
	    (setq process (or (ignore-errors (start t))
			      ;; 疑似コンソールのない Windows。入力には答えられない
			      (prog1 (start nil)
				(xygit-delete-job-directory job))))))
      (error (c)
	(xygit-delete-job-directory job)
	(delete-buffer buffer)
	(error c)))
    (setf (xygit-job-process job) process)
    (when (xygit-job-directory job)
      (set-process-console-filter
       process
       #'(lambda (p string)
	   ;; askpass で答えた文字もここに出るので、使わなければ捨てる
	   (unless (xygit-job-askpass-used job)
	     (let ((s (concat (xygit-job-console job) string)))
	       (setf (xygit-job-console job)
		     (subseq s (max 0 (- (length s) 8000)))))))))
    (set-process-sentinel
     process
     #'(lambda (p)
	 (let ((code (process-exit-code p))
	       (text (save-excursion
		       (set-buffer buffer)
		       (buffer-substring (point-min) (point-max)))))
	   (delete-buffer buffer)
	   (xygit-delete-job-directory job)
	   (xygit-finish-job job code text))))))

(defun xygit-delete-job-directory (job)
  (let ((dir (xygit-job-directory job)))
    (when dir
      (setf (xygit-job-directory job) nil)
      (dolist (name '("git" "ssh" "message" "q" "q.tmp"))
	(delete-file (concat dir "/" name) :if-does-not-exist :skip :if-access-denied :skip))
      (ignore-errors (delete-directory dir)))))

(defun xygit-kill-local (job)
  "git を、git が動かしたものも含めて強制的に止める。"
  (setf (xygit-job-killed job) (get-internal-real-time))
  ;; kill-process で止まるのは、git を動かしている xyzzyenv だけなので、コマンドラインの目印で
  ;; git を探して、その子プロセスごと止める。止まったら sentinel が呼ばれる
  (handler-case
      (call-process
       (concat (quote-command-argument
		(merge-pathnames "System32/WindowsPowerShell/v1.0/powershell.exe"
				 (si:getenv "SystemRoot")))
	       (format nil " -NoProfile -NonInteractive -Command \"Get-CimInstance Win32_Process | Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -like '*xygit.job=~A*' } | ForEach-Object { taskkill.exe /F /T /PID $_.ProcessId }\""
		       (xygit-job-mark job)))
       :show :hide)
    (error (c)
      (ignore-errors (kill-process (xygit-job-process job))))))

(defun xygit-poll-local (job)
  (let ((dir (xygit-job-directory job))
	(process (xygit-job-process job)))
    ;; どうしても止められないものは、あきらめて切り離す
    (when (and (xygit-job-killed job)
	       (> (- (get-internal-real-time) (xygit-job-killed job))
		  (* 8 internal-time-units-per-second)))
      (set-process-sentinel process nil)
      (xygit-finish-job job nil "git が終わりません。タスクマネージャーで確認してください"))
    (when (and dir (eq (process-status process) :run))
      (let ((file (concat dir "/q")))
	(cond ((xygit-overdue-p job 3)
	       (xygit-kill-local job))
	      ((xygit-job-question job))
	      ((file-exist-p file)
	       (setf (xygit-job-askpass-used job) t)
	       (setf (xygit-job-console job) "")
	       (setf (xygit-job-question job)
		     (xygit-parse-question (xygit-read-bytes file)))
	       (delete-file file :if-does-not-exist :skip))
	      ((and (not (xygit-job-askpass-used job))
		    (xygit-console-prompt-p (xygit-job-console job)))
	       (setf (xygit-job-question job)
		     (cons "ssh" (xygit-strip-escape-sequences (xygit-job-console job))))
	       (setf (xygit-job-console job) ""))))
      (xygit-answer-question
       job #'(lambda (answer)
	       (process-send-console-string
		process
		(concat (if (xygit-job-askpass-used job) (xygit-hex answer) answer) "\r")))))))

(defun xygit-hex (string)
  "STRING の UTF-8 のバイト列を 16 進数で返す。"
  (let ((bytes (xygit-encode string)))
    ;; cmd.exe の set /p が読めるのは 1021 文字まで
    (when (> (length bytes) 510)
      (error "答えが長すぎます。Git Credential Manager などを使ってください"))
    (format nil "~{~2,'0x~}" (map 'list #'char-code bytes))))

;;; WSL とリモート

;; $1: 作業ツリー、残り: git の引数
(defvar *xygit-job-script*
  (concat "umask 077\n"
	  "t=$(mktemp -d) || exit 1\n"
	  "fail() { rm -rf \"$t\"; exit 1; }\n"
	  "cd -- \"$1\" || fail\n"
	  "shift\n"
	  "~{export ~A\n~}"
	  "command -v git >/dev/null 2>&1 || { echo 'git がありません'; fail; }\n"
	  "base64 -d > \"$t/i\" <<'XYGIT_EOF' || fail\n~A\nXYGIT_EOF\n"
	  "cat > \"$t/git\" <<'XYGIT_EOF' || fail\n"
	  "#!/bin/sh\n"
	  "d=${0%/*}\n"
	  ;; 先に開いておくと、答えを書く側が待たされない
	  "exec 3<> \"$d/a\" || exit 1\n"
	  "{ echo \"${0##*/}\"; printf '%s' \"$1\"; } > \"$d/q.tmp\" && mv \"$d/q.tmp\" \"$d/q\" || exit 1\n"
	  "IFS= read -r x <&3 || exit 1\n"
	  "printf '%s\\n' \"$x\"\n"
	  "XYGIT_EOF\n"
	  "cp \"$t/git\" \"$t/ssh\" && chmod 700 \"$t/git\" \"$t/ssh\" && mkfifo \"$t/a\" || fail\n"
	  "cat > \"$t/run\" <<'XYGIT_EOF' || fail\n"
	  "t=$1\n"
	  "shift\n"
	  "done_() { echo \"$1\" > \"$t/c.tmp\"; mv \"$t/c.tmp\" \"$t/c\"; exit; }\n"
	  ;; 中止されたときも、終わったことを残す (終わったプロセスを片付けないコンテナでは、
	  ;; kill -0 で調べられない)。trap は、同じシグナルを受けた git が終わってから動く
	  "trap 'done_ 143' TERM\n"
	  "echo $$ > \"$t/pid\"\n"
	  "git \"$@\" < \"$t/i\" > \"$t/o\" 2>&1\n"
	  "done_ $?\n"
	  "XYGIT_EOF\n"
	  "export GIT_ASKPASS=\"$t/git\" SSH_ASKPASS=\"$t/ssh\" DISPLAY=\"${DISPLAY:-:0}\"\n"
	  ;; 中止するときにまとめて止められるように、別のプロセスグループで動かす
	  "if command -v setsid >/dev/null 2>&1; then\n"
	  "setsid sh \"$t/run\" \"$t\" \"$@\" < /dev/null > /dev/null 2>&1 &\n"
	  "else\n"
	  "(set -m; sh \"$t/run\" \"$t\" \"$@\" < /dev/null > /dev/null 2>&1 &)\n"
	  "fi\n"
	  "echo \"XYGIT-JOB $t\"\n"
	  "exit 0"))

;; $1: 一時ディレクトリ
(defvar *xygit-poll-script*
  (concat "t=$1\n"
	  "done_() {\n"
	  "printf '\\nXYGIT-DONE %s\\n' \"$1\"\n"
	  "base64 < \"$t/o\"\n"
	  "echo XYGIT-END\n"
	  "rm -rf \"$t\"\n"
	  "}\n"
	  "if [ ! -d \"$t\" ]; then printf '\\nXYGIT-DONE 255\\nXYGIT-END\\n'\n"
	  "elif [ -f \"$t/c\" ]; then done_ \"$(cat \"$t/c\")\"\n"
	  "elif [ -f \"$t/pid\" ] && ! kill -0 \"$(cat \"$t/pid\")\" 2>/dev/null; then\n"
	  "if [ -f \"$t/c\" ]; then done_ \"$(cat \"$t/c\")\"; else done_ 143; fi\n"
	  "elif [ -f \"$t/q\" ]; then\n"
	  "printf '\\nXYGIT-ASK\\n'\n"
	  "base64 < \"$t/q\"\n"
	  "echo XYGIT-END\n"
	  "rm -f \"$t/q\"\n"
	  "else printf '\\nXYGIT-RUN\\n'\n"
	  "fi\n"
	  "exit 0"))

(defvar *xygit-signal-script*
  (concat "p=$(cat \"$1/pid\") || exit 0\n"
	  "kill -~A -- \"-$p\" 2>/dev/null || kill -~A \"$p\" 2>/dev/null\n"
	  ;; 強制的に止めると、run は何も残せない
	  "[ ~:*~A = KILL ] && [ ! -f \"$1/c\" ] && echo 137 > \"$1/c\"\n"
	  "exit 0"))

;; 1<> は、読む側がいなくても待たされない
(defvar *xygit-answer-script* "printf '%s\\n' \"$2\" 1<> \"$1/a\"")

(defun xygit-connection (repo)
  (find (tramp-connection-id (xygit-repo-vec repo)) *tramp-connections*
	:key #'tramp-connection-key :test #'equal))

(defun xygit-close-connection (repo)
  (let ((conn (xygit-connection repo)))
    (when (and conn (not (tramp-connection-busy conn)))
      (tramp-close-connection conn))))

(defun xygit-send-script (job script &rest args)
  (with-set-buffer
    (tramp-send-command (xygit-repo-vec (xygit-job-repo job)) script args)))

(defun xygit-remote-root (repo)
  (if (eq (xygit-repo-kind repo) :wsl)
      (xygit-repo-root repo)
    (tramp-remote-path (tramp-vec-with-path (xygit-repo-vec repo) (xygit-repo-root repo)))))

(defun xygit-start-remote (job message-text)
  (let ((repo (xygit-job-repo job)))
    (setf (xygit-job-keep-connection job) (and (xygit-connection repo) t))
    (multiple-value-bind (code output)
	(apply #'xygit-send-script job
	       (format nil *xygit-job-script*
		       (mapcar #'(lambda (x) (concat (car x) "=" (tramp-shell-quote (cdr x))))
			       *xygit-environment*)
		       (string-right-trim "\n" (si:base64-encode
						(xygit-encode (or message-text "")))))
	       (xygit-remote-root repo)
	       (xygit-full-arguments (xygit-job-args job)))
      (unless (and (eql code 0)
		   (string-match "XYGIT-JOB \\(/[^\n]*[^/\n]\\)\n?$" output))
	(error "~A~%~A" (xygit-repo-file-name repo "") (tramp-error-text output)))
      (setf (xygit-job-directory job) (match-string 1)))))

(defun xygit-signal-remote (job signal)
  (setf (xygit-job-killed job) (string= signal "KILL"))
  (let ((conn (xygit-connection (xygit-job-repo job))))
    (if (and conn (tramp-connection-busy conn))
	;; いまは送れないので、次に様子を見るときに送る
	(setf (xygit-job-cancelled job) 0
	      (xygit-job-killed job) nil)
      (xygit-send-script job (format nil *xygit-signal-script* signal signal)
			 (xygit-job-directory job)))))

(defun xygit-poll-remote (job)
  (let ((conn (xygit-connection (xygit-job-repo job)))
	(start (get-internal-real-time))
	;; 接続が切れていたらつなぎ直すが、ここではパスワードを聞かない
	(*tramp-no-prompt* t))
    (declare (special *tramp-no-prompt*))
    (unless (and conn (tramp-connection-busy conn))
      (cond ((xygit-overdue-p job 3)
	     (xygit-signal-remote job "KILL"))
	    ((xygit-job-question job))
	    (t
	     (multiple-value-bind (code output)
		 (xygit-send-script job *xygit-poll-script* (xygit-job-directory job))
	       (cond ((string-match "\nXYGIT-DONE \\([0-9]+\\)\n" output)
		      (let* ((status (parse-integer (match-string 1)))
			     (from (match-end 0))
			     (end (or (string-match "^XYGIT-END\n" output from) from)))
			(xygit-finish-job
			 job status
			 (xygit-decode (si:base64-decode (subseq output from end))))))
		     ((string-match "\nXYGIT-ASK\n" output)
		      (let* ((from (match-end 0))
			     (end (or (string-match "^XYGIT-END\n" output from)
				      (length output))))
			(setf (xygit-job-question job)
			      (xygit-parse-question
			       (si:base64-decode (subseq output from end))))))))
	     ;; 遅い回線では、間を空ける
	     (let ((now (get-internal-real-time)))
	       (setf (xygit-job-next job)
		     (+ now (min (* 5 internal-time-units-per-second)
				 (* 4 (- now start))))))))
      (let ((*tramp-no-prompt* nil))
	(declare (special *tramp-no-prompt*))
	(xygit-answer-question
	 job #'(lambda (answer)
		 (xygit-send-script job *xygit-answer-script*
				    (xygit-job-directory job) answer)))))))

(defun xygit-start-and-refresh (repo args &optional message-text on-success)
  "git を実行し、終わったら画面を更新して結果を表示する。"
  (xygit-start repo args
	       #'(lambda (ok text)
		   (when (and ok on-success)
		     (funcall on-success))
		   (xygit-after-change repo)
		   (cond (ok
			  (message "git ~A: 終わりました" (car args)))
			 ((string-match "^中止しました\n" text)
			  (message "git ~A を中止しました" (car args)))
			 (t
			  (message "git ~A に失敗しました: ~A ($ で確認)"
				(car args) (xygit-error-summary text))
			  (ding))))
	       message-text))

(defun xygit-error-summary (text)
  "git の出力から、失敗の理由が書かれていそうな行を選ぶ。"
  (or (find-if #'(lambda (l) (string-match "^\\(fatal\\|error\\|CONFLICT\\| ! \\)" l))
	       (xygit-lines text))
      (xygit-first-line text)))

;;; リポジトリを探す

(defun xygit-directory-location ()
  "カレントバッファのディレクトリを (種類 パス VEC) で返す。"
  ;; tramp を読み込んでいなければ、リモートのバッファもない
  (let ((vec (and (modulep "tramp") (tramp-buffer-directory-vec (selected-buffer)))))
    (cond (vec
	   (list :remote (tramp-remote-path vec) vec))
	  ((wsl-file-name-p (default-directory))
	   (xygit-require-tramp)
	   (setq vec (tramp-wsl-vec (default-directory)))
	   (list :wsl (fifth vec) vec))
	  (t
	   (list :local (default-directory) nil)))))

(defun xygit-find-repo (&optional noerror)
  "カレントバッファのディレクトリを含むリポジトリを返す。"
  (multiple-value-bind (kind path vec)
      (values-list (xygit-directory-location))
    (let ((repo (make-xygit-repo :kind kind :vec vec
				 :root (if (string-match "^\\([A-Za-z]:\\)?/$" path)
					   path
					 (string-right-trim "/" path)))))
      (multiple-value-bind (code out err)
	  (xygit-run repo '("rev-parse" "--show-toplevel" "--absolute-git-dir"))
	(let* ((lines (xygit-lines (substitute-string (xygit-decode out) "\r" "")))
	       (root (or (first lines) "")))
	  (cond ((and (eql code 0) (string/= root ""))
		 (setf (xygit-repo-root repo) root
		       (xygit-repo-git-dir repo) (and (eq kind :local) (second lines)))
		 repo)
		(noerror nil)
		((string-match "not a git repository" err)
		 (error "~A~%Git のリポジトリではありません" (xygit-repo-file-name repo "")))
		(t
		 (error "~A~%~A" (xygit-repo-file-name repo "")
			(if (string= err "")
			    "作業ツリーのないリポジトリには対応していません"
			  (xygit-error-text err))))))))))

;;; 状態の解析

(defstruct xygit-entry
  area		; :untracked :unstaged :staged :unmerged
  code		; "M" "A" "D" "R" など (:unmerged では "UU" など)
  path
  orig)		; 名前を変えたときの元の名前

(defstruct xygit-status
  (head nil)	; ブランチの名前。切り離されていれば nil
  (oid nil)	; コミットがなければ nil
  (upstream nil)
  (ahead 0)
  (behind 0)
  (entries nil))

(defun xygit-nth-field (line n)
  "空白で区切った N 番目から後ろを返す。"
  (let ((pos 0))
    (dotimes (i n (subseq line pos))
      (setq pos (1+ (or (position #\SPC line :start pos)
			(return "")))))))

(defun xygit-parse-status (output)
  "git status --porcelain=v2 --branch -z の出力を xygit-status にする。"
  (let ((status (make-xygit-status))
	(records (split-string output (code-char 0) t))
	(entries nil))
    (loop
      (unless records
	(return))
      (let* ((line (pop records))
	     (type (and (plusp (length line)) (char line 0))))
	(cond ((null type))
	      ((string-match "^# branch\\.oid \\(.+\\)$" line)
	       (let ((oid (match-string 1)))
		 (unless (string= oid "(initial)")
		   (setf (xygit-status-oid status) oid))))
	      ((string-match "^# branch\\.head \\(.+\\)$" line)
	       (let ((head (match-string 1)))
		 (unless (string= head "(detached)")
		   (setf (xygit-status-head status) head))))
	      ((string-match "^# branch\\.upstream \\(.+\\)$" line)
	       (setf (xygit-status-upstream status) (match-string 1)))
	      ((string-match "^# branch\\.ab \\+\\([0-9]+\\) -\\([0-9]+\\)$" line)
	       (let ((ahead (match-string 1)) (behind (match-string 2)))
		 (setf (xygit-status-ahead status) (parse-integer ahead)
		       (xygit-status-behind status) (parse-integer behind))))
	      ((char= type #\?)
	       (push (make-xygit-entry :area :untracked :code "?" :path (subseq line 2))
		     entries))
	      ((char= type #\u)
	       (push (make-xygit-entry :area :unmerged :code (subseq line 2 4)
				       :path (xygit-nth-field line 10))
		     entries))
	      ((or (char= type #\1) (char= type #\2))
	       (let* ((x (char line 2))
		      (y (char line 3))
		      (path (xygit-nth-field line (if (char= type #\1) 8 9)))
		      (orig (and (char= type #\2) (pop records))))
		 (unless (char= x #\.)
		   (push (make-xygit-entry :area :staged :code (string x) :path path
					   :orig (and (find x "RC") orig))
			 entries))
		 (unless (char= y #\.)
		   (push (make-xygit-entry :area :unstaged :code (string y) :path path
					   :orig (and (find y "RC") orig))
			 entries)))))))
    (setf (xygit-status-entries status) (nreverse entries))
    status))

(defun xygit-entries (status area)
  (remove-if-not #'(lambda (e) (eq (xygit-entry-area e) area))
		 (xygit-status-entries status)))

;;; 差分の解析

(defstruct xygit-file-diff
  path
  header		; 最初の @@ の前まで (バイト列、行のリスト)
  (hunks nil)
  (encoding nil))

(defstruct xygit-hunk
  header		; @@ の行 (バイト列)
  lines)		; 行 (バイト列) のリスト

(defun xygit-unquote (bytes)
  "git が \"...\" で囲んだ名前を元に戻す。"
  (if (string-match "^\"\\(.*\\)\"$" bytes)
      (let ((s (match-string 1))
	    (i 0))
	(with-output-to-string (o)
	  (while (< i (length s))
	    (let ((c (char s i)))
	      (incf i)
	      (if (and (char= c #\\) (< i (length s)))
		  (let ((e (char s i)))
		    (cond ((digit-char-p e 8)
			   (write-char (code-char (parse-integer s :start i :end (+ i 3) :radix 8)) o)
			   (incf i 3))
			  (t
			   (write-char (case e (#\n #\LFD) (#\t #\TAB) (#\r #\RET)
					 (#\a (code-char 7)) (#\b (code-char 8))
					 (#\f (code-char 12)) (#\v (code-char 11))
					 (t e))
				       o)
			   (incf i))))
		(write-char c o))))))
    bytes))

(defun xygit-diff-path (header)
  "差分の見出し HEADER (行のリスト) から、ファイル名を取り出す。"
  (flet ((field (regexp)
	   (dolist (line header)
	     (when (string-match regexp line)
	       (return (string-right-trim "\t" (match-string 1))))))
	 (strip (name)
	   (let ((name (xygit-unquote name)))
	     (and (string-match "^[ab]/" name)
		  (subseq name 2)))))
    (let ((new (field "^\\+\\+\\+ \\(.*\\)$"))
	  (old (field "^--- \\(.*\\)$"))
	  (renamed (field "^\\(?:rename\\|copy\\) to \\(.*\\)$")))
      (xygit-decode
       (or (and new (strip new))
	   (and old (strip old))
	   (and renamed (xygit-unquote renamed))
	   ;; 中身のない変更 (モードだけ、空のファイル、バイナリ)。両方の名前は同じ
	   (let ((rest (subseq (car header) (length "diff --git "))))
	     (strip (subseq rest (1+ (floor (length rest) 2)))))
	   "")))))

(defun xygit-parse-diff (output)
  "git diff の出力 (バイト列) を、xygit-file-diff のリストにする。"
  (let ((files nil) (header nil) (hunks nil) (hunk nil) (lines nil))
    (labels ((end-hunk ()
	       (when hunk
		 (push (make-xygit-hunk :header hunk :lines (nreverse lines)) hunks)
		 (setq hunk nil lines nil)))
	     (end-file ()
	       (end-hunk)
	       (when header
		 (let ((h (nreverse header)))
		   (push (make-xygit-file-diff :path (xygit-diff-path h) :header h
					       :hunks (nreverse hunks))
			 files))
		 (setq header nil hunks nil))))
      (dolist (line (xygit-lines output))
	(cond ((string-match "^diff --git " line)
	       (end-file)
	       (push line header))
	      ((null header))
	      ((string-match "^@@ " line)
	       (end-hunk)
	       (setq hunk line))
	      (hunk (push line lines))
	      (t (push line header))))
      (end-file))
    (nreverse files)))

(defun xygit-diff-encoding (diff)
  (or (xygit-file-diff-encoding diff)
      (setf (xygit-file-diff-encoding diff)
	    (xygit-content-encoding
	     (with-output-to-string (o)
	       (let ((n 0))
		 (dolist (h (xygit-file-diff-hunks diff))
		   (dolist (l (xygit-hunk-lines h))
		     (when (> (incf n) 2000)
		       (return))
		     (princ (substring l 1) o)
		     (terpri o)))))))))

(defun xygit-diff-new-p (diff)
  "ファイルの追加か削除の差分なら t を返す。"
  (some #'(lambda (l) (string-match "^\\(new\\|deleted\\) file mode " l))
	(xygit-file-diff-header diff)))

(defun xygit-hunk-patch (diff hunk reverse &optional selected)
  "HUNK を git apply に渡すパッチ (バイト列) にする。SELECTED は、行の番号 (0 から) が
選ばれていれば non-nil を返す関数で、nil なら全体。REVERSE は、逆向きに適用するなら
non-nil。選んだ範囲に変更がなければ nil を返す。"
  (let ((old 0) (new 0) (changed nil) (body nil) (i 0) (kept t))
    (dolist (line (xygit-hunk-lines hunk))
      (let ((c (if (string= line "") #\SPC (char line 0)))
	    (in (or (null selected) (funcall selected i))))
	(cond ((char= c #\\)
	       ;; \ No newline at end of file は、前の行と一緒に扱う
	       (when kept (push line body)))
	      ((char= c #\SPC)
	       (incf old) (incf new)
	       (setq kept t)
	       (push line body))
	      (in
	       (setq changed t kept t)
	       (if (char= c #\+) (incf new) (incf old))
	       (push line body))
	      ;; 選んでいない行のうち、適用する側にすでにあるものは、変わらない行にする
	      ((char= c (if reverse #\+ #\-))
	       (incf old) (incf new)
	       (setq kept t)
	       (push (concat " " (subseq line 1)) body))
	      (t
	       (setq kept nil))))
      (incf i))
    (when changed
      (string-match "^@@ -\\([0-9]+\\)\\(?:,[0-9]+\\)? \\+\\([0-9]+\\)\\(?:,[0-9]+\\)? @@"
		    (xygit-hunk-header hunk))
      (let* ((old-start (parse-integer (match-string 1)))
	     (new-start (parse-integer (match-string 2)))
	     (partial (and selected (xygit-diff-new-p diff)))
	     (header (if partial
			 ;; 一部だけなら、ファイルの追加や削除ではなくなる
			 (let ((path (xygit-encode (xygit-file-diff-path diff))))
			   (list (format nil "diff --git a/~A b/~A" path path)
				 (format nil "--- a/~A" path)
				 (format nil "+++ b/~A" path)))
		       (xygit-file-diff-header diff))))
	(format nil "~{~A~%~}@@ -~D,~D +~D,~D @@~%~{~A~%~}"
		header
		(if (and partial (zerop old-start)) 1 old-start) old
		(if (and partial (zerop new-start)) 1 new-start) new
		(nreverse body))))))

;;; 画面

(defstruct xygit-item
  type		; :section :entry :hunk :commit :stash
  value
  key		; 開いているかどうかを覚えるキー
  start
  (end nil)
  (area nil)
  (diff nil))	; :hunk のファイルの差分

(defvar-local xygit-repo nil)
(defvar-local xygit-view nil)	; :status :log :commit :diff
(defvar-local xygit-data nil)	; 画面に出すデータ (xygit-view による)
(defvar-local xygit-items nil)
(defvar-local xygit-toggled nil)	; 既定と違う開閉にしたもののキー
(defvar-local xygit-diffs nil)	; ((領域 . 差分のリスト) ...)
(defvar-local xygit-loader nil)	; xygit-data を読み直す関数
(defvar-local xygit-log-extend nil)	; ログに表示する数を増やす関数

(defun xygit-insert (text &optional face)
  (let ((start (point)))
    (insert text)
    (when face
      (apply #'set-text-attribute start (point) 'xygit (cdr (assoc face *xygit-faces*))))))

(defun xygit-toggled-p (key)
  (and (gethash key xygit-toggled) t))

(defmacro xygit-with-item ((&rest args) &body body)
  "BODY で書いた範囲を、ARGS の xygit-item にする。"
  `(let ((#1=#:item (make-xygit-item :start (point) ,@args)))
     (push #1# xygit-items)
     (prog1
	 (progn ,@body)
       (setf (xygit-item-end #1#) (point)))))

(defun xygit-insert-hunk (diff hunk area)
  (xygit-with-item (:type :hunk :value hunk :area area :diff diff
		    :key (list :hunk area (xygit-file-diff-path diff) (xygit-hunk-header hunk)))
    (let ((encoding (xygit-diff-encoding diff)))
      (flet ((decode (bytes)
	       (substitute-string (convert-encoding-to-internal encoding bytes) "\r$" "")))
	(xygit-insert (decode (xygit-hunk-header hunk)) :hunk)
	(insert "\n")
	(dolist (line (xygit-hunk-lines hunk))
	  (let ((c (if (string= line "") #\SPC (char line 0))))
	    (xygit-insert (decode line)
			  (case c (#\+ :added) (#\- :removed) (#\\ :hash)))
	    (insert "\n")))))))

(defun xygit-insert-diff (diff area)
  (if (xygit-file-diff-hunks diff)
      (dolist (hunk (xygit-file-diff-hunks diff))
	(xygit-insert-hunk diff hunk area))
    (dolist (line (cdr (xygit-file-diff-header diff)))
      (xygit-insert (concat "    " (xygit-decode line)) :hash)
      (insert "\n"))))

(defun xygit-area-diffs (area)
  "AREA (:unstaged か :staged) の差分のリストを返す。初めて使うときに読み込む。"
  (let ((cached (assoc area xygit-diffs)))
    (unless cached
      (multiple-value-bind (code out err)
	  (xygit-run xygit-repo (append '("diff") (if (eq area :staged) '("--cached"))
					*xygit-diff-options*))
	(unless (eql code 0)
	  (error "~A" (xygit-error-text err)))
	(setq cached (cons area (xygit-parse-diff out)))
	(push cached xygit-diffs)))
    (cdr cached)))

(defvar *xygit-code-names*
  '(("M" . "変更") ("A" . "追加") ("D" . "削除") ("R" . "名前変更") ("C" . "コピー")
    ("T" . "種類変更") ("UU" . "競合") ("AA" . "競合 (両方が追加)")
    ("DU" . "競合 (こちらが削除)") ("UD" . "競合 (相手が削除)")
    ("AU" . "競合 (こちらが追加)") ("UA" . "競合 (相手が追加)") ("DD" . "競合 (両方が削除)")))

(defun xygit-insert-entry (entry)
  (let* ((area (xygit-entry-area entry))
	 (path (xygit-entry-path entry))
	 (key (list :entry area path)))
    (xygit-with-item (:type :entry :value entry :area area :key key)
      (unless (eq area :untracked)
	(xygit-insert (format nil "~8A " (or (cdr (assoc (xygit-entry-code entry) *xygit-code-names*
							 :test #'string=))
					     (xygit-entry-code entry)))
		      (and (eq area :unmerged) :warning)))
      (xygit-insert (xygit-display-path path) (and (not (eq area :untracked)) :file))
      (when (xygit-entry-orig entry)
	(insert " (元の名前: " (xygit-display-path (xygit-entry-orig entry)) ")"))
      (insert "\n")
      (when (and (member area '(:unstaged :staged))
		 (xygit-toggled-p key))
	(let ((diff (find path (xygit-area-diffs area)
			  :key #'xygit-file-diff-path :test #'string=)))
	  (if diff
	      (xygit-insert-diff diff area)
	    (insert "    (差分はありません)\n")))))))

(defun xygit-display-path (path)
  "改行などを含む名前で、画面が崩れないようにする。"
  (substitute-if #\? #'(lambda (c) (< (char-code c) 32)) path))

(defun xygit-insert-refs (refs)
  "%D の \"HEAD -> main, origin/main, tag: v1\" を色を付けて書く。"
  (unless (string= refs "")
    (dolist (ref (split-string refs #\, nil " "))
      (cond ((string-match "^HEAD -> \\(.*\\)$" ref)
	     (xygit-insert (match-string 1) :branch))
	    ((string-match "^tag: \\(.*\\)$" ref)
	     (xygit-insert (match-string 1) :tag))
	    (t
	     (xygit-insert ref (if (find #\/ ref) :remote :branch))))
      (insert " "))))

(defun xygit-insert-commit (commit)
  "COMMIT (ハッシュ 参照 件名) を 1 行で書く。"
  (xygit-with-item (:type :commit :value (first commit) :key (list :commit (first commit)))
    (xygit-insert (first commit) :hash)
    (insert " ")
    (xygit-insert-refs (second commit))
    (insert (or (third commit) "") "\n")))

(defun xygit-insert-section (name title items fn)
  "見出し TITLE のあとに、ITEMS を FN で書く。ITEMS がなければ何も書かない。"
  (when items
    (let ((key (list :section name)))
      (xygit-with-item (:type :section :value name :key key)
	(xygit-insert title :section)
	(insert (format nil " (~D)~%" (length items)))
	(unless (xygit-toggled-p key)
	  (mapc fn items)))
      (insert "\n"))))

(defun xygit-render-status (data)
  (let* ((status (getf data :status))
	 (upstream (xygit-status-upstream status)))
    (insert "Head:     ")
    (if (xygit-status-head status)
	(xygit-insert (xygit-status-head status) :branch)
      (xygit-insert "(ブランチから切り離されています)" :warning))
    (insert " ")
    (if (getf data :recent)
	(let ((c (car (getf data :recent))))
	  (xygit-insert (first c) :hash)
	  (insert " " (or (third c) "")))
      (insert "(まだコミットがありません)"))
    (insert "\n")
    (when upstream
      (insert "Upstream: ")
      (xygit-insert upstream :remote)
      (insert (format nil "~:[~*~; (こちらが ~D 個進んでいる)~]~:[~*~; (こちらが ~D 個遅れている)~]~%"
		      (plusp (xygit-status-ahead status)) (xygit-status-ahead status)
		      (plusp (xygit-status-behind status)) (xygit-status-behind status))))
    (when (getf data :operation)
      (xygit-insert (format nil "途中:     ~A" (getf data :operation)) :warning)
      (insert "\n"))
    (insert "\n")
    (xygit-insert-section :unmerged "競合しているファイル"
			  (xygit-entries status :unmerged) #'xygit-insert-entry)
    (xygit-insert-section :untracked "追跡していないファイル"
			  (xygit-entries status :untracked) #'xygit-insert-entry)
    (xygit-insert-section :unstaged "ステージしていない変更"
			  (xygit-entries status :unstaged) #'xygit-insert-entry)
    (xygit-insert-section :staged "ステージした変更"
			  (xygit-entries status :staged) #'xygit-insert-entry)
    (xygit-insert-section :stashes "スタッシュ" (getf data :stashes)
			  #'(lambda (s)
			      (xygit-with-item (:type :stash :value (first s) :key (list :stash (first s)))
				(xygit-insert (first s) :hash)
				(insert " " (or (second s) "") "\n"))))
    (xygit-insert-section :unpulled (format nil "~A にあって、まだ取り込んでいないコミット" upstream)
			  (getf data :unpulled) #'xygit-insert-commit)
    (xygit-insert-section :unpushed (format nil "~A にまだ送っていないコミット" upstream)
			  (getf data :unpushed) #'xygit-insert-commit)
    (unless (getf data :unpushed)
      (xygit-insert-section :recent "最近のコミット" (getf data :recent)
			    #'xygit-insert-commit))))

(defun xygit-render-log (data)
  (xygit-insert (getf data :title) :section)
  (insert "\n\n")
  (dolist (line (getf data :lines))
    (if (cdr line)
	(xygit-with-item (:type :commit :value (second line) :key (list :commit (second line)))
	  (insert (first line))
	  (xygit-insert (second line) :hash)
	  (insert " ")
	  (xygit-insert (sixth line) :date)
	  (insert " ")
	  (xygit-insert-refs (third line))
	  (insert (or (fourth line) "") " ")
	  (xygit-insert (concat "<" (fifth line) ">") :author)
	  (insert "\n"))
      (insert (first line) "\n")))
  (when (getf data :more)
    (xygit-insert "(+ でさらに表示)" :hash)
    (insert "\n")))

(defun xygit-render-files (diffs)
  "差分のリスト DIFFS を、ファイルごとに書く。"
  (dolist (diff diffs)
    (let ((key (list :entry :commit (xygit-file-diff-path diff))))
      (xygit-with-item (:type :entry :area :commit :key key
			:value (make-xygit-entry :area :commit :code ""
						 :path (xygit-file-diff-path diff)))
	(xygit-insert (xygit-display-path (xygit-file-diff-path diff)) :file)
	(let ((added 0) (removed 0))
	  (dolist (h (xygit-file-diff-hunks diff))
	    (dolist (l (xygit-hunk-lines h))
	      (cond ((string-match "^\\+" l) (incf added))
		    ((string-match "^-" l) (incf removed)))))
	  (insert "  ")
	  (xygit-insert (format nil "+~D" added) :added)
	  (insert " ")
	  (xygit-insert (format nil "-~D" removed) :removed)
	  (insert "\n"))
	(unless (xygit-toggled-p key)
	  (xygit-insert-diff diff :commit))))))

(defun xygit-render-commit (data)
  (xygit-insert (getf data :title) :section)
  (insert "\n" (getf data :text) "\n")
  (xygit-render-files (getf data :diffs)))

(defun xygit-item-at (point)
  "POINT にある、いちばん内側の xygit-item を返す。"
  (let ((found nil))
    (dolist (item xygit-items found)
      (when (and (<= (xygit-item-start item) point)
		 (< point (xygit-item-end item))
		 (or (null found)
		     (> (xygit-item-start item) (xygit-item-start found))
		     (and (= (xygit-item-start item) (xygit-item-start found))
			  (< (xygit-item-end item) (xygit-item-end found)))))
	(setq found item)))))

(defun xygit-current-item ()
  (xygit-item-at (point)))

(defun xygit-find-item (key)
  (find key xygit-items :key #'xygit-item-key :test #'equal))

(defun xygit-lines-between (from to)
  (save-excursion
    (goto-char to)
    (let ((l (current-line-number)))
      (goto-char from)
      (- l (current-line-number)))))

(defun xygit-render ()
  "xygit-data から画面を作り直す。カーソルは、できるだけ同じ項目に置く。"
  (let* ((item (xygit-current-item))
	 (key (and item (xygit-item-key item)))
	 (parent (and item
		      (find-if #'(lambda (i) (and (not (eq i item))
						  (<= (xygit-item-start i) (xygit-item-start item))
						  (>= (xygit-item-end i) (xygit-item-end item))))
			       xygit-items)))
	 (offset (if item (xygit-lines-between (xygit-item-start item) (point)) 0))
	 (line (current-line-number)))
    (setq buffer-read-only nil)
    (erase-buffer (selected-buffer))
    (clear-all-text-attributes)
    (setq xygit-items nil)
    (unwind-protect
	(case xygit-view
	  (:status (xygit-render-status xygit-data))
	  (:log (xygit-render-log xygit-data))
	  (t (xygit-render-commit xygit-data)))
      (setq buffer-read-only t)
      (set-buffer-modified-p nil))
    (let ((new (or (and key (xygit-find-item key))
		   (and parent (xygit-find-item (xygit-item-key parent))))))
      (cond ((and new key (equal (xygit-item-key new) key))
	     (goto-char (xygit-item-start new))
	     (forward-line (min offset
				(max 0 (1- (xygit-lines-between (xygit-item-start new)
								(xygit-item-end new)))))))
	    (t
	     (goto-line line))))
    (goto-bol)))

;;; データの読み込み

(defun xygit-recent-arguments ()
  (list (format nil "-n~D" *xygit-recent-count*)))

(defun xygit-log-lines (repo args)
  "ログを (ハッシュ 参照 件名) のリストで返す。"
  (let ((out (xygit-output repo (xygit-log-arguments args))))
    (and out
	 (mapcar #'(lambda (l) (split-string l (code-char 1) t)) (xygit-lines out)))))

(defvar *xygit-operations*
  '(("MERGE_HEAD" . "マージ (m a で中止、c c で完了)")
    ("REBASE_HEAD" . "リベース (r r で続行、r s で飛ばす、r a で中止)")
    ("CHERRY_PICK_HEAD" . "チェリーピック (A A で続行、A a で中止)")
    ("REVERT_HEAD" . "リバート (V V で続行、V a で中止)")))

(defun xygit-operation-arguments (name)
  (list "rev-parse" "-q" "--verify" name))

(defun xygit-operation (repo)
  "マージやリベースの途中なら、それを知らせる文字列を返す。"
  ;; git status の文面は言語によるので、参照があるかどうかで調べる
  (some #'(lambda (x)
	    (and (if (xygit-repo-git-dir repo)
		     (file-exist-p (merge-pathnames (car x) (xygit-repo-git-dir repo)))
		   (eql 0 (xygit-run repo (xygit-operation-arguments (car x)))))
		 (cdr x)))
	*xygit-operations*))

(defvar *xygit-status-arguments*
  '("--no-optional-locks" "status" "--porcelain=v2" "--branch" "-z" "--untracked-files=normal"))
(defvar *xygit-stash-arguments* '("stash" "list" "--format=%gd%x01%gs"))
(defvar *xygit-unpushed-arguments* '("-n200" "@{upstream}..HEAD"))
(defvar *xygit-unpulled-arguments* '("-n200" "HEAD..@{upstream}"))

(defun xygit-log-arguments (args)
  (append '("log" "--decorate=short" "--format=%h%x01%D%x01%s") args '("--")))

(defun xygit-load-status (repo)
  (let ((*xygit-prefetched*
	 (xygit-prefetch repo
			 `(,*xygit-status-arguments*
			   ,*xygit-stash-arguments*
			   ,@(mapcar #'(lambda (x) (xygit-operation-arguments (car x)))
				     *xygit-operations*)
			   ,(xygit-log-arguments (xygit-recent-arguments))
			   ,(xygit-log-arguments *xygit-unpushed-arguments*)
			   ,(xygit-log-arguments *xygit-unpulled-arguments*)))))
    (xygit-load-status-1 repo)))

(defun xygit-load-status-1 (repo)
  (multiple-value-bind (code out err)
      (xygit-run repo *xygit-status-arguments*)
    (unless (eql code 0)
      (error "~A" (xygit-error-text err)))
    (let* ((status (xygit-parse-status (xygit-decode out)))
	   (upstream (xygit-status-upstream status))
	   (stashes (xygit-output repo *xygit-stash-arguments*)))
      (list :status status
	    :operation (and (xygit-status-oid status) (xygit-operation repo))
	    :stashes (and stashes
			  (mapcar #'(lambda (l) (split-string l (code-char 1) t))
				  (xygit-lines stashes)))
	    :recent (and (xygit-status-oid status)
			 (xygit-log-lines repo (xygit-recent-arguments)))
	    :unpushed (and upstream (plusp (xygit-status-ahead status))
			   (xygit-log-lines repo *xygit-unpushed-arguments*))
	    :unpulled (and upstream (plusp (xygit-status-behind status))
			   (xygit-log-lines repo *xygit-unpulled-arguments*))))))

(defun xygit-load-log (repo title args count paths)
  (multiple-value-bind (code out err)
      (xygit-run repo
		 (append (list "log" "--graph" "--decorate=short" (format nil "-n~D" count)
			       "--date=short" "--format=%x01%h%x01%D%x01%s%x01%an%x01%ad")
			 args '("--") paths))
    (unless (eql code 0)
      (error "~A" (xygit-error-text err)))
    (let* ((commits 0)
	   (lines (mapcar #'(lambda (l)
			      (let ((x (split-string l (code-char 1) t)))
				(when (cdr x) (incf commits))
				x))
			  (xygit-lines (xygit-decode out)))))
      (list :title title :lines lines :more (>= commits count)))))

(defun xygit-load-commit (repo commit)
  (let* ((text (or (xygit-output repo (list "show" "-s" "--decorate=short"
					    (concat "--format=commit %H%n"
						    "Refs:   %D%n"
						    "Author: %an <%ae>%n"
						    "Date:   %ad%n"
						    "Merge:  %P%n%n%B")
					    "--date=iso" commit "--"))
		   (error "コミットが見つかりません: ~A" commit)))
	 (merge (and (string-match "^Merge:  \\([^\n]*\\)$" text)
		     (find #\SPC (match-string 1)))))
    (multiple-value-bind (code out err)
	(xygit-run repo (if merge
			    (append '("diff") *xygit-diff-options*
				    (list (concat commit "^1") commit "--"))
			  (append '("show" "--format=") *xygit-diff-options* (list commit "--"))))
      (unless (eql code 0)
	(error "~A" (xygit-error-text err)))
      (list :title (format nil "コミット ~A" commit)
	    :text (if merge
		      (concat text "\n(1 番目の親との差分)\n")
		    (substitute-string text "^Merge:  [^\n]*\n" ""))
	    :diffs (xygit-parse-diff out)))))

(defun xygit-load-diff (repo title args)
  (multiple-value-bind (code out err)
      (xygit-run repo (append '("diff") *xygit-diff-options* args '("--")))
    (unless (eql code 0)
      (error "~A" (xygit-error-text err)))
    (let ((diffs (xygit-parse-diff out)))
      (list :title title :text (if diffs "" "差分はありません\n") :diffs diffs))))

(defun xygit-refresh ()
  "画面を、いまのリポジトリの状態に更新する。"
  (interactive)
  (unless xygit-loader
    (plain-error "xygit の画面ではありません"))
  (setq xygit-data (funcall xygit-loader))
  (setq xygit-diffs nil)
  (xygit-render))

;;; バッファ

(defvar *xygit-mode-map* nil)
(unless *xygit-mode-map*
  (setq *xygit-mode-map* (make-sparse-keymap))
  (dolist (x '((#\g xygit-refresh) (#\q xygit-quit) (#\? xygit-dispatch) (#\h xygit-dispatch)
	       (#\$ xygit-show-process) (#\C-g xygit-cancel)
	       (#\n xygit-next-item) (#\p xygit-previous-item)
	       (#\M-n xygit-next-section) (#\M-p xygit-previous-section)
	       (#\TAB xygit-toggle) (#\RET xygit-visit)
	       (#\SPC next-page) (#\C-h previous-page)
	       (#\s xygit-stage) (#\S xygit-stage-all)
	       (#\u xygit-unstage) (#\U xygit-unstage-all)
	       (#\k xygit-discard)
	       (#\c xygit-commit-menu) (#\b xygit-branch-menu) (#\d xygit-diff-menu)
	       (#\l xygit-log-menu) (#\+ xygit-log-more)
	       (#\P xygit-push-menu) (#\F xygit-pull-menu) (#\f xygit-fetch-menu)
	       (#\m xygit-merge-menu) (#\r xygit-rebase-menu) (#\z xygit-stash-menu)
	       (#\t xygit-tag-menu) (#\X xygit-reset-menu)
	       (#\A xygit-cherry-pick-menu) (#\V xygit-revert-menu)
	       (#\w xygit-copy-hash)))
    (define-key *xygit-mode-map* (first x) (second x))))

(defun xygit-mode ()
  "Git を操作する画面のモード。"
  (kill-all-local-variables)
  (setq buffer-mode 'xygit-mode)
  (setq mode-name "Git")
  (use-keymap *xygit-mode-map*)
  (setq need-not-save t)
  (setq auto-save nil)
  (setq kept-undo-information nil)
  (setq buffer-read-only t)
  (set-buffer-fold-width nil)
  (run-hooks '*xygit-mode-hook*))

(defun xygit-buffer (repo view name)
  "REPO の VIEW の画面のバッファを返す。すでにあれば、それを使う。"
  (let ((buffer (find-if #'(lambda (b)
			     (save-excursion
			       (set-buffer b)
			       (and (eq buffer-mode 'xygit-mode)
				    (eq xygit-view view)
				    (xygit-repo-equal xygit-repo repo))))
			 (buffer-list))))
    (or buffer
	(create-new-buffer (format nil "*~A: ~A*" name (xygit-repo-name repo))))))

(defun xygit-show (repo view name loader &optional keep)
  "REPO の画面を開く。LOADER は、出すデータを読み込む関数。KEEP なら、同じ画面を
作り直すときに、開閉の状態を残す。"
  (let ((data (funcall loader))
	(buffer (xygit-buffer repo view name)))
    (set-buffer buffer)
    (let ((toggled (and keep xygit-toggled)))
      (unless (eq buffer-mode 'xygit-mode)
	(xygit-mode))
      (when (eq (xygit-repo-kind repo) :local)
	(set-default-directory (xygit-repo-root repo)))
      (setq xygit-repo repo
	    xygit-view view
	    xygit-loader loader
	    xygit-data data
	    xygit-diffs nil
	    xygit-toggled (or toggled (make-hash-table :test #'equal))))
    (unless keep
      (setq xygit-items nil))
    (xygit-render)
    (unless keep
      (goto-char (point-min)))
    buffer))

(defun xygit-status-buffer (repo)
  (find-if #'(lambda (b)
	       (save-excursion
		 (set-buffer b)
		 (and (eq buffer-mode 'xygit-mode)
		      (eq xygit-view :status)
		      (xygit-repo-equal xygit-repo repo))))
	   (buffer-list)))

(defun xygit-quit ()
  "画面を閉じる。"
  (interactive)
  (if (eq xygit-view :status)
      ;; bury-buffer は、バッファを渡すと、ウィンドウの表示を切り替えない
      (let ((buffer (selected-buffer)))
	(set-buffer (other-buffer buffer))
	(bury-buffer buffer))
    (let ((status (xygit-status-buffer xygit-repo)))
      (delete-buffer (selected-buffer))
      (when status
	(set-buffer status)))))

;;; 開いているファイル

(defun xygit-repo-buffers (repo)
  "REPO のファイルを開いているバッファのリストを返す。"
  (let ((root (xygit-repo-file-name repo "")))
    (remove-if-not #'(lambda (b)
		       (let ((name (buffer-persistent-file-name b)))
			 (and name
			      (> (length name) (length root))
			      (if (eq (xygit-repo-kind repo) :local)
				  (string-equal root (subseq name 0 (length root)))
				(string= root (subseq name 0 (length root)))))))
		   (buffer-list))))

(defun xygit-save-repo-buffers (repo)
  (when *xygit-save-buffers*
    (dolist (b (xygit-repo-buffers repo))
      (when (and (buffer-modified-p b)
		 (or (eq *xygit-save-buffers* t)
		     (yes-no-or-cancel-p "~A~%をセーブしますか?" (buffer-persistent-file-name b))))
	(save-excursion
	  (set-buffer b)
	  (save-buffer))))))

(defun xygit-revert-buffers (repo)
  "git がファイルを変えていたら、変更していないバッファを読み直す。リモートでは、1 つずつ
調べると時間がかかるので行わない。"
  (unless (eq (xygit-repo-kind repo) :remote)
    (dolist (b (xygit-repo-buffers repo))
      (unless (or (buffer-modified-p b)
		  (verify-visited-file-modtime b)
		  (not (file-exist-p (get-buffer-file-name b))))
	(save-excursion
	  (set-buffer b)
	  (ignore-errors (revert-buffer)))))))

(defun xygit-after-change (repo)
  "リポジトリを変えたあとに、画面と、開いているファイルを更新する。"
  (xygit-revert-buffers repo)
  (let ((buffer (xygit-status-buffer repo)))
    (when buffer
      (with-set-buffer
	(save-excursion
	  (set-buffer buffer)
	  (xygit-refresh)))
      (refresh-screen))))

;;; 移動と開閉

(defun xygit-toggle ()
  "カーソルのところを開閉する。"
  (interactive)
  (let ((item (xygit-current-item)))
    (unless item
      (quit))
    ;; 差分の中では、そのファイルを閉じる
    (when (eq (xygit-item-type item) :hunk)
      (setq item (or (find-if #'(lambda (i)
				  (and (eq (xygit-item-type i) :entry)
				       (<= (xygit-item-start i) (point))
				       (< (point) (xygit-item-end i))))
			      xygit-items)
		     item))
      (goto-char (xygit-item-start item)))
    (case (xygit-item-type item)
      ((:commit :stash) (xygit-visit))
      (t
       (let ((key (xygit-item-key item)))
	 (if (xygit-toggled-p key)
	     (remhash key xygit-toggled)
	   (setf (gethash key xygit-toggled) t))
	 (xygit-render))))))

(defun xygit-goto-item (test backward)
  (let ((starts (sort (delete-duplicates
		       (mapcar #'xygit-item-start (remove-if-not test xygit-items)))
		      #'<))
	(point (progn (goto-bol) (point))))
    (let ((to (if backward
		  (car (last (remove-if-not #'(lambda (s) (< s point)) starts)))
		(find-if #'(lambda (s) (> s point)) starts))))
      (when to
	(goto-char to)))))

(defun xygit-next-item ()
  (interactive)
  (xygit-goto-item #'identity nil))

(defun xygit-previous-item ()
  (interactive)
  (xygit-goto-item #'identity t))

(defun xygit-section-p (item)
  (eq (xygit-item-type item) :section))

(defun xygit-next-section ()
  (interactive)
  (xygit-goto-item #'xygit-section-p nil))

(defun xygit-previous-section ()
  (interactive)
  (xygit-goto-item #'xygit-section-p t))

(defun xygit-hunk-line (item)
  "差分の中のカーソルの行に当たる、新しいファイルの行番号を返す。"
  (let ((n (xygit-lines-between (xygit-item-start item) (point)))
	(line (progn
		(string-match "^@@ -[0-9,]+ \\+\\([0-9]+\\)" (xygit-hunk-header (xygit-item-value item)))
		(parse-integer (match-string 1)))))
    (dolist (l (xygit-hunk-lines (xygit-item-value item)))
      (when (<= (decf n) 0)
	(return))
      (unless (string-match "^[-\\]" l)
	(incf line)))
    (max line 1)))

(defun xygit-visit ()
  "カーソルのところのファイルやコミットを開く。"
  (interactive)
  (let* ((item (or (xygit-current-item) (quit)))
	 (repo xygit-repo))
    (case (xygit-item-type item)
      (:commit (xygit-show-commit repo (xygit-item-value item)))
      (:stash
       (let ((stash (xygit-item-value item)))
	 (xygit-show repo :commit "xygit-commit"
		     #'(lambda ()
			 (let ((data (xygit-load-diff repo (format nil "スタッシュ ~A" stash)
						      (list (concat stash "^1") stash))))
			   data)))))
      (:section (xygit-toggle))
      (t
       (let* ((path (if (eq (xygit-item-type item) :hunk)
			(xygit-file-diff-path (xygit-item-diff item))
		      (xygit-entry-path (xygit-item-value item))))
	      (line (and (eq (xygit-item-type item) :hunk)
			 (xygit-hunk-line item)))
	      (file (xygit-repo-file-name repo path)))
	 (when (string-match "/$" path)
	   (plain-error "ディレクトリです: ~A" path))
	 (xygit-check-file-names repo (list path))
	 (when (and (not (eq (xygit-repo-kind repo) :remote))
		    (not (file-exist-p file)))
	   (plain-error "ファイルがありません: ~A" path))
	 (find-file file)
	 (when line
	   (goto-line line)))))))

(defun xygit-show-commit (repo commit)
  (xygit-show repo :commit "xygit-commit" #'(lambda () (xygit-load-commit repo commit))))

(defun xygit-copy-hash ()
  "カーソルのところのコミットのハッシュを、クリップボードに入れる。"
  (interactive)
  (let* ((commit (or (xygit-commit-at-point) (plain-error "コミットの行で実行してください")))
	 (hash (xygit-output-line xygit-repo (list "rev-parse" "--verify" commit))))
    (copy-to-clipboard hash)
    (message "~A" hash)))

;;; 選んだもの

(defun xygit-commit-at-point ()
  (let ((item (xygit-current-item)))
    (cond ((and item (eq (xygit-item-type item) :commit))
	   (xygit-item-value item))
	  ((and (eq xygit-view :commit)
		(string-match "^コミット \\(.+\\)$" (getf xygit-data :title)))
	   (match-string 1)))))

(defun xygit-selection ()
  "選択範囲を (開始 . 終了) で返す。なければ nil。行単位の選択なら、行の全体。"
  ;; selection-start-end は選択を解除するので使わない
  (when (member (get-selection-type) '(1 2))
    (let ((start (min (selection-mark) (selection-point)))
	  (end (max (selection-mark) (selection-point))))
      (when (eql (get-selection-type) 1)
	(save-excursion
	  (setq start (progn (goto-char start) (goto-bol) (point))
		end (progn (goto-char end) (goto-eol) (forward-char 1) (point)))))
      (and (< start end)
	   (cons start end)))))

(defun xygit-selected-entries (areas)
  "選択範囲かカーソルのところにある、AREAS のファイルのリストを返す。見出しなら、その
すべて。差分の中では nil。"
  (let ((range (xygit-selection))
	(item (xygit-current-item)))
    (flet ((ok (i) (and (eq (xygit-item-type i) :entry)
			(member (xygit-item-area i) areas)))
	   (values-of (items)
	     (mapcar #'xygit-item-value (sort (copy-list items) #'< :key #'xygit-item-start))))
      (cond (range
	     (values-of (remove-if-not #'(lambda (i)
					   (and (ok i)
						(< (xygit-item-start i) (cdr range))
						(>= (xygit-item-start i)
						    (save-excursion
						      (goto-char (car range))
						      (goto-bol)
						      (point)))))
				       xygit-items)))
	    ((null item) nil)
	    ((ok item) (list (xygit-item-value item)))
	    ((and (eq (xygit-item-type item) :section)
		  (member (xygit-item-value item) areas))
	     (xygit-entries (getf xygit-data :status) (xygit-item-value item)))))))

(defun xygit-selected-lines (item)
  "差分 ITEM の中の選択範囲を、xygit-hunk-patch に渡す関数にする。選んでいなければ nil。"
  (let ((range (xygit-selection)))
    (when range
      (let* ((start (xygit-item-start item))
	     (from (1- (xygit-lines-between start (max start (car range)))))
	     (to (1- (xygit-lines-between start (min (1- (xygit-item-end item))
						     (max start (1- (cdr range))))))))
	#'(lambda (i) (<= from i to))))))

(defun xygit-current-hunk (areas)
  "カーソルか選択範囲の先頭が AREAS の差分の中にあれば、その xygit-item を返す。"
  (let* ((range (xygit-selection))
	 (item (xygit-item-at (if range (car range) (point)))))
    (when (and item
	       (eq (xygit-item-type item) :hunk)
	       (member (xygit-item-area item) areas))
      (when (and range (> (1- (cdr range)) (1- (xygit-item-end item))))
	(plain-error "1 つの差分 (@@ から次の @@ まで) の中だけを選んでください"))
      item)))

(defun xygit-check-status ()
  (unless (eq xygit-view :status)
    (plain-error "状態の画面で実行してください")))

(defun xygit-entry-paths (entries)
  (mapcan #'(lambda (e)
	      (if (xygit-entry-orig e)
		  (list (xygit-entry-path e) (xygit-entry-orig e))
		(list (xygit-entry-path e))))
	  entries))

;;; ステージ

(defun xygit-apply (repo item reverse options)
  "差分 ITEM を git apply で適用する。"
  (let ((patch (or (xygit-hunk-patch (xygit-item-diff item) (xygit-item-value item) reverse
				     (xygit-selected-lines item))
		   (plain-error "選んだ範囲に変更がありません"))))
    (xygit-do repo (append '("apply" "--whitespace=nowarn") options
			   (and reverse '("--reverse")) '("-"))
	      patch)))

(defun xygit-finish (repo)
  (stop-selection)
  (xygit-after-change repo))

(defun xygit-stage ()
  "カーソルのところのファイルか差分をステージする。差分の中で行を選んでいれば、その行だけ。"
  (interactive)
  (xygit-check-status)
  (let ((repo xygit-repo)
	(hunk (xygit-current-hunk '(:unstaged :staged))))
    (cond ((and hunk (eq (xygit-item-area hunk) :staged))
	   (plain-error "すでにステージしてあります"))
	  (hunk
	   (xygit-apply repo hunk nil '("--cached")))
	  (t
	   (let ((entries (xygit-selected-entries '(:untracked :unstaged :unmerged))))
	     (unless entries
	       (plain-error "ステージするものがありません"))
	     (let ((unmerged (remove-if-not #'(lambda (e) (eq (xygit-entry-area e) :unmerged))
					    entries)))
	       (when (and unmerged
			  (not (yes-or-no-p "競合を解決したものとしてステージします。よいですか?~%~{~%  ~A~}"
					    (mapcar #'xygit-entry-path unmerged))))
		 (quit)))
	     (xygit-do repo (append '("add" "-A") *xygit-paths-options*)
		       (xygit-paths-input (xygit-entry-paths entries))))))
    (xygit-finish repo)))

(defun xygit-stage-all ()
  "追跡しているファイルの変更を、すべてステージする。"
  (interactive)
  (xygit-check-status)
  (when (xygit-entries (getf xygit-data :status) :unmerged)
    (plain-error "競合しているファイルがあります。1 つずつステージしてください"))
  (xygit-do xygit-repo '("add" "-u"))
  (xygit-finish xygit-repo))

(defun xygit-unborn-p ()
  (null (xygit-status-oid (getf xygit-data :status))))

(defun xygit-unstage ()
  "カーソルのところのファイルか差分をステージから外す。ファイルの内容は変わらない。"
  (interactive)
  (xygit-check-status)
  (let ((repo xygit-repo)
	(hunk (xygit-current-hunk '(:unstaged :staged))))
    (cond ((and hunk (eq (xygit-item-area hunk) :unstaged))
	   (plain-error "ステージしていません"))
	  (hunk
	   (xygit-apply repo hunk t '("--cached")))
	  (t
	   (let ((entries (xygit-selected-entries '(:staged))))
	     (unless entries
	       (plain-error "ステージから外すものがありません"))
	     (xygit-do repo (append (if (xygit-unborn-p)
					'("rm" "--cached" "-r" "-q" "-f")
				      '("reset" "-q"))
				    *xygit-paths-options*)
		       (xygit-paths-input (xygit-entry-paths entries))))))
    (xygit-finish repo)))

(defun xygit-unstage-all ()
  "すべてステージから外す。ファイルの内容は変わらない。"
  (interactive)
  (xygit-check-status)
  (unless (xygit-entries (getf xygit-data :status) :staged)
    (plain-error "ステージした変更はありません"))
  (when (yes-or-no-p "すべてステージから外しますか?~%(ファイルの内容は変わりません)")
    (if (xygit-unborn-p)
	(xygit-do xygit-repo '("rm" "--cached" "-r" "-q" "-f" "."))
      (xygit-do xygit-repo '("reset" "-q")))
    (xygit-finish xygit-repo)))

;;; 変更を捨てる

(defun xygit-backup (repo)
  "捨てる前の変更を、あとで戻せるように控えておき、そのハッシュを返す。作業ツリーと
スタッシュの一覧は変わらない。控えは、git gc で消えるまで残る。"
  (multiple-value-bind (code out err)
      (xygit-run repo '("stash" "create" "xygit backup"))
    ;; 競合しているときや、名前とメールアドレスの設定がないときなど
    (unless (or (eql code 0)
		(yes-or-no-p "捨てる変更の控えを作れませんでした。捨てると戻せません。続けますか?~%~%~A"
			     (xygit-error-text err)))
      (quit))
    (let ((hash (and (eql code 0)
		     (string-right-trim "\r\n" (xygit-decode out)))))
      (when (and hash (string/= hash ""))
	(xygit-log-command (list "stash" "create") 0
			   (format nil "捨てる前の変更の控え: ~A~%戻すには: git stash apply ~A" hash hash))
	hash))))

(defun xygit-untracked-warning (repo paths)
  "追跡していない PATHS を捨てたとき、どうなるかの説明を返す。"
  (cond ((null paths) nil)
	((not (eq (xygit-repo-kind repo) :local))
	 "追跡していないファイルは完全に削除し、戻せません。")
	((some #'(lambda (p) (string-match "/$" p)) paths)
	 "追跡していないファイルはごみ箱に入れますが、フォルダは完全に削除し、戻せません。")
	(t
	 "追跡していないファイルはごみ箱に入れます。")))

(defun xygit-delete-untracked (repo paths)
  (xygit-check-file-names repo paths)
  (if (eq (xygit-repo-kind repo) :local)
      ;; ごみ箱に入れる
      (dolist (path paths)
	(let ((file (string-right-trim "/" (xygit-repo-file-name repo path))))
	  (if (file-directory-p file)
	      (xygit-do repo (list "clean" "-f" "-d" "-q" "--" path))
	    (delete-file file :recycle t))))
    (xygit-do repo (append '("clean" "-f" "-d" "-q" "--") paths))))

(defun xygit-discard ()
  "カーソルのところの変更を捨てる。追跡していないファイルは削除する。"
  (interactive)
  (xygit-check-status)
  (let* ((repo xygit-repo)
	 (item (xygit-current-item))
	 (hunk (xygit-current-hunk '(:unstaged :staged))))
    (when (or (and hunk (eq (xygit-item-area hunk) :staged))
	      (and item (eq (xygit-item-area item) :staged))
	      (and item (eq (xygit-item-value item) :staged)))
      (error "ステージした変更は、u でステージから外してから捨ててください"))
    (cond ((and item (eq (xygit-item-type item) :stash))
	   (xygit-stash-drop (xygit-item-value item)))
	  (hunk
	   (unless (yes-or-no-p "~A~%この差分を捨てますか?"
				(xygit-file-diff-path (xygit-item-diff hunk)))
	     (quit))
	   (let ((backup (xygit-backup repo)))
	     (xygit-apply repo hunk t nil)
	     (xygit-finish repo)
	     (xygit-discarded-message backup)))
	  (t
	   (let* ((entries (or (xygit-selected-entries '(:untracked :unstaged))
			       (plain-error "捨てる変更がありません")))
		  (untracked (remove-if-not #'(lambda (e) (eq (xygit-entry-area e) :untracked))
					    entries))
		  (tracked (remove-if #'(lambda (e) (eq (xygit-entry-area e) :untracked))
				      entries))
		  (names (mapcar #'xygit-entry-path entries)))
	     ;; 途中まで捨ててからエラーにならないように、先に調べる
	     (xygit-check-file-names repo (mapcar #'xygit-entry-path untracked))
	     (unless (yes-or-no-p "次の ~D 個の変更を捨てますか?~@[~%~A~]~%~{~%  ~A~}~@[~%  ...~]"
				  (length names)
				  (xygit-untracked-warning repo (mapcar #'xygit-entry-path untracked))
				  (subseq names 0 (min 10 (length names)))
				  (> (length names) 10))
	       (quit))
	     (let ((backup (and tracked (xygit-backup repo))))
	       (when tracked
		 (xygit-do repo (append '("checkout" "-q") *xygit-paths-options*)
			   (xygit-paths-input (mapcar #'xygit-entry-path tracked))))
	       (when untracked
		 (xygit-delete-untracked repo (mapcar #'xygit-entry-path untracked)))
	       (xygit-finish repo)
	       (xygit-discarded-message backup)))))))

(defun xygit-discarded-message (backup)
  (if backup
      (message "捨てました。戻すには git stash apply ~A (くわしくは $)" (subseq backup 0 10))
    (message "捨てました")))

;;; メニュー

(defvar *xygit-menu-buffer* " *xygit-menu*")

(defun xygit-read-key ()
  (read-char *keyboard*))

(defun xygit-menu (title items)
  "ITEMS ((キー 説明 関数) ...) を表示し、押されたキーの関数を呼ぶ。"
  (let ((conf (current-window-configuration))
	(buffer (selected-buffer))
	(menu (get-buffer-create *xygit-menu-buffer*))
	(choice nil)
	(*xygit-reading* t))
    (unwind-protect
	(progn
	  (pop-to-buffer menu (- (min (+ (length items) 3) 16)))
	  (setq need-not-save t)
	  (setq buffer-read-only nil)
	  (erase-buffer menu)
	  (clear-all-text-attributes)
	  (xygit-insert title :section)
	  (insert "\n")
	  (dolist (x items)
	    (insert " ")
	    (xygit-insert (string (first x)) :key)
	    (insert "  " (second x) "\n"))
	  (goto-char (point-min))
	  (set-buffer-modified-p nil)
	  (refresh-screen)
	  (message "キーを押してください (q か C-g で中止)")
	  (let ((c (xygit-read-key)))
	    (setq choice (find c items :key #'first))
	    (unless (or choice (member c '(#\q #\C-g #\ESC)))
	      (message "~A は使えません" c)
	      (ding))))
      (set-window-configuration conf)
      (set-buffer buffer)
      (delete-buffer menu))
    (unless choice
      (quit))
    (clear-message)
    (let ((*xygit-reading* nil))
      (funcall (third choice)))))

(defun xygit-dispatch ()
  "使えるキーの一覧を表示する。"
  (interactive)
  (with-output-to-temp-buffer ("*xygit-help*" t)
    (princ "xygit のキー

カーソルのところ
  TAB  開く・閉じる            RET  ファイルやコミットを開く
  s    ステージする            u    ステージから外す
  S    すべてステージする      U    すべて外す
  k    変更を捨てる            w    コミットのハッシュをコピー
  (差分の中で行を選んで s / u / k を押すと、その行だけ)

移動
  n p  次・前の項目            M-n M-p  次・前の見出し
  g    更新                    q    閉じる

コマンド (続けてキーを押す)
  c  コミット      b  ブランチ      l  ログ          d  差分
  P  プッシュ      F  プル          f  フェッチ      z  スタッシュ
  m  マージ        r  リベース      t  タグ          X  リセット
  A  チェリーピック  V  リバート

  $    実行した git のコマンドと出力
  C-g  動いている git を中止
")))

(defun xygit-check-ref (name)
  (when (or (null name) (string= name "") (string-match "^-" name)
	    (find-if #'(lambda (c) (<= (char-code c) 32)) name))
    (plain-error "名前が正しくありません: ~A" (or name "")))
  name)

(defun xygit-refs (repo &rest patterns)
  (let ((out (xygit-output repo (append '("for-each-ref" "--format=%(refname:short)") patterns))))
    (and out
	 (remove-if #'(lambda (r) (string-match "/HEAD$\\|^origin$" r)) (xygit-lines out)))))

(defun xygit-read-ref (prompt repo patterns &optional default)
  (xygit-check-ref (completing-read prompt (apply #'xygit-refs repo patterns)
				    :default (or default ""))))

(defun xygit-remotes (repo)
  (let ((out (xygit-output repo '("remote"))))
    (and out (xygit-lines out))))

(defun xygit-read-remote (prompt repo)
  (let ((remotes (or (xygit-remotes repo) (plain-error "リモートが登録されていません"))))
    (if (cdr remotes)
	(xygit-check-ref (completing-read prompt remotes :must-match t
					  :default (or (find "origin" remotes :test #'string=)
						       (car remotes))))
      (car remotes))))

(defun xygit-current-branch (repo)
  (or (xygit-output-line repo '("symbolic-ref" "--short" "-q" "HEAD"))
      (plain-error "ブランチから切り離されています")))

;;; コミット

(defvar *xygit-scissors* "# ------------------------ この行より下は、コミットメッセージに含まれません ------------------------")

(defvar-local xygit-commit-options nil)
(defvar-local xygit-commit-configuration nil)

(defvar *xygit-commit-mode-map* nil)
(unless *xygit-commit-mode-map*
  (setq *xygit-commit-mode-map* (make-sparse-keymap))
  (define-key *xygit-commit-mode-map* '(#\C-c #\C-c) 'xygit-commit-finish)
  (define-key *xygit-commit-mode-map* '(#\C-c #\C-k) 'xygit-commit-cancel)
  (define-key *xygit-commit-mode-map* #\C-g 'xygit-cancel))

(defun xygit-commit-mode ()
  "コミットメッセージを書くモード。C-c C-c でコミットし、C-c C-k で中止する。"
  (interactive)
  (kill-all-local-variables)
  (setq buffer-mode 'xygit-commit-mode)
  (setq mode-name "Git Commit")
  (use-keymap *xygit-commit-mode-map*)
  (setq need-not-save t)
  (setq auto-save nil)
  (run-hooks '*xygit-commit-mode-hook*))

(defun xygit-commit-menu ()
  (interactive)
  (let ((repo xygit-repo))
    (xygit-menu "コミット"
		(list (list #\c "コミットする" #'(lambda () (xygit-commit-start repo)))
		      (list #\a "直前のコミットを直す (メッセージも編集)"
			    #'(lambda () (xygit-commit-amend repo '("--amend"))))
		      (list #\e "直前のコミットに、ステージした変更を足す (メッセージはそのまま)"
			    #'(lambda () (xygit-commit-extend repo)))
		      (list #\w "直前のコミットのメッセージだけを直す"
			    #'(lambda () (xygit-commit-amend repo '("--amend" "--only"))))))))

(defun xygit-commit-start (repo)
  (let* ((data (xygit-load-status repo))
	 (status (getf data :status))
	 (options nil))
    (when (xygit-entries status :unmerged)
      (plain-error "競合しているファイルがあります。解決してステージしてください"))
    (unless (or (xygit-entries status :staged)
		(getf data :operation))
      (if (and (xygit-entries status :unstaged)
	       (yes-or-no-p "ステージした変更がありません。~%追跡しているファイルの変更を、すべてコミットしますか?"))
	  (setq options '("--all"))
	(plain-error "コミットする変更がありません")))
    (xygit-commit-edit repo options
		       (if (string-match "^マージ" (or (getf data :operation) ""))
			   (or (xygit-merge-message repo) "")
			 "")
		       status)))

(defun xygit-merge-message (repo)
  (let ((name (xygit-output-line repo '("name-rev" "--name-only" "--no-undefined" "MERGE_HEAD"))))
    (format nil "Merge ~A~%" (if name (concat "branch '" name "'") "commit"))))

(defun xygit-check-pushed (repo)
  "直前のコミットがすでに送ってあれば、直してよいかを確認する。"
  (let ((out (xygit-output repo '("branch" "-r" "--contains" "HEAD" "--format=%(refname:short)"))))
    (when (and out (string/= (string-trim "\r\n " out) "")
	       (not (yes-or-no-p "このコミットは、すでに ~A に送ってあります。~%それでも直しますか?"
				 (xygit-first-line out))))
      (quit))))

(defun xygit-commit-amend (repo options)
  (xygit-check-pushed repo)
  (let ((message-text (or (xygit-output repo '("log" "-1" "--format=%B"))
			  (plain-error "まだコミットがありません"))))
    (xygit-commit-edit repo options (concat (string-right-trim "\n" message-text) "\n")
		       (getf (xygit-load-status repo) :status))))

(defun xygit-commit-extend (repo)
  (xygit-check-pushed repo)
  (xygit-start-and-refresh repo '("commit" "--amend" "--no-edit")))

(defun xygit-commit-edit (repo options message-text status)
  (let ((conf (current-window-configuration))
	(buffer (find-if #'(lambda (b)
			     (save-excursion
			       (set-buffer b)
			       (and (eq buffer-mode 'xygit-commit-mode)
				    (xygit-repo-equal xygit-repo repo))))
			 (buffer-list))))
    (if buffer
	(progn
	  (pop-to-buffer buffer t)
	  (message "書きかけのコミットメッセージがあります"))
      (progn
	(pop-to-buffer (create-new-buffer (format nil "*xygit-message: ~A*" (xygit-repo-name repo)))
		       t)
	(xygit-commit-mode)
	(setq xygit-repo repo
	      xygit-commit-options options
	      xygit-commit-configuration conf)
	(set-buffer-fileio-encoding *encoding-utf8n*)
	(insert message-text "\n" *xygit-scissors* "\n"
		"# C-c C-c でコミット、C-c C-k で中止\n#\n"
		(format nil "# ブランチ: ~A~%~{# オプション: ~A~%~}#~%"
			(or (xygit-status-head status) "(なし)") options))
	(dolist (e (xygit-entries status (if (member "--all" options :test #'string=)
					     :unstaged :staged)))
	  (insert (format nil "#   ~A  ~A~%"
			  (or (cdr (assoc (xygit-entry-code e) *xygit-code-names* :test #'string=)) "")
			  (xygit-display-path (xygit-entry-path e)))))
	(goto-char (point-min))
	(save-excursion
	  (when (scan-buffer *xygit-scissors*)
	    (set-text-attribute (point) (point-max) 'xygit :foreground 15)))
	(set-buffer-modified-p nil)
	(message "C-c C-c でコミット、C-c C-k で中止")))))

(defun xygit-commit-message-text ()
  (save-excursion
    (goto-char (point-min))
    (let ((text (buffer-substring (point-min)
				  (if (scan-buffer *xygit-scissors*) (point) (point-max)))))
      (setq text (string-trim " \t\n" (substitute-string text "[ \t]+$" "")))
      (and (string/= text "")
	   (concat text "\n")))))

(defun xygit-commit-finish ()
  "書いたメッセージでコミットする。失敗したら、メッセージは残る。"
  (interactive)
  (unless (and xygit-repo (eq buffer-mode 'xygit-commit-mode))
    (plain-error "コミットメッセージの画面ではありません"))
  (let ((repo xygit-repo)
	(buffer (selected-buffer))
	(conf xygit-commit-configuration)
	(text (or (xygit-commit-message-text)
		  (plain-error "コミットメッセージが空です"))))
    (xygit-start repo
		 (append '("commit") xygit-commit-options
			 '("--cleanup=whitespace" "-F" "-"))
		 #'(lambda (ok output)
		     (if ok
			 (progn
			   (unless (deleted-buffer-p buffer)
			     (when (eq buffer (selected-buffer))
			       (ignore-errors (set-window-configuration conf)))
			     (delete-buffer buffer))
			   (xygit-after-change repo)
			   (message "コミットしました: ~A" (xygit-first-line output)))
		       (progn
			 (xygit-after-change repo)
			 (message "コミットできませんでした: ~A ($ で確認)"
				  (xygit-error-summary output))
			 (ding))))
		 text)))

(defun xygit-commit-cancel ()
  "コミットをやめる。"
  (interactive)
  (when (or (not (buffer-modified-p (selected-buffer)))
	    (yes-or-no-p "書いたメッセージを捨てて、コミットをやめますか?"))
    (let ((conf xygit-commit-configuration)
	  (buffer (selected-buffer)))
      (set-buffer-modified-p nil)
      (ignore-errors (set-window-configuration conf))
      (delete-buffer buffer)
      (message "コミットをやめました"))))

;;; ログと差分

(defun xygit-show-log (repo title args &optional paths)
  (let ((count *xygit-log-count*))
    (xygit-show repo :log "xygit-log"
		#'(lambda () (xygit-load-log repo title args count paths)))
    (setq xygit-log-extend
	  #'(lambda ()
	      (setq count (* count 2))
	      (xygit-refresh)))))

(defun xygit-log-more ()
  "ログに表示するコミットを増やす。"
  (interactive)
  (unless (and (eq xygit-view :log) xygit-log-extend)
    (plain-error "ログの画面で実行してください"))
  (funcall xygit-log-extend))

(defun xygit-log-menu ()
  (interactive)
  (let ((repo xygit-repo))
    (xygit-menu "ログ"
		(list (list #\l "いまのブランチ" #'(lambda () (xygit-show-log repo "ログ: HEAD" '("HEAD"))))
		      (list #\a "すべてのブランチ" #'(lambda () (xygit-show-log repo "ログ: すべて" '("--all"))))
		      (list #\o "ほかのブランチ"
			    #'(lambda ()
				(let ((ref (xygit-read-ref "Log: " repo '("refs/heads" "refs/remotes" "refs/tags"))))
				  (xygit-show-log repo (concat "ログ: " ref) (list ref)))))
		      (list #\r "HEAD の移動の記録 (reflog)"
			    #'(lambda () (xygit-show-log repo "ログ: reflog" '("--no-graph" "-g" "HEAD"))))))))

(defun xygit-log ()
  "カレントバッファのリポジトリのログを表示する。"
  (interactive)
  (xygit-show-log (or xygit-repo (xygit-find-repo)) "ログ: HEAD" '("HEAD")))

(defun xygit-buffer-path (repo)
  "カレントバッファのファイルの、REPO のルートからのパスを返す。"
  (let ((name (or (buffer-persistent-file-name) (plain-error "ファイルのバッファではありません")))
	(root (xygit-repo-file-name repo "")))
    (unless (and (> (length name) (length root))
		 (string-equal root (subseq name 0 (length root))))
      (error "~A~%リポジトリのファイルではありません" name))
    (subseq name (length root))))

(defun xygit-log-buffer-file ()
  "カレントバッファのファイルの変更の履歴を表示する。"
  (interactive)
  (let* ((repo (xygit-find-repo))
	 (path (xygit-buffer-path repo)))
    (xygit-show-log repo (concat "ログ: " path) '("HEAD" "--follow") (list path))))

(defun xygit-diff-menu ()
  (interactive)
  (let ((repo xygit-repo))
    (flet ((show (title args)
	     (xygit-show repo :diff "xygit-diff" #'(lambda () (xygit-load-diff repo title args)))))
      (xygit-menu "差分"
		  (list (list #\d "作業ツリーと HEAD" #'(lambda () (show "差分: 作業ツリーと HEAD" '("HEAD"))))
			(list #\u "ステージしていない変更" #'(lambda () (show "差分: ステージしていない変更" nil)))
			(list #\s "ステージした変更" #'(lambda () (show "差分: ステージした変更" '("--cached"))))
			(list #\r "2 つのブランチやコミット"
			      #'(lambda ()
				  (let* ((refs '("refs/heads" "refs/remotes" "refs/tags"))
					 (from (xygit-read-ref "From: " repo refs))
					 (to (xygit-read-ref "To: " repo refs "HEAD")))
				    (show (format nil "差分: ~A から ~A" from to) (list from to))))))))))

;;; ブランチ

(defun xygit-branch-menu ()
  (interactive)
  (let ((repo xygit-repo)
	(commit (xygit-commit-at-point)))
    (flet ((run (&rest args) (xygit-start-and-refresh repo args)))
      (xygit-menu "ブランチ"
		  (list
		   (list #\b "切り替える"
			 #'(lambda ()
			     (let ((ref (xygit-read-ref "Checkout: " repo '("refs/heads" "refs/remotes"))))
			       (xygit-checkout repo ref))))
		   (list #\c "作って切り替える"
			 #'(lambda ()
			     (let ((name (xygit-check-ref (read-string "New branch: "))))
			       (run "checkout" "-b" name (xygit-read-start repo commit)))))
		   (list #\n "作る (切り替えない)"
			 #'(lambda ()
			     (let ((name (xygit-check-ref (read-string "New branch: "))))
			       (run "branch" name (xygit-read-start repo commit)))))
		   (list #\m "いまのブランチの名前を変える"
			 #'(lambda ()
			     (run "branch" "-m"
				  (xygit-check-ref (read-string "Rename to: " :default (xygit-current-branch repo))))))
		   (list #\k "削除する"
			 #'(lambda () (xygit-delete-branch repo))))))))

(defun xygit-read-start (repo commit)
  (xygit-read-ref "Start point: " repo '("refs/heads" "refs/remotes" "refs/tags") (or commit "HEAD")))

(defun xygit-checkout (repo ref)
  (let ((locals (xygit-refs repo "refs/heads"))
	(remote (find-if #'(lambda (r)
			     (and (> (length ref) (1+ (length r)))
				  (string= (concat r "/") (subseq ref 0 (1+ (length r))))))
			 (xygit-remotes repo))))
    (xygit-save-repo-buffers repo)
    (cond ((member ref locals :test #'string=)
	   (xygit-start-and-refresh repo (list "checkout" ref "--")))
	  ((null remote)
	   (xygit-start-and-refresh repo (list "checkout" ref "--")))
	  (t
	   ;; リモートのブランチなら、それを追跡するブランチを作る
	   (let ((name (subseq ref (1+ (length remote)))))
	     (if (member name locals :test #'string=)
		 (xygit-start-and-refresh repo (list "checkout" name "--"))
	       (xygit-start-and-refresh repo (list "checkout" "-b" name "--track" ref))))))))

(defun xygit-delete-branch (repo)
  (let ((name (xygit-read-ref "Delete branch: " repo '("refs/heads"))))
    (when (equal name (xygit-output-line repo '("symbolic-ref" "--short" "-q" "HEAD")))
      (plain-error "いまのブランチは削除できません"))
    (unless (yes-or-no-p "ブランチ ~A を削除しますか?" name)
      (quit))
    (multiple-value-bind (code out err)
	(xygit-run repo (list "branch" "-d" name))
      (xygit-log-command (list "branch" "-d" name) code (concat (xygit-decode out) err))
      (unless (eql code 0)
	(let ((hash (xygit-output-line repo (list "rev-parse" "--short" (concat "refs/heads/" name)))))
	  (unless (and hash
		       (yes-or-no-p "~A には、まだマージしていないコミットがあります。~%それでも削除しますか?~%~%(戻すには git branch ~A ~A)"
				    name name hash))
	    (quit))
	  (xygit-do repo (list "branch" "-D" name)))))
    (xygit-after-change repo)
    (message "ブランチ ~A を削除しました" name)))

;;; 送受信

(defun xygit-upstream (repo)
  "いまのブランチの送り先を (リモート ブランチ) で返す。なければ nil。"
  (let* ((branch (xygit-current-branch repo))
	 (remote (xygit-output-line repo (list "config" "--get" (format nil "branch.~A.remote" branch))))
	 (merge (xygit-output-line repo (list "config" "--get" (format nil "branch.~A.merge" branch)))))
    (and remote merge
	 (string-match "^refs/heads/\\(.*\\)$" merge)
	 (list remote (match-string 1)))))

(defun xygit-push (repo &optional force)
  (let* ((branch (xygit-current-branch repo))
	 (upstream (xygit-upstream repo))
	 (remote (if upstream (first upstream) (xygit-read-remote "Push to: " repo)))
	 (target (if upstream (second upstream) branch)))
    (unless (yes-or-no-p "~A を ~A/~A に送りますか?~@[~*~%~%強制なので、送り先にだけあるコミットは消えます。~]"
			 branch remote target force)
      (quit))
    (xygit-start-and-refresh
     repo (append '("push") (and force '("--force-with-lease")) (unless upstream '("--set-upstream"))
		  (list remote (format nil "refs/heads/~A:refs/heads/~A" branch target))))))

(defun xygit-push-menu ()
  (interactive)
  (let ((repo xygit-repo))
    (xygit-menu "プッシュ"
		(list (list #\p "いまのブランチを送る" #'(lambda () (xygit-push repo)))
		      (list #\f "強制的に送る (--force-with-lease)" #'(lambda () (xygit-push repo t)))
		      (list #\t "タグを 1 つ送る"
			    #'(lambda ()
				(let ((remote (xygit-read-remote "Push to: " repo))
				      (tag (xygit-read-ref "Tag: " repo '("refs/tags"))))
				  (when (yes-or-no-p "タグ ~A を ~A に送りますか?" tag remote)
				    (xygit-start-and-refresh
				     repo (list "push" remote (concat "refs/tags/" tag)))))))))))

(defun xygit-pull-menu ()
  (interactive)
  (let ((repo xygit-repo))
    (flet ((pull (&rest options)
	     (unless (xygit-upstream repo)
	       (plain-error "取り込み元が決まっていません。先に P p で送るか、git branch -u で決めてください"))
	     (xygit-save-repo-buffers repo)
	     (xygit-start-and-refresh repo (cons "pull" options))))
      (xygit-menu "プル"
		  (list (list #\p "取り込む (早送りできるときだけ)" #'(lambda () (pull "--ff-only")))
			(list #\m "取り込んでマージする" #'(lambda () (pull "--no-rebase")))
			(list #\r "取り込んでリベースする" #'(lambda () (pull "--rebase"))))))))

(defun xygit-fetch-menu ()
  (interactive)
  (let ((repo xygit-repo))
    (xygit-menu "フェッチ"
		(list (list #\f "1 つのリモートから"
			    #'(lambda () (xygit-start-and-refresh repo (list "fetch" (xygit-read-remote "Fetch from: " repo)))))
		      (list #\a "すべてのリモートから" #'(lambda () (xygit-start-and-refresh repo '("fetch" "--all"))))
		      (list #\p "すべて。消えたブランチも反映 (--prune)"
			    #'(lambda () (xygit-start-and-refresh repo '("fetch" "--all" "--prune"))))))))

;;; マージ・リベースなど

(defun xygit-merge-menu ()
  (interactive)
  (let ((repo xygit-repo))
    (flet ((merge (&rest options)
	     (let ((ref (xygit-read-ref "Merge: " repo '("refs/heads" "refs/remotes" "refs/tags"))))
	       (xygit-save-repo-buffers repo)
	       (xygit-start-and-refresh repo (append '("merge" "--no-edit") options (list ref))))))
      (xygit-menu "マージ"
		  (list (list #\m "マージする" #'(lambda () (merge)))
			(list #\n "マージコミットを必ず作る (--no-ff)" #'(lambda () (merge "--no-ff")))
			(list #\a "途中のマージを中止する"
			      #'(lambda ()
				  (when (yes-or-no-p "マージを中止して、始める前に戻しますか?")
				    (xygit-start-and-refresh repo '("merge" "--abort"))))))))))

(defun xygit-rebase-menu ()
  (interactive)
  (let ((repo xygit-repo))
    (flet ((run (&rest args)
	     (xygit-start-and-refresh repo (cons "rebase" args))))
      (xygit-menu "リベース"
		  (list (list #\e "ほかのブランチの上に移す"
			      #'(lambda ()
				  (let ((ref (xygit-read-ref "Rebase onto: " repo '("refs/heads" "refs/remotes"))))
				    (when (yes-or-no-p "~A を ~A の上に移しますか?~%(コミットは作り直されます)"
						       (xygit-current-branch repo) ref)
				      (xygit-save-repo-buffers repo)
				      (run ref)))))
			(list #\r "続ける (競合を解決してステージしたあと)" #'(lambda () (run "--continue")))
			(list #\s "いまのコミットを飛ばす"
			      #'(lambda ()
				  (when (yes-or-no-p "いまのコミットを飛ばしますか?~%(その変更は、なくなります)")
				    (run "--skip"))))
			(list #\a "中止して、始める前に戻す"
			      #'(lambda ()
				  (when (yes-or-no-p "リベースを中止して、始める前に戻しますか?")
				    (run "--abort")))))))))

(defun xygit-sequencer-menu (title command continue-key)
  (let ((repo xygit-repo)
	(commit (xygit-commit-at-point)))
    (flet ((run (&rest args)
	     (xygit-start-and-refresh repo (cons command args))))
      (xygit-menu title
		  (list (list continue-key (if commit
					       (format nil "~A を適用する (途中なら続ける)" commit)
					     "続ける")
			      #'(lambda ()
				  (cond ((string-match "続行" (or (xygit-operation repo) ""))
					 (run "--continue"))
					((null commit)
					 (plain-error "コミットの行で実行してください"))
					((yes-or-no-p "~A: ~A~%を適用しますか?" title commit)
					 (xygit-save-repo-buffers repo)
					 (if (string= command "revert")
					     (run "--no-edit" commit)
					   (run commit))))))
			(list #\a "途中のものを中止する"
			      #'(lambda ()
				  (when (yes-or-no-p "中止して、始める前に戻しますか?")
				    (run "--abort")))))))))

(defun xygit-cherry-pick-menu ()
  (interactive)
  (xygit-sequencer-menu "チェリーピック" "cherry-pick" #\A))

(defun xygit-revert-menu ()
  (interactive)
  (xygit-sequencer-menu "リバート" "revert" #\V))

(defun xygit-reset-menu ()
  (interactive)
  (let ((repo xygit-repo)
	(commit (xygit-commit-at-point)))
    (flet ((reset (mode explain)
	     (let ((ref (xygit-read-ref "Reset to: " repo '("refs/heads" "refs/remotes" "refs/tags")
					(or commit "HEAD"))))
	       (when (yes-or-no-p "いまのブランチを ~A に合わせますか?~%~A" ref explain)
		 (let ((backup (and (string= mode "--hard") (xygit-backup repo)))
		       (old (xygit-output-line repo '("rev-parse" "--short" "HEAD"))))
		   (xygit-do repo (list "reset" "-q" mode ref "--"))
		   (xygit-after-change repo)
		   (message "~A から ~A に合わせました~@[ (捨てた変更は git stash apply ~A)~]"
			    old ref (and backup (subseq backup 0 10))))))))
      (xygit-menu "リセット"
		  (list (list #\m "ステージも戻す (--mixed)。ファイルは変えない"
			      #'(lambda () (reset "--mixed" "ファイルの内容は変わりません。")))
			(list #\s "ブランチだけを動かす (--soft)"
			      #'(lambda () (reset "--soft" "ファイルの内容とステージは変わりません。")))
			(list #\h "ファイルも戻す (--hard)"
			      #'(lambda () (reset "--hard" "コミットしていない変更は、すべてなくなります。"))))))))

;;; スタッシュとタグ

(defun xygit-stash-at-point ()
  (let ((item (xygit-current-item)))
    (and item (eq (xygit-item-type item) :stash)
	 (xygit-item-value item))))

(defun xygit-stash-drop (stash)
  (when (yes-or-no-p "~A を削除しますか?" stash)
    (let ((hash (xygit-output-line xygit-repo (list "rev-parse" stash))))
      (xygit-do xygit-repo (list "stash" "drop" "-q" stash))
      (xygit-finish xygit-repo)
      (message "削除しました。戻すには git stash store ~A" (or hash "")))))

(defun xygit-stash-menu ()
  (interactive)
  (let ((repo xygit-repo)
	(stash (or (xygit-stash-at-point) "stash@{0}")))
    (flet ((push-stash (&rest options)
	     (let ((text (read-string "Stash message: " :default "")))
	       (xygit-save-repo-buffers repo)
	       (xygit-start-and-refresh
		repo (append '("stash" "push") options
			     (and (string/= text "") (list "-m" text)))))))
      (xygit-menu "スタッシュ"
		  (list (list #\z "変更をしまう" #'(lambda () (push-stash)))
			(list #\u "追跡していないファイルも一緒にしまう"
			      #'(lambda () (push-stash "--include-untracked")))
			(list #\p (format nil "~A を戻して、一覧から消す" stash)
			      #'(lambda () (xygit-start-and-refresh repo (list "stash" "pop" stash))))
			(list #\a (format nil "~A を戻す (一覧に残す)" stash)
			      #'(lambda () (xygit-start-and-refresh repo (list "stash" "apply" stash))))
			(list #\k (format nil "~A を削除する" stash)
			      #'(lambda () (xygit-stash-drop stash))))))))

(defun xygit-tag-menu ()
  (interactive)
  (let ((repo xygit-repo)
	(commit (xygit-commit-at-point)))
    (xygit-menu "タグ"
		(list (list #\t "作る"
			    #'(lambda ()
				(let ((name (xygit-check-ref (read-string "Tag: ")))
				      (start (xygit-read-start repo commit))
				      (text (read-string "Message (空なら軽量タグ): " :default "")))
				  (xygit-start-and-refresh
				   repo (append '("tag") (and (string/= text "") (list "-a" "-m" text))
						(list name start))))))
		      (list #\k "削除する"
			    #'(lambda ()
				(let ((name (xygit-read-ref "Delete tag: " repo '("refs/tags"))))
				  (when (yes-or-no-p "タグ ~A を削除しますか?" name)
				    (xygit-start-and-refresh repo (list "tag" "-d" name))))))))))

;;; 入り口

(defun xygit-status ()
  "カレントバッファのファイルがあるリポジトリの状態を表示する。"
  (interactive)
  (let ((repo (or (and (eq buffer-mode 'xygit-mode) xygit-repo)
		  (xygit-find-repo))))
    (xygit-save-repo-buffers repo)
    (let ((keep (and (xygit-status-buffer repo) t)))
      (xygit-show repo :status "xygit" #'(lambda () (xygit-load-status repo)) keep))))

(setf (symbol-function 'magit-status) #'xygit-status)
