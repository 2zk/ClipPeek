#!/bin/bash
# ClipPeek.app を組み立てて署名する。
#   scripts/build-app.sh            ビルドして build/ClipPeek.app を作る
#   scripts/build-app.sh --install  さらに ~/Applications に置き換えて起動し直す
#   scripts/build-app.sh --dev      動作確認用の「ClipPeek Dev」を build/ に作り、裏で起動し直す
#   scripts/build-app.sh --dev-build 「ClipPeek Dev」を作るだけで、起動しない
#   scripts/build-app.sh --dev-stop 「ClipPeek Dev」を終了する
#
# ClipPeek Dev: 識別子が違うので、設定（UserDefaults）も macOS の許可も普段の ClipPeek と別になる。
# データと ~/Pictures なども build/dev-home に置く。普段の ClipPeek を止めずに並べて動かせる。
# 初期状態に戻すには、--dev-stop の後に build/dev-home を消し、defaults delete io.github.2zk.ClipPeek.dev を実行する
#
# 署名: 開発用の自己署名証明書（専用キーチェーン ~/Library/Keychains/clippeek-dev.keychain-db）が
# あればそれで署名する。署名が毎回同じなので、アクセシビリティなどの許可を出し直さずに済む。
# なければその場しのぎの署名（ad-hoc）になり、ビルドのたびに許可が外れる。
#
# アップデート（Sparkle）: 更新を確かめる公開鍵は CLIPPEEK_UPDATE_PUBLIC_KEY で渡す。渡さなければ、アプリは更新を確かめない。
# 版は CLIPPEEK_VERSION と CLIPPEEK_BUILD、更新情報の場所は CLIPPEEK_UPDATE_FEED で変えられる（更新の試験に使う）
#
# 配布版は scripts/release/build.sh で作る（署名する証明書を CLIPPEEK_SIGN_KEYCHAIN と CLIPPEEK_SIGN_IDENTITY で渡してくる）
set -euo pipefail
cd "$(dirname "$0")/.."

# 既定は release（最適化をかけ、開発用の --ocr-selftest などを入れない）。CONFIG=debug で debug ビルドにもできる
CONFIG="${CONFIG:-release}"
APP="build/ClipPeek.app"
INSTALL_DIR="$HOME/Applications"
KEYCHAIN="$HOME/Library/Keychains/clippeek-dev.keychain-db"
PASSFILE="$HOME/.config/clippeek-dev/keychain-password"
IDENTITY="${CLIPPEEK_SIGN_IDENTITY:-ClipPeek Dev}"
BUNDLE_ID="io.github.2zk.ClipPeek"
EXECUTABLE="ClipPeek"
# ターミナルのコマンド。大文字と小文字を区別しないディスクで本体とぶつからないよう、MacOS ではなく Helpers に置く
COMMAND="clippeek"
MODE="${1:-}"
case "$MODE" in
  ""|--install|--dev|--dev-build|--dev-stop) ;;
  *) echo "使い方: scripts/build-app.sh [--install | --dev | --dev-build | --dev-stop]" >&2; exit 2 ;;
esac

if [[ "$MODE" == --dev* ]]; then
  APP="build/ClipPeek Dev.app"
  BUNDLE_ID="io.github.2zk.ClipPeek.dev"
  # 名前を変えておくと、--install の pkill -x ClipPeek に巻き込まれない
  EXECUTABLE="ClipPeekDev"
  # 普段の clippeek のリンクに触れないよう、別の名前にする（TerminalCommand.swift と合わせる）
  COMMAND="clippeek-dev"
  DEV_HOME="$PWD/build/dev-home"
fi

# 名前がぴったり同じプロセスだけを終了し、保存を終えて終わる（ロックを放す）まで待つ
stop_process() {
  pkill -x "$1" 2>/dev/null || return 0
  for _ in {1..60}; do pgrep -x "$1" >/dev/null || return 0; sleep 0.1; done
  echo "$1 が終了しません" >&2
  return 1
}
stop_dev() { stop_process ClipPeekDev; }

if [[ "$MODE" == "--dev-stop" ]]; then
  stop_dev
  echo "ClipPeek Dev を終了しました"
  exit 0
fi

swift build -c "$CONFIG"
BIN="$(swift build -c "$CONFIG" --show-bin-path)/ClipPeek"

if [[ "$MODE" == --dev* ]]; then stop_dev; fi
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/$EXECUTABLE"
cp "$(dirname "$BIN")/ClipPeekCLI" "$APP/Contents/Helpers/$COMMAND"
cp Resources/Info.plist "$APP/Contents/Info.plist"
# アプリのアイコン（作り直すときは scripts/make-icon.sh）
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# アップデートに使う Sparkle と、その使用許諾
mkdir -p "$APP/Contents/Frameworks"
ditto "$(dirname "$BIN")/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
cp .build/artifacts/sparkle/Sparkle/LICENSE "$APP/Contents/Resources/Sparkle-LICENSE.txt"
# 対応するのは Apple シリコンだけなので、Intel 用の部分は外す（署名の前に行う）
while IFS= read -r -d '' file; do
  if [[ "$(lipo -archs "$file" 2>/dev/null)" == *" "* ]]; then lipo "$file" -thin arm64 -output "$file"; fi
done < <(find "$APP/Contents/Frameworks" -type f -perm +111 -print0)
PLIST="$APP/Contents/Info.plist"
plutil -replace CFBundleVersion -string "${CLIPPEEK_BUILD:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}" "$PLIST"
if [[ -n "${CLIPPEEK_VERSION:-}" ]]; then plutil -replace CFBundleShortVersionString -string "$CLIPPEEK_VERSION" "$PLIST"; fi
if [[ -n "${CLIPPEEK_UPDATE_PUBLIC_KEY:-}" ]]; then plutil -replace SUPublicEDKey -string "$CLIPPEEK_UPDATE_PUBLIC_KEY" "$PLIST"; fi
if [[ -n "${CLIPPEEK_UPDATE_FEED:-}" ]]; then
  plutil -replace SUFeedURL -string "$CLIPPEEK_UPDATE_FEED" "$PLIST"
  # この Mac の中のサーバーで試すとき（http）は、macOS にも許してもらう
  if [[ "$CLIPPEEK_UPDATE_FEED" == http://127.0.0.1:* ]]; then plutil -replace NSAppTransportSecurity -json '{"NSAllowsLocalNetworking":true}' "$PLIST"; fi
elif [[ "$MODE" == --dev* ]]; then
  # 動作確認用のアプリが、配布版に置き換わらないようにする
  plutil -remove SUFeedURL "$PLIST"
fi
if [[ "$MODE" == --dev* ]]; then
  plutil -replace CFBundleIdentifier -string "$BUNDLE_ID" "$PLIST"
  plutil -replace CFBundleExecutable -string "$EXECUTABLE" "$PLIST"
  plutil -replace CFBundleName -string "ClipPeek Dev" "$PLIST"
  plutil -replace CFBundleDisplayName -string "ClipPeek Dev" "$PLIST"
  # どの開き方でも、データが普段の場所に行かないようにする
  plutil -replace LSEnvironment -json '{}' "$PLIST"
  plutil -replace LSEnvironment.CFFIXED_USER_HOME -string "$DEV_HOME" "$PLIST"
fi

if [[ -n "${CLIPPEEK_SIGN_KEYCHAIN:-}" ]]; then
  # 渡されたキーチェーンの証明書で署名する。使えなければ止まる（ほかの署名には切り替えない）
  SIGN=(codesign --force --timestamp=none --sign "$IDENTITY" --keychain "$CLIPPEEK_SIGN_KEYCHAIN")
elif [[ -f "$KEYCHAIN" && -f "$PASSFILE" ]]; then
  security unlock-keychain -p "$(cat "$PASSFILE")" "$KEYCHAIN"
  SIGN=(codesign --force --timestamp=none --sign "$IDENTITY" --keychain "$KEYCHAIN")
else
  echo "注意: 開発用の証明書がないため ad-hoc 署名にします（ビルドのたびに許可が外れます）" >&2
  SIGN=(codesign --force --timestamp=none --sign -)
fi
# 内側から順に署名する。Sparkle の部品も同じ証明書にそろえないと、更新が動かない
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework/Versions/Current"
for part in Autoupdate XPCServices/Downloader.xpc XPCServices/Installer.xpc Updater.app ""; do
  "${SIGN[@]}" --preserve-metadata=identifier,entitlements,flags "$(cd "$SPARKLE" && pwd -P)/$part"
done
"${SIGN[@]}" --options runtime --identifier "$BUNDLE_ID.cli" "$APP/Contents/Helpers/$COMMAND"
# Hardened Runtime を有効にする。自己署名では Sparkle と同じ開発者だと示せないので、その確認だけを外す（entitlements）
"${SIGN[@]}" --options runtime --entitlements Resources/ClipPeek.entitlements --identifier "$BUNDLE_ID" "$APP"
codesign --verify --deep --strict "$APP"
codesign -dr- "$APP" 2>&1 | grep designated || true

if [[ "$MODE" == "--install" ]]; then
  # 動いているまま置き換えない（終わらなければ、ここで止まる）
  stop_process ClipPeek
  mkdir -p "$INSTALL_DIR"
  rm -rf "$INSTALL_DIR/ClipPeek.app"
  ditto "$APP" "$INSTALL_DIR/ClipPeek.app"
  open "$INSTALL_DIR/ClipPeek.app"
  echo "起動しました: $INSTALL_DIR/ClipPeek.app"
fi

if [[ "$MODE" == "--dev" ]]; then
  mkdir -p "$DEV_HOME/Library/Application Support" "$DEV_HOME/Pictures"
  # 初めてのときだけ設定を用意する: 初回の案内・ログイン項目・アップデートの確認を出さず、
  # 普段の ClipPeek と重なるショートカットは外し、普段のコピーを記録しないよう一時停止で始める
  if ! defaults read "$BUNDLE_ID" settings.v1 >/dev/null 2>&1; then
    SEED='{"didOnboard":true,"launchAtLogin":false,"autoCheckUpdates":false,"shortcuts":{"assigned":{},"removed":["panel"]}}'
    defaults write "$BUNDLE_ID" settings.v1 -data "$(printf '%s' "$SEED" | xxd -p | tr -d '\n')"
    defaults write "$BUNDLE_ID" recordingPause indefinite
  fi
  open -g "$APP"
  echo "起動しました: $PWD/${APP}（データ: ${DEV_HOME}）"
fi
