#!/bin/bash
# アプリ内のアップデートを、この Mac の中だけで試す（SPEC 11.7）。
#   scripts/test-update.sh            新しい版（99.0.0）と更新情報を作り、古い版の ClipPeek Dev を起動して待つ
#   scripts/test-update.sh --tampered 更新ファイルを署名の後で書き換える（入れるのを断るはず）
# 起動したら、設定の「アップデート」で「今すぐ確かめる…」を押す。Ctrl-C で終える。
# 鍵は使い捨てで、どこにも残さない。配布用の鍵は使わない
set -euo pipefail
cd "$(dirname "$0")/.."
PORT="${PORT:-18765}"
DIR="build/update-test"
APP="build/ClipPeek Dev.app"
export CLIPPEEK_UPDATE_FEED="http://127.0.0.1:$PORT/appcast.xml"

KEYS="$(xcrun swift - <<'SWIFT'
import CryptoKit
import Foundation
let key = Curve25519.Signing.PrivateKey()
print(key.publicKey.rawRepresentation.base64EncodedString(), key.rawRepresentation.base64EncodedString())
SWIFT
)"
export CLIPPEEK_UPDATE_PUBLIC_KEY="${KEYS% *}"

rm -rf "$DIR"
mkdir -p "$DIR"
CLIPPEEK_VERSION=99.0.0 CLIPPEEK_BUILD=999999 scripts/build-app.sh --dev-build
ditto -c -k --sequesterRsrc --keepParent "$APP" "$DIR/ClipPeek-99.0.0.zip"
# 配布するノート（docs/RELEASING.md の見本）と同じ形にして、更新の案内での見え方も確かめる
printf '## 変わったこと\n\n- 更新の試験\n\n## Changed\n\n- Update test\n\n[すべての変更 / Full changelog](https://github.com/2zk/ClipPeek/releases)\n' > "$DIR/ClipPeek-99.0.0.md"
# 展開したアプリの控えを ~/Library/Caches に残さないよう、別の場所をホームとして渡す
printf '%s' "${KEYS#* }" | CFFIXED_USER_HOME="$PWD/build/update-test-home" .build/artifacts/sparkle/Sparkle/bin/generate_appcast --ed-key-file - \
  --download-url-prefix "http://127.0.0.1:$PORT/" --release-notes-url-prefix "http://127.0.0.1:$PORT/" --maximum-deltas 0 "$DIR"
rm -rf build/update-test-home
if [[ "${1:-}" == "--tampered" ]]; then
  # 大きさを変えずに、最後の 1 バイトを反転する
  python3 -c 'import sys; f = open(sys.argv[1], "r+b"); f.seek(-1, 2); b = f.read(1)[0]; f.seek(-1, 2); f.write(bytes([b ^ 255]))' "$DIR/ClipPeek-99.0.0.zip"
fi

scripts/build-app.sh --dev
echo "更新情報: $CLIPPEEK_UPDATE_FEED"
exec python3 -m http.server "$PORT" --bind 127.0.0.1 --directory "$DIR"
