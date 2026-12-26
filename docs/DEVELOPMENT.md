# 開発

仕様は [SPEC.md](../SPEC.md)、人手でしか確かめられない項目は [MANUAL_CHECKS.md](MANUAL_CHECKS.md) にあります。

## 必要なもの

- Apple シリコン搭載の Mac
- Xcode（Swift 6 のツールチェーン）

## 構成

| 場所 | 内容 |
| --- | --- |
| `Sources/ClipPeekCore` | 判定のロジック（履歴、検索、保存、貼り付けの流れなど）。試験はここを対象にする |
| `Sources/ClipPeek` | 画面と、macOS とのやり取り |
| `Sources/ClipPeekCLI` | ターミナルのコマンド `clippeek`。アプリの `Contents/Helpers` に入れる（ClipPeek Dev では `clippeek-dev`） |
| `Tests/ClipPeekCoreTests` | 試験 |
| `scripts` | アプリの組み立て、アップデートの試験、アイコンの作成 |
| `scripts/release` | 配布版の作成と検査。手順は [RELEASING.md](RELEASING.md) |
| `docs/releases` | 版ごとのリリースノート（0.10.0 から）。書き方は [RELEASING.md](RELEASING.md) |

## ビルドと起動

```bash
swift test                       # ロジックの試験
scripts/build-app.sh --install   # ~/Applications/ClipPeek.app に置いて起動し直す
scripts/build-app.sh --dev       # 動作確認用の「ClipPeek Dev」を build/ に作って起動する
scripts/build-app.sh --dev-stop  # ClipPeek Dev を終了する
scripts/test-update.sh           # アプリ内のアップデートを、この Mac の中だけで試す
scripts/release/test.sh          # 配布版を作る全工程を、使い捨ての証明書と鍵で試す
scripts/make-icon.sh             # アイコン（Resources/AppIcon.svg）を変えたときだけ。Google Chrome を使う
```

- `build-app.sh` は release で組み立てます（`CONFIG=debug scripts/build-app.sh` で debug にもできます）。
- ClipPeek Dev は、設定・データ・許可が普段の ClipPeek と別で、並べて動かせます。クリップボードだけは共通です。
- ClipPeek は 1 つだけ動きます。すでに動いているときに起動すると、知らせを出して終了します。

## 署名と許可

macOS の許可（アクセシビリティ、クリップボードの読み取り、画面収録）は、アプリの署名に結び付きます。
ビルドのたびに許可を出し直さずに済むよう、開発用の自己署名証明書で毎回同じ署名にしています。

- 証明書: 専用キーチェーン `~/Library/Keychains/clippeek-dev.keychain-db`（パスワードは `~/.config/clippeek-dev/keychain-password`）
- 証明書がない環境では ad-hoc 署名になり、ビルドのたびに許可が外れます

Hardened Runtime を有効にして署名します。自己署名では、同梱する Sparkle と同じ開発者だと macOS に示せないので、
その確認だけを `Resources/ClipPeek.entitlements` で外しています。

## アップデート

アプリ内の更新には [Sparkle](https://sparkle-project.org) を使います（ほかに依存するライブラリはありません）。
版は `Package.swift` で固定しています。

- 更新を確かめる公開鍵は、組み立てるときに `CLIPPEEK_UPDATE_PUBLIC_KEY` で渡します。渡さない組み立てでは、更新を確かめません。
- 秘密鍵はリポジトリに置きません。
- `scripts/test-update.sh` は、使い捨ての鍵で新しい版（99.0.0）を作り、ClipPeek Dev を古い版として起動します。
  設定の「アップデート」で「今すぐ確かめる…」を押すと、インストールと再起動まで試せます。
  `--tampered` を付けると、更新ファイルを書き換えて、断られることを確かめられます。

## 履歴を暗号化する鍵

自己署名では、キーチェーンの項目がビルドごとに確認を求めてくるため、鍵を
`~/Library/Application Support/ClipPeek/dev-key`（権限 600、バックアップから除外）に置きます。
チーム ID のある署名で動かしたときは、キーチェーンを使います。守れる範囲は SPEC の 10 章にあります。
