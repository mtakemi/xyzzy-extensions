;;; -*- Mode: Lisp; Package: EDITOR; Encoding: utf-8 -*-
;;;
;;; Copyright (C) 2026 m.takemi
;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; ni-install.l --- NetInstaller が、tramp をインストールしたあとに読み込む
;;;
;;; バイトコンパイルして、できた .lc をインストール済みファイルの一覧に加える (加えないと、
;;; 更新やアンインストールのときに古い .lc が残る)。コンパイルできなくても .l のまま動く。

(in-package "editor")

(let ((done nil))
  (dolist (name '("tramp-init" "tramp" "tramp-filer" "tramp-grep" "tramp-shell" "tramp-terminal"))
    (let* ((file (concat "site-lisp/tramp/" name ".l"))
	   (path (merge-pathnames file (si:system-root)))
	   (compiled (concat path "c")))
      (handler-case
	  (progn
	    (byte-compile-file path)
	    (push (concat file "c") done))
	(error (c)
	  (delete-file compiled :if-does-not-exist :skip :if-access-denied :skip)
	  (message "~A をコンパイルできませんでした: ~A" name (si:*condition-string c))))))
  (netinst::add-installed-files (nreverse done)))
