import Foundation

/// Quick Look に見せるもの（SPEC 5.3、6.4）
public enum QuickLookContent: Hashable, Sendable {
    /// 実際にあるファイル
    case file(path: String)
    /// 履歴に暗号化して残してある画像。見せている間だけ、一時的なファイルに写す。name は拡張子のない表示名（なければ nil）
    case copy(blob: UUID, name: String?)
}

/// 選んでいる行を、どちらのプレビューで見せるか（⌘Y・Space）。
/// タブではなく行の種類で決めるので、すべてのタブから探しているときも同じ動きになる
public enum QuickLookSelection: Equatable, Sendable {
    /// パネルの中のプレビュー（文字やスニペットが混ざっている、何も選んでいない）
    case panel
    /// 画像かファイルだが、見せられるものがない（元のファイルが消えていて、中身も残していない）
    case unavailable
    /// ファイルがあるかを確かめている途中
    case checking
    case ready([QuickLookContent])

    public enum Row: Sendable {
        /// フォルダタブのファイル
        case folderFile(path: String)
        case item(ClipItem)
        case other
    }

    /// exists: ファイルがあるか。すぐに分からなければ nil（外したネットワーク上のディスクなどで待たされないように）
    public init(rows: [Row], exists: (String) -> Bool?) {
        guard !rows.isEmpty else { self = .panel; return }
        var contents: [QuickLookContent] = []
        var isChecking = false
        for row in rows {
            switch row {
            case .other:
                self = .panel
                return
            case .folderFile(let path):
                contents.append(.file(path: path))
            case .item(let item):
                switch item.kind {
                case .text:
                    self = .panel
                    return
                case .image:
                    // 撮ったファイルが別にあっても、履歴の画像（注釈を付けた後など）と中身が違うことがあるので、履歴の画像を見せる
                    if let blob = item.imageBlobID { contents.append(.copy(blob: blob, name: item.name)) }
                case .file:
                    let files = item.files ?? []
                    for f in files {
                        switch exists(f.effectivePath) {
                        case true?:
                            contents.append(.file(path: f.effectivePath))
                        case nil:
                            isChecking = true
                        case false?:
                            // 画像 1 つの項目は、コピーしたときに残した中身を見せる（SPEC 5.10）
                            if files.count == 1, let blob = item.imageBlobID {
                                contents.append(.copy(blob: blob, name: (f.fileName as NSString).deletingPathExtension))
                            }
                        }
                    }
                }
            }
        }
        // 一部だけ分かっているときは、分かったものから見せる
        self = !contents.isEmpty ? .ready(contents) : isChecking ? .checking : .unavailable
    }
}
