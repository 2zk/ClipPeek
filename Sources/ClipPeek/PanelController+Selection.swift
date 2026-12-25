import AppKit
import ClipPeekCore

extension PanelController {
    var selectedFiles: [FolderEntry] { selectedRows.compactMap(\.folderEntry) }

    func firstSelectableRow() -> Int? {
        rows.indices.first { isSelectable($0) }
    }

    func isSelectable(_ row: Int) -> Bool {
        guard insertMode, case .item(let i) = rows[row] else { return true }
        // エディタに入れるときは、画像の項目は選べない
        return i.kind != .image
    }

    func selectRows(_ indexes: [Int]) {
        // 番号・右クリックで選ぶときも、選べない行（エディタに入れるときの画像）は外す
        let indexes = indexes.filter { rows.indices.contains($0) && isSelectable($0) }
        selectionOrder = indexes.map { rows[$0].id }
        cursorRow = indexes.last
        table.selectRowIndexes(IndexSet(indexes), byExtendingSelection: false)
        if let last = indexes.last { table.scrollRowToVisible(last) }
    }

    /// 一覧をすべて選ぶ。見ている位置が動かないよう、起点（cursorRow）はそのままにする
    func selectAllRows() {
        let all = rows.indices.filter { isSelectable($0) }
        guard !all.isEmpty else { return }
        selectionOrder = all.map { rows[$0].id }
        cursorRow = cursorRow ?? all.first
        table.selectRowIndexes(IndexSet(all), byExtendingSelection: false)
    }

    /// 選んだ順の行
    var selectedRows: [PanelRow] {
        let selected = table.selectedRowIndexes
        let ordered = selectionOrder.compactMap { rowIndex[$0] }.filter { selected.contains($0) }
        let orderedSet = Set(ordered)
        let rest = selected.filter { !orderedSet.contains($0) }
        return (ordered + rest).map { rows[$0] }
    }

    var selectedItems: [ClipItem] { selectedRows.compactMap(\.clipItem) }

    /// 番号（1〜9、0）。ピン留めした項目には振らない（SPEC 5.1）。
    func number(forRow row: Int) -> Int? {
        rowNumbers.indices.contains(row) ? rowNumbers[row] : nil
    }

    func row(forNumber n: Int) -> Int? {
        rowNumbers.firstIndex { $0 == n }
    }

    func move(_ delta: Int, extend: Bool) {
        guard !rows.isEmpty else { return }
        let extend = extend && table.allowsMultipleSelection
        let sel = table.selectedRowIndexes
        let current: Int
        if let c = cursorRow, sel.contains(c) { current = c }
        else { current = (delta > 0 ? sel.last : sel.first) ?? -1 }
        var next = current + delta
        // グリッドで ↓ を押したとき、下の行が短くて真下に項目がなければ、最後の項目へ移る
        if gridActive, delta > 1, next >= rows.count, current >= 0, current / delta < (rows.count - 1) / delta {
            next = rows.count - 1
        }
        while next >= 0, next < rows.count, !isSelectable(next) { next += delta }
        guard next >= 0, next < rows.count else { return }
        cursorRow = next
        if extend, current >= 0 {
            if sel.contains(next) {
                // 選択を縮める
                table.deselectRow(current)
                selectionOrder.removeAll { $0 == rows[current].id }
            } else {
                table.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: true)
                if !selectionOrder.contains(rows[next].id) { selectionOrder.append(rows[next].id) }
            }
            table.scrollRowToVisible(next)
        } else {
            selectRows([next])
        }
        cursorRow = next
        announceSelection()
        updatePreview()
    }

    /// 操作中の部品は検索欄のままなので、矢印で選んだ行を読み上げる（SPEC 13.2）
    func announceSelection() {
        guard NSWorkspace.shared.isVoiceOverEnabled, let c = cursorRow, rows.indices.contains(c) else { return }
        let text: String
        switch rows[c] {
        case .file(let f): text = f.name
        case .snippet(_, let s): text = s.title
        case .snippetFolder(let f): text = L("フォルダ、\(f.title)", "Folder, \(f.title)")
        case .item(let i):
            switch i.kind {
            case .text: text = i.name ?? TextClassifier.excerpt(i.text ?? "", limit: 60)
            case .image: text = i.name ?? L("画像 \(i.imageWidth ?? 0)×\(i.imageHeight ?? 0)", "Image \(i.imageWidth ?? 0)×\(i.imageHeight ?? 0)")
            case .file: text = i.name ?? (i.files ?? []).map(\.fileName).joined(separator: L("、", ", "))
            }
        }
        NSAccessibility.post(element: window as Any, notification: .announcementRequested, userInfo: [
            .announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
    }

    /// 確認の画面をパネルに出す。出している間はパネルを閉じず、閉じた後はパネルにキーを戻す
    /// （ClipPeek は手前のアプリにならないため、戻さないとキー操作が効かなくなる）
    func runSheet(_ alert: NSAlert, then: @escaping (NSApplication.ModalResponse) -> Void) {
        suppressClose = true
        alert.beginSheetModal(for: window) { [weak self] resp in
            guard let self else { return }
            self.suppressClose = false
            self.window.makeKeyAndOrderFront(nil)
            then(resp)
        }
    }
}
