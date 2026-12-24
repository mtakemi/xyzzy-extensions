;;; -*- Mode: Lisp; Package: EDITOR; Encoding: utf-8 -*-
;;;
;;; Copyright (C) 2026 m.takemi
;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; ni-autoload.l --- NetInstaller の (ni-autoload) で、xygit を使えるようにする
;;;
;;; site-lisp/ni-autoload/xyzzy-extensions/xygit.l としてインストールされる。tramp より先に
;;; 読み込まれることもあるので、tramp-init はここでも読み込む。

(in-package "editor")

(if (and (find-load-path "remote")
	 (find-load-path "tramp/tramp-init"))
    (progn
      (require "tramp-init" "tramp/tramp-init")
      (require "xygit" "xygit/xygit"))
  (message "xygit: 使うには、対応する xyzzy と tramp が必要です"))
