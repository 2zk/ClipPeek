# ClipPeek

仕様は `SPEC.md`、ビルドと署名は `docs/DEVELOPMENT.md`、人手に回す確認は `docs/MANUAL_CHECKS.md` にある。

## 動作確認のしかた

毎回この順で行い、変更に必要な段まで進める。普段使いの ClipPeek（`~/Applications`）は確認に使わない。

1. **試験**（すべての変更）: `swift test`。判定のロジックは `ClipPeekCore` に置き、試験を足す。
2. **画像への書き出し**（注釈の描き方・文字の読み取り・フォルダの一覧）: `swift build` の後、
   `.build/debug/ClipPeek --annotation-selftest 出力先.png` など（引数は `Sources/ClipPeek/main.swift`）。画面も許可も要らない。
3. **ClipPeek Dev を操作**（画面の見た目、キー、窓、設定など）: 下の手順。
4. **人手に回す**: 3 で確かめられなかったものだけを `docs/MANUAL_CHECKS.md` に足す。

### ClipPeek Dev の手順

1. `scripts/build-app.sh --dev` で組み立てて起動する。識別子が違うので、設定・データ・許可は普段の ClipPeek と別になり、並べて動かせる。
2. computer-use の `request_access` に `ClipPeek Dev` を渡し、`app_*`（裏での操作。識別子は `io.github.2zk.ClipPeek.dev`）で操作する。
   - 設定やエディタは `app_menu` の「ClipPeek Dev」メニューから開く。
   - パネルは `open "build/ClipPeek Dev.app"` で開く（Dock のアイコンを押したときと同じ動き）。
   - 「Dock にアイコンを表示」がオフだと `request_access` で見つからない。オンのままにする。
3. `app_*` では確かめられないものがある。その項目だけ別の方法を使い、何を使ったかを報告に書く。
   - Return・Esc・文字は本物のキー入力として届かない（日本語の変換、箇条書きの続きなど）→ 画面全体の操作。ClipPeek Dev を手前にしてから送る。
   - 操作の後に手前のアプリが元に戻ることがある（手前かどうか自体を確かめるとき）→ AppleScript や AXPress。
4. 終わったら `scripts/build-app.sh --dev-stop`。試験用に作ったファイルも片付ける。

注意:

- 初期状態は、記録が一時停止、ショートカットなし。履歴やショートカットの確認では、Dev の設定で必要な分だけ変える。
- クリップボードは普段の ClipPeek と共通なので、試験でコピーしたものは普段の履歴にも入る。コピーを使う確認の前に、その旨を伝える。
- 自動の貼り付けとスクリーンショットには、ClipPeek Dev への macOS の許可が要る（署名が同じなので初回だけ）。許可は利用者に頼む。
- `CFFIXED_USER_HOME` だけを変えて普段の識別子のまま起動しない。データは分かれるが、設定は普段の方に書き込まれる。
- `scripts/build-app.sh --install` は普段の ClipPeek を終了して置き換える。頼まれたときだけ行い、先に
  `defaults export io.github.2zk.ClipPeek <控えのファイル>` で設定を控え、後で変わっていないか比べる。

### 報告

どの段まで、何を使って確かめたかと、確かめていない項目とその理由を書く。画面を見ていないものを「確認した」と書かない。
