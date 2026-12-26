import AppKit
import ClipPeekCore

extension PanelController {
    // MARK: - フォルダタブのグリッド表示（SPEC 6.3）

    /// すべてのタブから探しているときは、いろいろな種類が混ざるのでリストで出す
    var gridActive: Bool {
        guard !searchAll else { return false }
        if tab == .history(.image) { return model.settings.imageTabGrid && !insertMode }
        return tab.registeredFolder?.viewMode == .grid
    }

    /// サムネイル表示とリスト表示を切り替えられるタブか（フォルダタブと画像タブ）
    var viewModeSwitchable: Bool { tab.registeredFolder != nil || tab == .history(.image) }

    var gridSide: CGFloat { CGFloat(model.settings.folderThumbnailSize.side) }

    func updateGridVisibility() {
        viewModeButton.isHidden = !viewModeSwitchable || insertMode || searchAll
        let grid = gridActive
        tableScroll.isHidden = grid
        gridScroll.isHidden = !grid
        if viewModeSwitchable {
            let toList = grid
            viewModeButton.image = NSImage(systemSymbolName: toList ? "list.bullet" : "square.grid.2x2",
                                           accessibilityDescription: toList ? L("リスト表示にする", "Show as List") : L("サムネイル表示にする", "Show as Thumbnails"))
            viewModeButton.toolTip = toList ? L("リスト表示にする", "Show as List") : L("サムネイル表示にする", "Show as Thumbnails")
            viewModeButton.setAccessibilityLabel(viewModeButton.toolTip)
        }
        let side = gridSide
        // フォルダタブは、名前を 2 行まで出す分だけ高くする（SPEC 6.3）
        let size = NSSize(width: side, height: side + (tab.registeredFolder != nil ? 36 : 22))
        if gridLayout.itemSize != size { gridLayout.itemSize = size }
    }

    /// 1 行に並ぶサムネイルの数（↑↓ で 1 行分動くため）
    var gridColumns: Int {
        GridGeometry.columns(width: Double(gridScroll.contentView.bounds.width), itemWidth: Double(gridSide),
                             spacing: Double(gridLayout.minimumInteritemSpacing), inset: Double(gridLayout.sectionInset.left))
    }

    /// table の選択を grid に写す
    func syncGridSelection() {
        // grid のクリックから来たときは、grid がもう同じ選択を持っている
        guard gridActive, !syncingGrid else { return }
        syncingGrid = true
        defer { syncingGrid = false }
        let paths = Set(table.selectedRowIndexes.filter { $0 < grid.numberOfItems(inSection: 0) }.map { IndexPath(item: $0, section: 0) })
        if grid.selectionIndexPaths != paths { grid.selectionIndexPaths = paths }
        if let c = cursorRow ?? table.selectedRowIndexes.last, c < grid.numberOfItems(inSection: 0) {
            grid.scrollToItems(at: [IndexPath(item: c, section: 0)], scrollPosition: .nearestHorizontalEdge)
        }
    }

    @objc func toggleViewMode() {
        if tab == .history(.image) {
            model.updateSettings { $0.imageTabGrid.toggle() }
            reload(selectFirst: false)
            return
        }
        guard let folder = tab.registeredFolder else { return }
        let next: RegisteredFolder.ViewMode = folder.viewMode == .grid ? .list : .grid
        model.updateSettings { s in
            if let i = s.folders.firstIndex(where: { $0.id == folder.id }) { s.folders[i].viewMode = next }
        }
        reload(selectFirst: false)
    }

    func gridDoubleClicked() {
        // 画像タブのグリッドは、リストと同じくダブルクリックで貼る
        if insertMode || tab.registeredFolder == nil { activate(.normal) } else { openFiles() }
    }

    /// 画像を注釈エディタで開く設定のときは、画像だけをエディタで開く（SPEC 6.4、11.3）
    private func openWithEditorIfSet(_ urls: [URL]) -> Bool {
        guard model.settings.folderImageDoubleClick == .annotationEditor, urls.count == 1, let u = urls.first,
              FileRef.imageExtensions.contains(u.pathExtension.lowercased()) else { return false }
        openAnnotationEditor(file: u)
        return true
    }

    /// パネルに落としたフォルダを登録し、そのタブを開く（SPEC 6.1）
    func registerDroppedFolders(_ urls: [URL]) -> Bool {
        var added: [RegisteredFolder] = []
        var firstExisting: RegisteredFolder?
        model.updateSettings { s in
            for u in urls {
                let path = u.standardizedFileURL.path
                let r = s.registerFolder(path: path, name: FileManager.default.displayName(atPath: path))
                if r.added { added.append(r.folder) } else { firstExisting = firstExisting ?? r.folder }
            }
        }
        // 隠していたタブなら表示に戻す
        let target = added.first ?? firstExisting
        if let t = target, !PanelTab.all.contains(.folder(t.id)) {
            model.updateSettings { $0.hiddenTabs.removeAll { $0 == PanelTab.folder(t.id).key } }
        }
        if let t = target {
            select(tab: .folder(t.id))
            window.makeKey()
        }
        if added.isEmpty {
            HUD.shared.show(L("そのフォルダはもう登録してあります", "That folder has already been added"))
        } else {
            let names = added.map { L("「\($0.name)」", "“\($0.name)”") }.joined(separator: L("、", ", "))
            HUD.shared.show(L("\(names)をフォルダタブに登録しました（設定で名前や表示する種類を変えられます）", "Added \(names) as a folder tab (you can change the name and file types in Settings)"), duration: 3)
        }
        return target != nil
    }

    func folderRows(query: String) -> [PanelRow] {
        folderMessage = nil
        guard let folder = tab.registeredFolder else { return [] }
        FolderService.shared.stopWatching(except: [folder.id])
        FolderService.shared.watch(folder) { [weak self] in self?.folderDidChange() }
        switch FolderService.shared.list(folder) {
        case .ok(let entries):
            let q = query.trimmingCharacters(in: .whitespaces)
            let search = SearchQuery(q)
            let hits = q.isEmpty ? entries : entries.filter { search.matches($0.searchName) }
            return hits.map(PanelRow.file)
        case .denied:
            folderMessage = L("アクセスが許可されていません: \((folder.path as NSString).abbreviatingWithTildeInPath)\nシステム設定 > プライバシーとセキュリティ > ファイルとフォルダ（またはフルディスクアクセス）で ClipPeek に許可してください。", "Access not allowed: \((folder.path as NSString).abbreviatingWithTildeInPath)\nAllow ClipPeek in System Settings > Privacy & Security > Files and Folders (or Full Disk Access).")
        case .missing:
            folderMessage = L("フォルダが見つかりません: \((folder.path as NSString).abbreviatingWithTildeInPath)\n設定でフォルダを登録し直してください。", "Folder not found: \((folder.path as NSString).abbreviatingWithTildeInPath)\nAdd the folder again in Settings.")
        }
        return []
    }

    /// フォルダの中身が増えたり消えたりしたら、一覧に反映する（SPEC 6.2）
    func folderDidChange() {
        guard window.isVisible, tab.registeredFolder != nil else { return }
        // 続けて届く知らせをまとめる
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(reloadKeepingSelection), object: nil)
        perform(#selector(reloadKeepingSelection), with: nil, afterDelay: 0.2)
    }

    @objc func reloadKeepingSelection() {
        guard window.isVisible else { return }
        reload(selectFirst: false)
    }

    // MARK: - フォルダタブの操作（SPEC 6.4）

    /// フォルダタブの中身を見ているか（すべてのタブから探しているときは、種類が混ざるので含めない）
    var showsFolderTab: Bool { tab.registeredFolder != nil && !searchAll }

    func openFiles() {
        let urls = selectedFiles.map(\.url)
        guard !urls.isEmpty else { return }
        if openWithEditorIfSet(urls) { return }
        if !fixed { close() }
        for u in urls { NSWorkspace.shared.open(u) }
    }

    /// ファイルをゴミ箱に入れる。「次回から確認しない」を選ぶまでは確かめる。
    /// alwaysConfirm は、押し間違えやすい Delete だけのとき。その設定によらず毎回確かめる
    func trashSelection(alwaysConfirm: Bool = false) {
        let urls = selectedFiles.map(\.url)
        guard !urls.isEmpty else { return }
        let firstIndex = table.selectedRowIndexes.first ?? 0
        let go = { [weak self] in
            FolderService.shared.trash(urls) { ok in
                guard let self else { return }
                let what = urls.count == 1 ? L("「\(urls[0].lastPathComponent)」", "“\(urls[0].lastPathComponent)”") : L("\(urls.count) 個のファイル", "\(urls.count) files")
                HUD.shared.show(ok ? L("\(what)をゴミ箱に入れました（⌘Z で戻せます）", "Moved \(what) to the Trash (⌘Z to undo)") : L("ゴミ箱に入れられないファイルがありました", "Some files couldn’t be moved to the Trash"), duration: 2)
                self.reloadKeepingPosition(near: firstIndex)
            }
        }
        guard alwaysConfirm || model.settings.confirmTrash else { go(); return }
        let alert = NSAlert()
        alert.messageText = urls.count == 1 ? L("「\(urls[0].lastPathComponent)」をゴミ箱に入れます", "Move “\(urls[0].lastPathComponent)” to the Trash?") : L("\(urls.count) 個のファイルをゴミ箱に入れます", "Move \(urls.count) files to the Trash?")
        alert.informativeText = L("履歴から消すのと違い、フォルダの中の実際のファイルが macOS のゴミ箱に移ります。直後なら ⌘Z で元の場所に戻せます。", "Unlike deleting from history, this moves the actual files in the folder to the macOS Trash. You can put them back right away with ⌘Z.")
        alert.addButton(withTitle: L("ゴミ箱に入れる", "Move to Trash"))
        alert.addButton(withTitle: L("キャンセル", "Cancel"))
        if !alwaysConfirm {
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = L("次回から確認しない", "Don’t ask again")
        }
        runSheet(alert) { resp in
            guard resp == .alertFirstButtonReturn else { return }
            if !alwaysConfirm, alert.suppressionButton?.state == .on {
                AppModel.shared.updateSettings { $0.confirmTrash = false }
            }
            go()
        }
    }

    /// 履歴の削除とゴミ箱を、どのタブで行ったかにかかわらず、新しいものから 1 つずつ取り消す（SPEC 5.9）
    func undoLast() {
        let next = model.undoJournal.popNext { [model] kind in
            switch kind {
            case .historyDelete: return model.history.hasUndoableDelete()
            case .fileTrash: return FolderService.shared.canUndoTrash
            }
        }
        switch next {
        case .historyDelete?: restoreDeleted()
        case .fileTrash?: undoTrash()
        case nil:
            // 記録の上限を超えて順番がわからなくなったゴミ箱も、残っていれば戻す
            if FolderService.shared.canUndoTrash { undoTrash() } else { HUD.shared.show(L("取り消せる操作はありません", "Nothing to undo"), duration: 1.5) }
        }
    }

    /// 削除した項目を戻し、そのタブに切り替えて選んだ状態で見せる
    func restoreDeleted() {
        let result = model.undoDelete()
        guard let restored = result?.restored, let first = restored.first else {
            if result?.hadDuplicates == true {
                // 消した後に同じ内容をまたコピーしていたため、戻さずに今ある項目を残した
                HUD.shared.show(L("同じ内容がすでに履歴にあるため、戻す項目はありません", "Nothing to restore because the same content is already in the history"), duration: 2)
            } else {
                HUD.shared.show(L("戻せる項目はありません", "Nothing to restore"), duration: 1.5)
            }
            return
        }
        var message = restored.count == 1 ? L("削除した項目を戻しました", "Restored the deleted item") : L("削除した \(restored.count) 件を戻しました", "Restored \(restored.count) deleted items")
        if let t = HistoryTab.allCases.first(where: { $0.contains(first) }).map(PanelTab.history), t != tab {
            if PanelTab.all.contains(t) {
                select(tab: t)
            } else {
                message += L("（\(t.hiddenNotice)）", " (\(t.hiddenNotice))")
            }
        }
        selectionOrder = restored.map(\.id.uuidString)
        reload(selectFirst: false)
        HUD.shared.show(message, duration: 1.5)
    }

    func undoTrash() {
        let r = FolderService.shared.undoTrash()
        var messages: [String] = []
        if !r.restored.isEmpty {
            messages.append(r.restored.count == 1 ? L("「\(r.restored[0].lastPathComponent)」を元の場所に戻しました", "Put “\(r.restored[0].lastPathComponent)” back") : L("\(r.restored.count) 個のファイルを元の場所に戻しました", "Put \(r.restored.count) files back"))
            // 戻したファイルのフォルダタブを開く
            let dir = r.restored[0].deletingLastPathComponent().path
            if let f = model.settings.folders.first(where: { $0.isAt(dir) }),
               tab != .folder(f.id), PanelTab.all.contains(.folder(f.id)) {
                select(tab: .folder(f.id))
            }
            selectionOrder = r.restored.map(\.path)
            reload(selectFirst: false)
        }
        if !r.blocked.isEmpty {
            messages.append(L("元の場所に同じ名前のファイルがあるため戻せないものがあります（\(r.blocked.map(\.lastPathComponent).joined(separator: "、"))）。ゴミ箱に残っています", "Some files couldn’t be put back because a file with the same name exists in the original location (\(r.blocked.map(\.lastPathComponent).joined(separator: ", "))). They remain in the Trash."))
        }
        if !r.gone.isEmpty {
            messages.append(L("ゴミ箱に見つからないものがありました（\(r.gone.map(\.lastPathComponent).joined(separator: "、"))）", "Some files weren’t found in the Trash (\(r.gone.map(\.lastPathComponent).joined(separator: ", ")))"))
        }
        HUD.shared.show(messages.isEmpty ? L("戻せるファイルはありません", "No files to put back") : messages.joined(separator: "\n"), duration: messages.count > 1 || !r.blocked.isEmpty ? 4 : 1.5)
    }

    func renameFile(_ f: FolderEntry) {
        let alert = NSAlert()
        alert.messageText = L("名前を変更", "Rename")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.stringValue = f.name
        alert.accessoryView = field
        alert.addButton(withTitle: L("変更", "Rename"))
        alert.addButton(withTitle: L("キャンセル", "Cancel"))
        alert.window.initialFirstResponder = field
        runSheet(alert) { [weak self] resp in
            guard let self else { return }
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard resp == .alertFirstButtonReturn, !name.isEmpty, name != f.name else { return }
            guard !name.contains("/"), !name.hasPrefix(".") else {
                HUD.shared.show(L("その名前は使えません", "That name can’t be used"))
                return
            }
            let dest = f.url.deletingLastPathComponent().appendingPathComponent(name)
            // 大文字・小文字だけの変更は、区別しないボリュームでは自分自身に当たるので確かめない
            let caseOnly = name.caseInsensitiveCompare(f.name) == .orderedSame
            if !caseOnly, FileManager.default.fileExists(atPath: dest.path) {
                HUD.shared.show(L("同じ名前のファイルがあります", "A file with that name already exists"))
                return
            }
            do {
                try FileManager.default.moveItem(at: f.url, to: dest)
                FolderService.shared.invalidateLists()
                self.selectionOrder = [dest.path]
                self.reload(selectFirst: false)
                if let folder = self.tab.registeredFolder, !folder.shows(fileNamed: name) {
                    HUD.shared.show(L("名前を変更しました。このタブで表示しない種類のため、一覧から外れます", "Renamed. It’s no longer listed because this tab doesn’t show that file type."), duration: 3)
                }
            } catch {
                HUD.shared.show(L("名前を変更できませんでした", "Couldn’t rename the file"))
            }
        }
    }

    @objc func toggleFixed() {
        fixed.toggle()
        fixButton.state = fixed ? .on : .off
        fixButton.toolTip = fixed ? L("固定をやめる（⌘L）", "Stop keeping the panel open (⌘L)") : L("固定ウィンドウにする（⌘L）", "Keep the panel open as a window (⌘L)")
        window.becomesKeyOnlyIfNeeded = false
        window.collectionBehavior = fixed ? [.canJoinAllSpaces, .fullScreenAuxiliary] : [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        // 固定に切り替えたときのタブ（SPEC 4.3。既定は「そのまま」）
        if fixed, model.settings.fixedTab == .lastFolder, let key = model.settings.lastFolderTab,
           let t = PanelTab(key: key), PanelTab.all.contains(t), t != tab {
            select(tab: t)
        }
        noteFixedActivity()
        updateFooter()
    }

    /// 固定中に操作したことを覚える。設定の秒数だけ操作がなければ隠す（SPEC 4.3。既定はオフ）
    func noteFixedActivity() {
        autoHideWork?.cancel()
        let seconds = model.settings.fixedAutoHideSeconds
        guard fixed, seconds > 0 else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.fixed else { return }
            // 保存パネルなどを出すために一時的に隠している間は、戻ってから数え直す
            guard self.window.isVisible else {
                if NSApp.modalWindow != nil { self.noteFixedActivity() }
                return
            }
            // ポインタが乗っている間、シートやメニュー、ドラッグの最中は隠さない
            if NSMouseInRect(NSEvent.mouseLocation, self.window.frame, false) || self.window.attachedSheet != nil
                || NSEvent.pressedMouseButtons != 0 || NSApp.modalWindow != nil {
                return self.noteFixedActivity()
            }
            self.hideWhileFixed()
        }
        autoHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + TimeInterval(seconds), execute: work)
    }

    /// ⌘Y / Space。画像とファイル（フォルダタブと履歴）は Quick Look、文字やスニペットはパネルの中の大きなプレビュー（SPEC 5.3）
    func togglePreview() {
        if quickLookWanted { closeQuickLook(); return }
        switch quickLookSelection(selectedRows) {
        case .ready, .checking:
            showQuickLook()
        case .panel, .unavailable:
            // フォルダタブで何も選んでいないときは、見せるものがない
            if !showsFolderTab { toggleLargePreview() }
        }
    }
}

// MARK: - グリッドのデータ

extension PanelController: NSCollectionViewDataSource, NSCollectionViewDelegate {
    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        gridActive ? rows.count : 0
    }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: GridCell.id, for: indexPath)
        if let cell = item as? GridCell, rows.indices.contains(indexPath.item) {
            switch rows[indexPath.item] {
            case .file(let f): cell.configure(f, side: gridSide)
            case .item(let clip): cell.configure(clip, side: gridSide)
            case .snippet, .snippetFolder: break
            }
            cell.onDoubleClick = { [weak self] in self?.gridDoubleClicked() }
        }
        return item
    }

    // クリックでは「外す」「選ぶ」が続けて届く。途中の空の選択でプレビューや Quick Look を閉じないよう、まとめて 1 回扱う
    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) { scheduleGridSelectionChanged() }
    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) { scheduleGridSelectionChanged() }

    func scheduleGridSelectionChanged() {
        guard !syncingGrid, !gridSelectionPending else { return }
        gridSelectionPending = true
        DispatchQueue.main.async { [weak self] in
            self?.gridSelectionPending = false
            self?.gridSelectionChanged()
        }
    }

    /// クリックで選んだものを table に写す（選択の元は table）
    func gridSelectionChanged() {
        guard !syncingGrid else { return }
        let idx = IndexSet(grid.selectionIndexPaths.map(\.item).filter { rows.indices.contains($0) })
        // クリックしたものを起点にしてから table に写す（古い起点へ巻き戻してスクロールしないため）
        if let last = idx.last { cursorRow = last }
        // プレビュー・Quick Look・足元の表示は、table の選択の知らせ（tableViewSelectionDidChange）で更新する
        syncingGrid = true
        table.selectRowIndexes(idx, byExtendingSelection: false)
        syncingGrid = false
    }

    func collectionView(_ collectionView: NSCollectionView, canDragItemsAt indexPaths: Set<IndexPath>, with event: NSEvent) -> Bool { true }

    func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> NSPasteboardWriting? {
        guard rows.indices.contains(indexPath.item) else { return nil }
        switch rows[indexPath.item] {
        case .file(let f): return f.url as NSURL
        case .item(let clip): return ItemWriter.dragWriter(clip)
        case .snippet, .snippetFolder: return nil
        }
    }
}
