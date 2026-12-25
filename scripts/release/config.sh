# shellcheck shell=bash disable=SC2034
# 配布の設定。どれも公開してよい値で、秘密の値は書かない（作り方は docs/RELEASING.md）

RELEASE_REPOSITORY="2zk/ClipPeek"

# 配布版に署名する証明書の名前と、証明書そのもの（DER 形式）の SHA-256。
# macOS の許可は証明書に結び付くので、名前が同じでも別の証明書では配布しない
RELEASE_IDENTITY="ClipPeek Code Signing"
RELEASE_CERT_SHA256="81b4888e59f6fa52b37cb661ad187ffe5aa181f4275ba6bf77af7f51978579f0"

# 更新ファイルを確かめる公開鍵（Sparkle の EdDSA）。アプリに埋め込む
RELEASE_UPDATE_PUBLIC_KEY="r+zzg34Ou5e8EDS+tVmVX+hTzTf45jSnXSDV4yNfi6s="
