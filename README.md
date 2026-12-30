# xyzzy の拡張

> **xyzzy の派生版 [mtakemi/xyzzy](https://github.com/mtakemi/xyzzy)（0.2.2.300 以降）が必要です。** オリジナルの 0.2.2.235 では動きません。派生版は[こちらからダウンロード](https://github.com/mtakemi/xyzzy/releases)できます。

xyzzy の派生版で使う拡張です。派生版は、[xyzzy-022/xyzzy](https://github.com/xyzzy-022/xyzzy) の 0.2.2.253 をもとに、64 ビット対応や、リモートのファイルを扱う拡張への対応などを加えたものです。

| 拡張 | 内容 |
|---|---|
| [tramp](https://github.com/mtakemi/xyzzy-tramp) | ssh、PuTTY の plink、Docker でつながる場所のファイルを、ローカルと同じように編集する |
| [xygit](https://github.com/mtakemi/xyzzy-xygit) | xyzzy で Git を操作する画面。Emacs の [Magit](https://magit.vc/) を参考にしたもの（リモートと WSL のリポジトリでは tramp も必要） |

このリポジトリにあるのは、NetInstaller に登録する一覧だけです。プログラムと使い方の説明は、それぞれの拡張のリポジトリにあります。

## 入れ方

### NetInstaller で入れる

xyzzy 0.2.2.300 以降に同梱の NetInstaller を使います。書庫 DLL は要りません。以前の NetInstaller が `site-lisp/ni` に残っていれば、先に削除してください（以前のものでは入れられません）。

1. `M-x netinstaller` を実行し、`a` で次の URL を登録します。

   ```
   https://github.com/mtakemi/xyzzy-extensions/releases/latest/download/packages.l
   ```

2. `tramp` と `xygit` に `Enter` でマークをつけ、`I` でインストールします。バイトコンパイルも自動で行います。`xygit` だけでも、手元のリポジトリなら使えます。リモートや WSL のリポジトリでも使うなら、`tramp` も選んでください（自動では入りません）。
3. `.xyzzy` に次のように書き、xyzzy を起動し直します。`tramp-init` と `xygit` は `(ni-autoload)` が読み込むので、`load-library` の行は要りません。設定は `(ni-autoload)` より後に書きます。

   ```lisp
   (ni-autoload)
   (global-set-key '(#\C-x #\g) 'xygit-status)
   ```

更新するときは、サイトの行で `r` を押してから、もう一度インストールします。手作業で `site-lisp` に置いたものがあるときは、上書きするかを確認されます。

### 手作業で入れる

[tramp](https://github.com/mtakemi/xyzzy-tramp) と [xygit](https://github.com/mtakemi/xyzzy-xygit) のリポジトリのファイルを、xyzzy の `site-lisp` の `tramp` フォルダと `xygit` フォルダにコピーし、`.xyzzy` に次のように書きます。

```lisp
(load-library "tramp/tramp-init")

(load-library "xygit/xygit")
(global-set-key '(#\C-x #\g) 'xygit-status)
```

片方だけを使うなら、使わないほうのフォルダと行は要りません。`tramp-init` は、`xygit` や `*tramp-…*` の設定より前に書いてください。

## 公開するとき

拡張は、それぞれのリポジトリで公開します。その版を利用者の NetInstaller に届けるには、続けてこのリポジトリで一覧を公開します。

1. 載せる版を、拡張のリポジトリの Release で先に公開します（下書きのままでは載りません）。
2. このリポジトリに、次の番号のタグを付けて push します。ファイルを変える必要はありません。

   ```
   git tag -a v4 -m "v4"
   git push origin v4
   ```

3. GitHub Actions（[release.yml](.github/workflows/release.yml)）が、[repositories.txt](repositories.txt) のリポジトリの最新の Release を集めて `packages.l` を作り、Release の下書きに付けます。
4. 下書きの版を確かめて、GitHub の画面で公開します。

- zip は、それぞれの拡張の Release から直接ダウンロードされます。一覧に載せた Release は、消したりファイルを差し替えたりしないでください。
- zip と `packages.l` が拡張のリポジトリの CI で作られたことと、zip の SHA-256 を確かめ、合わなければ失敗します。公開中の一覧より古い版になるときも失敗します。
- Actions の画面から手で実行すると、`packages.l` を作るところまでを試せます。
- 「プレリリース」にすると、利用者が登録した URL には反映されません。
- 拡張を増やすときは、`repositories.txt` と、この README の表に加えます。拡張のリポジトリには、[xyzzy-tramp](https://github.com/mtakemi/xyzzy-tramp) と同じ `release.yml` と `packages.l` が要ります。

`packages.l` には、このリポジトリの CI で作ったことの証明（artifact attestation）を付けます。[GitHub CLI](https://cli.github.com/) で確かめられます。NetInstaller が確かめるのは、zip の SHA-256 だけです。

```
gh attestation verify packages.l --repo mtakemi/xyzzy-extensions
```

## ライセンス

[GNU General Public License](LICENSE) のバージョン 3、またはそれ以降（GPL-3.0-or-later）です。参考にした Emacs の [TRAMP](https://www.gnu.org/software/tramp/) と [Magit](https://magit.vc/) に合わせています。

Copyright (C) 2026 m.takemi
