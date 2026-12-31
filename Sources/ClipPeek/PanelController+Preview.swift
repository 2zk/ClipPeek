import AppKit
import ClipPeekCore

extension PanelController {
    // MARK: - 表示

    /// 足元には、今できる操作のキーだけを大事な順に出す（SPEC 4.2）。
    /// 選んでいるものの名前はプレビュー欄、固定や絞り込みなどの状態は上に出す
    func updateFooter() {
        footer.note = nil
        // スニペットのフォルダを選んでいるときは、貼るキーではなく開くキーを出す（SPEC 7.2）
        if selectedSnippetFolder != nil {
            footer.hints = [
                KeyHint("→ Return", L("開く", "Open")),
                // 固定中の Esc では閉じない
                fixed ? nil : KeyHint("Esc", L("閉じる", "Close")),
            ].compactMap { $0 }
            return
        }
        // ← は、検索欄に文字があるときは検索欄のカーソルを動かす
        let back = showsSnippetTab && snippetFolderFilter != nil && searchField.stringValue.isEmpty
            ? KeyHint("←", L("フォルダの一覧", "Folders")) : nil
        if insertsIntoEditor {
            footer.hints = [
                KeyHint("Return", L("エディタに入れる", "Insert into Editor")),
                back,
                KeyHint("⇧Return", L("プレーンテキストで入れる", "Insert as Plain Text")),
                fixed ? nil : KeyHint("Esc", L("閉じる", "Close")),
            ].compactMap { $0 }
            return
        }
        let s = model.settings
        if !s.autoPaste { footer.note = L("自動で貼り付けない設定です。選ぶとクリップボードに入ります。", "Auto-paste is off. Selecting an item copies it to the clipboard.") }
        // 検索欄に文字があるときの ⌘Delete と Space は検索欄に効くので、いつでも効くキーを出す
        let searching = !searchField.stringValue.isEmpty
        let paste = KeyHint("Return", s.autoPaste ? L("貼り付け", "Paste") : L("クリップボードへ", "To Clipboard"))
        let copy = KeyHint("⌘C", L("コピー", "Copy"))
        let preview = KeyHint(searching ? "⌘Y" : "Space", L("プレビュー", "Preview"))
        let undo = searching ? nil : KeyHint("⌘Z", L("戻す", "Undo"))
        let menu = KeyHint("⌃Return", L("メニュー", "Menu"))
        var firstIsSnippet = false
        if case .snippet? = selectedRows.first { firstIsSnippet = true }
        let hints: [KeyHint?]
        if showsFolderTab || selectionIsFiles {
            hints = [
                paste,
                KeyHint(searching ? "⇧⌘Delete" : showsFolderTab ? "Delete" : "⌘Delete", L("ゴミ箱", "Trash")),
                undo,
                showsFolderTab && !searching ? KeyHint("⌘A", L("すべて選択", "Select All")) : nil,
                copy, preview,
                s.shiftReturn.appliesToFolderFiles ? returnHint("⇧Return", s.shiftReturn, plain: L("パス", "Path")) : nil,
                KeyHint(L("ダブルクリック", "Double-click"), L("開く", "Open")),
                KeyHint("⌥⌘C", L("パスをコピー", "Copy Path")),
                s.optionReturn.appliesToFolderFiles ? returnHint("⌥Return", s.optionReturn, plain: L("パス", "Path")) : nil,
                menu,
            ]
        } else if firstIsSnippet || (tab == .snippets && !searchAll) {
            hints = [paste, back, copy, KeyHint("⌘E", L("編集", "Edit")), preview]
        } else {
            // ファイルの項目は、設定にかかわらずパスを貼る（SPEC 5.7）
            let isFile = selectedItems.first?.kind == .file
            let plain = isFile ? L("パス", "Path") : plainKeySwapped(for: selectedItems) ? L("書式付き", "Rich Text") : L("書式なし", "Plain Text")
            hints = [
                paste,
                KeyHint(searching ? "⇧⌘Delete" : "⌘Delete", L("削除", "Delete")),
                copy,
                returnHint("⇧Return", s.shiftReturn, plain: plain),
                KeyHint("⌘P", L("ピン", "Pin")),
                KeyHint("⌘E", L("編集", "Edit")),
                preview, undo,
                returnHint("⌥Return", s.optionReturn, plain: plain),
                menu,
            ]
        }
        footer.hints = hints.compactMap { $0 }
    }

    /// ⇧Return / ⌥Return は、設定の割り当てに合わせる（SPEC 5.7）
    private func returnHint(_ key: String, _ action: ReturnAction, plain: String) -> KeyHint? {
        switch action {
        case .plain: return KeyHint(key, plain)
        case .sequence: return KeyHint(key, L("順番に貼る", "Paste in Sequence"))
        case .pasteAndDelete: return KeyHint(key, L("貼って消す", "Paste and Delete"))
        case .none: return nil
        }
    }

    /// 選んだファイルの名前。nil なら出さない。path は、乗せたときに出すフルパス
    func setPreviewTitle(_ title: String?, path: String? = nil) {
        previewTitle.stringValue = title ?? ""
        previewTitle.isHidden = title == nil
        previewTitle.toolTip = path
    }

    /// ファイルのあるフォルダ（名前は previewTitle に出すので、くり返さない）
    private static func folderText(_ path: String) -> String {
        ((path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath
    }

    func updateBanner() {
        var messages: [String] = []
        bannerAction = nil
        var buttonTitle: String?
        func offer(_ title: String, _ action: @escaping () -> Void) {
            guard bannerAction == nil else { return }
            buttonTitle = title
            bannerAction = action
        }
        if let e = model.storageError { messages.append(e) }
        if !AX.isTrusted {
            messages.append(L("「\(Permissions.accessibilityName)」が許可されていないため、選んだものはクリップボードに入れるだけになります。", "“\(Permissions.accessibilityName)” isn’t allowed, so selected items are only copied to the clipboard."))
            offer(L("許可する", "Allow")) { Permissions.openAccessibilitySettings() }
        }
        if !Permissions.pasteboardAlwaysAllowed {
            messages.append(L("クリップボードの読み取りを「常に許可」にすると、確認なしで履歴を記録できます。", "Set clipboard access to “Always Allow” to record history without being asked."))
            offer(L("システム設定を開く", "Open System Settings")) { Permissions.openPasteboardSettings() }
        }
        if model.temporaryMode {
            messages.append(L("一時履歴モード中です。普段の履歴とピン留めを隠しています。終えると、この間の履歴は消えます。", "Temporary history mode is on. Your usual history and pinned items are hidden. When you end it, the history from this period is erased."))
            offer(L("終える", "End")) { AppModel.shared.requestExitTemporaryMode() }
        }
        if let p = model.pause.label {
            messages.append(p)
            offer(L("再開する", "Resume")) { AppModel.shared.pause = .none }
        }
        let skipped = model.skippedSincePanel.filter { $0.1 != .paused }
        if !skipped.isEmpty {
            let reasons = Set(skipped.map(\.1.rawValue).map(T)).sorted().joined(separator: L("、", ", "))
            messages.append(L("前回開いてから、記録しなかったものが \(skipped.count) 件あります（\(reasons)）",
                               skipped.count == 1 ? "1 item wasn’t recorded since you last opened the panel (\(reasons))" : "\(skipped.count) items weren’t recorded since you last opened the panel (\(reasons))"))
            // クリックで、いつ・なぜ記録しなかったかの一覧を出す（SPEC 4.1）
            offer(L("理由を見る", "Show Reasons")) { [weak self] in self?.showSkippedReasons(skipped) }
        }
        bannerBox.isHidden = messages.isEmpty
        bannerLabel.stringValue = messages.joined(separator: "\n")
        bannerButton.isHidden = buttonTitle == nil
        bannerButton.title = buttonTitle ?? ""
    }

    func showSkippedReasons(_ skipped: [(Date, PrivacyFilter.Reason)]) {
        let a = NSAlert()
        a.messageText = L("記録しなかったもの（\(skipped.count) 件）", "Not Recorded (\(skipped.count))")
        let f = DateFormatter()
        f.dateFormat = "M/d HH:mm:ss"
        a.informativeText = skipped.suffix(30).map { "\(f.string(from: $0.0))　\(T($0.1.rawValue))" }.joined(separator: "\n")
            + L("\n\n記録しなかった内容そのものは、どこにも残していません。", "\n\nThe content that wasn’t recorded is not kept anywhere.")
        a.addButton(withTitle: "OK")
        runSheet(a) { _ in }
    }

    @objc func bannerClicked() {
        bannerAction?()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.updateBanner() }
    }

    /// プレビューに出す文字数の上限（大きなコピーで、矢印キーの操作が止まらないように）
    static let previewLimit = 50_000

    static func clipped(_ s: String) -> String {
        guard s.utf16.count > previewLimit else { return s }
        return String(s.prefix(previewLimit)) + L("\n…（長いため、ここまでを表示しています）", "\n… (too long; showing only up to here)")
    }

    /// プレビューに書式なしの文字を入れる。
    /// `previewText.string = ...` だと直前に出した書式付きの文字の書式（コピー元の背景色など）が引き継がれ、
    /// 黒い背景に黒い文字のように読めなくなるため、書式ごと入れ替える
    func setPreviewPlain(_ s: String, fontSize: CGFloat? = nil) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize ?? textSize.titleSize - 1),
            .foregroundColor: NSColor.labelColor,
        ]
        previewText.typingAttributes = attrs
        previewText.textStorage?.setAttributedString(NSAttributedString(string: s, attributes: attrs))
    }

    func updatePreview() {
        previewGeneration += 1
        let selected = selectedRows
        previewImage.image = nil
        previewImage.isHidden = true
        previewTextScroll.isHidden = false
        previewInfo.stringValue = ""
        setPreviewTitle(nil)
        setPreviewPlain("")
        linkButton.isHidden = true
        defer { updateFooter() }
        updateEmptyState()
        guard let first = selected.first else {
            // 空のときの理由と次にできることは、一覧の真ん中に出す（updateEmptyState）
            if showsFolderTab, !rows.isEmpty { setPreviewTitle(L("\(rows.count) 個のファイル", rows.count == 1 ? "1 file" : "\(rows.count) files")) }
            return
        }
        let files = selected.compactMap(\.folderEntry)
        if files.count > 1, files.count == selected.count {
            // 何を選んだかを確かめられるよう、パスではなく名前を並べる
            setPreviewTitle(L("\(files.count) 個のファイルを選択", "\(files.count) files selected"))
            setPreviewPlain(Self.clipped(files.map(\.searchName).joined(separator: "\n")))
            let total = ByteCountFormatter.string(fromByteCount: files.reduce(0) { $0 + Int64($1.size) }, countStyle: .file)
            previewInfo.stringValue = L("合計 \(total)　まとめてファイルとして貼ります", "\(total) in total　Pasted together as files")
            return
        }
        let items = selected.compactMap(\.clipItem)
        if items.count == selected.count, JoinedItems.asFiles(items.map(\.kind), plain: false) {
            let names = items.flatMap { ($0.files ?? []).map(\.fileName) }
            setPreviewTitle(L("\(names.count) 個のファイルを選択", "\(names.count) files selected"))
            setPreviewPlain(Self.clipped(names.joined(separator: "\n")))
            previewInfo.stringValue = L("\(items.count) 件を選んでいます（まとめてファイルとして貼ります）", "\(items.count) items selected (pasted together as files)")
            return
        }
        if selected.count > 1 {
            // 先頭から、表示する分だけつなぐ（何千件も選んだときに、すべてをつながない）
            var joined = ""
            for r in selected {
                if !joined.isEmpty { joined += model.settings.separator.string }
                switch r {
                case .snippet(_, let s): joined += s.body
                case .item(let i): joined += PasteService.shared.joinedText([i])
                case .file(let f): joined += f.url.path
                case .snippetFolder(let f): joined += f.title
                }
                if joined.utf16.count > Self.previewLimit { break }
            }
            setPreviewPlain(Self.clipped(joined))
            previewInfo.stringValue = L("\(selected.count) 件を選んでいます（選んだ順につないで貼ります）", "\(selected.count) items selected (joined in the order selected when pasted)")
            return
        }
        switch first {
        case .snippet(let f, let s):
            setPreviewPlain(Self.clipped(s.body))
            previewInfo.stringValue = "\(f.title) / \(s.title)"
        case .item(let item):
            showPreview(item)
        case .file(let f):
            showPreview(f)
        case .snippetFolder(let f):
            showPreview(f)
        }
    }

    func showPreview(_ f: FolderEntry) {
        let size = ByteCountFormatter.string(fromByteCount: Int64(f.size), countStyle: .file)
        let mod = DateFormatter.localizedString(from: f.modified, dateStyle: .medium, timeStyle: .short)
        setPreviewTitle(f.searchName, path: f.url.path)
        let folder = Self.folderText(f.url.path)
        previewInfo.stringValue = L("\(size)　更新 \(mod)　\(folder)", "\(size)　Modified \(mod)　\(folder)")
        if f.hasThumbnail {
            previewTextScroll.isHidden = true
            previewImage.isHidden = false
            let path = f.url.path
            previewImage.image = FolderService.shared.thumbnail(f.url, size: 320, modified: f.modified) { [weak self] img in
                guard let self, self.selectedFiles.count == 1, self.selectedFiles.first?.url.path == path else { return }
                self.previewImage.image = img
            } ?? NSWorkspace.shared.icon(forFile: path)
            return
        }
        // 文書: テキストなら先頭を見せる
        let textExts: Set<String> = ["txt", "md", "csv"]
        if textExts.contains(f.url.pathExtension.lowercased()), let h = FileHandle(forReadingAtPath: f.url.path) {
            let data = (try? h.read(upToCount: 20_000)) ?? Data()
            try? h.close()
            setPreviewPlain(Self.decodeText(data))
        } else {
            setPreviewPlain("\(f.name)\n\((f.url.path as NSString).abbreviatingWithTildeInPath)")
        }
    }

    /// ファイルの大きさと更新日
    private static func fileDetails(_ path: String) -> String? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
        let size = ByteCountFormatter.string(fromByteCount: (attrs[.size] as? Int64) ?? 0, countStyle: .file)
        let mod = (attrs[.modificationDate] as? Date).map { DateFormatter.localizedString(from: $0, dateStyle: .medium, timeStyle: .short) } ?? ""
        return L("\(size)　更新 \(mod)", "\(size)　Modified \(mod)")
    }

    /// 文書の先頭を文字にする。UTF-8 で読めなければ Shift_JIS（Excel の CSV など）として読む
    static func decodeText(_ data: Data) -> String {
        // 途中で切った最後の文字が欠けていても UTF-8 と判定できるよう、末尾の数バイトを除いて試す
        for cut in 0...3 where data.count > cut {
            if let s = String(data: data.dropLast(cut), encoding: .utf8) { return s }
        }
        if let s = String(data: data, encoding: .shiftJIS) { return s }
        return String(decoding: data, as: UTF8.self)
    }

    /// 書式付きの項目の見た目。矢印キーで眺めるたびに取り込み直さないよう、直前の 1 件を覚えておく
    func cachedAttributed(_ item: ClipItem) -> NSAttributedString? {
        if let c = attributedCache, c.id == item.id { return c.value }
        let v = model.attributedText(for: item)
        attributedCache = (item.id, v)
        return v
    }

    func showPreview(_ item: ClipItem) {
        let when = Formatters.ago(item.createdAt)
        let app = item.displaySourceName ?? ""
        switch item.kind {
        case .text:
            let text = item.text ?? ""
            let generation = previewGeneration
            let attr = item.hasRichText ? cachedAttributed(item) : nil
            // HTML の取り込みの間に別の行を選んだときは、そちらの表示を優先する
            guard generation == previewGeneration else { return }
            if let attr, attr.length < 200_000 {
                previewText.textStorage?.setAttributedString(attr)
            } else {
                setPreviewPlain(Self.clipped(text))
            }
            var showedPage = false
            if case .url(let u) = TextClassifier.classify(text) { showedPage = showLinkPreview(u, item: item) }
            var info = L("\(TextTransforms.counts(text).chars) 文字　\(app)　\(when)", "\(TextTransforms.counts(text).chars) characters　\(app)　\(when)")
            switch TextClassifier.classify(text) {
            case .color(let c): info = L("色 \(c.hex)　", "Color \(c.hex)　") + info
            // ボタンが同じ行に並ぶときは、本文に全文が出ている URL を省いて場所を空ける
            case .url(let u): info = (showedPage || !linkButton.isHidden ? "" : "URL \(TextClassifier.displayURL(u))　") + info
            case .plain: if item.hasRichText { info = L("書式付き　", "Rich text　") + info }
            }
            if previewInfo.stringValue.isEmpty { previewInfo.stringValue = info }
        case .image:
            previewTextScroll.isHidden = true
            previewImage.isHidden = false
            previewImage.image = model.image(for: item)
            let bytes = ByteCountFormatter.string(fromByteCount: Int64(item.imageBytes ?? 0), countStyle: .file)
            previewInfo.stringValue = "\(item.imageWidth ?? 0)×\(item.imageHeight ?? 0) px　\(bytes)　\(app)　\(when)"
        case .file:
            let files = item.files ?? []
            FileTracker.shared.follow(item)
            model.ensureFileImageSaved(item)
            if files.count == 1, let f = files.first { setPreviewTitle(f.fileName, path: f.effectivePath) }
            let latest = model.history.item(id: item.id) ?? item
            if files.count == 1, let f = files.first, f.isImageFile, let img = model.image(for: latest) {
                previewTextScroll.isHidden = true
                previewImage.isHidden = false
                previewImage.image = img
                guard model.fileExists(f) else {
                    previewInfo.stringValue = L("元のファイルは見つかりません。保存しておいた画像を表示しています", "Original file not found. Showing the saved image")
                    return
                }
                var parts: [String] = []
                if let w = latest.imageWidth, let h = latest.imageHeight { parts.append("\(w)×\(h) px") }
                if FileProbe.shared.exists(f.effectivePath) == true, let d = Self.fileDetails(f.effectivePath) { parts.append(d) }
                parts.append(Self.folderText(f.effectivePath))
                // 移動したものは、コピーしたときのパスも並べる
                if f.currentPath != nil { parts.append(L("コピーしたとき: ", "When copied: ") + (f.originalPath as NSString).abbreviatingWithTildeInPath) }
                previewInfo.stringValue = parts.joined(separator: "　")
                return
            }
            var lines: [String] = []
            for f in files {
                if files.count > 1 { lines.append(f.fileName) }
                lines.append("  " + f.effectivePath)
                if let cur = f.currentPath, cur != f.originalPath { lines.append(L("  コピーしたとき: ", "  When copied: ") + f.originalPath) }
                let exists = FileProbe.shared.exists(f.effectivePath)
                if exists == nil {
                    lines.append(L("  確かめています…", "  Checking…"))
                } else if exists == true, let details = Self.fileDetails(f.effectivePath) {
                    lines.append("  " + details)
                } else {
                    lines.append(L("  見つかりません", "  Not found"))
                }
            }
            setPreviewPlain(lines.joined(separator: "\n"), fontSize: 12)
            previewInfo.stringValue = L("\(files.count) 個のファイル　\(app)　\(when)", "\(files.count == 1 ? "1 file" : "\(files.count) files")　\(app)　\(when)")
        }
    }
}
