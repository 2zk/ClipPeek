#!/bin/bash
# 更新情報（appcast.xml）を作り、アプリに埋め込んだ公開鍵で確かめられるかを調べる。
#   SPARKLE_ED_PRIVATE_KEY=… scripts/release/appcast.sh <X.Y.Z> [出力先（既定は dist）]
# 出力先に ClipPeek-X.Y.Z.zip と、リリースノートの ClipPeek-X.Y.Z.md が要る（ノートには Sparkle の署名の注意書きが足される）
set -euo pipefail
cd "$(dirname "$0")/../.."
# shellcheck source=scripts/release/lib.sh
source scripts/release/lib.sh
[[ $# -ge 1 && $# -le 2 ]] || { echo "使い方: $0 <X.Y.Z> [出力先]" >&2; exit 2; }
VERSION="$1"
DIST="${2:-dist}"
check_version "$VERSION"
check_config
[[ -n "${SPARKLE_ED_PRIVATE_KEY:-}" ]] || die "SPARKLE_ED_PRIVATE_KEY が要ります"
NAME="ClipPeek-$VERSION"
for file in "$DIST/$NAME.zip" "$DIST/$NAME.md"; do [[ -s "$file" ]] || die "ありません: $file"; done
[[ ! -e "$DIST/appcast.xml" ]] || die "すでにあります。上書きしません: $DIST/appcast.xml"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
cp "$DIST/$NAME.zip" "$DIST/$NAME.md" "$WORK/"
URL="https://github.com/$RELEASE_REPOSITORY/releases/download/v$VERSION/"
# 展開したアプリの控えを ~/Library/Caches に残さないよう、一時フォルダをホームとして渡す
mkdir "$WORK/home" "$WORK/files"
mv "$WORK/$NAME.zip" "$WORK/$NAME.md" "$WORK/files/"
printf '%s' "$SPARKLE_ED_PRIVATE_KEY" | CFFIXED_USER_HOME="$WORK/home" "$SPARKLE_BIN/generate_appcast" --ed-key-file - \
  --download-url-prefix "$URL" --release-notes-url-prefix "$URL" \
  --link "https://github.com/$RELEASE_REPOSITORY/releases/tag/v$VERSION" --maximum-deltas 0 "$WORK/files"

# 秘密鍵ではなく公開鍵で確かめる。鍵の組が違うと、利用者の側でだけ更新が断られるため
xcrun swift scripts/release/verify-appcast.swift "$WORK/files/appcast.xml" "$WORK/files" "$URL" "$VERSION" "$RELEASE_UPDATE_PUBLIC_KEY"
printf '%s' "$SPARKLE_ED_PRIVATE_KEY" | "$SPARKLE_BIN/sign_update" --verify --ed-key-file - "$WORK/files/appcast.xml"

mv "$WORK/files/$NAME.md" "$WORK/files/appcast.xml" "$DIST/"
echo "作りました: $DIST/appcast.xml"
