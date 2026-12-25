; -*- Mode: Lisp; Encoding: utf-8 -*-
; NetInstaller (xyzzy 0.2.2.300 以降に同梱) 用のパッケージの一覧。UTF-8 で保存すること。
; 公開するときは、変えたパッケージの "version" と "time" (universal-time) を上げる。time が増えると
; 更新と判定される。"file"、"src"、"sha256" は CI が加えるので、書かない。手順は README.md。
; ファイルを増やしたら "install-files" と、各フォルダの ni-install.l にも加える。
("name" . "mtakemi/xyzzy-extensions")
("author" . "mtakemi")
("url" . "https://github.com/mtakemi/xyzzy-extensions")
("description" . "xyzzy 0.2.2.300 以降 (派生版) の拡張")
("packages"
 (("name" . "tramp")
  ("version" . "1.0.0")
  ("time" . 4007026800)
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
  ("version" . "1.0.1")
  ("time" . 4007152894)
  ("description" . "xyzzy で Git を操作する画面 (Emacs の Magit を参考にしたもの)")
  ("category" "Development")
  ("depends")
  ("changes" . "status の画面で q を押しても閉じないのを修正")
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
