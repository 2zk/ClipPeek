#!/bin/bash
# 配布の全工程を、使い捨ての証明書と鍵で試す。配布用の証明書や鍵は使わず、どこにも公開しない。
#   scripts/release/test.sh          正しく作れることと、証明書・鍵・中身が違うときに止まることを確かめる
#   scripts/release/test.sh --brew   さらに、Homebrew の Cask の書き方を調べる（検査に使う部品が Homebrew の中に入る）
set -euo pipefail
[[ $# -eq 0 || "$*" == --brew ]] || { echo "使い方: $0 [--brew]" >&2; exit 2; }
cd "$(dirname "$0")/../.."
# ロケールによって bash の動きが変わるので、GitHub Actions やターミナルと同じ UTF-8 にそろえる
export LC_ALL=en_US.UTF-8
VERSION=99.0.0
WORK="$(mktemp -d)"
TAP=""
cleanup() {
  hdiutil detach -quiet "$WORK/mount" >/dev/null 2>&1 || true
  [[ -z "$TAP" ]] || brew untap "$TAP" >/dev/null 2>&1 || true
  for keychain in "$WORK"/*.keychain-db; do [[ ! -e "$keychain" ]] || security delete-keychain "$keychain" || true; done
  rm -rf "$WORK"
}
trap cleanup EXIT
DIST="$WORK/dist"

step() { echo; echo "== $*"; }
# 失敗するはずの操作。通ってしまったり、別の理由で失敗したりしたら止まる
must_fail() {
  local expected="$1" output
  shift
  if output="$("$@" 2>&1)"; then echo "止まるはずなのに通りました: $*" >&2; exit 1; fi
  [[ "$output" == *"$expected"* ]] || { printf '別の理由で止まりました（期待: %s）\n%s\n' "$expected" "$output" >&2; exit 1; }
  echo "止まりました: $expected"
}
new_keys() {
  xcrun swift - <<'SWIFT'
import CryptoKit
import Foundation
let key = Curve25519.Signing.PrivateKey()
print(key.publicKey.rawRepresentation.base64EncodedString(), key.rawRepresentation.base64EncodedString())
SWIFT
}
write_config() { # <ファイル> <証明書の SHA-256> <公開鍵>
  printf 'RELEASE_REPOSITORY="2zk/ClipPeek"\nRELEASE_IDENTITY="ClipPeek Code Signing"\nRELEASE_CERT_SHA256="%s"\nRELEASE_UPDATE_PUBLIC_KEY="%s"\n' "$2" "$3" > "$1"
}

step "スクリプトの書き方を確かめる"
# macOS の bash は、UTF-8 のロケールで「$変数」の直後の日本語を変数名の一部と読む。${変数} と囲む
# shellcheck disable=SC2016
if LC_ALL=C grep -nE '\$([A-Za-z_][A-Za-z0-9_]*|[0-9])[^ -~[:space:]]' scripts/*.sh scripts/release/*.sh .github/workflows/*.yml; then
  echo "変数の直後に日本語があります。\${変数} と囲んでください" >&2
  exit 1
fi

step "タグを確かめる"
git init -q -b main "$WORK/repo"
git -C "$WORK/repo" -c user.name=test -c user.email=test@example.invalid commit -q --allow-empty -m 1
git -C "$WORK/repo" update-ref refs/remotes/origin/main HEAD
for tag in v1.9.0 v1.10.0 v2-memo; do git -C "$WORK/repo" tag "$tag"; done
check_tag() { GIT_DIR="$WORK/repo/.git" scripts/release/check-tag.sh "$1"; }
check_tag v1.10.0
must_fail "もっと新しいタグ" check_tag v1.9.0
must_fail "X.Y.Z の形" check_tag v2-memo
git -C "$WORK/repo" -c user.name=test -c user.email=test@example.invalid commit -q --allow-empty -m 2
git -C "$WORK/repo" tag v1.11.0
must_fail "main に入っていない" check_tag v1.11.0

step "使い捨ての証明書と鍵を作る"
SIGNING_CERT_PASSWORD="$(uuidgen)"
export SIGNING_CERT_PASSWORD
CERT_SHA="$(scripts/release/create-certificate.sh "$WORK/cert" | sed -n 's/^RELEASE_CERT_SHA256="\(.*\)"$/\1/p')"
SIGNING_CERT_P12_BASE64="$(base64 -i "$WORK/cert/ClipPeek-signing.p12")"
export SIGNING_CERT_P12_BASE64
KEYS="$(new_keys)"
OTHER_KEYS="$(new_keys)"
write_config "$WORK/config.sh" "$CERT_SHA" "${KEYS% *}"
write_config "$WORK/other-cert.sh" "$(printf '0%.0s' {1..64})" "${KEYS% *}"
export CLIPPEEK_RELEASE_CONFIG="$WORK/config.sh"

step "証明書を読み込む"
must_fail "配布に使う証明書と違います" env CLIPPEEK_RELEASE_CONFIG="$WORK/other-cert.sh" scripts/release/import-certificate.sh "$WORK/other.keychain-db"
export CLIPPEEK_SIGN_KEYCHAIN="$WORK/release.keychain-db"
scripts/release/import-certificate.sh "$CLIPPEEK_SIGN_KEYCHAIN"

step "ZIP と DMG を作る"
must_fail "X.Y.Z の形" scripts/release/build.sh v1.0 "$DIST"
scripts/release/build.sh "$VERSION" "$DIST"
(cd "$DIST" && shasum -a 256 -c "ClipPeek-$VERSION.zip.sha256" "ClipPeek-$VERSION.dmg.sha256")
must_fail "上書きしません" scripts/release/build.sh "$VERSION" "$DIST"

step "違うアプリを断る"
ditto -x -k "$DIST/ClipPeek-$VERSION.zip" "$WORK/app"
APP="$WORK/app/ClipPeek.app"
must_fail "配布用の証明書で署名されていません" env CLIPPEEK_RELEASE_CONFIG="$WORK/other-cert.sh" scripts/release/verify-app.sh "$APP" "$VERSION"
must_fail "CFBundleShortVersionString" scripts/release/verify-app.sh "$APP" 98.0.0
printf ' ' >> "$APP/Contents/Resources/Sparkle-LICENSE.txt"
must_fail "sealed resource" scripts/release/verify-app.sh "$APP" "$VERSION"

step "DMG の中身を確かめる"
mkdir "$WORK/mount"
hdiutil attach -quiet -nobrowse -readonly -mountpoint "$WORK/mount" "$DIST/ClipPeek-$VERSION.dmg"
result=0
[[ "$(readlink "$WORK/mount/Applications")" == /Applications ]] && scripts/release/verify-app.sh "$WORK/mount/ClipPeek.app" "$VERSION" || result=1
hdiutil detach -quiet "$WORK/mount"
[[ $result == 0 ]] || { echo "DMG の中身が違います" >&2; exit 1; }

step "更新情報を作る"
printf '# ClipPeek %s\n\n- 配布の試験\n' "$VERSION" > "$DIST/ClipPeek-$VERSION.md"
must_fail "署名を確かめられません" env SPARKLE_ED_PRIVATE_KEY="${OTHER_KEYS#* }" scripts/release/appcast.sh "$VERSION" "$DIST"
SPARKLE_ED_PRIVATE_KEY="${KEYS#* }" scripts/release/appcast.sh "$VERSION" "$DIST"
must_fail "署名を確かめられません" xcrun swift scripts/release/verify-appcast.swift "$DIST/appcast.xml" "$DIST" \
  "https://github.com/2zk/ClipPeek/releases/download/v$VERSION/" "$VERSION" "${OTHER_KEYS% *}"

step "Homebrew の Cask を作る"
SHA="$(cut -d' ' -f1 "$DIST/ClipPeek-$VERSION.zip.sha256")"
scripts/release/cask.sh "$VERSION" "$SHA" > "$WORK/clippeek.rb"
ruby -c "$WORK/clippeek.rb" >/dev/null
if [[ "${1:-}" == --brew ]]; then
  TAP="clippeek/release-test-$$"
  HOMEBREW_NO_AUTO_UPDATE=1 brew tap-new --no-git "$TAP" >/dev/null
  mkdir -p "$(brew --repository "$TAP")/Casks"
  cp "$WORK/clippeek.rb" "$(brew --repository "$TAP")/Casks/"
  HOMEBREW_NO_AUTO_UPDATE=1 brew style --cask "$TAP/clippeek"
else
  echo "Homebrew での書き方の検査は省きました（--brew で行う）"
fi

echo
echo "配布の試験: すべて成功"
