;;; -*- Mode: Lisp; Package: EDITOR; Encoding: utf-8 -*-
;;;
;;; Copyright (C) 2026 m.takemi
;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; ni-autoload.l --- NetInstaller の (ni-autoload) で、tramp を使えるようにする
;;;
;;; site-lisp/ni-autoload/xyzzy-extensions/tramp.l としてインストールされる。

(in-package "editor")

;; 必要なもの (lisp/remote.l と lisp/secret.l) のない古い xyzzy では、起動を妨げないように何もしない
(if (and (find-load-path "remote")
	 (find-load-path "secret"))
    (require "tramp-init" "tramp/tramp-init")
  (message "tramp: この xyzzy では使えません (0.2.2.300 以降の派生版が必要です)"))
