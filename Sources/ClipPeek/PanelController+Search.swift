import AppKit
import ClipPeekCore

extension PanelController {
    // MARK: - すべてのタブから探す（⌘⇧F。SPEC 5.6）

    /// ⌘F（タブの中）と ⌘⇧F（すべてのタブ）を切り替える
    func setSearchScope(all: Bool) {
        window.makeFirstResponder(searchField)
        guard all != searchAll else { return }
        closeQuickLook()
        searchAll = all
        rebuildTabs()
        reload(selectFirst: true)
        updateModeLabel()
    }

    /// 検索欄の案内で、どこから探すかを示す。
    /// スニペットのフォルダ名もここに出す（右上の状態表示に出すと、タブが折り返して、出入りのたびに一覧の位置が動く）
    func updateSearchPlaceholder() {
        let text: String
        if searchAll {
            text = L("すべてのタブから検索", "Search All Tabs")
        } else if showsSnippetTab, let id = snippetFolderFilter, let f = model.snippets.folders.first(where: { $0.id == id }) {
            text = L("「\(f.title)」から検索", "Search in “\(f.title)”")
        } else {
            text = L("検索", "Search")
        }
        searchField.placeholderString = text
        searchField.setAccessibilityLabel(text)
    }

    /// すべてのタブの行。履歴は絞り込みの条件に従う。スニペットとフォルダのファイルは、検索語があるときだけ出す
    func allTabRows(query: String) -> [PanelRow] {
        let now = Date()
        var out = model.history.list(tab: nil, query: query).filter { filter.matches($0, now: now) }.map(PanelRow.item)
        let q = query.trimmingCharacters(in: .whitespaces)
        // 絞り込みの条件は履歴にしか当てはまらないので、条件があるときは履歴だけにする
        guard !q.isEmpty, !filter.isActive else { return out }
        if PanelTab.all.contains(.snippets) {
            out += model.snippets.enabledEntries(query: q).map { PanelRow.snippet($0.folder, $0.snippet) }
        }
        let search = SearchQuery(q)
        for folder in model.settings.folders where PanelTab.all.contains(.folder(folder.id)) {
            if case .ok(let entries) = FolderService.shared.list(folder) {
                out += entries.filter { search.matches($0.searchName) }.prefix(200).map(PanelRow.file)
            }
        }
        return out
    }

    // MARK: - 絞り込み（⌥⌘F。SPEC 5.6）

    /// 絞り込みは履歴のタブ（とすべてのタブ）で使える
    var filterAvailable: Bool { searchAll || tab.isHistory }

    func updateFilterButton() {
        filterButton.isEnabled = filterAvailable
        filterButton.state = filter.isActive ? .on : .off
        // 絞り込み中は塗りつぶした記号にし、色だけでなく形でも分かるようにする
        filterButton.image = NSImage(systemSymbolName: filter.isActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle",
                                     accessibilityDescription: filter.isActive ? L("絞り込み中", "Filtered") : L("絞り込み", "Filter"))
        filterButton.contentTintColor = filter.isActive ? .controlAccentColor : nil
        filterButton.setAccessibilityLabel(filter.isActive ? L("絞り込みの条件（絞り込み中）", "Filter options (active)") : L("絞り込みの条件", "Filter options"))
    }

    @objc func showFilterMenu() {
        guard filterAvailable else {
            HUD.shared.show(L("絞り込みは、テキスト・画像・ファイルのタブと、すべてのタブからの検索で使えます", "Filters work in the Text, Images, and Files tabs, and when searching all tabs"), duration: 2)
            updateFilterButton()
            return
        }
        let menu = NSMenu()
        func choice<T: Equatable>(_ title: String, _ options: [(String, T)], current: T, set: @escaping (T) -> Void) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let sub = NSMenu()
            for (label, value) in options {
                let mi = ClosureMenuItem(title: label) { [weak self] in
                    set(value)
                    self?.filterChanged()
                }
                mi.state = value == current ? .on : .off
                sub.addItem(mi)
            }
            item.submenu = sub
            if current != options.first?.1 { item.title += L("（\(options.first { $0.1 == current }?.0 ?? "")）", " (\(options.first { $0.1 == current }?.0 ?? ""))") }
            menu.addItem(item)
        }
        choice(L("種類", "Type"), HistoryFilter.Kind.allCases.map { (T($0.rawValue), $0) }, current: filter.kind) { [weak self] in self?.filter.kind = $0 }
        choice(L("コピー元のアプリ", "Source App"), [(L("すべて", "All"), nil as String?)] + HistoryFilter.appChoices(model.history.items).map { (T($0.name), Optional($0.id)) },
               current: filter.app) { [weak self] in self?.filter.app = $0 }
        let folders = HistoryFilter.folderChoices(model.history.items)
        if !folders.isEmpty || filter.folder != nil {
            let options = [(L("すべて", "All"), nil as String?)] + folders.map { ((($0 as NSString).abbreviatingWithTildeInPath), Optional($0)) }
            choice(L("保存場所のフォルダ（ファイル）", "Location (Files)"), options, current: filter.folder) { [weak self] in self?.filter.folder = $0 }
        }
        choice(L("期間", "Date"), HistoryFilter.Period.allCases.map { (T($0.rawValue), $0) }, current: filter.period) { [weak self] in self?.filter.period = $0 }
        choice(L("文字数", "Length"), HistoryFilter.Length.allCases.map { (T($0.rawValue), $0) }, current: filter.length) { [weak self] in self?.filter.length = $0 }
        menu.addItem(.separator())
        let clear = ClosureMenuItem(title: L("条件をすべて外す", "Clear All Filters")) { [weak self] in
            self?.filter = HistoryFilter()
            self?.filterChanged()
        }
        clear.isEnabled = filter.isActive
        menu.autoenablesItems = false
        menu.addItem(clear)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: filterButton.bounds.height + 4), in: filterButton)
        updateFilterButton()
    }

    func filterChanged() {
        reload(selectFirst: true)
        updateModeLabel()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(searchField)
    }

    // MARK: - 文字の大きさ（SPEC 11.1）

    var textSize: PanelTextSize { model.settings.panelTextSize }

    func applyTextSize() {
        let size = textSize
        searchField.font = .systemFont(ofSize: size.titleSize)
        previewInfo.font = .systemFont(ofSize: size.detailSize)
        previewTitle.font = .systemFont(ofSize: size.detailSize + 1, weight: .semibold)
        footer.font = .systemFont(ofSize: max(10, size.detailSize - 0.5))
        guard window.isVisible else { return }
        table.reloadData()
        updatePreview()
    }

    // MARK: - パネルで使えるキーの一覧（⌘/。SPEC 12.2）

    func showKeyHelp() {
        let groups: [(String, [(String, String)])] = [
            (L("選ぶ・貼る", "Select and Paste"), [
                ("↑ ↓", L("項目の移動", "Move between items")), ("⇧↑ ⇧↓", L("選択を広げる・縮める", "Extend or shrink selection")), ("Tab ⇧Tab", L("次・前の項目", "Next / previous item")),
                ("⌘A", L("フォルダタブのファイルをすべて選ぶ（検索欄が空のとき）", "Select all files in a folder tab (when the search field is empty)")),
                ("← →", L("グリッドで項目の移動。⇧ を付けると選択を広げる・縮める（検索欄が空のとき）", "Move in the grid; add ⇧ to extend or shrink the selection (when the search field is empty)")),
                ("→ ←", L("スニペットのフォルダを開く・一覧に戻る（検索欄が空のとき）", "Open a snippet folder / back to folders (when the search field is empty)")),
                ("Return", insertsIntoEditor ? L("エディタに入れる", "Insert into Editor") : plainKeySwapped ? L("貼り付け（テキストは書式なし）", "Paste (text without formatting)") : L("貼り付け", "Paste")),
                ("⇧Return", insertsIntoEditor ? L("プレーンテキストで入れる", "Insert as Plain Text") : returnActionHelp(model.settings.shiftReturn)),
                ("⌥Return", insertsIntoEditor ? L("使わない（エディタに入れるとき）", "Not used when inserting into the editor") : returnActionHelp(model.settings.optionReturn)),
                (L("⌘1〜⌘9、⌘0", "⌘1–⌘9, ⌘0"), L("番号の項目を貼り付け", "Paste item by number")),
            ]),
            (L("タブと検索", "Tabs and Search"), [
                ("⌃Tab ⌃⇧Tab", L("次・前のタブ", "Next / previous tab")), (L("⌃1〜⌃9", "⌃1–⌃9"), L("タブを直接選ぶ", "Go to tab")),
                ("⌘F", L("タブの中から検索", "Search in this tab")), ("⌘⇧F", L("すべてのタブから検索", "Search all tabs")), ("⌥⌘F", L("絞り込みの条件", "Filter options")),
            ]),
            (L("項目の操作", "Items"), [
                (L("⌘Y、Space", "⌘Y, Space"), L("大きく表示・Quick Look（Space は検索欄が空のとき）", "Large preview / Quick Look (Space when the search field is empty)")),
                ("⌘C", L("コピー", "Copy")), ("⌥⌘C", L("パスをコピー", "Copy path")), ("⌘P", L("ピン留め・解除", "Pin / unpin")),
                ("⌘E", L("エディタで開く（画像は注釈エディタ）", "Open in editor (images in annotation editor)")), ("⌘N", L("空のエディタを開く", "Open an empty editor")),
                ("⌘Delete", L("削除（フォルダタブではゴミ箱）。検索欄に文字があるときは、その文字を消す", "Delete (Move to Trash in folder tabs). Clears the search text if there is any")),
                ("Delete", L("フォルダタブでゴミ箱に入れる（検索欄が空のとき。毎回確認する）", "Move to Trash in folder tabs (when the search field is empty; always asks first)")),
                ("⇧⌘Delete", L("削除", "Delete")), ("⌘Z", L("削除・ゴミ箱・検索欄の入力を取り消す", "Undo delete, Move to Trash, or search typing")),
                ("⌃Return", L("右クリックメニューを開く", "Open the context menu")),
            ]),
            (L("パネル", "Panel"), [
                ("⌘L", L("固定ウィンドウにする・戻す", "Keep open as a window / undo")), ("⌘J", L("「…」メニュー", "“…” menu")), ("⌘/", L("この一覧", "This list")),
                ("Esc", fixed ? L("Quick Look を閉じる → 検索欄を空にする → すべてのタブからの検索をやめる", "Close Quick Look → clear the search field → stop searching all tabs")
                              : L("Quick Look を閉じる → 検索欄を空にする → すべてのタブからの検索をやめる → 閉じる", "Close Quick Look → clear the search field → stop searching all tabs → close")),
                ("⌘W", fixed ? L("固定したまま隠す", "Hide (stays kept open)") : L("閉じる", "Close")), ("⌘,", L("設定を開く", "Open Settings")),
            ]),
        ]
        let text = NSMutableAttributedString()
        let para = NSMutableParagraphStyle()
        para.tabStops = [NSTextTab(textAlignment: .left, location: 130)]
        para.headIndent = 130
        para.paragraphSpacing = 2
        let body: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12), .paragraphStyle: para, .foregroundColor: NSColor.labelColor]
        let head: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: 12), .foregroundColor: NSColor.labelColor]
        for (i, (title, keys)) in groups.enumerated() {
            text.append(NSAttributedString(string: (i == 0 ? "" : "\n") + title + "\n", attributes: head))
            for (k, v) in keys { text.append(NSAttributedString(string: "\(KeySymbols.symbolWithName(k))\t\(v)\n", attributes: body)) }
        }
        let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: 440, height: 320))
        tv.isEditable = false
        tv.drawsBackground = false
        tv.textStorage?.setAttributedString(text)
        tv.setAccessibilityLabel(L("パネルで使えるキーの一覧", "List of panel keyboard shortcuts"))
        let scroll = NSScrollView(frame: tv.frame)
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        // スクロールバーの分を除いた幅で折り返す（端の文字が欠けないように）
        tv.textContainerInset = NSSize(width: 2, height: 4)
        tv.isVerticallyResizable = true
        tv.autoresizingMask = [.width]
        tv.setFrameSize(scroll.contentSize)
        scroll.documentView = tv
        tv.sizeToFit()
        // カーソルが末尾にあると、出したときにそこまで送られてしまう
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        let alert = NSAlert()
        alert.messageText = L("パネルで使えるキー", "Panel Keyboard Shortcuts")
        alert.informativeText = L("日本語の変換中は、どのキーも日本語入力の操作に使います。", "While an input method is composing text, keys go to the input method.")
        alert.accessoryView = scroll
        alert.addButton(withTitle: L("閉じる", "Close"))
        // 先に大きさを決めてから、先頭に合わせて出す
        alert.layout()
        tv.scrollToBeginningOfDocument(nil)
        runSheet(alert) { _ in }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { tv.scrollToBeginningOfDocument(nil) }
    }

    // MARK: - URL のページ情報（SPEC 5.3）

    /// URL の項目のプレビューで、ページ情報を出す。取っていなければ、設定に従って取りに行くかボタンを出す
    func showLinkPreview(_ url: URL, item: ClipItem) -> Bool {
        let mode = model.settings.linkPreview
        guard mode != .off else { return false }
        switch LinkPreviewService.shared.state(for: url) {
        case .done(let r)?:
            showPageInfo(r, url: url)
            if let title = r.info.title, item.pageTitle != title { model.setPageTitle(item.id, title) }
            return true
        case .loading?:
            linkButton.isHidden = false
            linkButton.isEnabled = false
            linkButton.title = L("取得中…", "Fetching…")
        case .failed(let why)?:
            linkButton.isHidden = false
            linkButton.isEnabled = true
            linkButton.title = L("もう一度取得", "Try Again")
            previewInfo.stringValue = L("ページ情報を取れませんでした: \(why)", "Couldn’t get page info: \(why)")
        case nil:
            if LinkPolicy.mayFetchAutomatically(url, mode: mode) {
                fetchLinkInfo(automatic: true)
            } else {
                linkButton.isHidden = false
                linkButton.isEnabled = true
                linkButton.title = L("ページ情報を取得", "Get Page Info")
                linkButton.toolTip = LinkPolicy.isSensitive(url) && mode == .automatic
                    ? L("ログイン・確認用のリンクや社内のアドレスに見えるため、自動では取りに行きません", "Not fetched automatically because it looks like a sign-in or verification link, or an internal address")
                    : L("このページにアクセスして、題・アイコン・説明を取ります", "Visits this page to get its title, icon, and description")
            }
        }
        return false
    }

    private func showPageInfo(_ r: LinkPreviewService.Result, url: URL) {
        let s = NSMutableAttributedString()
        if let icon = r.icon {
            let a = NSTextAttachment()
            a.image = icon
            a.bounds = NSRect(x: 0, y: -3, width: 16, height: 16)
            s.append(NSAttributedString(attachment: a))
            s.append(NSAttributedString(string: " "))
        }
        let size = textSize
        s.append(NSAttributedString(string: (r.info.title ?? L("（題なし）", "(No title)")) + "\n",
                                    attributes: [.font: NSFont.boldSystemFont(ofSize: size.titleSize), .foregroundColor: NSColor.labelColor]))
        if let d = r.info.summary {
            s.append(NSAttributedString(string: d + "\n", attributes: [.font: NSFont.systemFont(ofSize: size.titleSize - 1), .foregroundColor: NSColor.secondaryLabelColor]))
        }
        s.append(NSAttributedString(string: "\n" + url.absoluteString, attributes: [.font: NSFont.systemFont(ofSize: size.detailSize), .foregroundColor: NSColor.linkColor]))
        previewText.textStorage?.setAttributedString(s)
    }

    @objc func fetchLinkInfoTapped() { fetchLinkInfo(automatic: false) }

    func fetchLinkInfo(automatic: Bool) {
        guard case .item(let item)? = selectedRows.first, item.kind == .text,
              case .url(let url) = TextClassifier.classify(item.text ?? "") else { return }
        LinkPreviewService.shared.fetch(url, automatic: automatic) { [weak self] in
            guard let self, case .item(let cur)? = self.selectedRows.first, cur.id == item.id else { return }
            self.updatePreview()
        }
    }

    @objc func linkPreviewUpdated(_ note: Notification) {
        guard window.isVisible else { return }
        updatePreview()
        // ファビコンが届いたら、その URL の行だけ描き直す
        if let page = note.object as? URL, !gridActive {
            let rowsToUpdate = rows.indices.filter { i in
                if case .item(let item) = rows[i], item.kind == .text, case .url(let u) = TextClassifier.classify(item.text ?? "") { return u == page }
                return false
            }
            if !rowsToUpdate.isEmpty {
                table.reloadData(forRowIndexes: IndexSet(rowsToUpdate), columnIndexes: IndexSet(integer: 0))
            }
        }
    }

    /// キーの一覧に出す ⇧Return / ⌥Return の説明。入れ替えがオンのときは「書式なしで貼る」のキーが書式付きになる（SPEC 5.7）
    func returnActionHelp(_ action: ReturnAction) -> String {
        switch action {
        case .plain:
            return plainKeySwapped ? L("書式付きで貼る（ファイルはパス）", "Paste with formatting (files as paths)")
                                   : L("書式なしで貼る（ファイルはパス）", "Paste as plain text (files as paths)")
        case .sequence:
            return L("選んだ項目を順番に貼る（⌃⌘↓ で次、⌃⌘↑ で戻る、⌃⌘Esc で終える）", "Paste selected items in sequence (⌃⌘↓ next, ⌃⌘↑ back, ⌃⌘Esc end)")
        default:
            return T(action.rawValue)
        }
    }
}
