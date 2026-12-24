# リファレンス

tramp が公開する変数と関数の一覧です。

## *tramp-ssh-program*

```text
/ssh: のファイルで使う ssh の実行ファイルです。
nil (初期値) なら、Windows に付属する OpenSSH クライアントを探します。
```

## *tramp-ssh-arguments*

```text
ssh に渡すオプションのリストです。
初期値は ("-o" "ConnectTimeout=10" "-o" "ServerAliveInterval=30") です。

例:
  ;; 使う鍵を指定する
  (require "tramp")
  (setq *tramp-ssh-arguments*
        (append *tramp-ssh-arguments* '("-i" "C:/Users/me/.ssh/id_work")))
```

## *tramp-plink-program*

```text
/plink: のファイルで使う PuTTY の plink の実行ファイルです。
nil (初期値) なら、PATH と %ProgramFiles%\PuTTY から plink.exe を探します。
```

## *tramp-plink-arguments*

```text
plink に渡すオプションのリストです。初期値は ("-share" "-no-antispoof") です。

  -share        : PuTTY の接続の共有を使います。同じホスト・ユーザー・ポート
                  への 2 つ目の接続からは認証しません。
  -no-antispoof : 認証のあとの「Press Return to begin session」を出しません
                  (PuTTY 0.71 以降)。
```

## *tramp-docker-program*

```text
/docker: のファイルで使う docker の実行ファイルです。
nil (初期値) なら、PATH と Docker Desktop のフォルダから docker を探します。
"podman" のように、コマンドラインの書き方が同じプログラムも指定できます。
```

## *tramp-use-pseudo-console*

```text
non-nil (初期値) なら、疑似コンソール (Windows 10 1809 以降) で ssh を起動して、
パスワードの入力やホスト鍵の確認をミニバッファで受け付けます。

nil なら BatchMode=yes で起動します。このときは、パスワードなしでログインでき
(ssh-agent など)、ホスト鍵が known_hosts に登録されている必要があります。
```

## *tramp-connection-timeout*

```text
接続してから、リモートのシェルが応答するまで待つ秒数です。初期値は 60 です。
パスワードなどを入力している間は数えません。
```

## *tramp-cache-directory*

```text
リモートのファイルの作業用コピーを置くディレクトリです。
nil (初期値) なら、%TEMP%\xyzzy-tramp に置きます。

作業用コピーは、バッファを閉じたときと xyzzy を終了したときに消えます。
リモートに保存できていないものは残ります。
```

## *tramp-default-fileio-encoding*

```text
リモートのファイルで、文字コードを判定できないとき (ASCII だけのファイル) と、
新しいファイルに使う文字コードです。初期値は *encoding-utf8n* (BOM なしの UTF-8)
です。nil なら、ローカルのファイルと同じ (*find-file-default-encoding*) です。

例:
  ;; EUC-JP にする
  (require "tramp")
  (setq *tramp-default-fileio-encoding* *encoding-euc-jp*)
```

## *tramp-password-cache*

```text
non-nil (初期値) なら、入力したパスワードを覚えて、同じ相手から聞かれたときに
使います。覚えるのはメモリの中だけで、ファイルには保存しません。xyzzy を終了
すると消えます。

nil なら覚えません。確認コードなどの 1 回限りのものは、いつも覚えません。
```

## *tramp-password-cache-expiry*

```text
入力したパスワードを覚えておく秒数です。初期値は 7200 (2 時間) です。
nil なら、xyzzy を終了するまで覚えておきます。
```

## tramp-clear-password-cache

`tramp-clear-password-cache`

```text
覚えているパスワードをすべて忘れます。
```

## tramp-file-name-p

`tramp-file-name-p FILENAME`

```text
FILENAME がリモートのファイルの名前 (/ssh: /scp: /plink: /docker: で始まるもの)
なら t を、そうでなければ nil を返します。接続はしません。

例:
  (tramp-file-name-p "/ssh:h:/a")
  => t
```

## tramp-dissect-file-name

`tramp-dissect-file-name FILENAME`

```text
リモートのファイルの名前を、要素のリスト
(METHOD USER HOST PORT PATH SUDO-USER) に分けます。
リモートのファイルの名前でなければ nil を返します。接続はしません。

  METHOD    : "ssh" (/scp: も)、"plink"、"docker" のどれか
  USER      : ユーザー名。省略されていれば nil
  HOST      : ホスト名。"docker" ではコンテナの名前か ID
  PORT      : ポート番号。省略されていれば nil
  PATH      : リモートのパス
  SUDO-USER : |sudo: のユーザー名。|sudo: がなければ nil

例:
  (tramp-dissect-file-name "/ssh:me@h#22:/etc/hosts")
  => ("ssh" "me" "h" 22 "/etc/hosts" nil)
  (tramp-dissect-file-name "/ssh:me@h|sudo::/etc/hosts")
  => ("ssh" "me" "h" nil "/etc/hosts" "root")
  (tramp-dissect-file-name "C:/a")
  => nil
```

## tramp-make-file-name

`tramp-make-file-name VEC`

```text
tramp-dissect-file-name が返す形のリスト VEC から、リモートのファイルの名前を
作ります。

例:
  (tramp-make-file-name '("ssh" "me" "h" 22 "/etc/hosts" nil))
  => "/ssh:me@h#22:/etc/hosts"
```

## tramp-buffer-remote-file-name

`tramp-buffer-remote-file-name &optional BUFFER`

```text
BUFFER (省略時はカレントバッファ) がリモートのファイルのバッファなら、その名前
(/ssh:HOST:/PATH など) を返します。そうでなければ nil を返します。

リモートのファイルのバッファでは、get-buffer-file-name は作業用コピーの名前を
返します。
```

## tramp-revert-buffer

`tramp-revert-buffer`

```text
カレントバッファがリモートのファイルのバッファなら、リモートのファイルを
読み直します。そうでなければ、普通の revert-buffer と同じです。

tramp.l を読み込むと revert-buffer がこれを使うので、直接呼び出す必要は
ありません。
```

## tramp-cleanup-connections

`tramp-cleanup-connections`

```text
リモートのファイルを扱うための接続を、すべて閉じます。
開いているバッファはそのまま使えます。次に保存したり開いたりするときに、
自動でつなぎ直します。
```

## tramp-list-connections

`tramp-list-connections`

```text
リモートのファイルを扱うための接続の一覧を表示します。
一覧では、以下のキーが使えます。

  d k   : その行の接続を切断する
  g     : 一覧を更新する
  q     : 一覧を閉じる
  n SPC : 次の行
  p     : 前の行

切断しても、保存したり開いたりすれば自動でつなぎ直します。
```

## *tramp-filer-chunk-size*

```text
ファイラでローカルとリモートの間のコピーをするときに、1 回で送受信する
バイト数です。初期値は 786432 (768 KB) です。
```

## *tramp-filer-stop-on-error*

```text
ファイラでリモートの複数のファイルを操作しているときに、失敗したファイルが
あった場合の動作です。

  nil     : 飛ばして続け、最後に一覧を *Filer Errors* バッファに表示します
            (初期値)。
  non-nil : ローカルのファイルと同じように、1 つずつ確認します。
```

## *tramp-grep-confirm-size*

```text
リモートの Grep と Gresreg で、取り寄せるファイルの合計がこのバイト数を超えたら、
続けるかを確認します。初期値は 20971520 (20 MB) です。nil なら確認しません。

補足：
  xyzzy 0.2.2.300 から利用可能です。
```
