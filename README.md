# xyzzy の拡張

xyzzy の派生版 [mtakemi/xyzzy](https://github.com/mtakemi/xyzzy)（0.2.2.300 以降）で使う拡張です。派生版は、[xyzzy-022/xyzzy](https://github.com/xyzzy-022/xyzzy) の 0.2.2.253 をもとに、64 ビット対応や、リモートのファイルを扱う拡張への対応などを加えたものです。[ダウンロード](https://github.com/mtakemi/xyzzy/releases)してお使いください。オリジナルの 0.2.2.235 では動きません。

| フォルダ | 内容 |
|---|---|
| [tramp](tramp/README.md) | ssh、PuTTY の plink、Docker でつながる場所のファイルを、ローカルと同じように編集する |
| [xygit](xygit/README.md) | xyzzy で Git を操作する画面。Emacs の [Magit](https://magit.vc/) を参考にしたもの（リモートと WSL のリポジトリでは tramp も必要） |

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

`tramp` と `xygit` のフォルダを、xyzzy の `site-lisp` フォルダにコピーし、`.xyzzy` に次のように書きます。

```lisp
(load-library "tramp/tramp-init")

(load-library "xygit/xygit")
(global-set-key '(#\C-x #\g) 'xygit-status)
```

片方だけを使うなら、使わないほうのフォルダと行は要りません。`tramp-init` は、`xygit` や `*tramp-…*` の設定より前に書いてください。

## テスト

`XYZZY` に xyzzy のリポジトリ（ビルド済み）の場所を設定して、`run-tests.bat` を実行します。引数でテストのファイルを指定することもできます。

```bat
set XYZZY=C:\src\xyzzy
run-tests.bat
run-tests.bat tramp\tests\tramp-grep-tests.l
```

## 公開するとき

`v1`、`v2` のようなタグを push すると、GitHub Actions（[release.yml](.github/workflows/release.yml)）が、配布する zip と `packages.l` を作り、Release の下書きに付けます。Release に付く `packages.l` は、このリポジトリのものに zip の URL と SHA-256 を加えたものです。

1. `packages.l` で、変えたパッケージの `version`、`time`、`changes` を書き換えて push します。`time` は `(get-universal-time)` の値で、これが増えると「更新あり」と判定されます。変えていないパッケージは、そのままにします。
2. タグを付けて push します。タグは Release の番号で、パッケージの版とは別です。

   ```
   git tag -a v1 -m "v1"
   git push origin v1
   ```

3. できた下書きの内容を確かめて、GitHub の画面で公開します。zip と `packages.l` は同時に公開されます。

- 内容を変えたのに版を上げ忘れると、CI が失敗します（公開中の Release と比べます）。
- ファイルを増やしたときは、`packages.l` の `install-files` に加えます。コンパイルするものは、そのフォルダの `ni-install.l` にも加えます。
- 公開した Release のファイルは差し替えないでください。直すときは、版を上げて新しい Release を作ります。
- 「プレリリース」にすると、利用者が登録した URL には反映されません。
- `packages.l` は UTF-8 で保存します。

zip を作るところだけを手元で試すこともできます。`dist` にできます。

```
docker run --rm -v "${PWD}:/w" -w /w python:3-slim python .github/make-release.py --tag v1 --repo mtakemi/xyzzy-extensions
```

zip と `packages.l` には、このリポジトリの CI で作ったことの証明（artifact attestation）を付けます。[GitHub CLI](https://cli.github.com/) で確かめられます。NetInstaller が確かめるのは SHA-256 だけです。

```
gh attestation verify tramp-1.0.0.zip --repo mtakemi/xyzzy-extensions
```

## ライセンス

[GNU General Public License](LICENSE) のバージョン 3、またはそれ以降（GPL-3.0-or-later）です。参考にした Emacs の [TRAMP](https://www.gnu.org/software/tramp/) と [Magit](https://magit.vc/) に合わせています。

Copyright (C) 2026 m.takemi
