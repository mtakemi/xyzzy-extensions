;;; -*- Mode: Lisp; Package: EDITOR; Encoding: utf-8 -*-
;;;
;;; Copyright (C) 2026 m.takemi
;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; make-packages.l --- NetInstaller で配布する zip を作り、packages.l にハッシュを書く
;;;
;;; make-packages.bat から使う。packages.l のパッケージごとに、install-files に書いた
;;; ファイルを入れた zip を dist/ に作り、その SHA-256 を packages.l の sha256 に書く。
;;;
;;; zip は無圧縮で、日時は packages.l の time にする。ファイルの内容が同じなら、いつ
;;; 作っても同じ zip (同じハッシュ) になる。

(require "netinst/setup")

(in-package "netinst")

(defvar *mp-directory* (directory-namestring *load-pathname*))

(defun mp-bytes (value size)
  "VALUE を SIZE バイトのリトルエンディアンにする。"
  (let (codes)
    (dotimes (i size)
      (push (logand 255 (ash value (* -8 i))) codes))
    (map 'string #'code-char (nreverse codes))))

(defun mp-zip (files time)
  "((名前 . 内容) ...) を無圧縮で入れた zip の内容を返す。"
  (multiple-value-bind (sec min hour day month year)
      ;; 作る場所の時刻帯で変わらないように、日本時間にする
      (decode-universal-time time -9)
    (let ((dos-time (+ (ash hour 11) (ash min 5) (ash sec -1)))
	  (dos-date (+ (ash (- year 1980) 9) (ash month 5) day))
	  (offset 0)
	  locals
	  centrals)
      (dolist (f files)
	(let* ((name (car f))
	       (data (cdr f))
	       (common (concat (mp-bytes 20 2) (mp-bytes 0 2) (mp-bytes 0 2)
			       (mp-bytes dos-time 2) (mp-bytes dos-date 2)
			       (mp-bytes (zip-crc32 data) 4)
			       (mp-bytes (length data) 4) (mp-bytes (length data) 4)
			       (mp-bytes (length name) 2) (mp-bytes 0 2)))
	       (local (concat "PK\x3\x4" common name data)))
	  (push local locals)
	  (push (concat "PK\x1\x2" (mp-bytes 20 2) common (mp-bytes 0 10)
			(mp-bytes offset 4) name)
		centrals)
	  (incf offset (length local))))
      (let ((central (format nil "~{~A~}" (reverse centrals))))
	(concat (format nil "~{~A~}" (reverse locals)) central
		"PK\x5\x6" (mp-bytes 0 4)
		(mp-bytes (length files) 2) (mp-bytes (length files) 2)
		(mp-bytes (length central) 4) (mp-bytes offset 4) (mp-bytes 0 2))))))

(defun mp-make (app)
  "APP の zip を dist/ に作り、ハッシュを返す。"
  (let ((file (format nil "~A-~A.zip" (app-name app) (app-version app))))
    ;; 版だけを上げて、URL を直し忘れたときに気付けるようにする
    (unless (and (equal (app-file app) file)
		 (string-match (concat "/" (regexp-quote file) "$") (or (app-src app) "")))
      (ni-error "~A: file と src の名前を ~A にしてください" (app-name app) file))
    (let* ((names (mapcar #'car (app-install-files app)))
	   (path (merge-pathnames (concat "dist/" file) *mp-directory*)))
      (write-file-bytes path
			(mp-zip (mapcar #'(lambda (name)
					    (cons name (read-file-bytes
							(merge-pathnames name *mp-directory*))))
					names)
				(app-time app)))
      ;; NetInstaller が読めて、すべてのファイルの行き先が正しいことを確かめる
      (let ((*src-directory* (merge-pathnames "dist" *mp-directory*)))
	(unless (= (length (install-map app)) (length names))
	  (ni-error "~A: install-files を確かめてください" (app-name app))))
      (sha256sum path))))

(defun mp-replace-hash (text name hash)
  "packages.l の内容 TEXT の、パッケージ NAME の sha256 の値を HASH にする。"
  (let* ((start (and (string-match (concat "(\"name\"[ \t]+\\.[ \t]+\"" (regexp-quote name) "\")") text)
		     (match-end 0)))
	 (next (and start
		    (string-match "(\"name\"[ \t]+\\." text start)
		    (match-beginning 0))))
    (unless (and start
		 (string-match "(\"sha256\"[ \t]+\\.[ \t]+\"\\([^\"]*\\)\")" text start)
		 (or (null next) (< (match-beginning 0) next)))
      (ni-error "packages.l の ~A に sha256 がありません" name))
    (concat (subseq text 0 (match-beginning 1)) hash (subseq text (match-end 1)))))

(defun mp-main ()
  "すべてのパッケージの zip を作り、結果の文字列を返す。"
  (let* ((list (merge-pathnames "packages.l" *mp-directory*))
	 (text (read-file-bytes list))
	 (report nil))
    (dolist (app (site-apps (read-site-data-file list)))
      (let ((hash (mp-make app)))
	(push (format nil "~A~%  ~A~%  ~A~%" (app-file app) hash
		      (if (string-equal hash (or (app-sha256 app) "")) "unchanged" "updated"))
	      report)
	(setq text (mp-replace-hash text (app-name app) hash))))
    (unless (string= text (read-file-bytes list))
      (write-file-bytes list text))
    (format nil "~{~A~}" (nreverse report))))

(let* ((ok nil)
       (report (handler-case (prog1 (mp-main) (setq ok t))
		 (error (c) (format nil "error: ~A~%" (si:*condition-string c))))))
  (write-file-bytes (si:getenv "MAKE_PACKAGES_REPORT")
		    (ed::http-string-to-bytes report *encoding-sjis*))
  (kill-xyzzy ok))
