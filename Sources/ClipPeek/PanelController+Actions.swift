import AppKit
import ClipPeekCore

extension PanelController {
    // MARK: - 操作

    @objc func doubleClicked() {
        guard table.clickedRow >= 0 else { return }
        // フォルダタブのファイルは、既定のアプリか、設定によっては注釈エディタで開く（SPEC 6.4）
        if selectionIsFiles, !insertMode { restoreNarrowedSelection(); openFiles(); return }
        activate(.normal)
    }

    /// 選んでいるのがすべてフォルダタブのファイルか（すべてのタブから探しているときは、タブではなく行の種類で決める）
    var selectionIsFiles: Bool {
        let s = selectedRows
        return !s.isEmpty && s.allSatisfy { if case .file = $0 { return true }; return false }
    }

    /// 種類（履歴・スニペット・ファイル）の違う行を一緒に選んでいるか
    var selectionMixesKinds: Bool {
        let kinds = Set(selectedRows.map { r -> Int in
            switch r {
            case .item: return 0
            case .snippet: return 1
            case .file: return 2
            case .snippetFolder: return 3
            }
        })
        return kinds.count > 1
    }

    /// エディタのカーソル位置に入れる経路か（「エディタへ入れる」モードか、固定中に直前に使っていたのがエディタ。SPEC 4.3）。
    /// この経路では「Return で書式なし」の入れ替え・⇧Return と ⌥Return の割り当て・順番に貼るを使わない
    var insertsIntoEditor: Bool {
        insertMode || (fixed && FocusTracker.shared.editorHadFocus && EditorController.shared.window.isVisible)
    }

    /// Return と「書式なしで貼る」を割り当てたキーの役割が入れ替わっているか（SPEC 5.7）。
    /// キーの案内・一覧・右クリックメニューの名前を、実際の動きに合わせるために使う
    var plainKeySwapped: Bool { model.settings.alwaysPlainText && !insertsIntoEditor }

    /// 今選んでいる項目を貼るとき、役割が入れ替わるか
    func plainKeySwapped(for items: [ClipItem]) -> Bool {
        !insertsIntoEditor && PlainTextSwap.applies(alwaysPlain: model.settings.alwaysPlainText, kinds: items.map(\.kind))
    }

    /// onPasted: 貼った（エディタに入れた）履歴の項目の id。貼れなかったときは呼ばない
    func activate(_ mode: PasteMode, onPasted: (([UUID]) -> Void)? = nil) {
        // スニペットのフォルダは、貼るのではなく中に入る（SPEC 7.2）
        if openSelectedSnippetFolder() { return }
        let selected = selectedRows
        guard !selected.isEmpty else { return }
        if selectionMixesKinds {
            HUD.shared.show(L("履歴の項目・スニペット・ファイルは、一緒には貼れません。種類ごとに選んでください", "History items, snippets, and files can’t be pasted together. Select one kind at a time."), duration: 2.5)
            return
        }
        // 固定中に、直前に使っていたのがエディタのときも、エディタのカーソル位置に入れる（SPEC 4.3）
        if insertsIntoEditor {
            let items = selectedItems
            insertIntoEditor(selected, plain: mode == .plain)
            onPasted?(PasteAndDelete.pastedIDs(items, intoEditor: true))
            return
        }
        let files = selectedFiles.map(\.url)
        let items = selectedItems
        let from = window.frame
        pasteFromPanel { target in
            if case .file = selected[0] {
                // フォルダタブのファイル: 貼る前の内容に戻し、履歴に記録しない（SPEC 5.7）
                if mode == .plain {
                    PasteService.shared.pasteText(ItemWriter.formatPaths(files.map(\.path)), target: target)
                } else {
                    PasteService.shared.paste(target: target, after: .restorePrevious) { FileWriter.write(files, to: $0) }
                }
            } else if case .snippet = selected[0] {
                // 入力欄があれば入力画面を出し、自動で入る値を埋めてから貼る（SPEC 7.3）
                SnippetExpander.paste(selected.compactMap(\.snippet), plain: mode == .plain, target: target, from: from)
            } else {
                PasteService.shared.pasteHistoryItems(items, mode: mode, target: target, onPasted: onPasted)
            }
        }
    }

    /// 修飾キーと Return に割り当てた動き（SPEC 5.7）
    func perform(_ action: ReturnAction) {
        switch action {
        case .plain: activate(.plain)
        case .sequence: startSequence(reversed: false)
        case .pasteAndDelete: pasteThenDelete()
        case .none: NSSound.beep()
        }
    }

    /// 貼った後に、その項目を履歴から消す（⌘Z で戻せる）
    func pasteThenDelete() {
        // 貼れたものだけを消す（貼り付け先を手前に出せなかったときや、まとめて貼って除いた画像は残す）
        let delay = model.settings.restoreDelay + 1
        activate(.normal) { ids in
            // 貼り付けを終えるのを待ってから消す
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { AppModel.shared.delete(ids) }
        }
    }

    /// 選んだ項目を、選んだ順（reversed なら逆順）に 1 つずつ貼り始める（SPEC 5.7）
    func startSequence(reversed: Bool) {
        if openSelectedSnippetFolder() { return }
        var selected = selectedRows
        guard !selected.isEmpty else { return }
        if insertsIntoEditor { return activate(.plain) }
        if reversed { selected.reverse() }
        let plain = model.settings.alwaysPlainText
        // 始められないと分かっているとき（自動で貼り付けない設定、許可がない）は、入力画面を出さない。理由は SequencePaster が知らせる
        let canStart = model.settings.autoPaste && AX.isTrusted
        let from = window.frame
        pasteFromPanel { target in
            let snippets = canStart ? selected.compactMap(\.snippet) : []
            // スニペットの入力欄は、始める前にまとめて尋ねる（SPEC 7.3）。やめたら始めない。
            // 自動で入る値も、ここで展開しておく（書くときはクリップボードを空にした後なので、{{clipboard}} が空になってしまう）
            SnippetExpander.expandEach(snippets, from: from) { contents in
                guard var contents = contents.map({ $0[...] }) else { return }
                let entries: [SequencePasteFlow.Entry] = selected.compactMap { row in
                    switch row {
                    case .item(let i):
                        let label = i.name ?? (i.kind == .text ? TextClassifier.excerpt(i.text ?? "", limit: 30) : (i.kind == .image ? L("画像", "Image") : (i.files?.first?.fileName ?? L("ファイル", "File"))))
                        return .init(label: label) { ItemWriter.write(i, mode: plain && i.kind == .text ? .plain : .normal, to: $0) }
                    case .snippet(_, let s):
                        let text = contents.popFirst()?.text ?? s.body
                        return .init(label: s.title) { pb in
                            SnippetContent(text: text, rtf: nil, imagePNG: s.imagePNG, cursorOffsetFromEnd: nil).write(to: pb)
                        }
                    case .file(let f):
                        return .init(label: f.name) { FileWriter.write([f.url], to: $0) }
                    case .snippetFolder:
                        return nil
                    }
                }
                SequencePaster.shared.start(entries, target: target)
            }
        }
    }

    /// 変換してから貼る（SPEC 5.8）。貼った後は元の項目に戻し、変換したものは履歴に残さない
    func pasteTransformed(_ text: String, original: ClipItem?) {
        pasteFromPanel { target in
            if let original {
                PasteService.shared.paste(target: target, after: .put({ ItemWriter.write(original, mode: .normal, to: $0) })) {
                    $0.setString(text, forType: .string)
                }
            } else {
                PasteService.shared.pasteText(text, target: target)
            }
        }
    }

    /// 形式を変えた色をコピーする。クリップボードに残すコピーなので、履歴にも記録する（SPEC 5.7）
    func copyText(_ text: String) {
        model.copyAndRecord(text)
        HUD.shared.show(L("「\(text)」をコピーしました", "Copied “\(text)”"), duration: 1.2)
    }

    /// 貼り付け先のアプリ。固定中は、固定ウィンドウをクリックする直前に手前にあったアプリ、それ以外はパネルを開く前のアプリ。
    /// パネルを閉じる前に読む
    var currentPasteTarget: NSRunningApplication? {
        fixed ? FocusTracker.shared.currentExternalFrontmost() : target
    }

    /// 注釈エディタで開く（SPEC 9 章）。⌘Return では、パネルを開く前のアプリに貼る
    func openAnnotationEditor(item: ClipItem) {
        let target = currentPasteTarget
        let from = window.frame
        if !fixed { close() }
        AnnotationEditorController.shared.openHistoryItem(item, target: target, from: from)
    }

    func openAnnotationEditor(file url: URL) {
        let target = currentPasteTarget
        let from = window.frame
        if !fixed { close() }
        AnnotationEditorController.shared.openFile(url, target: target, from: from)
    }

    /// パネルから貼る決まった手順: 貼り付け先を決め、パネルを隠してから貼り、固定中なら貼った後にまた出す
    func pasteFromPanel(_ paste: (_ target: NSRunningApplication?) -> Void) {
        let target = currentPasteTarget
        if fixed { self.target = target }
        let wasFixed = fixed
        hideForPaste()
        paste(target)
        if wasFixed { reappearAfterPaste() }
    }

    /// エディタや設定などの別の窓を開く前に、パネルを閉じる。固定中は、出したままにする（SPEC 4.3）
    func closeUnlessFixed() {
        guard fixed else { return close() }
        closeQuickLook()
        footer.hidePopover()
    }

    /// 貼り付けの前に、キー入力を貼り付け先へ返す
    func hideForPaste() {
        closeQuickLook()
        saveFrame()
        footer.hidePopover()
        if fixed { fixedHiding = .paste }
        // ふつうに隠すと、macOS が ClipPeek のほかの窓（開いたままのエディタなど）にキーを渡し、そこに貼ってしまう
        window.orderOutYieldingKey()
        if !fixed { stopFolderWatching() }
    }

    /// 固定中は、貼った後にまた表示する（キー入力は貼り付け先に残す）。
    /// スニペットの入力画面が開いている間は、その上に重ならないよう、閉じるまで待つ
    func reappearAfterPaste() {
        DispatchQueue.main.asyncAfter(deadline: .now() + model.settings.restoreDelay + 0.2) { [weak self] in
            guard let self else { return }
            if SnippetFillForm.shared.isOpen {
                SnippetFillForm.shared.onClosed = { [weak self] in self?.reappearAfterPaste() }
            } else {
                self.reappear()
            }
        }
    }

    /// 貼るために隠した固定ウィンドウを戻す。その間に撮影を始めたり、利用者が開き直したり閉じたりしていたら、何もしない
    func reappear() {
        guard fixed, fixedHiding == .paste else { return }
        fixedHiding = nil
        window.orderFrontRegardless()
        noteFixedActivity()
    }

    func insertIntoEditor(_ selected: [PanelRow], plain: Bool) {
        // 固定中は画像の項目も選べるので、入れられないことを知らせる（SPEC 4.6）
        let images = selected.filter { $0.clipItem?.kind == .image }.count
        if images == selected.count {
            HUD.shared.show(L("画像はエディタに入れられません", "Images can’t be inserted into the editor"))
            return
        }
        if images > 0 {
            HUD.shared.show(L("画像は除いて、エディタに入れました", "Inserted into the editor without the images"))
        }
        // スニペットだけを選んだときは、入力画面を出して埋めてから入れる
        let snippets = selected.compactMap(\.snippet)
        if !snippets.isEmpty, snippets.count == selected.count {
            let from = window.frame
            if fixed { leaveInsertModeWhileFixed() } else { close() }
            SnippetExpander.expand(snippets, separator: model.settings.separator.string, from: from) { content in
                if let content { EditorController.shared.insertAtCursor(content.text) }
            }
            return
        }
        var parts: [String] = []
        for r in selected {
            switch r {
            case .snippet(_, let s): parts.append(SnippetExpander.expandWithoutForm(s))
            case .file(let f): parts.append(ItemWriter.formatPaths([f.url.path]))
            case .snippetFolder: continue
            case .item(let i):
                switch i.kind {
                case .text:
                    if !plain, i.hasRichText, let attr = model.attributedText(for: i) {
                        parts.append(RichText.markdown(from: attr).text)
                    } else {
                        parts.append(i.text ?? "")
                    }
                case .file: parts.append(ItemWriter.pathText(i))
                case .image: continue
                }
            }
        }
        if fixed { leaveInsertModeWhileFixed() } else { close() }
        EditorController.shared.insertAtCursor(parts.joined(separator: model.settings.separator.string))
    }

    /// 固定中にエディタへ入れた後は、「エディタへ入れる」モードを解く。
    /// 次からは、直前に使っていたのがエディタかどうかで入れ先を決める（SPEC 4.3）
    private func leaveInsertModeWhileFixed() {
        guard insertMode else { return }
        insertMode = false
        updateModeLabel()
        reload(selectFirst: false)
    }

    func copySelection() {
        let items = selectedItems
        if !items.isEmpty {
            let copied = PasteService.shared.copyHistoryItems(items)
            if copied == 0 {
                HUD.shared.show(items.count == 1 ? L("画像を読み込めなかったため、コピーしませんでした", "Couldn’t load the image, so nothing was copied")
                                : L("画像はまとめてコピーできません。1 つずつコピーしてください", "Images can’t be copied together. Copy them one at a time"))
            } else if items.count == 1 {
                HUD.shared.show(L("クリップボードにコピーしました", "Copied to the clipboard"), duration: 1.2)
            } else if JoinedItems.asFiles(items.map(\.kind), plain: false), !ItemWriter.existingFiles(items).isEmpty {
                HUD.shared.show(L("\(copied) 件をファイルとしてコピーしました", "Copied \(copied) items as files"), duration: 1.2)
            } else if copied < items.count {
                HUD.shared.show(L("画像は除いて、\(copied) 件をコピーしました", "Copied \(copied) \(copied == 1 ? "item" : "items"), leaving out images"))
            } else {
                HUD.shared.show(L("\(copied) 件をつないでコピーしました", "Copied \(copied) items joined together"), duration: 1.2)
            }
        } else if case .snippet? = selectedRows.first {
            // 貼るときと同じく、選んだスニペットをすべてつなぐ（入力欄があれば尋ねる）
            let snippets = selectedRows.compactMap(\.snippet)
            let from = window.frame
            closeUnlessFixed()
            SnippetExpander.copy(snippets, from: from)
        } else if !selectedFiles.isEmpty {
            FileWriter.copyAndRecord(selectedFiles.map(\.url))
        }
    }

    // MARK: 取り消し

    /// 履歴の削除とゴミ箱を、どのタブで行ったかにかかわらず、新しいものから 1 つずつ取り消す（SPEC 5.9）
    func undoLast() {
        if FolderService.shared.refusesUndoWhileTrashing() { return }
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
        let visible = PanelTab.all
        let shown = HistoryTab.toShow(first, deletedFrom: deletedFrom[first.id]) { visible.contains(.history($0)) }
        restored.forEach { deletedFrom[$0.id] = nil }
        if let t = shown.map(PanelTab.history), t != tab {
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

    func copyPaths() {
        let paths = selectedItems.filter { $0.kind == .file }.map(ItemWriter.pathText) + selectedFiles.map { ItemWriter.formatPaths([$0.url.path]) }
        guard !paths.isEmpty else { return }
        let s = paths.joined(separator: "\n")
        model.copyAndRecord(s)
        HUD.shared.show(L("パスをコピーしました", "Copied the path"), duration: 1.2)
    }

    func togglePin() {
        let ids = selectedItems.map(\.id)
        guard !ids.isEmpty else { return }
        model.history.togglePin(ids)
        model.historyDidChange()
    }

    func deleteSelection() {
        if selectionMixesKinds {
            HUD.shared.show(L("ファイルと履歴の項目は、一緒には消せません。種類ごとに選んでください", "Files and history items can’t be deleted together. Select one kind at a time."), duration: 2.5)
            return
        }
        if selectionIsFiles { trashSelection(); return }
        let ids = selectedItems.map(\.id)
        guard !ids.isEmpty else { return }
        let firstIndex = table.selectedRowIndexes.first ?? 0
        if !searchAll, case .history(let t) = tab { ids.forEach { deletedFrom[$0] = t } }
        model.delete(ids)
        reloadKeepingPosition(near: firstIndex)
    }

    /// 消した後に一覧を読み直し、消した場所に近い行を選ぶ
    func reloadKeepingPosition(near index: Int) {
        selectionOrder = []
        reload(selectFirst: false)
        if !rows.isEmpty { selectRows([min(index, rows.count - 1)]) }
        updatePreview()
    }

    func openInEditor() {
        guard !insertMode else { return }
        if tab.registeredFolder != nil || searchAll, case .file(let f)? = selectedRows.first {
            if f.isImage { openAnnotationEditor(file: f.url) }
            return
        }
        // テキストと一緒に選んだファイルは、まとめて貼るときと同じくパスを入れる。画像は入れられない
        let hasText = selectedItems.contains { $0.kind == .text }
        let items = hasText ? selectedItems.filter { $0.kind != .image } : []
        if items.isEmpty {
            if let image = selectedItems.first(where: { $0.kind == .image || $0.isAllImageFiles }) {
                openAnnotationEditor(item: image)
            } else if case .snippet(_, let s)? = selectedRows.first {
                let target = currentPasteTarget
                let from = window.frame
                closeUnlessFixed()
                EditorController.shared.open(text: s.body, target: target, notice: nil, from: from)
            }
            return
        }
        var notice: String?
        if items.count < selectedItems.count { notice = L("画像は除きました", "Images were left out") }
        var texts: [String] = []
        for i in items {
            if i.kind == .file {
                texts.append(ItemWriter.pathText(i))
            } else if i.hasRichText, let attr = model.attributedText(for: i) {
                let r = RichText.markdown(from: attr)
                texts.append(r.text)
                if r.lostFormatting { notice = L("Markdown にできない書式（文字の色や大きさなど）を外しました", "Removed formatting that Markdown can’t express (such as text color and size)") }
            } else {
                texts.append(i.text ?? "")
            }
        }
        let target = currentPasteTarget
        let from = window.frame
        closeUnlessFixed()
        EditorController.shared.open(text: texts.joined(separator: model.settings.separator.string), target: target, notice: notice, from: from)
    }
}
