; -*- Mode: Lisp; Encoding: utf-8 -*-
; NetInstaller (xyzzy 0.2.2.300 以降に同梱) 用のパッケージの一覧。UTF-8 で保存すること。
; 公開するときは "version" と "time" (universal-time) を上げ、"file" と "src" の版も合わせる。
; time が増えると更新と判定される。"sha256" は make-packages.bat が書く。手順は README.md。
; ファイルを増やしたら "install-files" と、各フォルダの ni-install.l にも加える。
("name" . "xyzzy-extensions")
("author" . "mtakemi")
("url" . "https://github.com/mtakemi/xyzzy-extensions")
("description" . "xyzzy 0.2.2.300 以降 (派生版) の拡張")
("packages"
 (("name" . "tramp")
  ("version" . "1.0.0")
  ("time" . 4007026800)
  ("file" . "tramp-1.0.0.zip")
  ("src" . "https://github.com/mtakemi/xyzzy-extensions/releases/download/tramp-1.0.0/tramp-1.0.0.zip")
  ("sha256" . "b7071f3267b43e31a5fc0d145e0a3cb202dd2409b8ce1c058a9888e856d7daf9")
  ("description" . "ssh、plink、Docker でつながる場所のファイルを、ローカルと同じように編集する")
  ("category" "File Systems" "Network")
  ("depends")
  ("changes" . "NetInstaller に対応")
  ("notice" . "xyzzy 0.2.2.300 以降 (派生版) が必要です。
https://github.com/mtakemi/xyzzy
.xyzzy に (ni-autoload) を書いて、xyzzy を起動し直してください。")
  ("install-files"
   ("tramp/ni-autoload.l" . "site-lisp/ni-autoload/xyzzy-extensions/tramp.l")
   ("tramp/ni-install.l" . "site-lisp/tramp/")
   ("tramp/tramp-init.l" . "site-lisp/tramp/")
   ("tramp/tramp.l" . "site-lisp/tramp/")
   ("tramp/tramp-filer.l" . "site-lisp/tramp/")
   ("tramp/tramp-grep.l" . "site-lisp/tramp/")
   ("tramp/tramp-shell.l" . "site-lisp/tramp/")
   ("tramp/tramp-terminal.l" . "site-lisp/tramp/")
   ("LICENSE" . "site-lisp/tramp/")
   ("tramp/README.md" . "site-lisp/tramp/")
   ("tramp/REFERENCE.md" . "site-lisp/tramp/"))
  ("load-after-install" . "site-lisp/tramp/ni-install.l"))
 (("name" . "xygit")
  ("version" . "1.0.0")
  ("time" . 4007026800)
  ("file" . "xygit-1.0.0.zip")
  ("src" . "https://github.com/mtakemi/xyzzy-extensions/releases/download/xygit-1.0.0/xygit-1.0.0.zip")
  ("sha256" . "50d109721db14b41716722180df0dcd782170c81019e0edf6e6e3068dc686922")
  ("description" . "xyzzy で Git を操作する画面 (Emacs の Magit を参考にしたもの)")
  ("category" "Development")
  ("depends")
  ("changes" . "NetInstaller に対応")
  ("notice" . "xyzzy 0.2.2.300 以降 (派生版) が必要です。
https://github.com/mtakemi/xyzzy
リモートと WSL のリポジトリでは、tramp も必要です (自動ではインストールされません)。
.xyzzy に (ni-autoload) を書いて、xyzzy を起動し直してください。
M-x xygit-status で始めます。")
  ("install-files"
   ("xygit/ni-autoload.l" . "site-lisp/ni-autoload/xyzzy-extensions/xygit.l")
   ("xygit/ni-install.l" . "site-lisp/xygit/")
   ("xygit/xygit.l" . "site-lisp/xygit/")
   ("LICENSE" . "site-lisp/xygit/")
   ("xygit/README.md" . "site-lisp/xygit/"))
  ("load-after-install" . "site-lisp/xygit/ni-install.l")))
