import AppKit
import ClipPeekCore

extension PanelController {
    // MARK: - スニペットのフォルダを行き来する（SPEC 7.2）

    /// スニペットタブを見ている（すべてのタブからの検索中を除く）
    var showsSnippetTab: Bool { tab == .snippets && !searchAll }

    /// 一覧にスニペットのフォルダが並んでいる
    var listsSnippetFolders: Bool {
        if case .snippetFolder? = rows.first { return true }
        return false
    }

    /// 選んでいるのがスニペットのフォルダなら、そのフォルダ
    var selectedSnippetFolder: SnippetFolder? { selectedRows.last?.snippetFolder }

    /// 選んでいるフォルダの中に入る。フォルダを選んでいなければ、何もせず false を返す
    @discardableResult
    func openSelectedSnippetFolder() -> Bool {
        guard let folder = selectedSnippetFolder else { return false }
        snippetFolderFilter = folder.id
        reload(selectFirst: true)
        announceSelection()
        return true
    }

    /// フォルダの一覧に戻り、いままで見ていたフォルダを選ぶ。フォルダの中にいなければ、何もせず false を返す
    @discardableResult
    func leaveSnippetFolder() -> Bool {
        guard showsSnippetTab, let id = snippetFolderFilter else { return false }
        snippetFolderFilter = nil
        selectionOrder = [id.uuidString]
        reload(selectFirst: false)
        announceSelection()
        return true
    }

    func snippetTabRows(query: String) -> [PanelRow] {
        // 見ている間に消したり無効にしたりしたフォルダからは、フォルダの一覧に戻す
        if let id = snippetFolderFilter, !model.snippets.folders.contains(where: { $0.id == id && $0.enabled }) {
            snippetFolderFilter = nil
        }
        return model.snippets.panelEntries(in: snippetFolderFilter, query: query).map {
            switch $0 {
            case .folder(let f): return .snippetFolder(f)
            case .snippet(let f, let s): return .snippet(f, s)
            }
        }
    }

    /// フォルダのプレビュー: 開く前に中身が分かるよう、題を番号付きで並べる（番号は、開いた後の ⌘1〜⌘0 と同じ）
    func showPreview(_ f: SnippetFolder) {
        let snippets = f.enabledSnippets
        setPreviewPlain(Self.clipped(snippets.enumerated().map { "\($0.offset + 1). \($0.element.title)" }.joined(separator: "\n")))
        previewInfo.stringValue = "\(f.title)　" + Self.snippetCount(snippets.count)
    }

    static func snippetCount(_ n: Int) -> String {
        L("\(n) 件", n == 1 ? "1 snippet" : "\(n) snippets")
    }
}
