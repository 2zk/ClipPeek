#!/bin/bash
# 公開してよいタグかを確かめる。GitHub Actions で、公開の前に使う（タグと main の履歴をすべて取得しておく）。
#   scripts/release/check-tag.sh <vX.Y.Z>
set -euo pipefail
cd "$(dirname "$0")/../.."
# shellcheck source=scripts/release/lib.sh
source scripts/release/lib.sh
[[ $# -eq 1 ]] || { echo "使い方: $0 <vX.Y.Z>" >&2; exit 2; }
[[ "$1" == v* ]] || die "タグは vX.Y.Z の形にしてください: $1"
check_version "${1#v}"

# 古い版を後から公開すると「最新」が古い版に戻り、利用者に新しい版が届かなくなる
NEWEST="$(git tag --list 'v*' | { grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' || true; } | sort -V | tail -1)"
[[ "$NEWEST" == "$1" ]] || die "もっと新しいタグがあります。古い版は公開しません（${1}、いちばん新しいのは ${NEWEST:-なし}）"
git merge-base --is-ancestor "$1^{commit}" origin/main || die "main に入っていないコミットは公開しません: $1"
echo "タグを確かめました: $1"
