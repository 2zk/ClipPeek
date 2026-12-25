#!/bin/bash
# Homebrew の Cask を標準出力に書く。
#   scripts/release/cask.sh <X.Y.Z> <ZIP の SHA-256>
set -euo pipefail
cd "$(dirname "$0")/../.."
# shellcheck source=scripts/release/lib.sh
source scripts/release/lib.sh
[[ $# -eq 2 ]] || { echo "使い方: $0 <X.Y.Z> <SHA-256>" >&2; exit 2; }
check_version "$1"
[[ "$2" =~ ^[0-9a-f]{64}$ ]] || die "SHA-256 は小文字の 16 進数 64 桁で指定してください"
cat <<CASK
cask "clippeek" do
  version "$1"
  sha256 "$2"

  url "https://github.com/$RELEASE_REPOSITORY/releases/download/v#{version}/ClipPeek-#{version}.zip"
  name "ClipPeek"
  desc "Clipboard history, snippets and screenshots in the menu bar"
  homepage "https://github.com/$RELEASE_REPOSITORY"

  auto_updates true
  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "ClipPeek.app"

  zap trash: [
    "~/Library/Application Support/ClipPeek",
    "~/Library/Caches/io.github.2zk.ClipPeek",
    "~/Library/HTTPStorages/io.github.2zk.ClipPeek",
    "~/Library/Preferences/io.github.2zk.ClipPeek.plist",
  ]

  caveats <<~EOS
    ClipPeek is signed with a self-signed certificate and has not been notarized by Apple.
    If macOS blocks the first launch:
      1. Try to open ClipPeek once.
      2. Open System Settings > Privacy & Security.
      3. Scroll to Security and click Open Anyway for ClipPeek.
  EOS
end
CASK
