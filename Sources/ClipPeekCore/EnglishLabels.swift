import Foundation

/// Core の列挙型などが持つ日本語の表示名 → 英語（SPEC 13.1）。抜けは LocalizationTests が見つける
public enum EnglishLabels {
    public static let table: [String: String] = [
        // ClipPeek が付ける出所名（保存は日本語のまま）
        ClipItem.screenshotSourceName: "Screenshot", ClipItem.editorSourceName: "ClipPeek Editor",
        ClipItem.editedSourceName: "ClipPeek (Edited)", ClipItem.convertedSourceName: "ClipPeek (Converted)",
        ClipItem.textRecognitionSourceName: "ClipPeek (Text Recognition)", ClipItem.colorPickerSourceName: "ClipPeek (Color Picker)",
        // 設定の選択肢
        "システムに従う": "Follow system", "ライト": "Light", "ダーク": "Dark",
        "そのまま": "Unchanged", "最後に見ていたフォルダタブ": "Last folder tab viewed",
        "既定のアプリで開く": "Open in default app", "注釈エディタで開く": "Open in annotation editor",
        "Markdown のまま": "Markdown as is", "書式付き": "Rich text", "記号を外したテキスト": "Text without markup",
        "改行": "Line break", "空行": "Blank line", "カンマ": "Comma", "タブ": "Tab", "区切りなし": "None",
        "追加日": "Date added", "更新日": "Date modified", "ファイル名": "File name",
        "サムネイル": "Thumbnails", "リスト": "List",
        "小": "Small", "中": "Medium", "大": "Large",
        "毎日": "Daily", "毎週": "Weekly", "毎月": "Monthly",
        "オフ": "Off", "毎日（日付が変わったら）": "Daily (when the date changes)", "毎週（週が変わったら）": "Weekly (when the week changes)",
        "フルパスそのまま": "Full path", "ホームフォルダを ~ で省略": "Abbreviate home folder as ~",
        "空白を含むときは引用符で囲む": "Quote when it contains spaces",
        "プレビューで押したときだけ": "Only when I click in the preview", "プレビューを表示したときに自動で": "Automatically when previewing",
        "取得しない": "Never",
        "書式なしで貼る": "Paste as plain text", "順番に貼る": "Paste in sequence", "貼った後に履歴から消す": "Paste and remove from history",
        "割り当てない": "Not assigned", "何もしない": "Do nothing",
        "注釈エディタを開く": "Open annotation editor", "サムネイルを出す": "Show a thumbnail",
        "2 倍のまま": "Keep 2x", "見た目の大きさに縮める": "Shrink to on-screen size",
        "自動": "Automatic", "日本語を優先": "Prefer Japanese", "英語を優先": "Prefer English",
        "見た目どおりに残す": "Keep as shown", "取り除く": "Remove",
        "細": "Thin", "太": "Thick",
        // 絞り込み
        "すべて": "All", "URL・カラーコード以外": "Except URLs and colors", "カラーコード": "Color codes",
        "今日": "Today", "過去 7 日": "Last 7 days", "過去 30 日": "Last 30 days",
        "短いもの（100 文字まで）": "Short (up to 100 characters)", "長いもの（1,000 文字以上）": "Long (1,000+ characters)",
        // 記録しなかった理由
        "ほかのデバイスからのコピー": "Copied on another device", "一時的な内容の印が付いていた": "Marked as transient",
        "機密の印が付いていた": "Marked as confidential", "秘密の情報に見える形だった": "Looked like a secret",
        "大きさの上限を超えていた": "Exceeded the size limit", "記録を一時停止中": "Recording paused",
        "除外アプリからのコピー": "Copied from an excluded app",
        // 隠す候補
        "メールアドレス": "Email address", "電話番号": "Phone number", "カード番号": "Card number",
        "IP アドレス": "IP address", "郵便番号": "Postal code",
        // 変換
        "JSON を整形する": "Format JSON", "JSON を 1 行に圧縮する": "Minify JSON",
        "Base64 エンコード": "Base64-encode", "Base64 デコード": "Base64-decode",
        "URL エンコード": "URL-encode", "URL デコード": "URL-decode",
        "全角英数を半角にする": "Full-width alphanumerics to half-width", "半角を全角にする": "Half-width to full-width",
        "前後の空白・空行を削る": "Trim surrounding spaces and blank lines", "大文字にする": "Uppercase", "小文字にする": "Lowercase",
        "改行を半角スペースに置き換える": "Replace line breaks with spaces", "改行を取り除く": "Remove line breaks",
        "改行コードを CRLF にそろえる": "Use CRLF line endings", "改行コードを LF にそろえる": "Use LF line endings",
        "連続する空行を 1 行にまとめる": "Collapse consecutive blank lines",
        // 注釈の道具
        "選択・移動": "Select / Move", "矩形": "Rectangle", "楕円": "Ellipse", "直線": "Line", "塗りつぶし": "Fill",
        "モザイク": "Mosaic", "矢印": "Arrow", "文字": "Text", "吹き出し": "Callout", "番号": "Number",
        "ペン": "Pen", "マーカー": "Marker", "スポットライト": "Spotlight", "切り抜き": "Crop",
        // 注釈の色
        "赤": "Red", "黄": "Yellow", "青": "Blue", "緑": "Green", "黒": "Black",
        // ショートカットの機能
        "パネルを開く": "Open panel", "履歴（テキストタブ）を開く": "Open history (Text tab)", "スニペットを開く": "Open snippets",
        "エディタを開く": "Open editor", "書式なしで貼る（パネルを開かずに）": "Paste as plain text (without the panel)",
        "フォルダタブを開く": "Open folder tab", "フォルダ常時表示を出す・隠す": "Show or hide the always-visible folder",
        "スクリーンショット（範囲選択）": "Screenshot (selection)",
        "ウィンドウを撮る": "Capture window", "画面全体を撮る": "Capture entire screen", "画面の文字を読み取る": "Capture text from screen",
        "数秒後に撮る": "Capture after a delay", "前回の範囲で撮り直す": "Capture previous area again",
        "画面の色を取る": "Pick a color from the screen", "一時履歴モードの切り替え": "Toggle temporary history mode",
        "設定を開く": "Open settings",
        // macOS 標準のショートカット
        "画面のピクチャをファイルとして保存": "Save picture of screen as a file",
        "画面のピクチャをクリップボードにコピー": "Copy picture of screen to the clipboard",
        "選択部分のピクチャをファイルとして保存": "Save picture of selected area as a file",
        "選択部分のピクチャをクリップボードにコピー": "Copy picture of selected area to the clipboard",
        "スクリーンショットと収録のオプション": "Screenshot and recording options",
        "Spotlight 検索を表示": "Show Spotlight search", "Finder の検索ウインドウを表示": "Show Finder search window",
        "前の入力ソースを選択": "Select the previous input source", "入力メニューの次のソースを選択": "Select next source in Input menu",
        "アプリケーションウインドウ": "Application windows", "左の操作スペースに移動": "Move left a space", "右の操作スペースに移動": "Move right a space",
    ]
}
