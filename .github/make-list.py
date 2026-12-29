#!/usr/bin/env python3
# Copyright (C) 2026 m.takemi
# SPDX-License-Identifier: GPL-3.0-or-later
"""拡張の Release を集めて、NetInstaller に登録する packages.l を作る。

    python3 .github/make-list.py --input DIR [--previous 前の packages.l]
    python3 .github/make-list.py --repositories

DIR/OWNER/REPO/ に、repositories.txt のリポジトリごとの Release のファイル (packages.l と
zip) と、タグの名前を書いた tag.txt を置いておく。zip のハッシュなどを確かめ、パッケージの
記述をそのまま集めて dist/packages.l に書く。Release の説明は dist/notes.md に書く。

--repositories は、repositories.txt のリポジトリの名前を出力するだけ。
"""
import argparse
import hashlib
import pathlib
import re
import sys
import zipfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
TOKEN = re.compile(r'\s+|;[^\n]*|(?P<open>\()|(?P<close>\))|(?P<dot>\.(?=\s))'
                   r'|"(?P<str>(?:[^"\\]|\\.)*)"|(?P<int>-?\d+)', re.S)


def fail(message):
    sys.exit(f"error: {message}")


def parse(text, where):
    """packages.l を読み、(値, 始まり, 終わり) のリストを返す。リストは tuple、文字列は str。"""
    stack, starts, pos = [[]], [], 0
    while pos < len(text):
        m = TOKEN.match(text, pos)
        if not m:
            fail(f"{where}: 読めない文字があります: {text[pos:pos + 20]!r}")
        start, pos = pos, m.end()
        if m.group("open"):
            stack.append([])
            starts.append(start)
        elif m.group("close"):
            if len(stack) == 1:
                fail(f"{where}: 閉じ括弧が多すぎます")
            done = tuple(stack.pop())
            stack[-1].append((done, starts.pop(), pos))
        elif m.group("str") is not None:
            stack[-1].append((re.sub(r"\\(.)", r"\1", m.group("str"), flags=re.S), start, pos))
        elif m.group("int"):
            stack[-1].append((int(m.group("int")), start, pos))
    if len(stack) != 1:
        fail(f"{where}: 括弧が閉じていません")
    return stack[0]


def plain(node):
    """parse の結果から、位置を除く。"""
    return tuple(plain(x[0]) for x in node) if isinstance(node, tuple) else node


def packages(text, where):
    """({項目: 値のタプル}, 元の記述) のリストと、packages の閉じ括弧の位置を返す。"""
    for entry, _, end in parse(text, where):
        if entry and entry[0][0] == "packages":
            result = []
            for app, start, stop in entry[1:]:
                items = plain(app)
                keys = [item[0] for item in items]
                if len(keys) != len(set(keys)):
                    fail(f"{where}: 同じ項目が 2 つあります")
                result.append(({item[0]: item[1:] for item in items}, text[start:stop]))
            return result, end - 1
    fail(f"{where}: packages がありません")


def value(app, key, where, kind=str):
    values = app.get(key, ())
    if len(values) != 1 or not isinstance(values[0], kind):
        fail(f"{where}: {key} がないか、正しくありません")
    return values[0]


def repositories():
    lines = (ROOT / "repositories.txt").read_text(encoding="utf-8").splitlines()
    repos = [line.strip() for line in lines if line.strip() and not line.startswith("#")]
    for repo in repos:
        if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9_][A-Za-z0-9._-]*", repo):
            fail(f"repositories.txt: {repo!r} は、所有者/名前 の形ではありません")
    if not repos or len(repos) != len(set(repos)):
        fail("repositories.txt: 空か、同じリポジトリが 2 つあります")
    return repos


def check_zip(app, path, where):
    """zip がハッシュと一致し、インストールするファイルがそろっていることを確かめる。"""
    if not path.is_file():
        fail(f"{where}: Release に {path.name} がありません")
    if hashlib.sha256(path.read_bytes()).hexdigest() != value(app, "sha256", where):
        fail(f"{where}: {path.name} の SHA-256 が packages.l と違います")
    with zipfile.ZipFile(path) as z:
        names = set(z.namelist())
    for name, *_ in app.get("install-files", ()):
        if name not in names:
            fail(f"{where}: {path.name} に {name} がありません")


def targets(app, where):
    """インストール先のファイルの名前を返す。"""
    if not app.get("install-files"):
        fail(f"{where}: install-files がありません")
    return [to + name.rsplit("/", 1)[-1] if to.endswith("/") else to
            for name, to in app["install-files"]]


def collect(folder):
    result, names, files = [], set(), {}
    for repo in repositories():
        base = folder / repo
        for name in ("packages.l", "tag.txt"):
            if not (base / name).is_file():
                fail(f"{repo}: {name} がありません")
        tag = (base / "tag.txt").read_text(encoding="utf-8").strip()
        if not re.fullmatch(r"[A-Za-z0-9._-]+", tag):
            fail(f"{repo}: タグの名前が正しくありません")
        apps, _ = packages((base / "packages.l").read_bytes().decode("utf-8"), repo)
        if not apps:
            fail(f"{repo}: パッケージがありません")
        for app, source in apps:
            name = value(app, "name", repo)
            where = f"{repo} の {name}"
            file = value(app, "file", where)
            value(app, "version", where)
            value(app, "time", where, int)
            if not re.fullmatch(r"[A-Za-z0-9_-]+", name) or not re.fullmatch(r"[A-Za-z0-9._-]+\.zip", file):
                fail(f"{where}: 名前に使えない文字があります")
            if value(app, "src", where) != f"https://github.com/{repo}/releases/download/{tag}/{file}":
                fail(f"{where}: src が、この Release の zip を指していません")
            check_zip(app, base / file, where)
            if name in names:
                fail(f"{where}: 同じ名前のパッケージが、ほかにもあります")
            names.add(name)
            for target in targets(app, where):
                other = files.setdefault(target.lower(), name)
                if other != name:
                    fail(f"{where}: インストール先の {target} が {other} と重なっています")
            result.append((app, source, repo, tag))
    return result


def check_previous(entries, path):
    """公開中の一覧より古いものを載せたり、更新と判定されない変更をしたりしないようにする。"""
    old = {value(app, "name", "公開中の一覧"): app
           for app, _ in packages(path.read_bytes().decode("utf-8"), "公開中の一覧")[0]}
    changed = False
    for app, *_ in entries:
        name = app["name"][0]
        before = old.pop(name, None)
        if before is None:
            print(f"追加: {name} {app['version'][0]}")
            changed = True
        elif before["sha256"] != app["sha256"]:
            if app["time"][0] <= before["time"][0] or app["version"] == before["version"]:
                fail(f"{name}: 内容が公開中のものと違うのに、version か time が新しくなっていません")
            print(f"更新: {name} {before['version'][0]} -> {app['version'][0]}")
            changed = True
        elif app["time"] != before["time"] or app["version"] != before["version"]:
            fail(f"{name}: 内容が公開中のものと同じなのに、version か time が違います")
    for name in old:
        print(f"削除: {name}")
        changed = True
    if not changed:
        print("公開中の一覧から変わったものはありません")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--repositories", action="store_true")
    parser.add_argument("--input", type=pathlib.Path)
    parser.add_argument("--previous", type=pathlib.Path)
    args = parser.parse_args()
    if args.repositories:
        print("\n".join(repositories()))
        return
    if not args.input:
        parser.error("--input を指定してください")
    text = (ROOT / "packages.l").read_bytes().decode("utf-8")
    listed, end = packages(text, "packages.l")
    if listed:
        fail("packages.l: 拡張の情報は CI が入れるので、書かないでください")
    entries = collect(args.input)
    if args.previous:
        check_previous(entries, args.previous)
    dist = ROOT / "dist"
    dist.mkdir(exist_ok=True)
    result = text[:end] + "".join(f"\n {source}" for _, source, _, _ in entries) + text[end:]
    if len(packages(result, "作った一覧")[0]) != len(entries):
        fail("作った一覧を読み直せません")
    (dist / "packages.l").write_bytes(result.encode("utf-8"))
    notes = ["| 拡張 | 版 |", "|---|---|"]
    for app, _, repo, tag in entries:
        name, version = app["name"][0], app["version"][0]
        notes.append(f"| {name} | [{version}](https://github.com/{repo}/releases/tag/{tag}) |")
        print(f"{name} {version} ({repo} {tag})")
    (dist / "notes.md").write_bytes(("\n".join(notes) + "\n").encode("utf-8"))


main()
