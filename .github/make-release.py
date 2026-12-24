#!/usr/bin/env python3
# Copyright (C) 2026 m.takemi
# SPDX-License-Identifier: GPL-3.0-or-later
"""NetInstaller で配布する zip と、その SHA-256 を書いた packages.l を作る。

    python3 .github/make-release.py --tag v1 --repo OWNER/REPO [--previous 前の packages.l]

リポジトリの packages.l のパッケージごとに、install-files に書いたファイルを入れた
NAME-VERSION.zip を dist/ に作る。dist/packages.l は、packages.l に file、src、sha256 を
加えたもの。zip は無圧縮で、日時は packages.l の time にする。ファイルの内容が同じなら、
いつ作っても同じ zip (同じハッシュ) になる。
"""
import argparse
import datetime
import hashlib
import io
import pathlib
import re
import sys
import zipfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
TOKEN = re.compile(r'\s+|;[^\n]*|(?P<open>\()|(?P<close>\))|(?P<dot>\.(?=\s))'
                   r'|"(?P<str>(?:[^"\\]|\\.)*)"|(?P<int>-?\d+)', re.S)
JST = datetime.timezone(datetime.timedelta(hours=9))


def fail(message):
    sys.exit(f"error: {message}")


def parse(text):
    """packages.l を読み、(値, 終わりの位置) のリストを返す。リストは tuple、文字列は str。"""
    stack, pos = [[]], 0
    while pos < len(text):
        m = TOKEN.match(text, pos)
        if not m:
            fail(f"packages.l: 読めない文字があります: {text[pos:pos + 20]!r}")
        pos = m.end()
        if m.group("open"):
            stack.append([])
        elif m.group("close"):
            if len(stack) == 1:
                fail("packages.l: 閉じ括弧が多すぎます")
            done = tuple(stack.pop())
            stack[-1].append((done, pos))
        elif m.group("str") is not None:
            stack[-1].append((re.sub(r"\\(.)", r"\1", m.group("str"), flags=re.S), pos))
        elif m.group("int"):
            stack[-1].append((int(m.group("int")), pos))
    if len(stack) != 1:
        fail("packages.l: 括弧が閉じていません")
    return stack[0]


def packages(text):
    """パッケージごとに、{項目: (値のリスト, 項目の終わりの位置)} を返す。"""
    for entry, _ in parse(text):
        if entry and entry[0][0] == "packages":
            return [{item[0][0]: ([v for v, _ in item[1:]], end) for item, end in app}
                    for app, _ in entry[1:]]
    fail("packages.l: packages がありません")


def value(app, key):
    if key not in app or len(app[key][0]) != 1:
        fail(f"packages.l: {key} がないか、正しくありません")
    return app[key][0][0]


def make_zip(app):
    date = (datetime.datetime(1900, 1, 1, tzinfo=datetime.timezone.utc)
            + datetime.timedelta(seconds=value(app, "time"))).astimezone(JST)
    out = io.BytesIO()
    with zipfile.ZipFile(out, "w", zipfile.ZIP_STORED) as z:
        for pair in app["install-files"][0]:
            name = pair[0][0]
            path = ROOT / name
            if not re.fullmatch(r"[A-Za-z0-9_-][A-Za-z0-9._-]*(/[A-Za-z0-9_-][A-Za-z0-9._-]*)*", name) \
                    or not path.is_file() or path.is_symlink():
                fail(f"install-files の {name} がないか、正しくありません")
            info = zipfile.ZipInfo(name, date.timetuple()[:6])
            info.create_system = 0      # 作る OS で変わらないようにする
            z.writestr(info, path.read_bytes())
    return out.getvalue()


def check_listed(apps):
    """install-files に書き忘れた .l がないことを確かめる。"""
    listed = {pair[0][0] for app in apps for pair in app["install-files"][0]}
    for folder in sorted({name.split("/")[0] for name in listed if "/" in name}):
        for path in sorted((ROOT / folder).glob("*.l")):
            name = f"{folder}/{path.name}"
            if name not in listed and not name.endswith("-tests.l"):
                fail(f"{name} が install-files にありません")


def check_previous(app, digest, previous):
    """内容を変えたのに、版と time を上げ忘れていないことを確かめる。"""
    name = value(app, "name")
    for old in previous:
        if value(old, "name") != name or value(old, "sha256") == digest:
            continue
        if value(app, "version") == value(old, "version") or value(app, "time") <= value(old, "time"):
            fail(f"{name}: 内容が前の Release と違います。version と time を上げてください")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--tag", required=True)
    parser.add_argument("--repo", required=True)
    parser.add_argument("--previous", type=pathlib.Path)
    args = parser.parse_args()
    if not re.fullmatch(r"[A-Za-z0-9._-]+", args.tag) or not re.fullmatch(r"[\w.-]+/[\w.-]+", args.repo):
        fail("tag か repo が正しくありません")
    text = (ROOT / "packages.l").read_bytes().decode("utf-8")
    apps = packages(text)
    previous = packages(args.previous.read_bytes().decode("utf-8")) if args.previous else []
    check_listed(apps)
    dist = ROOT / "dist"
    dist.mkdir(exist_ok=True)
    result = text
    for app in reversed(apps):          # 位置がずれないように、後ろから書き込む
        name, version = value(app, "name"), value(app, "version")
        if not re.fullmatch(r"[A-Za-z0-9_-]+", name) or not re.fullmatch(r"[A-Za-z0-9._-]+", version):
            fail(f"{name} {version}: 名前か版に使えない文字があります")
        if {"file", "src", "sha256"} & app.keys():
            fail(f"{name}: file、src、sha256 は、このスクリプトが書くので消してください")
        data = make_zip(app)
        digest = hashlib.sha256(data).hexdigest()
        check_previous(app, digest, previous)
        file = f"{name}-{version}.zip"
        (dist / file).write_bytes(data)
        end = app["time"][1]
        result = (result[:end]
                  + f'\n  ("file" . "{file}")'
                  + f'\n  ("src" . "https://github.com/{args.repo}/releases/download/{args.tag}/{file}")'
                  + f'\n  ("sha256" . "{digest}")'
                  + result[end:])
        print(f"{digest}  {file}")
    (dist / "packages.l").write_bytes(result.encode("utf-8"))


main()
