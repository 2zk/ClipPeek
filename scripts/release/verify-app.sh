#!/bin/bash
# 配布するアプリの中身を確かめる。1 つでも違えば止まる。
#   scripts/release/verify-app.sh <ClipPeek.app> <X.Y.Z>
set -euo pipefail
[[ $# -eq 2 ]] || { echo "使い方: $0 <ClipPeek.app> <X.Y.Z>" >&2; exit 2; }
APP="$(cd "$1" && pwd)"
VERSION="$2"
cd "$(dirname "$0")/../.."
# shellcheck source=scripts/release/lib.sh
source scripts/release/lib.sh
check_version "$VERSION"
check_config

codesign --verify --deep --strict "$APP"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework/Versions/Current"
# Sparkle の部品も同じ証明書でないと、更新が動かない
for target in "$APP" "$APP/Contents/Helpers/clippeek" "$SPARKLE" "$SPARKLE"/{Autoupdate,Updater.app,XPCServices/Downloader.xpc,XPCServices/Installer.xpc}; do
  target="$(realpath "$target")"
  rm -f "$WORK"/cert*
  codesign -d --extract-certificates="$WORK/cert" "$target" 2>/dev/null || true
  [[ -f "$WORK/cert0" ]] || die "証明書で署名されていません: $target"
  [[ "$(shasum -a 256 "$WORK/cert0" | cut -d' ' -f1)" == "$RELEASE_CERT_SHA256" ]] || die "配布用の証明書で署名されていません: $target"
  [[ "$(codesign -dv "$target" 2>&1)" == *flags=*runtime* ]] || die "Hardened Runtime が有効になっていません: $target"
done
codesign -d --entitlements - --xml "$APP" 2>/dev/null > "$WORK/entitlements.plist"
[[ "$(plutil -convert json -o - "$WORK/entitlements.plist")" == '{"com.apple.security.cs.disable-library-validation":true}' ]] ||
  die "entitlements が Resources/ClipPeek.entitlements と違います"

expect() {
  local actual
  actual="$(plutil -extract "$1" raw -o - "$APP/Contents/Info.plist" 2>/dev/null || true)"
  [[ "$actual" == "$2" ]] || die "Info.plist の $1 が違います（期待: ${2}、実際: ${actual:-なし}）"
}
expect CFBundleIdentifier io.github.2zk.ClipPeek
expect CFBundleShortVersionString "$VERSION"
expect CFBundleVersion "$VERSION"
expect LSMinimumSystemVersion 14.0
expect SUFeedURL "https://github.com/$RELEASE_REPOSITORY/releases/latest/download/appcast.xml"
expect SUPublicEDKey "$RELEASE_UPDATE_PUBLIC_KEY"
expect SURequireSignedFeed true
expect SUVerifyUpdateBeforeExtraction true
# 試験や動作確認のための設定が残っていないこと
expect LSEnvironment ""
expect NSAppTransportSecurity ""

count=0
while IFS= read -r -d '' file; do
  archs="$(lipo -archs "$file" 2>/dev/null)" || continue
  [[ "$archs" == arm64 ]] || die "Apple シリコン以外の部分が入っています: ${file}（${archs}）"
  count=$((count + 1))
done < <(find "$APP/Contents" -type f -print0)
[[ $count -ge 7 ]] || die "実行ファイルが足りません（$count 個）"
echo "アプリを確かめました: $VERSION"
