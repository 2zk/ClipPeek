import AppKit
import ClipPeekCore
import UniformTypeIdentifiers

extension PanelController {
    // MARK: - 右クリックメニュー（SPEC 5.9）

    func showContextMenuForSelection() {
        guard let r = table.selectedRowIndexes.first else { return }
        let menu = NSMenu()
        buildContextMenu(menu, rows: selectedRows)
        if gridActive, let frame = grid.item(at: IndexPath(item: cursorRow ?? r, section: 0))?.view.frame {
            menu.popUp(positioning: nil, at: NSPoint(x: frame.midX, y: frame.maxY), in: grid)
            return
        }
        let rect = table.rect(ofRow: r)
        menu.popUp(positioning: nil, at: NSPoint(x: rect.minX + 40, y: rect.maxY), in: table)
    }

    func buildContextMenu(_ menu: NSMenu, rows selected: [PanelRow]) {
        menu.removeAllItems()
        // 同じ操作のキーを右端に出し、その場で覚えられるようにする
        func add(_ title: String, _ key: MenuKey? = nil, _ handler: @escaping @MainActor () -> Void) {
            let item = ClosureMenuItem(title: title, keyEquivalent: key?.key ?? "", handler: handler)
            if let key { item.keyEquivalentModifierMask = key.modifiers }
            menu.addItem(item)
        }
        guard !selected.isEmpty else { return }
        if selected.last?.snippetFolder != nil {
            add(L("開く", "Open"), .return()) { [weak self] in self?.openSelectedSnippetFolder() }
            add(L("スニペットを編集…", "Edit Snippets…")) { [window] in WindowManager.shared.showSnippets(from: window.frame) }
            return
        }
        // フォルダの中では、マウスだけでも一覧に戻れるようにする（SPEC 7.2）
        if showsSnippetTab, snippetFolderFilter != nil {
            add(L("フォルダの一覧に戻る", "Back to Folders")) { [weak self] in self?.leaveSnippetFolder() }
            menu.addItem(.separator())
        }
        if insertMode {
            add(L("エディタに入れる", "Insert into Editor"), .return()) { [weak self] in self?.activate(.normal) }
            add(L("プレーンテキストで入れる", "Insert as Plain Text"), .return(.shift)) { [weak self] in self?.activate(.plain) }
            return
        }
        // 固定中で直前に使っていたのがエディタのときは、貼る操作だけがエディタに入れる操作になる（SPEC 4.3）
        let toEditor = insertsIntoEditor
        let files = selected.compactMap(\.folderEntry)
        if !files.isEmpty {
            add(toEditor ? L("エディタに入れる", "Insert into Editor") : L("貼り付け", "Paste"), .return()) { [weak self] in self?.activate(.normal) }
            if !toEditor { add(L("パスとして貼り付け", "Paste as Path"), returnKey(for: .plain)) { [weak self] in self?.activate(.plain) } }
            add(L("開く", "Open")) { [weak self] in self?.openFiles() }
            if files.count == 1, let f = files.first, f.isImage {
                add(L("編集（注釈エディタ）", "Edit in Annotation Editor"), .command("e")) { [weak self] in self?.openAnnotationEditor(file: f.url) }
            }
            add("Quick Look", .command("y")) { [weak self] in self?.showQuickLook() }
            add(L("コピー", "Copy"), .command("c")) { [weak self] in self?.copySelection() }
            add(L("パスをコピー", "Copy Path"), MenuKey(key: "c", modifiers: [.command, .option])) { [weak self] in self?.copyPaths() }
            if files.count == 1, let f = files.first {
                add(L("名前を変更…", "Rename…")) { [weak self] in self?.renameFile(f) }
            }
            add(L("Finder で表示", "Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting(files.map(\.url)) }
            menu.addItem(.separator())
            add(L("ゴミ箱に入れる", "Move to Trash"), deleteKey) { [weak self] in self?.trashSelection() }
            return
        }
        let items = selected.compactMap(\.clipItem)
        let canQuickLook = switch quickLookSelection(selected) {
        case .ready, .checking: true
        case .panel, .unavailable: false
        }
        // 入れ替えがオンのときは、Return が書式なし、「書式なしで貼る」のキーが書式付きになる（SPEC 5.7）
        let swapped = plainKeySwapped(for: items)
        add(toEditor ? L("エディタに入れる", "Insert into Editor") : swapped ? L("プレーンテキストで貼り付け", "Paste as Plain Text") : L("貼り付け", "Paste"), .return()) { [weak self] in self?.activate(.normal) }
        if items.contains(where: { $0.kind == .text }) {
            add(toEditor ? L("プレーンテキストで入れる", "Insert as Plain Text") : swapped ? L("書式付きで貼り付け", "Paste with Formatting") : L("プレーンテキストで貼り付け", "Paste as Plain Text"), returnKey(for: .plain)) { [weak self] in self?.activate(.plain) }
        }
        if selected.count > 1, !toEditor {
            add(L("順番に貼る", "Paste in Sequence"), returnKey(for: .sequence)) { [weak self] in self?.startSequence(reversed: false) }
            add(L("逆順に貼る", "Paste in Reverse Order")) { [weak self] in self?.startSequence(reversed: true) }
        }
        if canQuickLook { add("Quick Look", .command("y")) { [weak self] in self?.showQuickLook() } }
        if items.count == 1, let item = items.first, item.kind == .text, let text = item.text {
            addTransformMenus(menu, text: text, item: item)
        }
        if items.count == 1, let item = items.first {
            if item.isAllImageFiles, !toEditor {
                add(L("画像として貼り付け", "Paste as Image")) { [weak self] in self?.activate(.imageOnly) }
            }
            // Retina で撮った画像は、見た目の大きさに縮めてコピーできる（SPEC 5.9、8.3）
            if item.kind == .image, let data = model.imageData(for: item) {
                let scale = ImageCodec.scale(of: data)
                if scale > 1 { add(L("見た目の大きさでコピー", "Copy at Display Size")) { ScreenshotOutput.copyAtDisplaySize(data, scale: scale) } }
            }
            if item.kind == .file {
                if !toEditor { add(L("パスとして貼り付け", "Paste as Path"), returnKey(for: .plain)) { [weak self] in self?.activate(.plain) } }
                add(L("パスをコピー", "Copy Path"), MenuKey(key: "c", modifiers: [.command, .option])) { [weak self] in self?.copyPaths() }
                add(L("Finder で表示", "Show in Finder")) { Self.revealInFinder(item) }
            }
            if item.kind == .text, case .url(let url) = TextClassifier.classify(item.text ?? "") {
                add(L("URL をブラウザで開く", "Open URL in Browser")) { NSWorkspace.shared.open(url) }
            }
            if item.kind == .image || item.isAllImageFiles {
                add(L("編集（注釈エディタ）", "Edit in Annotation Editor"), .command("e")) { [weak self] in self?.openAnnotationEditor(item: item) }
                add(L("文字をコピー", "Copy Text in Image")) { [weak self] in self?.copyRecognizedText(item) }
                add(L("サイズと形式を変える…", "Change Size and Format…")) { [weak self] in self?.convertImage(item) }
            }
            if item.kind == .image {
                add(L("ファイルとして保存…", "Save as File…")) { [weak self] in self?.saveImageAsFile(item) }
            }
            if item.hasEditableAnnotations {
                add(L("注釈を確定する", "Finalize Annotations")) { [weak self] in self?.confirmFinalize(item) }
            }
            if item.kind == .text {
                add(L("編集（エディタで開く）", "Edit in Editor"), .command("e")) { [weak self] in self?.openInEditor() }
            }
            if item.kind == .text || item.kind == .image {
                add(L("スニペットに登録", "Add to Snippets")) { [weak self] in self?.registerSnippet(item) }
            }
            if !toEditor { add(L("貼り付けた後に履歴から削除", "Paste and Delete from History"), returnKey(for: .pasteAndDelete)) { [weak self] in self?.pasteThenDelete() } }
        }
        if !items.isEmpty {
            menu.addItem(.separator())
            let pinned = items.allSatisfy(\.pinned)
            add(pinned ? L("ピン留めを外す", "Unpin") : L("ピン留め", "Pin"), .command("p")) { [weak self] in self?.togglePin() }
            if items.count == 1, let item = items.first, item.pinned {
                add(L("名前を付ける…", "Set Name…")) { [weak self] in self?.rename(item) }
            }
            menu.addItem(.separator())
            add(L("履歴から削除", "Delete from History"), deleteKey) { [weak self] in self?.deleteSelection() }
        }
        menu.addItem(.separator())
        let clear = NSMenuItem(title: L("直近の履歴を消す", "Clear Recent History"), action: nil, keyEquivalent: "")
        clear.submenu = StatusMenu.clearMenu()
        menu.addItem(clear)
    }

    /// ⇧Return / ⌥Return のうち、その動きを割り当ててあるもの（設定で変えられる。SPEC 5.7）
    private func returnKey(for action: ReturnAction) -> MenuKey? {
        // エディタに入れるときは割り当てを使わず、⇧Return はいつもプレーンテキスト（SPEC 4.6）
        if insertsIntoEditor { return action == .plain ? .return(.shift) : nil }
        if model.settings.shiftReturn == action { return .return(.shift) }
        if model.settings.optionReturn == action { return .return(.option) }
        return nil
    }

    /// 検索欄に文字があるときの ⌘Delete はその文字を消すので、いつでも項目を消せる ⇧⌘Delete を出す（SPEC 5.9）
    private var deleteKey: MenuKey {
        .delete(searchField.stringValue.isEmpty ? .command : [.command, .shift])
    }

    /// 変換して貼る（SPEC 5.8）と、カラーコードの形式を変えて貼る・コピー
    private func addTransformMenus(_ menu: NSMenu, text: String, item: ClipItem) {
        let transform = NSMenuItem(title: L("変換して貼る", "Transform and Paste"), action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for t in TextTransform.allCases {
            sub.addItem(ClosureMenuItem(title: T(t.rawValue)) { [weak self] in
                guard let out = t.apply(text) else {
                    HUD.shared.show(L("「\(t.rawValue)」を適用できませんでした", "Couldn’t apply “\(T(t.rawValue))”"))
                    return
                }
                self?.pasteTransformed(out, original: item)
            })
        }
        transform.submenu = sub
        menu.addItem(transform)
        guard case .color(let c) = TextClassifier.classify(text) else { return }
        for (title, copy) in [(L("形式を変えて貼る", "Paste in Another Format"), false), (L("形式を変えてコピー", "Copy in Another Format"), true)] {
            let mi = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let cs = NSMenu()
            for f in ColorFormat.allCases {
                let s = f.string(c)
                cs.addItem(ClosureMenuItem(title: "\(T(f.rawValue))  \(s)") { [weak self] in
                    if copy { self?.copyText(s) } else { self?.pasteTransformed(s, original: item) }
                })
            }
            mi.submenu = cs
            menu.addItem(mi)
        }
    }

    static func revealInFinder(_ item: ClipItem) {
        guard let f = item.files?.first else { return }
        let fm = FileManager.default
        if fm.fileExists(atPath: f.effectivePath) {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: f.effectivePath)])
        } else {
            // ファイルが消えていても、パスにあったフォルダが残っていれば開く
            let dir = (f.effectivePath as NSString).deletingLastPathComponent
            if fm.fileExists(atPath: dir) { NSWorkspace.shared.open(URL(fileURLWithPath: dir)) }
            else { HUD.shared.show(L("ファイルもフォルダも見つかりません", "Neither the file nor its folder was found")) }
        }
    }

    /// 注釈を確定する: 編集前の画像を消す。消した後は、注釈を直せなくなる（SPEC 9.2）
    func confirmFinalize(_ item: ClipItem) {
        let alert = NSAlert()
        alert.messageText = L("注釈を確定しますか", "Finalize annotations?")
        alert.informativeText = L("残しておいた編集前の画像を消します。この後は、矢印や文字を動かしたり消したりできなくなります。", "This deletes the saved original image. After this, arrows and text can no longer be moved or removed.")
        alert.addButton(withTitle: L("確定する", "Finalize"))
        alert.addButton(withTitle: L("キャンセル", "Cancel"))
        runSheet(alert) { resp in
            guard resp == .alertFirstButtonReturn else { return }
            AppModel.shared.finalizeAnnotations(item.id)
            HUD.shared.show(L("注釈を確定しました", "Annotations finalized"))
        }
    }

    /// 画像に写っている文字をコピーする（SPEC 5.9、8.4）。読み取り済みならそれを使う
    func copyRecognizedText(_ item: ClipItem) {
        // 読み取り済みで文字があれば、それを使う（空のときは、念のためその場で読み直す）
        if let text = model.history.item(id: item.id)?.ocrText, !text.isEmpty {
            return TextCopy.copy(text, source: L("画像", "the image"))
        }
        guard let data = model.imageData(for: item), let cg = ImageCodec.decode(data) else {
            HUD.shared.show(L("画像を読み込めませんでした", "Couldn’t load the image"))
            return
        }
        HUD.shared.show(L("文字を読み取っています…", "Recognizing text…"), duration: 10)
        TextRecognizer.readAsync(cg) { TextCopy.copy($0, source: L("画像", "the image")) }
    }

    /// リサイズ・形式変換をしてから、貼り付け・コピー・保存する（SPEC 5.8）
    func convertImage(_ item: ClipItem) {
        guard let data = model.imageData(for: item), let src = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int else {
            HUD.shared.show(L("画像を読み込めませんでした", "Couldn’t load the image"))
            return
        }
        let sourceType = CGImageSourceGetType(src) as String?
        let sourceFormat = ImageOutputFormat.allCases.first { $0.typeIdentifier == sourceType }
        let target = currentPasteTarget
        let wasFixed = fixed
        if wasFixed { hideForPaste() } else { close() }
        let dialog = ImageConvertDialog(original: CGSize(width: w, height: h), sourceFormat: sourceFormat)
        // 画面を出すために ClipPeek を前に出すので、貼る以外で終えたときは元のアプリに戻す（入力していた場所を見失わないように）
        func returnFocus() {
            if wasFixed { window.orderFrontRegardless() }
            else if let target, !target.isTerminated { target.activate() }
        }
        guard let action = dialog.run() else {
            returnFocus()
            return
        }
        let original = CGSize(width: w, height: h)
        guard dialog.spec.isAcceptable(for: original),
              let out = ImageConverter.convert(data, spec: dialog.spec, format: dialog.format, quality: dialog.qualityValue) else {
            HUD.shared.show(dialog.spec.isAcceptable(for: original)
                            ? L("変換できませんでした", "Couldn’t convert the image") : L("大きすぎるため変換できません（1 辺 \(Int(ResizeSpec.maxDimension)) px まで）", "Too large to convert (up to \(Int(ResizeSpec.maxDimension)) px per side)"), duration: 3)
            returnFocus()
            return
        }
        let base = item.name ?? item.files?.first.map { ($0.fileName as NSString).deletingPathExtension } ?? L("画像", "Image")
        let summary = L("\(Int(out.size.width))×\(Int(out.size.height)) の \(out.format.rawValue)（\(ByteCountFormatter.string(fromByteCount: Int64(out.data.count), countStyle: .file))）",
                        "\(Int(out.size.width))×\(Int(out.size.height)) \(out.format.rawValue) (\(ByteCountFormatter.string(fromByteCount: Int64(out.data.count), countStyle: .file)))")
        switch action {
        case .paste:
            // 貼った後は、元の画像をクリップボードに戻す（変換して貼るのと同じ扱い。SPEC 5.7）
            PasteService.shared.paste(target: target, after: .put({ ItemWriter.write(item, mode: .normal, to: $0) })) {
                // 貼り終えたら、一時ファイルを消す
                if let url = ImageConverter.write(out, baseName: base, to: $0) { ImageConverter.removeLater(url) }
            }
            if wasFixed { reappearAfterPaste() }
        case .copy:
            // クリップボードに残すコピーなので、履歴にも記録する
            var fileURL: URL?
            let change = ClipboardMonitor.shared.writeOwn { pb in
                pb.clearContents()
                fileURL = ImageConverter.write(out, baseName: base, to: pb)
            }
            if let fileURL { ImageConverter.keepWhileOnClipboard(fileURL, change: change) }
            model.recordOwnImage(.image(png: out.data, width: Int(out.size.width), height: Int(out.size.height),
                                        sourceBundleID: Bundle.main.bundleIdentifier, sourceAppName: ClipItem.convertedSourceName),
                                 data: out.data, changeCount: change)
            HUD.shared.show(L("\(summary)をコピーしました", "Copied \(summary)"), duration: 2)
            returnFocus()
        case .save:
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "\(ScreenshotNaming.sanitize(base)).\(out.format.fileExtension)"
            if let t = UTType(out.format.typeIdentifier) { panel.allowedContentTypes = [t] }
            panel.canCreateDirectories = true
            NSApp.activate(ignoringOtherApps: true)
            if panel.runModal() == .OK, let url = panel.url {
                do {
                    try out.data.write(to: url, options: .atomic)
                    HUD.shared.show(L("\(summary)を保存しました", "Saved \(summary)"), duration: 2)
                } catch {
                    HUD.shared.show(L("保存できませんでした（\(error.localizedDescription)）", "Couldn’t save (\(error.localizedDescription))"), duration: 4)
                }
            }
            returnFocus()
        }
    }

    /// 画像をそのままの形式でファイルに保存する（SPEC 5.9）
    func saveImageAsFile(_ item: ClipItem) {
        guard let data = model.imageData(for: item) else {
            HUD.shared.show(L("画像を読み込めませんでした", "Couldn’t load the image"))
            return
        }
        let src = CGImageSourceCreateWithData(data as CFData, nil)
        let type = src.flatMap { CGImageSourceGetType($0) as String? }.flatMap { UTType($0) } ?? .png
        let ext = type.preferredFilenameExtension ?? "png"
        let base = item.name ?? "ClipPeek \(Self.fileDate(item.createdAt))"
        let wasFixed = fixed
        if wasFixed { hideForPaste() } else { close() }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(ScreenshotNaming.sanitize(base)).\(ext)"
        panel.allowedContentTypes = [type]
        panel.canCreateDirectories = true
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try data.write(to: url, options: .atomic)
                HUD.shared.show(L("「\(url.lastPathComponent)」を保存しました", "Saved “\(url.lastPathComponent)”"), actionTitle: L("Finder で表示", "Show in Finder"), duration: 3) {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            } catch {
                HUD.shared.show(L("保存できませんでした（\(error.localizedDescription)）", "Couldn’t save (\(error.localizedDescription))"), duration: 4)
            }
        }
        if wasFixed { window.orderFrontRegardless() }
    }

    private static func fileDate(_ d: Date) -> String {
        let f = DateFormatter()
        // 暦の設定（和暦など）によらず、西暦の数字でファイル名を作る
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return f.string(from: d)
    }

    /// 履歴の項目をスニペットに登録する。書式付きのテキストは書式も、画像は画像のスニペットとして残す（SPEC 7.1）。
    /// 履歴の内容は {{ }} を文字として持っていることがあるので、入力欄を使わない（本文をそのまま貼る）設定にする
    func registerSnippet(_ item: ClipItem) {
        var snippet: Snippet
        switch item.kind {
        case .text:
            guard let text = item.text else { return }
            snippet = Snippet(title: item.name ?? TextClassifier.excerpt(text, limit: 30), body: text)
            if item.hasRichText, let attr = model.attributedText(for: item), attr.string == text {
                snippet.rtf = attr.rtfData
            }
            snippet.raw = SnippetTemplate.needsRaw(text)
        case .image:
            guard let data = model.imageData(for: item), let rep = NSBitmapImageRep(data: data),
                  let png = rep.representation(using: .png, properties: [:]) else { return }
            guard png.count <= Snippet.maxImageBytes else {
                HUD.shared.show(L("画像が大きすぎるため、スニペットに登録できません（PNG で 5MB まで）", "The image is too large to add as a snippet (up to 5 MB as PNG)"), duration: 3)
                return
            }
            snippet = Snippet(title: item.name ?? L("画像 \(rep.pixelsWide)×\(rep.pixelsHigh)", "Image \(rep.pixelsWide)×\(rep.pixelsHigh)"), body: "")
            snippet.imagePNG = png
        case .file:
            return
        }
        var lib = model.snippets
        if lib.folders.isEmpty { lib.folders.append(SnippetFolder(title: L("スニペット", "Snippets"))) }
        lib.folders[0].snippets.append(snippet)
        model.snippets = lib
        HUD.shared.show(L("「\(lib.folders[0].title)」に登録しました", "Added to “\(lib.folders[0].title)”"))
    }

    func rename(_ item: ClipItem) {
        let alert = NSAlert()
        alert.messageText = L("名前を付ける", "Set Name")
        alert.informativeText = L("一覧で内容の代わりに表示し、検索にも使います。", "Shown in the list instead of the content, and used in search.")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = item.name ?? ""
        alert.accessoryView = field
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: L("キャンセル", "Cancel"))
        alert.window.initialFirstResponder = field
        // キャンセルしたときも、パネルにキーを戻す
        runSheet(alert) { resp in
            guard resp == .alertFirstButtonReturn else { return }
            AppModel.shared.history.rename(item.id, to: field.stringValue)
            AppModel.shared.historyDidChange()
        }
    }

    @objc func showMoreMenu() {
        let menu = StatusMenu.buildMenu(forPanel: true)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: moreButton.bounds.height + 4), in: moreButton)
    }
}

extension PanelController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        var clicked = table.clickedRow
        // 右クリックで開いたときだけ、ポインタの下の項目を選ぶ（キーや読み上げから開いたときは今の選択のまま）
        let byMouse = [.rightMouseDown, .leftMouseDown, .otherMouseDown].contains(NSApp.currentEvent?.type)
        if gridActive, !byMouse {
            clicked = -1
        } else if gridActive {
            let p = grid.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            clicked = grid.indexPathForItem(at: p)?.item ?? -1
        }
        if clicked >= 0, !table.selectedRowIndexes.contains(clicked) {
            selectRows([clicked])
        }
        buildContextMenu(menu, rows: selectedRows)
    }
}
