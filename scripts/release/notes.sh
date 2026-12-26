#!/bin/bash
# 手で書いたリリースノート（docs/releases/X.Y.Z.md）を確かめ、前の版との差分へのリンクを足して出す。
#   scripts/release/notes.sh <X.Y.Z> [ノートのフォルダ（既定は docs/releases）]
# アプリの更新の案内と GitHub のリリースに、そのまま出る。書き方は docs/RELEASING.md
set -euo pipefail
cd "$(dirname "$0")/../.."
# shellcheck source=scripts/release/lib.sh
source scripts/release/lib.sh
[[ $# -ge 1 && $# -le 2 ]] || { echo "使い方: $0 <X.Y.Z> [ノートのフォルダ]" >&2; exit 2; }
VERSION="$1"
FILE="${2:-docs/releases}/$VERSION.md"
check_version "$VERSION"
[[ -f "$FILE" ]] || die "リリースノートがありません: $FILE"
grep -q '[^[:space:]]' "$FILE" || die "リリースノートが空です: $FILE"
# 末尾の改行をそろえる（改行がないと、下のリンクが最後の箇条書きの続きになる）
printf '%s\n' "$(cat "$FILE")"

# この版より小さい版のうち、いちばん新しいもの（この版のタグは、まだなくてもよい）
PREVIOUS="$({ git tag --list 'v*'; echo "v$VERSION"; } | { grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' || true; } |
  sort -Vu | awk -v v="v$VERSION" '$0 == v { print p; exit } { p = $0 }')"
if [[ -n "$PREVIOUS" ]]; then
  printf '\n[すべての変更 / Full changelog](https://github.com/%s/compare/%s...v%s)\n' "$RELEASE_REPOSITORY" "$PREVIOUS" "$VERSION"
fi
