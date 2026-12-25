#!/bin/bash
# 配布用の証明書（p12）を新しいキーチェーンに読み込み、いつもの証明書かを確かめる。GitHub Actions で使う。
#   scripts/release/import-certificate.sh <作るキーチェーン>
# p12 は SIGNING_CERT_P12_BASE64、パスワードは SIGNING_CERT_PASSWORD で受け取り、表示しない
set -euo pipefail
cd "$(dirname "$0")/../.."
# shellcheck source=scripts/release/lib.sh
source scripts/release/lib.sh
[[ $# -eq 1 && "$1" == /* ]] || { echo "使い方: $0 <作るキーチェーンの絶対パス>" >&2; exit 2; }
KEYCHAIN="$1"
[[ ! -e "$KEYCHAIN" ]] || die "すでにあります: $KEYCHAIN"
[[ -n "${SIGNING_CERT_P12_BASE64:-}" && -n "${SIGNING_CERT_PASSWORD:-}" ]] ||
  die "SIGNING_CERT_P12_BASE64 と SIGNING_CERT_PASSWORD が要ります"
check_config

umask 077
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
printf '%s' "$SIGNING_CERT_P12_BASE64" | base64 --decode > "$WORK/signing.p12"
PASSWORD="$(uuidgen)"
security create-keychain -p "$PASSWORD" "$KEYCHAIN"
security set-keychain-settings -lut 3600 "$KEYCHAIN"
security unlock-keychain -p "$PASSWORD" "$KEYCHAIN"
security import "$WORK/signing.p12" -k "$KEYCHAIN" -P "$SIGNING_CERT_PASSWORD" -T /usr/bin/codesign >/dev/null
# 署名のたびに確認の画面が出ないようにする
security set-key-partition-list -S apple-tool:,apple: -s -k "$PASSWORD" "$KEYCHAIN" >/dev/null

ACTUAL="$(security find-certificate -c "$RELEASE_IDENTITY" -p "$KEYCHAIN" | cert_sha256)"
[[ "$ACTUAL" == "$RELEASE_CERT_SHA256" ]] ||
  die "配布に使う証明書と違います。このまま配布すると、利用者の macOS の許可が外れます（期待: ${RELEASE_CERT_SHA256}、実際: ${ACTUAL}）"

# macOS 26 の codesign は、検索の一覧にないキーチェーンの証明書を見つけられない。
# 利用者の Mac の一覧は変えたくないので、使い捨ての環境（GitHub Actions）でだけ加える
if [[ "${GITHUB_ACTIONS:-}" == true ]]; then
  keychains=("$KEYCHAIN")
  while IFS= read -r line; do
    [[ "$line" =~ \"(.+)\" ]] && keychains+=("${BASH_REMATCH[1]}")
  done < <(security list-keychains -d user)
  security list-keychains -d user -s "${keychains[@]}"
fi
echo "証明書を確かめました: $RELEASE_IDENTITY"
