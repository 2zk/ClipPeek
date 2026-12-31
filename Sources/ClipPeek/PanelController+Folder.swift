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

    /// ダブルクリックの 1 回目で 1 つに絞った選択を、元に戻す（SPEC 6.4）
    func restoreNarrowedSelection() {
        // 1 回目のクリックで 1 つに絞ったので、元の選択（選んだ順も）に戻してから開く。
        // 1 回目のクリックが届かないことがあるので、今のダブルクリックで絞ったときに限る（前の選択を開かないように）
        let narrowed = narrowedSelection
        narrowedSelection = nil
        if let narrowed, selectionOrder == [narrowed.id],
           ProcessInfo.processInfo.systemUptime - narrowed.at <= NSEvent.doubleClickInterval {
            let ids = Set(narrowed.previous)
            selectionOrder = narrowed.previous
            table.selectRowIndexes(IndexSet(rows.indices.filter { ids.contains(rows[$0].id) }), byExtendingSelection: false)
        }
    }

    func gridDoubleClicked() {
        restoreNarrowedSelection()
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
        let urls = selectedFiles.map(\.url).filter { !FolderService.shared.trashing.contains($0) }
        guard !urls.isEmpty else { return }
        let firstIndex = table.selectedRowIndexes.first ?? 0
        let go = { [weak self] in
            FolderService.shared.trash(urls) { ok in
                guard let self else { return }
                HUD.shared.show(FolderService.trashMessage(urls, ok: ok), duration: 2)
                self.reloadKeepingPosition(near: firstIndex)
            }
        }
        guard alwaysConfirm || model.settings.confirmTrash else { go(); return }
        let alert = FolderService.trashAlert(urls, offersSuppression: !alwaysConfirm)
        runSheet(alert) { resp in
            guard resp == .alertFirstButtonReturn else { return }
            if !alwaysConfirm, alert.suppressionButton?.state == .on {
                AppModel.shared.updateSettings { $0.confirmTrash = false }
            }
            go()
        }
    }

    func undoTrash() {
        let r = FolderService.shared.undoTrash()
        if !r.restored.isEmpty {
            // 戻したファイルのフォルダタブを開く
            let dir = r.restored[0].deletingLastPathComponent().path
            let visible = PanelTab.all
            let folders = model.settings.folders.filter { visible.contains(.folder($0.id)) }
            // 今のタブに出るなら移らない。サブフォルダの中身もまとめて出しているタブも探す
            let shown = folders.first { tab == .folder($0.id) && $0.covers(directory: dir) }
                ?? folders.first { $0.isAt(dir) } ?? folders.first { $0.covers(directory: dir) }
            if let f = shown, tab != .folder(f.id) { select(tab: .folder(f.id)) }
            awaitedFiles = (r.restored.map(\.path), Date().addingTimeInterval(5))
            selectionOrder = r.restored.map(\.path)
            reload(selectFirst: false)
        }
        r.showMessage()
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
                if self.showsFolderTab, let folder = self.tab.registeredFolder {
                    if !folder.shows(fileNamed: name) {
                        HUD.shared.show(L("名前を変更しました。このタブで表示しない種類のため、一覧から外れます", "Renamed. It’s no longer listed because this tab doesn’t show that file type."), duration: 3)
                    }
                } else {
                    // すべてのタブからの検索では、いまのタブではなく、ファイルのあるフォルダの設定で判断する
                    let folders = self.model.settings.folders.filter { PanelTab.all.contains(.folder($0.id)) }
                    if RegisteredFolder.hidesFile(named: name, directory: dest.deletingLastPathComponent().path, in: folders) {
                        HUD.shared.show(L("名前を変更しました。フォルダタブで表示しない種類のため、一覧から外れます", "Renamed. It’s no longer listed because its folder tab doesn’t show that file type."), duration: 3)
                    }
                }
            } catch {
                HUD.shared.show(L("名前を変更できませんでした", "Couldn’t rename the file"))
            }
        }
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

    func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forItemsAt indexPaths: Set<IndexPath>) {
        grid.dragged = true
        ItemWriter.addRemainingFiles(of: indexPaths.map(\.item).sorted().filter(rows.indices.contains).compactMap { rows[$0].clipItem }, to: session.draggingPasteboard)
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
