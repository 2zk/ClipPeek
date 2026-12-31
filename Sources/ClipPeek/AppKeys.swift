import Foundation

// 保存や通知に使う名前を 1 か所にまとめる。
// 保存ファイルと UserDefaults のキーは、変えると前の版で保存したものを読めなくなるので、値は変えないこと。

/// 暗号化して保存するファイルの名前（データのフォルダの中の「名前.enc」）
nonisolated enum StoreFile {
    static let snippets = "snippets"
    static let drafts = "drafts"
}

/// UserDefaults のキー
nonisolated enum DefaultsKey {
    static let settings = "settings.v1"
    /// 読めなかった設定（既定値で上書きする前に残しておく）
    static let settingsUnreadable = "settings.v1.unreadable"
    /// 最初の起動で「スクリーンショット」のフォルダタブを作った（消された後に作り直さない）
    static let didCreateDefaultFolder = "didCreateDefaultFolder"
    /// macOS が見る、このアプリの表示言語
    static let appleLanguages = "AppleLanguages"
    /// 画面収録の許可を一度求めた（2 回目からは説明を出さずに撮ってみて、撮れなかったときに案内する）
    static let didRequestScreenCapture = "didRequestScreenCapture"
    /// 前回スクリーンショットを撮った範囲（「前回と同じ範囲」で使う）
    static let lastScreenshotRegion = "lastScreenshotRegion"
    /// スクリーンショットのファイル名の連番（{{seq}}）
    static let screenshotSequence = "screenshotSequence"
    /// 設定画面で最後に開いていたタブ
    static let settingsLastPane = "settingsLastPane"
    /// 設定の窓の高さ（利用者が変えたもの）
    static let settingsContentHeight = "settingsContentHeight"
    /// 記録の一時停止（「再開するまで」と時間を決めたもの。起動し直しても続けるため）
    static let recordingPause = "recordingPause"
    /// フォルダ常時表示: 出しているか、枠、出しているフォルダ（この Mac の画面に合わせたものなので、設定の書き出しには入れない）
    static let folderPeekShown = "folderPeekShown"
    static let folderPeekFrame = "folderPeekFrame"
    static let folderPeekFolder = "folderPeekFolder"
}

nonisolated extension Notification.Name {
    static let historyChanged = Notification.Name("ClipPeekHistoryChanged")
    static let settingsChanged = Notification.Name("ClipPeekSettingsChanged")
    /// メニューバーのアイコンに出す状態（一時停止・一時履歴モードなど）が変わったか、読めなかったデータを消した
    static let statusChanged = Notification.Name("ClipPeekStatusChanged")
    /// Finder でコピーした画像ファイルの中身を保存した
    static let fileImageSaved = Notification.Name("ClipPeekFileImageSaved")
    /// スクリーンショット・文字の読み取り・スポイトを終えた（撮った・やめた）
    static let captureSessionEnded = Notification.Name("ClipPeekCaptureSessionEnded")
    /// ページのアイコンが後から届いた
    static let linkPreviewUpdated = Notification.Name("ClipPeekLinkPreviewUpdated")
    /// スニペットが変わった（編集の窓・パネルからの登録・同期のどれでも）
    static let snippetsChanged = Notification.Name("ClipPeekSnippetsChanged")
    /// 最後に操作していたのがエディタかどうかが変わった
    static let editorFocusChanged = Notification.Name("ClipPeekEditorFocusChanged")
    static let snippetSyncStatusChanged = Notification.Name("ClipPeekSnippetSyncStatusChanged")
    static let globalShortcutsRegistered = Notification.Name("ClipPeekGlobalShortcutsRegistered")
    /// ショートカットの記録を終え、止めていたショートカットを登録し直した
    static let hotKeysResumed = Notification.Name("ClipPeekHotKeysResumed")
    /// フォルダの一覧を裏で読み終えた（すべてのタブからの検索を、新しい一覧で出し直すため）
    static let folderListLoaded = Notification.Name("ClipPeekFolderListLoaded")
}
