#!/bin/bash
# 配布版に署名する、自己署名の証明書を作る（最初の 1 回だけ。作り直すと、利用者は macOS の許可を出し直すことになる）。
#   scripts/release/create-certificate.sh <まだないフォルダ>
# フォルダに ClipPeek-signing.p12（証明書と秘密鍵）を作り、公開してよい SHA-256 だけを表示する。
# パスワードは、画面で尋ねる（SIGNING_CERT_PASSWORD があれば、それを使う）
set -euo pipefail
[[ $# -eq 1 ]] || { echo "使い方: $0 <まだないフォルダ>" >&2; exit 2; }
[[ ! -e "$1" ]] || { echo "すでにあります。上書きしません: $1" >&2; exit 1; }
mkdir -p "$(dirname "$1")"
OUT="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
cd "$(dirname "$0")/../.."
# shellcheck source=scripts/release/lib.sh
source scripts/release/lib.sh
case "$OUT/" in "$PWD"/*) die "リポジトリの外のフォルダを指定してください（秘密鍵を誤って公開しないため）" ;; esac

if [[ -z "${SIGNING_CERT_PASSWORD:-}" ]]; then
  read -rsp "p12 のパスワード（12 文字以上）: " SIGNING_CERT_PASSWORD; echo
  read -rsp "もう一度: " again; echo
  [[ "$SIGNING_CERT_PASSWORD" == "$again" ]] || die "パスワードが一致しません"
fi
[[ ${#SIGNING_CERT_PASSWORD} -ge 12 ]] || die "パスワードは 12 文字以上にしてください"
export SIGNING_CERT_PASSWORD

umask 077
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
cat > "$WORK/cert.conf" <<CONF
[req]
distinguished_name = name
x509_extensions = usage
prompt = no
[name]
CN = $RELEASE_IDENTITY
[usage]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
CONF
# macOS に読み込める形式で書き出すため、macOS に付属の openssl を使う。期限は 20 年
/usr/bin/openssl req -x509 -newkey rsa:3072 -sha256 -nodes -days 7300 \
  -config "$WORK/cert.conf" -keyout "$WORK/key.pem" -out "$WORK/cert.pem" 2>/dev/null
mkdir "$OUT"
/usr/bin/openssl pkcs12 -export -name "$RELEASE_IDENTITY" -inkey "$WORK/key.pem" -in "$WORK/cert.pem" \
  -out "$OUT/ClipPeek-signing.p12" -passout env:SIGNING_CERT_PASSWORD
echo "作りました: $OUT/ClipPeek-signing.p12"
echo "RELEASE_CERT_SHA256=\"$(cert_sha256 < "$WORK/cert.pem")\""
