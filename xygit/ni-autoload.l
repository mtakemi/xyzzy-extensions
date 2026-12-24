;;; -*- Mode: Lisp; Package: EDITOR; Encoding: utf-8 -*-
;;;
;;; Copyright (C) 2026 m.takemi
;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; ni-autoload.l --- NetInstaller の (ni-autoload) で、xygit を使えるようにする
;;;
;;; site-lisp/ni-autoload/xyzzy-extensions/xygit.l としてインストールされる。

(in-package "editor")

;; lisp/secret.l のない古い xyzzy では、起動を妨げないように何もしない
(if (find-load-path "secret")
    (require "xygit" "xygit/xygit")
  (message "xygit: この xyzzy では使えません (0.2.2.300 以降の派生版が必要です)"))
