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
   https://raw.githubusercontent.com/mtakemi/xyzzy-extensions/HEAD/packages.l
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

`packages.l` は NetInstaller が読むパッケージの一覧です。UTF-8 で保存します。

- 新しい版を出すときは、`version`、`time`、`changes` を書き換え、`file` と `src` の版も合わせます。`time` は `(get-universal-time)` の値で、これが増えると「更新あり」と判定されます。
- ファイルを増やしたときは、`packages.l` の `install-files` に加えます。コンパイルするものは、そのフォルダの `ni-install.l` にも加えます。
- `sha256` は手で書きません。次の手順で作ります。

配布する zip は、GitHub が自動で作るものではなく、`make-packages.bat` で作ったものを使います（GitHub が作る zip は、内容が同じでもハッシュが変わることがあるため）。

1. `packages.l` を書き換え、`make-packages.bat` を実行します。`dist\名前-版.zip` ができ、`packages.l` の `sha256` が書き換わります。ファイルの内容が同じなら、いつ作っても同じ zip になります。

   ```bat
   set XYZZY=C:\src\xyzzy
   make-packages.bat
   ```

2. **先に** Release を作り、zip を添付します。タグは `名前-版`（例: `tramp-1.0.0`）で、`packages.l` の `src` の URL と合わせます。`packages.l` はまだ push しません。
3. zip をダウンロードできることを確かめてから、`packages.l` を push します。先に push すると、利用者には、まだない版が「更新あり」と表示されます。

公開した zip は差し替えないでください。ハッシュが合わなくなり、インストールできなくなります。直すときは版を上げます。

## ライセンス

[GNU General Public License](LICENSE) のバージョン 3、またはそれ以降（GPL-3.0-or-later）です。参考にした Emacs の [TRAMP](https://www.gnu.org/software/tramp/) と [Magit](https://magit.vc/) に合わせています。

Copyright (C) 2026 m.takemi
