# shellcheck shell=bash
# 配布用のスクリプトの共通部分。読み込む前に、リポジトリの一番上へ cd しておく

# 試験（scripts/release/test.sh）では、使い捨ての証明書と鍵を書いた別の設定を渡す
# shellcheck source=scripts/release/config.sh
source "${CLIPPEEK_RELEASE_CONFIG:-scripts/release/config.sh}"

die() { echo "エラー: $*" >&2; exit 1; }

check_version() {
  [[ "$1" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] || die "版は X.Y.Z の形で指定してください: $1"
}

check_config() {
  [[ "$RELEASE_CERT_SHA256" =~ ^[0-9a-f]{64}$ ]] || die "scripts/release/config.sh に、配布用の証明書の SHA-256（小文字の 16 進数 64 桁）がありません"
  [[ "$(printf '%s' "$RELEASE_UPDATE_PUBLIC_KEY" | base64 --decode 2>/dev/null | wc -c | tr -d ' ')" == 32 ]] ||
    die "scripts/release/config.sh に、更新ファイルを確かめる公開鍵（32 バイト）がありません"
}

# PEM の証明書を標準入力から読み、DER 形式の SHA-256 を出す
cert_sha256() { /usr/bin/openssl x509 -outform der | shasum -a 256 | cut -d' ' -f1; }

# shellcheck disable=SC2034 # appcast.sh で使う
SPARKLE_BIN=".build/artifacts/sparkle/Sparkle/bin"
