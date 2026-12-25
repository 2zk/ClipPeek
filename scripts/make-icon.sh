#!/bin/bash
# Resources/AppIcon.svg から Resources/AppIcon.icns を作る。
#   scripts/make-icon.sh
#
# 小さい大きさも縮小ではなく図形から描き直すため、Google Chrome を画面なしで使って
# 各大きさの PNG を作り、macOS の iconutil で .icns にまとめる。
# アイコンを変えたときだけ実行し、できた AppIcon.icns をコミットする（ビルドのたびには不要）。
set -euo pipefail
cd "$(dirname "$0")/.."

CHROME="${CHROME:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}"
SRC="Resources/AppIcon.svg"
OUT="Resources/AppIcon.icns"

if [[ ! -x "$CHROME" ]]; then
  echo "Google Chrome が見つかりません。CHROME=... で場所を指定してください" >&2
  exit 1
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
ICONSET="$WORK/AppIcon.iconset"
mkdir -p "$ICONSET"

# 透明な背景の上に、SVG を指定の大きさで描くページ
render() {
  local size="$1" dest="$2"
  local page="$WORK/icon-$size.html"
  {
    echo "<!doctype html><html><head><style>html,body{margin:0;background:transparent}div{width:${size}px;height:${size}px}</style></head><body><div>"
    cat "$SRC"
    echo "</div></body></html>"
  } > "$page"
  "$CHROME" --headless=new --disable-gpu --hide-scrollbars --force-device-scale-factor=1 \
    --default-background-color=00000000 --window-size="$size,$size" \
    --screenshot="$dest" "file://$page" >/dev/null 2>&1
}

# iconutil が求める名前と大きさ（@2x は 2 倍の画素）
for spec in 16:icon_16x16 32:icon_16x16@2x 32:icon_32x32 64:icon_32x32@2x \
            128:icon_128x128 256:icon_128x128@2x 256:icon_256x256 512:icon_256x256@2x \
            512:icon_512x512 1024:icon_512x512@2x; do
  render "${spec%%:*}" "$ICONSET/${spec#*:}.png"
done

iconutil -c icns "$ICONSET" -o "$OUT"
echo "作りました: $OUT"
