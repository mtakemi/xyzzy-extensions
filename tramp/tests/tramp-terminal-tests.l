;;; -*- Mode: Lisp; Package: user; Encoding: utf-8 -*-
;;;
;;; Copyright (C) 2026 m.takemi
;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; tramp-terminal-tests.l
;;;
;;; tramp-terminal.l (リモートのファイルでの M-x open-terminal) のテスト。端末は
;;; 開かず、起動するコマンドを確かめる。

(load (merge-pathnames "../tramp-init.l" (directory-namestring *load-pathname*)))
(require "tramp-terminal")

(defmacro with-tramp-terminal-tests-programs (&body body)
  `(let ((*tramp-ssh-program* "ssh") (*tramp-ssh-arguments* '("-o" "X=1"))
	 (*tramp-plink-program* "plink") (*tramp-plink-arguments* '("-share"))
	 (*tramp-docker-program* "C:/docker.exe"))
     (with-fake-functions ((ed::tramp-terminal-shell-script (path &optional find-shell)
			     (format nil "S~:[~;F~] ~A" find-shell path)))
       ,@body)))

(deftest tramp-terminal-command ()
  (with-tramp-terminal-tests-programs
    (mapcar #'(lambda (name) (remote-file-operation :terminal-command name))
	    '("/ssh:me@host#22:/a b/" "/ssh:host|sudo:www@:" "/plink:me@host#22:/x/"
	      "/docker:me@web:/x/" "/docker:web:~/x/")))
  => (("ssh" "-o" "X=1" "-t" "-l" "me" "-p" "22" "--" "host" "exec sh -c 'S /a b/'")
      ("ssh" "-o" "X=1" "-t" "--" "host" "exec sudo -H -u 'www' -- sh -c 'S .'")
      ("plink" "-ssh" "-share" "-t" "-l" "me" "-P" "22" "host" "exec sh -c 'S /x/'")
      ("C:\\docker.exe" "exec" "-it" "-e" "TERM=xterm-256color" "-u" "me" "web" "sh" "-c" "SF /x/")
      ("C:\\docker.exe" "exec" "-it" "-e" "TERM=xterm-256color" "web" "sh" "-c" "SF x/")))

(deftest tramp-terminal-command-option-host ()
  "- で始まるホスト名は、オプションとして解釈されないようにエラーにする"
  (with-tramp-terminal-tests-programs
    (remote-file-operation :terminal-command "/ssh:-oProxyCommand=x:/"))
  !! simple-error)

(deftest tramp-terminal-shell-script ()
  "パスは引用符で囲む。wt.exe が正しく渡せない \" は使わない"
  (values (ed::tramp-terminal-shell-script "/it's; x/")
	  (find #\" (ed::tramp-terminal-shell-script "/" t)))
  => "cd 2>/dev/null; cd -- '/it'\\''s; x/'; exec ${SHELL:-sh} -l"
  => nil)
