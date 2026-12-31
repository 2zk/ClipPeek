# 開発

仕様は [SPEC.md](../SPEC.md)、人手でしか確かめられない項目は [MANUAL_CHECKS.md](MANUAL_CHECKS.md) にあります。

## 必要なもの

- Apple シリコン搭載の Mac
- Xcode（Swift 6 のツールチェーン）

## 構成

| 場所 | 内容 |
| --- | --- |
| `Sources/ClipPeekCore` | 判定のロジック（履歴、検索、保存、貼り付けの流れなど）。試験は主にここを対象にする |
| `Sources/ClipPeek` | 画面と、macOS とのやり取り |
| `Sources/ClipPeekCLI` | ターミナルのコマンド `clippeek`。アプリの `Contents/Helpers` に入れる（ClipPeek Dev では `clippeek-dev`） |
| `Tests/ClipPeekCoreTests` | 判定のロジックの試験 |
| `Tests/ClipPeekAppTests` | 本体の試験。描画や QR コードの読み取りなど、macOS の機能を本当に動かさないと確かめられないもの |
| `scripts` | アプリの組み立て、アップデートの試験、アイコンの作成 |
| `scripts/release` | 配布版の作成と検査。手順は [RELEASING.md](RELEASING.md) |
| `docs/releases` | 版ごとのリリースノート（0.10.0 から）。書き方は [RELEASING.md](RELEASING.md) |

## ビルドと起動

```bash
swift test                       # 試験（ロジックと本体）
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

## 本体の試験の決まり

`Tests/ClipPeekAppTests` は本体のコードをそのまま動かすので、普段の ClipPeek のデータとクリップボードに触れないようにします。

- 判定は今までどおり `ClipPeekCore` に置き、そちらで試験します。
- 保存先は一時フォルダ、クリップボードは `NSPasteboard.withUniqueName()`、設定は値そのものを渡します。`AppModel.shared` などの `.shared` は使いません。
- 守れていない試験は `TestSafetyTests` が見つけます。`AppModel.shared`、`ClipboardMonitor.shared`、`PasteService.shared` に届くと、その場で試験全体が止まります（`TestRun.swift`。debug だけに入り、配布版には入りません）。
- 表示の文言を期待値にしません（Mac の言語で変わるため）。

## 公開前の通しの確認

コピーしてから貼るまでを続けて確かめる自動の試験はないので、公開の前に ClipPeek Dev で一通り動かします（手順は [CLAUDE.md](../CLAUDE.md)）。

1. 文字、書式付きの文字、画像、ファイルをコピーすると、それぞれのタブに出る
2. Return で貼れる。⇧Return では書式が外れる。複数を選ぶとつながって貼られる。⌘C でコピーできる
3. スニペットを、入力欄を埋めて貼れる
4. 固定して貼れる。エディタを使った直後は、エディタに入る
5. 撮影して塗りつぶし、コピーすると、塗りつぶした後の画像が履歴とクリップボードに入る
6. 画像の QR コードを読み取れる
7. フォルダタブで Quick Look を開ける。ゴミ箱に入れて ⌘Z で戻せる
8. 終了して起動し直しても、履歴とスニペットが残っている
9. ClipPeek の窓を 2 つ以上出したままでも、選んだ所に貼れる（窓が 1 つだけのときには出ない不具合があるため、必ず組み合わせて確かめる）
   - エディタを開いたまま、ほかのアプリの入力欄を選び、パネルから貼る → エディタではなく、その入力欄に入る
   - 固定したパネルから、入力欄のあるスニペットを貼る → 入力画面が隠れず、固定したパネルの検索欄ではなく、元のアプリに入る
   - 固定したパネルを出したまま、エディタの ⌘Return で貼る → 元のアプリに入る
10. 日本語の変換中に Return を押しても、変換が確定するだけで、貼られたり欄が移ったりしない（パネルの検索欄、エディタ、スニペットの入力画面）

ClipPeek Dev では確かめられないものは、公開した版で確かめます（[MANUAL_CHECKS.md](MANUAL_CHECKS.md)）。

- 初回起動: ClipPeek Dev は初回の案内を済ませた状態で始まります（「公開前」の 1）
- 1 つ前の版からの更新（「5. アップデート」）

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
