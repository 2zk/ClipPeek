#!/bin/bash
# 配布版の ZIP・DMG と、それぞれの SHA-256 を作る。
#   CLIPPEEK_SIGN_KEYCHAIN=<証明書のあるキーチェーン> scripts/release/build.sh <X.Y.Z> [出力先（既定は dist）]
set -euo pipefail
cd "$(dirname "$0")/../.."
# shellcheck source=scripts/release/lib.sh
source scripts/release/lib.sh
[[ $# -ge 1 && $# -le 2 ]] || { echo "使い方: $0 <X.Y.Z> [出力先]" >&2; exit 2; }
VERSION="$1"
DIST="${2:-dist}"
check_version "$VERSION"
check_config
[[ -n "${CLIPPEEK_SIGN_KEYCHAIN:-}" ]] || die "CLIPPEEK_SIGN_KEYCHAIN に、証明書のあるキーチェーンを指定してください"
NAME="ClipPeek-$VERSION"
for file in "$DIST/$NAME".{zip,dmg}{,.sha256}; do [[ ! -e "$file" ]] || die "すでにあります。上書きしません: $file"; done

# ビルド番号は版と同じにする。Sparkle はこの値で新しいかを比べるので、実行した回数などに左右されないようにする
env -u CLIPPEEK_UPDATE_FEED CONFIG=release CLIPPEEK_SIGN_IDENTITY="$RELEASE_IDENTITY" CLIPPEEK_VERSION="$VERSION" CLIPPEEK_BUILD="$VERSION" \
  CLIPPEEK_UPDATE_PUBLIC_KEY="$RELEASE_UPDATE_PUBLIC_KEY" scripts/build-app.sh

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir "$WORK/dmg"
mv build/ClipPeek.app "$WORK/dmg/ClipPeek.app"
APP="$WORK/dmg/ClipPeek.app"
scripts/release/verify-app.sh "$APP" "$VERSION"

mkdir -p "$DIST"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$WORK/$NAME.zip"
ln -s /Applications "$WORK/dmg/Applications"
hdiutil create -quiet -volname "ClipPeek $VERSION" -srcfolder "$WORK/dmg" -format UDZO "$WORK/$NAME.dmg"
hdiutil verify -quiet "$WORK/$NAME.dmg"
# 配るものを展開し直しても、署名が壊れていないこと
mkdir "$WORK/unzipped"
ditto -x -k "$WORK/$NAME.zip" "$WORK/unzipped"
scripts/release/verify-app.sh "$WORK/unzipped/ClipPeek.app" "$VERSION"

for ext in zip dmg; do
  (cd "$WORK" && shasum -a 256 "$NAME.$ext" > "$NAME.$ext.sha256")
  mv "$WORK/$NAME.$ext" "$WORK/$NAME.$ext.sha256" "$DIST/"
done
echo "作りました: $DIST/$NAME.zip、$DIST/$NAME.dmg（Apple の公証は受けていません）"
