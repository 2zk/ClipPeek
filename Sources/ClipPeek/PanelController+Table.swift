import AppKit
import ClipPeekCore

// MARK: - 一覧のデータ

extension PanelController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        let textHeight = CGFloat(textSize.rowHeight)
        if case .item(let i) = rows[row], i.kind == .image || i.isAllImageFiles { return max(56, textHeight) }
        if case .file(let f) = rows[row], f.hasThumbnail { return max(56, textHeight) }
        return textHeight
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = (tableView.makeView(withIdentifier: RowCell.id, owner: nil) as? RowCell) ?? RowCell()
        cell.configure(rows[row], number: number(forRow: row), disabled: !isSelectable(row), excerptLimit: model.settings.listExcerptLength)
        return cell
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { isSelectable(row) }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let selectedIDs = table.selectedRowIndexes.filter { rows.indices.contains($0) }.map { rows[$0].id }
        let selectedSet = Set(selectedIDs)
        // 複数を選んだ中の 1 つをクリックして絞ったとき。続けて 2 回目のクリックが来たら、選んでいた全部を開く（SPEC 6.4）
        if !gridActive, selectionIsFiles, let event = NSApp.currentEvent, [.leftMouseDown, .leftMouseUp].contains(event.type),
           event.modifierFlags.isDisjoint(with: [.command, .shift]) {
            narrowedSelection = selectedIDs.count == 1 && selectionOrder.count > 1 && selectionOrder.contains(selectedIDs[0])
                ? (selectedIDs[0], selectionOrder, ProcessInfo.processInfo.systemUptime) : nil
        }
        selectionOrder.removeAll { !selectedSet.contains($0) }
        var known = Set(selectionOrder)
        for id in selectedIDs where !known.contains(id) {
            selectionOrder.append(id)
            known.insert(id)
        }
        updatePreview()
        refreshQuickLook()
        syncGridSelection()
    }

    // MARK: ピン留めの並べ替え（SPEC 5.5）

    /// 並べ替えられるのは、履歴のタブで、検索していないときに、ピン留めした項目だけをドラッグしたとき
    private var draggedPinnedIDs: [UUID]? {
        guard !searchAll, searchField.stringValue.isEmpty, !insertMode, tab.isHistory else { return nil }
        let rowsDragged = table.selectedRowIndexes.filter { rows.indices.contains($0) }
        let items = rowsDragged.compactMap { rows[$0].clipItem }
        guard !items.isEmpty, items.count == rowsDragged.count, items.allSatisfy(\.pinned) else { return nil }
        return items.map(\.id)
    }

    private var pinnedRowCount: Int {
        rows.prefix { $0.clipItem?.pinned ?? false }.count
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) {
        // ドラッグした行を選んだ状態にそろえる（選んでいない行を掴んだときも、その行を並べ替える）
        if !rowIndexes.isSubset(of: table.selectedRowIndexes) { table.selectRowIndexes(rowIndexes, byExtendingSelection: false) }
        ItemWriter.addRemainingFiles(of: rowIndexes.filter(rows.indices.contains).compactMap { rows[$0].clipItem }, to: session.draggingPasteboard)
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
        guard (info.draggingSource as? NSTableView) === table else {
            // ほかのアプリから落としたフォルダは、パネルの地と同じく登録として受ける（SPEC 6.1）
            let op = (window.contentView as? PanelContentView)?.validateForwarded(info) ?? []
            if !op.isEmpty { tableView.setDropRow(-1, dropOperation: .on) }
            return op
        }
        guard draggedPinnedIDs != nil else { return [] }
        let limit = pinnedRowCount
        if op == .on || row > limit {
            tableView.setDropRow(min(row, limit), dropOperation: .above)
        }
        return .move
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        guard (info.draggingSource as? NSTableView) === table else {
            return (window.contentView as? PanelContentView)?.acceptForwarded(info) ?? false
        }
        guard let ids = draggedPinnedIDs else { return false }
        // 落とした位置の行がドラッグ中の行なら、その後ろの、ドラッグしていない最初のピン留めの前に入れる
        let moving = Set(ids)
        let before = (row..<pinnedRowCount).lazy.compactMap { self.rows[$0].clipItem?.id }.first { !moving.contains($0) }
        model.history.movePinned(ids, before: before)
        model.historyDidChange()
        selectionOrder = ids.map(\.uuidString)
        reload(selectFirst: false)
        return true
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        switch rows[row] {
        case .item(let i): return ItemWriter.dragWriter(i)
        case .snippet(_, let s): return s.body as NSString
        case .file(let f): return f.url as NSURL
        case .snippetFolder: return nil
        }
    }
}

extension PanelController: NSSearchFieldDelegate {
    func controlTextDidChange(_ obj: Notification) {
        // 日本語の変換中（確定前の「とうきょう」など）は絞り込まない。確定したときにもう一度呼ばれる
        // （変換中に一覧が空になったり戻ったりせず、件数が多いときに 1 打鍵ごとに重くならないように）
        if let editor = obj.userInfo?["NSFieldEditor"] as? NSTextView, editor.hasMarkedText() { return }
        if undoingSearch {
            undoingSearch = false
            _ = searchEditSerials.popLast()
        } else if searchEditSerials.last != model.undoJournal.recorded {
            searchEditSerials.append(model.undoJournal.recorded)
        }
        reload(selectFirst: true)
        announceSearchResults()
    }
}

extension PanelController: NSWindowDelegate {
    func windowDidBecomeKey(_ notification: Notification) {
        // 見つからなかった・読めなかったフォルダが、その後で使えるようになっていれば出す
        if tab.registeredFolder != nil, folderMessage != nil { reload(selectFirst: true) }
    }

    func windowDidResignKey(_ notification: Notification) {
        // Quick Look の窓がキーを取った。キーをパネルに取り返し、↑↓←→・Space・Esc をパネルで受ける（SPEC 6.4）。
        // （Quick Look の窓は、2 回目からはキーを取った知らせを出さないことがあるので、ここでも取り返す）
        if quickLookVisible, quickLookTookKey {
            DispatchQueue.main.async { [weak self] in self?.keepKeyInPanel() }
            return
        }
        // パネルの外をクリックしたときと、別のアプリに切り替えたときも閉じる
        guard !fixed, !suppressClose, window.attachedSheet == nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.window.isKeyWindow, self.window.attachedSheet == nil, !self.suppressClose else { return }
            // Quick Look を出している間は、キーが Quick Look に移るので閉じない。
            // ほかのアプリをクリックしたときは watchOutsideClicks で閉じる
            if self.quickLookVisible { return }
            self.close()
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // 日本語の変換中の ⌘W は、パネルの操作にしない（SPEC 12.2）。閉じるボタンのクリックはそのまま効く
        if NSApp.currentEvent?.type == .keyDown, window.isComposingText { return false }
        if fixed { toggleFixed() }
        close()
        return false
    }
}
