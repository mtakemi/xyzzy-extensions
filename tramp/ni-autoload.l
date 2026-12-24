;;; -*- Mode: Lisp; Package: EDITOR; Encoding: utf-8 -*-
;;;
;;; Copyright (C) 2026 m.takemi
;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; ni-autoload.l --- NetInstaller の (ni-autoload) で、tramp を使えるようにする
;;;
;;; site-lisp/ni-autoload/xyzzy-extensions/tramp.l としてインストールされる。

(in-package "editor")

;; 差し込み口 (lisp/remote.l) のない xyzzy では、起動を妨げないように何もしない
(if (find-load-path "remote")
    (require "tramp-init" "tramp/tramp-init")
  (message "tramp: この xyzzy では使えません (lisp/remote.l がありません)"))
