# リリース

`vX.Y.Z` のタグを送ると、GitHub Actions（[release.yml](../.github/workflows/release.yml)）が配布版を作って公開します。
Apple Developer Program には加入していないので、自己署名で、公証は受けません。

## 最初の 1 回だけの準備

証明書と鍵は、**なくしたり作り直したりすると利用者に影響します**。

| もの | 作り直すと |
| --- | --- |
| 配布用の証明書 | 利用者は、アクセシビリティなどの許可を出し直すことになる |
| 更新ファイルに署名する鍵 | 配布済みの ClipPeek は、アプリ内の更新を受け取れなくなる |

パスワードマネージャーなど、この Mac の外にも控えを置いてください。秘密の値は、リポジトリ、チャット、Issue に貼らないでください。

### 1. 配布用の証明書

```bash
scripts/release/create-certificate.sh ~/ClipPeek-secrets
```

パスワードを尋ねられるので、12 文字以上で決めます。表示された `RELEASE_CERT_SHA256="…"` の行を、
[scripts/release/config.sh](../scripts/release/config.sh) の同じ行と置き換えます（公開してよい値です）。

### 2. 更新ファイルに署名する鍵

`--account ClipPeek` を必ず付けてください。付けないと、ほかのアプリの鍵がこの Mac にあるときに、それが使われます。

```bash
swift package resolve
```

```bash
.build/artifacts/sparkle/Sparkle/bin/generate_keys --account ClipPeek
```

表示された公開鍵（`SUPublicEDKey` の値）を、`scripts/release/config.sh` の `RELEASE_UPDATE_PUBLIC_KEY` に書きます。
秘密鍵は、この Mac のキーチェーンに入ります。次のコマンドで、控えのファイルに書き出します。

```bash
.build/artifacts/sparkle/Sparkle/bin/generate_keys --account ClipPeek -x ~/ClipPeek-secrets/sparkle-private-key
```

`config.sh` の 2 つの値は、コミットして `main` に送っておきます。どちらかが空の間は、リリースは途中で止まります。

### 3. GitHub の Secrets

リポジトリの Settings › Secrets and variables › Actions に登録します。コマンドで登録すると、値が画面に出ません。

| 名前 | 中身 |
| --- | --- |
| `SIGNING_CERT_P12_BASE64` | 証明書の p12 を Base64 にしたもの |
| `SIGNING_CERT_PASSWORD` | p12 のパスワード |
| `SPARKLE_ED_PRIVATE_KEY` | 更新ファイルに署名する秘密鍵 |

```bash
base64 -i ~/ClipPeek-secrets/ClipPeek-signing.p12 | gh secret set SIGNING_CERT_P12_BASE64 --repo 2zk/ClipPeek
```

```bash
gh secret set SIGNING_CERT_PASSWORD --repo 2zk/ClipPeek
```

```bash
gh secret set SPARKLE_ED_PRIVATE_KEY --repo 2zk/ClipPeek < ~/ClipPeek-secrets/sparkle-private-key
```

登録した値で配布版を作れること（下の「公開の前に試す」）と、控えがあることを確かめたら、`~/ClipPeek-secrets` は消します。

## 公開の前に試す

リポジトリが非公開の間は、公開せずに配布版だけを作れます。リリースは作りません。
**公開しているリポジトリでは使えません**（作ったものを誰でもダウンロードできるため、途中で止まります）。今は公開しているので、公開の前には下の「手元で試す」を使います。

Actions の「Trial build」を手動で動かすか、次のコマンドを実行します。

```bash
gh workflow run trial.yml --repo 2zk/ClipPeek -f version=0.9.0
```

終わったら、その実行のページから `ClipPeek-trial` をダウンロードし、[MANUAL_CHECKS.md](MANUAL_CHECKS.md) の「公開前」を確かめます。
版は、次に公開するものより小さくします。同じにすると、公開した版への更新がアプリに出ません。
作ったものは 3 日で消えます。リポジトリを公開に切り替える前に、残っていれば実行ごと消してください（公開すると、誰でもダウンロードできるため）。

## リリースのしかた

1. リリースノートを `docs/releases/X.Y.Z.md`（例: `docs/releases/0.9.2.md`）に書いて `main` に入れる（書き方は下の「リリースノート」）。
   できあがりは、タグを付ける前に見られる

   ```bash
   scripts/release/notes.sh 0.9.2
   ```

2. `main` の CI が成功していることを確かめる
3. タグを付けて送る（版は前より大きくする。小さい版は、途中で止まって公開されない）

   ```bash
   git tag v0.9.2
   ```

   ```bash
   git push origin v0.9.2
   ```

4. Actions の Release が最後まで成功したら、公開された DMG を入れて起動し、画面の見た目と [MANUAL_CHECKS.md](MANUAL_CHECKS.md) の 5 を確かめる
   （GitHub では手元と違う版の Xcode で作るので、見た目や動きが変わることがある）

### リリースノート

アプリの更新の案内と、GitHub のリリースのページに、書いたとおりに出ます。末尾には、前の版との差分へのリンクが自動で付きます。

- 使う人に関わる変更を、Markdown の箇条書きで書きます。中の作りだけの変更は書きません。
- これまでと動きが変わるもの（保存先や、キーの働きなど）は、直したものより先に書きます。
- 日本語の後に、同じ内容を英語で書きます。版の番号は見出しに出るので、書かなくてかまいません。

```markdown
## 変わったこと

- 注釈エディタの ⌘S は、撮ったファイルを上書きせず、別のファイルに保存します。

## 直したこと

- 上限の欄に数を打っている途中で、履歴が消えることがあったのを直しました。

## Changed

- ⌘S in the annotation editor now saves to a separate file instead of overwriting the original.

## Fixed

- History could be deleted while you were still typing a limit.
```

- ファイルがないか空のときは、公開の前に止まります。
- アプリでの見え方は、`scripts/test-update.sh` で公開の前に確かめられます（見本と同じ形のノートが出ます）。
- 公開した後は、リリースに添付した `ClipPeek-X.Y.Z.md` を差し替えません。署名と合わなくなり、アプリがノートを受け付けません。
  GitHub のページの本文だけなら直せますが、アプリの更新の案内には反映されません。

### 失敗したとき

- 公開の前に止まったときは、下書きのリリースが残るだけで、利用者には見えません。一時的な失敗なら、Actions で同じ実行をやり直せます。
- 直すのにコミットが要るときは、送ったタグは動かさず、次の版（例: `v0.9.3`）で出し直します。リリースノートも、次の版の名前にします。
  差分へのリンクは 1 つ前のタグ（公開されなかった版）からになるので、その版に入れるはずだった変更も、ノートに忘れずに書きます。

## 手元で試す

使い捨ての証明書と鍵で、配布の全工程を試します。配布用の鍵は使わず、どこにも公開しません。

```bash
scripts/release/test.sh
```

## 作られるもの

| ファイル | 使うところ |
| --- | --- |
| `ClipPeek-X.Y.Z.dmg` | 手動でのインストール |
| `ClipPeek-X.Y.Z.zip` | アプリ内の更新 |
| `*.sha256` | 上の 2 つのチェックサム |
| `ClipPeek-X.Y.Z.md` | リリースノート（アプリの更新の案内に出る） |
| `appcast.xml` | アプリが新しい版を見つけるための更新情報 |

ビルド番号（`CFBundleVersion`）は版と同じにします。アプリはこの値で新しいかどうかを比べます。
