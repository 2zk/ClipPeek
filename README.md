# ClipPeek

**コピーしたものを、見てから貼る。 / See what you copied, then paste it.**

[日本語](#日本語) | [English](#english)

## 日本語

コピーした内容をあとから見返して、すぐ貼り付けられる Mac アプリです。`⌃⌘V` でパネルを開き、選んで `Return` を押すと貼り付けます。

1.0.0 に向けて動作を確かめている段階です。気付いたことは [Issues](https://github.com/2zk/ClipPeek/issues) へお寄せください。履歴の内容やパスワードなど、公開したくないものは書かないでください。

<img src="docs/images/panel-ja.png" width="480" alt="ClipPeek のパネル。履歴の一覧と、選んだ項目の内容が出ている">

- **履歴**: テキスト、画像、ファイル。検索やピン留め、続けて貼ることもできます
- **スニペット**: 定型文。宛名などの穴埋めや、日付の自動入力に対応しています
- **エディタ**: 貼り付ける前に文章を整えます
- **フォルダ**: よく使うフォルダの画像や文書を、パネルから貼り付けます
- **スクリーンショット**: 撮影、注釈、画面の文字の読み取り
- **ターミナル**: `clippeek 見積書.pdf` でファイルをコピーし、チャットなどに貼り付けます（設定の「一般」で使えるようにします）

<img src="docs/images/annotation-ja.png" width="720" alt="注釈エディタ。スクリーンショットに枠、番号、矢印、文字、モザイクを付けている">

履歴は暗号化して Mac の中だけに保存します。通信するのは、アップデートの確認と、URL のページ情報の取得だけです。

### インストール

Apple シリコン搭載の Mac と、macOS 14 以降が必要です。動作を確認しているのは macOS 27 だけです。

[最新のリリース](https://github.com/2zk/ClipPeek/releases/latest)の DMG を開き、`ClipPeek.app` を `Applications` へドラッグします。

Apple の公証は受けていません。最初に起動を止められたら、配布元を確かめたうえで、システム設定の「プライバシーとセキュリティ」にある「このまま開く」を押してください。

### 詳しく

[仕様](SPEC.md) | [ソースからビルド](docs/DEVELOPMENT.md) | [MIT License](LICENSE)

## English

ClipPeek is a Mac app for looking back at what you copied and pasting it right away. Press `⌃⌘V` to open the panel, pick an item, and press `Return` to paste.

ClipPeek is still being tested ahead of 1.0.0. Please report anything you notice in [Issues](https://github.com/2zk/ClipPeek/issues), and leave out anything you don't want public, such as passwords or your clipboard history.

<img src="docs/images/panel-en.png" width="480" alt="The ClipPeek panel, showing clipboard history and the contents of the selected item">

- **History**: Text, images, and files, with search, pins, and pasting in sequence
- **Snippets**: Reusable text with fill-in fields and automatic dates
- **Editor**: Polish text before you paste it
- **Folders**: Paste images and documents from your favorite folders
- **Screenshots**: Capture, annotate, and read text on screen
- **Terminal**: Copy files with `clippeek invoice.pdf`, then paste them into a chat or another app (set it up in Settings > General)

<img src="docs/images/annotation-en.png" width="720" alt="The annotation editor, with a frame, numbers, an arrow, text, and mosaic on a screenshot">

History is encrypted and stored only on your Mac. ClipPeek goes online only to check for updates and to fetch page info for URLs.

### Installation

Requires a Mac with Apple silicon and macOS 14 or later. Tested only on macOS 27.

Open the DMG from the [latest release](https://github.com/2zk/ClipPeek/releases/latest) and drag `ClipPeek.app` to `Applications`.

ClipPeek is not notarized by Apple. If macOS blocks the first launch, check where the app came from, then click Open Anyway in System Settings > Privacy & Security.

### More

[Specification](SPEC.md) (Japanese) | [Building from source](docs/DEVELOPMENT.md) (Japanese) | [MIT License](LICENSE)
