import AppKit
import Carbon.HIToolbox
import ClipPeekCore
import QuickLookUI

// MARK: - フォルダ常時表示（コードの中では「小窓」と呼ぶ）

/// 登録フォルダの中身を、普段のパネルとは別の小さな窓に出し続ける。
/// 作業中のアプリを手前に残したまま使う。キーを受けるのは、クリックしたときとショートカットで出したときだけ。
/// ドラッグではキーを取らない（SPEC 6.5）
final class FolderPeekController: NSObject {
    static let shared = FolderPeekController()

    private let window: KeyPanel
    private let grid = PeekCollectionView()
    private let layout = NSCollectionViewFlowLayout()
    private let scroll = NSScrollView()
    private let folderButton = NSPopUpButton(frame: .zero, pullsDown: false)
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    private var model: AppModel { AppModel.shared }
    private var defaults: UserDefaults { .standard }

    private var entries: [FolderEntry] = []
    /// 今出しているフォルダ（設定が変わったかを比べるため、登録の中身ごと覚える）
    private var folder: RegisteredFolder?
    private var side: CGFloat = 0
    /// 矢印キーの起点。⇧ や ⌘ で複数選んだときは、最後に動かしたもの
    private var cursor: Int?
    private var reloadWork: DispatchWorkItem?
    private var retryWork: DispatchWorkItem?
    private var selectionPending = false
    /// 一覧が次に変わったときに選ぶもの（ゴミ箱に入れた・戻した後。一覧は遅れて届くことがある）
    private var pendingSelection: PendingSelection?
    /// キーを受けている間だけ見せる線（作業中のアプリのつもりで打つのを防ぐため）
    private let keyLine = NSBox()

    /// ゴミ箱に入れる前の確認。出している間はほかの操作を受けない
    private var confirmView: PeekConfirmView?

    private enum PendingSelection {
        case index(Int)
        case paths(Set<String>)
    }

    private let quickLook = QuickLookSource()
    private var quickLookObservers: [NSObjectProtocol] = []
    /// Quick Look を開いたときに手前にあったアプリ（ほかのアプリに移ったかを見分けるため）
    private var quickLookFrontmost: pid_t?
    /// Quick Look を開いた回数。前に閉じた知らせが遅れて届いたとき、次に開いたものを閉じないため
    private var quickLookSession = 0
    /// Quick Look が閉じる動きの途中に、もう一度開こうとした。その場では出せないので、閉じ切ってから開く
    private var reopenQuickLook = false
    private var outsideClickMonitor: Any?

    /// 利用者が出しておきたいか（一時履歴モードで隠している間も true）
    private(set) var wanted = false

    override private init() {
        window = KeyPanel(contentRect: NSRect(origin: .zero, size: FolderPeekLogic.defaultSize),
                          styleMask: [.nonactivatingPanel, .titled, .resizable, .fullSizeContentView, .closable],
                          backing: .buffered, defer: false)
        super.init()
        buildWindow()
    }

    /// 起動したとき。前回出したまま終えていれば、また出す
    func start() {
        wanted = defaults.bool(forKey: DefaultsKey.folderPeekShown)
        for name in [Notification.Name.settingsChanged, .statusChanged] {
            NotificationCenter.default.observeOnMain(name) { [weak self] _ in self?.stateChanged() }
        }
        stateChanged()
    }

    private func buildWindow() {
        window.title = L("フォルダ常時表示", "Always-Visible Folder")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.level = .floating
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.becomesKeyOnlyIfNeeded = true
        window.acceptsKey = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.minSize = FolderPeekLogic.minimumSize
        for b in [NSWindow.ButtonType.miniaturizeButton, .zoomButton] { window.standardWindowButton(b)?.isHidden = true }
        window.delegate = self
        window.keyHandler = { [weak self] e in self?.handleKey(e) ?? false }

        let root = PeekContentView()
        root.material = .popover
        root.state = .active
        root.onLayout = { [weak self] in self?.fitToWidth() }
        window.contentView = root

        layout.minimumLineSpacing = 4
        layout.sectionInset = NSEdgeInsets(top: 0, left: FolderPeekLogic.sideInset, bottom: 6, right: FolderPeekLogic.sideInset)
        grid.collectionViewLayout = layout
        grid.register(GridCell.self, forItemWithIdentifier: GridCell.id)
        grid.isSelectable = true
        grid.allowsMultipleSelection = true
        grid.allowsEmptySelection = true
        grid.dataSource = self
        grid.delegate = self
        grid.backgroundColors = [.clear]
        grid.setDraggingSourceOperationMask(.copy, forLocal: false)
        grid.setAccessibilityLabel(L("フォルダの中身", "Folder contents"))
        grid.onClick = { [weak self] in
            if let i = $0 { self?.selectOnly(i) }
            self?.takeKey()
        }
        grid.menuForItem = { [weak self] in self?.menu(for: $0) }
        scroll.documentView = grid
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.drawsBackground = false

        folderButton.isBordered = false
        folderButton.font = .systemFont(ofSize: 11)
        folderButton.target = self
        folderButton.action = #selector(folderChosen)
        folderButton.setAccessibilityLabel(L("表示するフォルダ", "Folder to show"))
        folderButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        keyLine.boxType = .custom
        keyLine.borderWidth = 0
        keyLine.fillColor = .controlAccentColor
        keyLine.isHidden = true

        messageLabel.font = .systemFont(ofSize: 11)
        messageLabel.textColor = .secondaryLabelColor
        messageLabel.alignment = .center
        messageLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        for v in [scroll, folderButton, messageLabel, keyLine] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        NSLayoutConstraint.activate([
            // 左の閉じるボタンの分を空ける
            folderButton.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 28),
            folderButton.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -6),
            folderButton.centerYAnchor.constraint(equalTo: root.topAnchor, constant: 14),
            scroll.topAnchor.constraint(equalTo: root.topAnchor, constant: 30),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            keyLine.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            keyLine.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            keyLine.bottomAnchor.constraint(equalTo: scroll.topAnchor),
            keyLine.heightAnchor.constraint(equalToConstant: 2),
            messageLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            messageLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            messageLabel.centerYAnchor.constraint(equalTo: root.centerYAnchor),
        ])
    }

    // MARK: - 出す・隠す

    func toggle() {
        if !wanted, model.settings.folders.isEmpty {
            HUD.shared.show(L("フォルダが登録されていません。設定の「フォルダタブ」で登録してください", "No folders have been added. Add one in Settings > Folder Tabs"), duration: 3)
            return
        }
        setWanted(!wanted)
        if wanted, !window.isVisible {
            HUD.shared.show(L("一時履歴モードの間は、フォルダを隠す設定になっています", "Folders are hidden during Temporary History Mode"))
        }
    }

    /// ショートカットで出したときは、続けて矢印や Space を使えるようにキーも受ける（Esc で作業中のアプリに返す）
    func toggleFromShortcut() {
        toggle()
        if window.isVisible { takeKey() }
    }

    private func setWanted(_ on: Bool) {
        wanted = on
        defaults.set(on, forKey: DefaultsKey.folderPeekShown)
        stateChanged()
    }

    /// 出したい・設定・一時履歴モードのどれかが変わった
    private func stateChanged() {
        let s = model.settings
        let target = FolderPeekLogic.folder(saved: defaults.string(forKey: DefaultsKey.folderPeekFolder).flatMap(UUID.init(uuidString:)),
                                            screenshotPath: s.screenshot.folderPath, in: s.folders)
        let show = target != nil && FolderPeekLogic.shouldShow(wanted: wanted, temporaryMode: model.temporaryMode,
                                                               hidesFolders: s.temporaryModeHidesSnippetsAndFolders)
        guard show else { orderOut(); return }
        updateFolderButton(selected: target)
        let changed = target != folder
        folder = target
        guard window.isVisible else {
            let saved = defaults.string(forKey: DefaultsKey.folderPeekFrame).map(NSRectFromString)
            guard let screen = NSScreen.underMouse ?? NSScreen.main ?? NSScreen.screens.first else { return }
            window.setFrame(FolderPeekLogic.frame(saved: saved, visibleFrames: NSScreen.screens.map(\.visibleFrame), fallback: screen.visibleFrame), display: true)
            if let id = target?.id { FolderService.shared.invalidateList(id) }
            reload()
            // キーは取らない（作業中のアプリで打ち続けられるように）
            window.orderFrontRegardless()
            return
        }
        if changed {
            // 前のフォルダのファイルの確認を、別のフォルダの上に残さない
            closeConfirm()
            pendingSelection = nil
            reload()
        }
    }

    private func orderOut() {
        reloadWork?.cancel()
        retryWork?.cancel()
        closeQuickLook(returnKey: false)
        closeConfirm()
        window.orderOutYieldingKey()
        FolderService.shared.stopWatching(owner: .folderPeek, except: [])
        // 次に出すときに読み直す。隠している間（一時履歴モードなど）に中身を残さない
        entries = []
        folder = nil
        cursor = nil
        pendingSelection = nil
        grid.reloadData()
    }

    private var orderedFolders: [RegisteredFolder] { FolderPeekLogic.ordered(model.settings.folders, tabOrder: model.settings.tabOrder) }

    private func updateFolderButton(selected: RegisteredFolder?) {
        let folders = orderedFolders
        folderButton.removeAllItems()
        for f in folders {
            // addItem(withTitle:) は同じ名前の項目を消すので使わない
            let item = NSMenuItem(title: f.name, action: nil, keyEquivalent: "")
            item.representedObject = f.id
            folderButton.menu?.addItem(item)
        }
        if let i = folders.firstIndex(where: { $0.id == selected?.id }) { folderButton.selectItem(at: i) }
    }

    @objc private func folderChosen() {
        if let id = folderButton.selectedItem?.representedObject as? UUID { select(folder: id) }
    }

    private func select(folder id: UUID) {
        guard id != folder?.id else { return }
        pendingSelection = nil
        cursor = nil
        defaults.set(id.uuidString, forKey: DefaultsKey.folderPeekFolder)
        closeQuickLook()
        stateChanged()
        grid.scroll(.zero)
    }

    // MARK: - 一覧

    private func reload() {
        reloadWork?.cancel()
        retryWork?.cancel()
        guard let folder else { return }
        let service = FolderService.shared
        service.stopWatching(owner: .folderPeek, except: [folder.id])
        // 見張りが外れていれば（フォルダが作り直されたときなど）、ここで張り直す
        service.watch(folder, owner: .folderPeek) { [weak self] in self?.scheduleReload() }
        let new: [FolderEntry]
        var unavailable = false
        switch service.list(folder) {
        case .ok(let e):
            new = e
            messageLabel.stringValue = !e.isEmpty ? "" : service.isLoading(folder.id)
                ? L("読み込み中…", "Loading…") : L("ファイルはありません", "No files")
        case .denied:
            new = []
            unavailable = true
            messageLabel.stringValue = L("アクセスが許可されていません。システム設定の「ファイルとフォルダ」で許可してください", "Access not allowed. Allow it in System Settings > Files and Folders")
        case .missing:
            new = []
            unavailable = true
            messageLabel.stringValue = L("フォルダが見つかりません", "Folder not found")
        }
        messageLabel.isHidden = messageLabel.stringValue.isEmpty
        folderButton.toolTip = (folder.path as NSString).abbreviatingWithTildeInPath
        if new != entries { show(new) }
        // 出し続けるので、許可が下りた・フォルダが作り直された・ディスクがつながったことに、自分で気づく必要がある
        if unavailable || !service.isWatching(folder.id) {
            let work = DispatchWorkItem { [weak self] in
                service.invalidateList(folder.id)
                self?.reload()
            }
            retryWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)
        }
    }

    /// 続けて届く知らせをまとめる
    private func scheduleReload() {
        reloadWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.reload() }
        reloadWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    /// 選んでいたファイルを選んだまま、一覧を入れ替える
    private func show(_ new: [FolderEntry]) {
        let selected = Set(selectedURLs)
        let current = cursor.flatMap { entries.indices.contains($0) ? entries[$0].url : nil }
        entries = new
        grid.reloadData()
        var indices = new.indices.filter { selected.contains(new[$0].url) }
        cursor = current.flatMap { url in new.firstIndex { $0.url == url } }
        switch pendingSelection {
        case .index(let i)? where indices.isEmpty && !new.isEmpty: indices = [min(i, new.count - 1)]
        case .paths(let paths)?:
            let found = new.indices.filter { paths.contains(new[$0].url.path) }
            if !found.isEmpty { indices = found }
        default: break
        }
        var scrollAfter: Int?
        if pendingSelection != nil, let first = indices.first {
            if !(cursor.map(indices.contains) ?? false) { cursor = first }
            scrollAfter = cursor
        }
        // 使うのは一覧が次に変わった 1 回だけ。残すと、ずっと後に届いたファイルを勝手に選んでしまう
        pendingSelection = nil
        select(indices)
        if let scrollAfter { scrollTo(scrollAfter) }
        selectionChanged()
    }

    private func select<S: Sequence>(_ indices: S) where S.Element == Int {
        grid.selectionIndexPaths = Set(indices.map { IndexPath(item: $0, section: 0) })
    }

    /// 複数を選んだ中の 1 つをクリックしたら、それだけを選ぶ（Finder と同じ）。
    /// macOS の一覧は選択を変えないので、1 つだけ消すつもりで全部消してしまわないように
    private func selectOnly(_ index: Int) {
        guard entries.indices.contains(index), grid.selectionIndexPaths.count > 1,
              grid.selectionIndexPaths.contains(IndexPath(item: index, section: 0)) else { return }
        cursor = index
        select([index])
        selectionChanged()
    }

    private func scrollTo(_ index: Int) {
        grid.scrollToItems(at: [IndexPath(item: index, section: 0)], scrollPosition: .nearestHorizontalEdge)
    }

    private var selectedURLs: [URL] {
        grid.selectionIndexPaths.map(\.item).sorted().filter(entries.indices.contains).map { entries[$0].url }
    }

    /// サムネイルを窓の幅に合わせる
    private func fitToWidth() {
        let new = FolderPeekLogic.side(width: scroll.contentSize.width)
        guard new != side else { return }
        let remake = FolderPeekLogic.thumbnailSide(new) != FolderPeekLogic.thumbnailSide(side)
        side = new
        layout.itemSize = FolderPeekLogic.itemSize(side: new)
        // 名前の折り返しも幅で変わるので、広げ終えたときにも作り直す（windowDidEndLiveResize）
        if remake || !window.inLiveResize { reloadCells() }
    }

    /// 選択を保ったまま描き直す
    private func reloadCells() {
        let selected = grid.selectionIndexPaths
        grid.reloadData()
        grid.selectionIndexPaths = selected
    }

    private func move(_ delta: Int, extend: Bool = false) {
        let selected = Set(grid.selectionIndexPaths.map(\.item))
        if extend {
            guard let r = FolderPeekLogic.extended(selected, from: cursor, by: delta, count: entries.count) else { return }
            cursor = r.cursor
            select(r.selection)
        } else {
            guard let i = FolderPeekLogic.moved(from: cursor ?? selected.min(), by: delta, count: entries.count) else { return }
            cursor = i
            select([i])
        }
        pendingSelection = nil
        if let cursor { scrollTo(cursor) }
        announceCursor()
        selectionChanged()
    }

    /// 一覧は操作中の部品にならないので、矢印で選んだファイルを読み上げる（パネルと同じ。SPEC 13.2）
    private func announceCursor() {
        guard NSWorkspace.shared.isVoiceOverEnabled, let c = cursor, entries.indices.contains(c) else { return }
        NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [
            .announcement: entries[c].name, .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
    }

    private func selectionChanged() {
        guard quickLookVisible else { return }
        let urls = selectedURLs
        if urls.isEmpty { closeQuickLook() } else if urls != quickLook.urls { showQuickLook() }
    }

    // MARK: - 操作

    private func handleKey(_ e: NSEvent) -> Bool {
        let mods = e.modifierFlags.intersection([.command, .control, .option, .shift])
        if let confirmView {
            // 押しっぱなしの Return で答えたことにしない
            switch (Int(e.keyCode), mods) {
            case (kVK_Return, []), (kVK_ANSI_KeypadEnter, []): if !e.isARepeat { confirmView.answer(true) }
            case (kVK_Escape, []): confirmView.answer(false)
            default:
                // 文字を打ち始めたら、作業中のアプリのつもりで Delete を押したとみる。やめて、キーを返す
                if mods.isSubset(of: [.shift]), let c = e.characters?.unicodeScalars.first, CharacterSet.alphanumerics.contains(c) {
                    confirmView.answer(false)
                    giveKeyBack()
                }
            }
            return true
        }
        switch (Int(e.keyCode), mods) {
        case (kVK_Space, []):
            // 押しっぱなしで開け閉めを繰り返さない
            guard !e.isARepeat else { return true }
            if quickLookVisible { closeQuickLook() } else { showQuickLook() }
        case (kVK_Escape, []):
            // 出し続ける窓なので、Esc では隠さず、キーだけを作業中のアプリに返す（固定ウィンドウも Esc では閉じない。SPEC 4.3）
            if quickLookVisible { closeQuickLook() } else { giveKeyBack() }
        case (kVK_LeftArrow, []), (kVK_RightArrow, []):
            let delta = Int(e.keyCode) == kVK_RightArrow ? 1 : -1
            // 複数を選んで開いているときは、選択はそのままで Quick Look の中を順に見る（パネルと同じ。SPEC 6.4）
            if quickLookVisible, quickLook.urls.count > 1, let ql = QLPreviewPanel.shared() {
                let count = quickLook.urls.count
                ql.currentPreviewItemIndex = (ql.currentPreviewItemIndex + delta + count) % count
            } else {
                move(delta)
            }
        case (kVK_UpArrow, []): move(-1)
        case (kVK_DownArrow, []): move(1)
        case (kVK_UpArrow, [.shift]), (kVK_LeftArrow, [.shift]): move(-1, extend: true)
        case (kVK_DownArrow, [.shift]), (kVK_RightArrow, [.shift]): move(1, extend: true)
        case (kVK_Tab, [.control]), (kVK_Tab, [.control, .shift]):
            if let id = FolderPeekLogic.next(after: folder?.id, by: mods.contains(.shift) ? -1 : 1, in: orderedFolders) { select(folder: id) }
        case (kVK_ANSI_A, [.command]):
            select(entries.indices)
            selectionChanged()
        case (kVK_ANSI_E, [.command]):
            if let e = entries.first(where: { selectedURLs.contains($0.url) && $0.isImage }) { edit(e.url) }
        // 押しっぱなしでは動かさない（続けて何枚も消さないように）
        case (kVK_Delete, []), (kVK_ForwardDelete, []):
            // キーを受けていることを忘れて、作業中のアプリのつもりで押すことがあるので、設定によらず毎回確かめる
            if !e.isARepeat { trash(selectedURLs, alwaysConfirm: true) }
        case (kVK_Delete, [.command]), (kVK_ForwardDelete, [.command]):
            if !e.isARepeat { trash(selectedURLs) }
        case (kVK_ANSI_Z, [.command]):
            if !e.isARepeat { undoTrash() }
        case (kVK_ANSI_C, [.command, .option]): copyPaths(selectedURLs)
        case (kVK_ANSI_C, [.command]):
            let urls = selectedURLs
            if !urls.isEmpty { FileWriter.copyAndRecord(urls) }
        case (kVK_ANSI_W, [.command]): setWanted(false)
        default: return false
        }
        return true
    }

    /// ダブルクリック。画像は注釈エディタ、それ以外は既定のアプリで開く（パネルの設定 folderImageDoubleClick にはよらない）
    private func open(_ url: URL) {
        let isImage = FileRef.imageExtensions.contains(url.pathExtension.lowercased())
        if isImage { edit(url) } else { NSWorkspace.shared.open(url) }
    }

    private func edit(_ url: URL) {
        closeQuickLook(returnKey: false)
        AnnotationEditorController.shared.openFile(url, target: FocusTracker.shared.currentExternalFrontmost())
    }

    private func copyPaths(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        model.copyAndRecord(ItemWriter.formatPaths(urls.map(\.path)))
        HUD.shared.show(L("パスをコピーしました", "Copied the path"), duration: 1.2)
    }

    /// ファイルをゴミ箱に入れる。alwaysConfirm は、「次回から確認しない」の設定によらず毎回確かめる（SPEC 6.5）。
    /// 確認は小窓の中に出す。別の窓（NSAlert）にすると、ボタンを押したときに ClipPeek が手前のアプリになり、
    /// キーと Quick Look も小窓から離れてしまう
    private func trash(_ urls: [URL], alwaysConfirm: Bool = false) {
        // 一覧が更新される前にもう一度押しても、同じファイルを 2 回送らない
        guard !urls.isEmpty, confirmView == nil, FolderService.shared.trashing.isDisjoint(with: urls) else { return }
        guard alwaysConfirm || model.settings.confirmTrash else { moveToTrash(urls); return }
        let view = PeekConfirmView(message: FolderService.trashQuestion(urls), offersSuppression: !alwaysConfirm)
        view.onAnswer = { [weak self, weak view] ok in
            let suppress = view?.suppresses ?? false
            self?.closeConfirm()
            guard ok else { return }
            if suppress { AppModel.shared.updateSettings { $0.confirmTrash = false } }
            self?.moveToTrash(urls)
        }
        guard let root = window.contentView else { return }
        view.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: scroll.topAnchor),
            view.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            view.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        confirmView = view
        folderButton.isEnabled = false
        NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [
            .announcement: view.message, .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }

    private func closeConfirm() {
        confirmView?.removeFromSuperview()
        confirmView = nil
        folderButton.isEnabled = true
    }

    private func moveToTrash(_ urls: [URL]) {
        // 消した所にある、次のファイルを選ぶ。Quick Look を出していれば、続けて次を見せる
        if let first = entries.firstIndex(where: { urls.contains($0.url) }) { pendingSelection = .index(first) }
        FolderService.shared.trash(urls) { [weak self] ok in
            // 1 つも入っていないかもしれないときに「取り消す」を出すと、その前に消したものを戻してしまう
            HUD.shared.show(FolderService.trashMessage(urls, ok: ok, undoKey: self?.window.isKeyWindow ?? false), actionTitle: ok ? L("取り消す", "Undo") : nil, duration: 4) { self?.undoTrash() }
            self?.reload()
            if !ok { self?.pendingSelection = nil }
        }
    }

    /// 直前にゴミ箱に入れた 1 回分を戻す。履歴の削除には触れない
    /// （パネルの undoLast は、パネルのタブを切り替えるので使わない）
    private func undoTrash() {
        let service = FolderService.shared
        // 終わるまで記録に入らないので、今取り消すと、その前に消したものを戻してしまう
        guard service.trashing.isEmpty else {
            HUD.shared.show(L("ゴミ箱に入れている途中です。終わってから取り消してください", "Still moving files to the Trash. Undo when it finishes"), duration: 1.5)
            return
        }
        guard service.canUndoTrash else {
            HUD.shared.show(L("戻せるファイルはありません", "No files to put back"), duration: 1.5)
            return
        }
        model.undoJournal.removeNewest(.fileTrash)
        let r = service.undoTrash()
        if !r.restored.isEmpty, window.isVisible { pendingSelection = .paths(Set(r.restored.map(\.path))) }
        r.showMessage()
        reload()
    }

    /// 右クリックのメニュー。開いている間に一覧が変わっても取り違えないよう、開いたときのファイルを対象にする
    private func menu(for index: Int) -> NSMenu? {
        guard entries.indices.contains(index) else { return nil }
        let path = IndexPath(item: index, section: 0)
        if !grid.selectionIndexPaths.contains(path) {
            grid.selectionIndexPaths = [path]
            cursor = index
            selectionChanged()
        }
        let urls = selectedURLs
        let entry = entries[index]
        let m = NSMenu()
        m.addItem(ClosureMenuItem(title: L("開く", "Open")) { urls.forEach { NSWorkspace.shared.open($0) } })
        m.addItem(ClosureMenuItem(title: "Quick Look") { [weak self] in
            self?.takeKey()
            self?.showQuickLook()
        })
        if urls.count == 1, entry.isImage {
            m.addItem(ClosureMenuItem(title: L("画像を編集", "Edit Image")) { [weak self] in self?.edit(entry.url) })
        }
        m.addItem(.separator())
        m.addItem(ClosureMenuItem(title: L("コピー", "Copy")) { FileWriter.copyAndRecord(urls) })
        m.addItem(ClosureMenuItem(title: L("パスをコピー", "Copy Path")) { [weak self] in self?.copyPaths(urls) })
        m.addItem(ClosureMenuItem(title: L("Finder で表示", "Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting(urls) })
        m.addItem(.separator())
        m.addItem(ClosureMenuItem(title: L("ゴミ箱に入れる", "Move to Trash")) { [weak self] in self?.trash(urls) })
        return m
    }

    // MARK: - Quick Look

    /// 小窓が出した Quick Look が見えているか（パネルが出したものは含めない）
    private var quickLookVisible: Bool {
        QuickLookOwnership.owner === self && QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible
    }

    private func showQuickLook() {
        let urls = selectedURLs
        guard !urls.isEmpty, window.isVisible, let ql = QLPreviewPanel.shared() else { return }
        quickLook.urls = urls
        let color = PanelController.shared.applyQuickLookFrameColor
        if quickLookVisible {
            ql.reloadData()
            color(ql)
            return
        }
        quickLook.onKey = { [weak self] in self?.handleKey($0) ?? false }
        window.quickLookSource = quickLook
        quickLookSession += 1
        let session = quickLookSession
        window.onQuickLookEnded = { [weak self] in self?.quickLookEnded(session: session) }
        // 閉じる動き（0.2 秒ほど）の間は「見えている」ままで、出し直しても、そのまま閉じ切ってしまう
        reopenQuickLook = QuickLookOwnership.owner == nil && ql.isVisible
        // 先に持ち主を替える。パネルが出していたときは、パネルは窓を閉じずに自分の片付けだけをする
        QuickLookOwnership.owner = self
        quickLookFrontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier
        ql.hidesOnDeactivate = false
        ql.level = NSWindow.Level(rawValue: window.level.rawValue + 1)
        ql.updateController()
        ql.orderFront(nil)
        if ql.dataSource !== quickLook {
            ql.dataSource = quickLook
            ql.delegate = quickLook
        }
        ql.reloadData()
        watchQuickLook(ql)
        takeKeyBack()
        color(ql)
        placeQuickLook(ql)
        // 開く動きの後に Quick Look が大きさを決め直すことがある
        DispatchQueue.main.async { [weak self] in self?.placeQuickLook(ql) }
    }

    /// 小窓に重ならない所へずらす
    private func placeQuickLook(_ ql: QLPreviewPanel) {
        guard quickLookVisible, !ql.styleMask.contains(.fullScreen), ql.frame.intersects(window.frame), let screen = window.screen,
              let frame = QuickLookPlacement.frame(for: ql.frame.size, beside: window.frame, in: screen.visibleFrame),
              frame != ql.frame else { return }
        ql.setFrame(frame, display: true, animate: false)
    }

    private func watchQuickLook(_ ql: QLPreviewPanel) {
        stopWatchingQuickLook()
        // ClipPeek は手前のアプリにならないので、Quick Look の窓がキーを取ると、キーが作業中のアプリに戻ってしまう。小窓で受ける
        let center = NotificationCenter.default
        quickLookObservers = [center.observeOnMain(NSWindow.didBecomeKeyNotification, object: ql) { [weak self] _ in self?.quickLookTookKey() }]
        // 画像を切り替えると Quick Look が大きさを変えるので、小窓に重なったらずらす。
        // 利用者が Quick Look をドラッグで動かしたり広げたりしている間は、その操作を優先する（パネルと同じ。SPEC 6.4）
        for name in [NSWindow.didResizeNotification, NSWindow.didMoveNotification] {
            quickLookObservers.append(center.observeOnMain(name, object: ql) { [weak self] _ in
                guard !ql.inLiveResize, NSEvent.pressedMouseButtons == 0 else { return }
                self?.placeQuickLook(ql)
            })
            quickLookObservers.append(center.observeOnMain(name, object: window) { [weak self] _ in self?.placeQuickLook(ql) })
        }
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            let location = NSEvent.mouseLocation
            DispatchQueue.main.async {
                guard let self, self.quickLookVisible else { return }
                // Quick Look の中身は別のプロセスが描くので、その中のクリックもここに届く
                if NSMouseInRect(location, QLPreviewPanel.shared().frame, false) { self.takeKeyBack(); return }
                // ほかのアプリに移った。キーはそのアプリに残す
                self.closeQuickLook(returnKey: false)
                self.giveKeyBack()
            }
        }
    }

    private func stopWatchingQuickLook() {
        quickLookObservers.forEach(NotificationCenter.default.removeObserver)
        quickLookObservers = []
        if let m = outsideClickMonitor { NSEvent.removeMonitor(m) }
        outsideClickMonitor = nil
    }

    /// 小窓でも Quick Look でもない所を押しているか。
    /// もともと手前にあるアプリをクリックしたときは、手前のアプリが変わらないので、これで見分ける。
    /// もうボタンを離していると見逃すので、そのときは outsideClickMonitor でキーを返す（giveKeyBack）
    private var clickedElsewhere: Bool {
        guard NSEvent.pressedMouseButtons != 0 else { return false }
        let location = NSEvent.mouseLocation
        return !NSMouseInRect(location, QLPreviewPanel.shared().frame, false) && !NSMouseInRect(location, window.frame, false)
    }

    /// Quick Look の窓がキーを取った。↑↓・Space・Esc を小窓で受けられるように取り返す
    private func quickLookTookKey() {
        let clickedElsewhere = clickedElsewhere
        DispatchQueue.main.async { [weak self] in
            guard let self, self.quickLookVisible else { return }
            // ほかのアプリに移ったとき（クリックや ⌘Tab）は、キーをそのアプリに残す
            if clickedElsewhere || NSWorkspace.shared.frontmostApplication?.processIdentifier != self.quickLookFrontmost {
                self.closeQuickLook(returnKey: false)
            } else {
                self.takeKeyBack()
            }
        }
    }

    /// Quick Look に移ったキーを小窓に戻す。ClipPeek のほかの窓（パネルや注釈エディタ）が持っているときは取らない
    private func takeKeyBack() {
        guard window.isVisible, !window.isKeyWindow else { return }
        if let key = NSApp.keyWindow, !(key is QLPreviewPanel) { return }
        takeKey()
    }

    /// キーを手前のアプリに返す。
    /// 素早いクリックでは「キーを失った」知らせが「外をクリックした」知らせより先に届き、いったん取り返してしまうため。
    /// 窓がキーを手放す方法は隠すことだけなので、隠してすぐ出し直す
    private func giveKeyBack() {
        guard window.isKeyWindow else { return }
        window.acceptsKey = false
        window.orderOutYieldingKey()
        window.orderFrontRegardless()
    }

    /// キーを受ける。失ったら、また受けない窓に戻す（windowDidResignKey）
    private func takeKey() {
        guard window.isVisible, !window.isKeyWindow else { return }
        window.acceptsKey = true
        window.makeKey()
        if !window.isKeyWindow { window.acceptsKey = false }
    }

    /// Quick Look が閉じたか、受け持ちがほかの窓に移った
    private func quickLookEnded(session: Int) {
        // 開いた直後に届くのは、前に閉じた分の知らせ（素早く開け閉めしたとき）。
        // 窓が見えていて自分が持ち主のままなら閉じず、外された中身を入れ直す
        if session == quickLookSession, quickLookVisible, NSApp.keyWindow == nil || NSApp.keyWindow === window || NSApp.keyWindow is QLPreviewPanel {
            DispatchQueue.main.async { [weak self] in
                guard let self, session == self.quickLookSession else { return }
                guard self.quickLookVisible else {
                    let reopen = self.reopenQuickLook
                    self.closeQuickLook(returnKey: !reopen)
                    if reopen { self.showQuickLook() }
                    return
                }
                guard let ql = QLPreviewPanel.shared(), ql.dataSource !== self.quickLook else { return }
                ql.dataSource = self.quickLook
                ql.delegate = self.quickLook
                ql.reloadData()
            }
            return
        }
        // 閉じるボタンで閉じたときも、続けて小窓のキーを使えるようにする
        closeQuickLook()
    }

    private func closeQuickLook(returnKey: Bool = true) {
        guard window.quickLookSource != nil else { return }
        let visible = quickLookVisible
        reopenQuickLook = false
        window.quickLookSource = nil
        window.onQuickLookEnded = nil
        stopWatchingQuickLook()
        guard QuickLookOwnership.owner === self else { return }
        QuickLookOwnership.owner = nil
        if visible { QLPreviewPanel.shared().orderOut(nil) }
        if returnKey { DispatchQueue.main.async { [weak self] in self?.takeKeyBack() } }
    }
}

// MARK: - 窓

extension FolderPeekController: NSWindowDelegate {
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        setWanted(false)
        return false
    }

    func windowDidMove(_ notification: Notification) { saveFrame() }

    func windowDidResize(_ notification: Notification) {
        if !window.inLiveResize { saveFrame() }
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        reloadCells()
        saveFrame()
    }

    private func saveFrame() {
        guard window.isVisible else { return }
        defaults.set(NSStringFromRect(window.frame), forKey: DefaultsKey.folderPeekFrame)
    }

    func windowDidBecomeKey(_ notification: Notification) { keyLine.isHidden = false }

    func windowDidResignKey(_ notification: Notification) {
        window.acceptsKey = false
        keyLine.isHidden = true
        guard quickLookVisible else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.quickLookVisible else { return }
            // パネルや注釈エディタなど、ClipPeek のほかの窓に移ったら、その窓を隠さないよう Quick Look を閉じる（SPEC 6.4）
            if let key = NSApp.keyWindow, key !== self.window, !(key is QLPreviewPanel) {
                self.closeQuickLook(returnKey: false)
            } else {
                // Quick Look の窓は、2 回目からはキーを取った知らせを出さないことがあるので、ここでも取り返す（パネルと同じ）
                self.quickLookTookKey()
            }
        }
    }
}

// MARK: - 一覧のデータ

extension FolderPeekController: NSCollectionViewDataSource, NSCollectionViewDelegate {
    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { entries.count }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: GridCell.id, for: indexPath)
        if let cell = item as? GridCell, entries.indices.contains(indexPath.item) {
            cell.configure(entries[indexPath.item], side: side, thumbnailSide: FolderPeekLogic.thumbnailSide(side))
            let url = entries[indexPath.item].url
            cell.takesFirstClick = true
            cell.onDoubleClick = { [weak self] in self?.open(url) }
        }
        return item
    }

    // クリックでは「外す」「選ぶ」が続けて届くので、まとめて 1 回扱う（途中の空の選択で Quick Look を閉じない）
    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        cursor = indexPaths.first?.item
        pendingSelection = nil
        scheduleSelectionChanged()
    }

    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) { scheduleSelectionChanged() }

    private func scheduleSelectionChanged() {
        guard !selectionPending else { return }
        selectionPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.selectionPending = false
            if let c = self.cursor, !self.grid.selectionIndexPaths.contains(IndexPath(item: c, section: 0)) { self.cursor = nil }
            self.selectionChanged()
        }
    }

    func collectionView(_ collectionView: NSCollectionView, canDragItemsAt indexPaths: Set<IndexPath>, with event: NSEvent) -> Bool { true }

    func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> NSPasteboardWriting? {
        entries.indices.contains(indexPath.item) ? entries[indexPath.item].url as NSURL : nil
    }

    func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forItemsAt indexPaths: Set<IndexPath>) {
        grid.dragged = true
    }
}

/// 小窓の一覧。クリックなら小窓がキーを受け、ドラッグなら作業中のアプリにキーを残す。
/// 項目の上のクリックは GridCellView（takesFirstClick）が受けてから、ここに回ってくる。
/// macOS の indexPathForItem(at:) は hitTest を使うので、ここで hitTest を上書きして一覧に集めてはいけない
private final class PeekCollectionView: NSCollectionView {
    var menuForItem: ((Int) -> NSMenu?)?
    /// 離したときに呼ぶ。修飾キーなしで項目をクリックしたときは、その番号を渡す
    var onClick: ((Int?) -> Void)?
    /// 今の押下からドラッグが始まった
    var dragged = false

    override var acceptsFirstResponder: Bool { false }
    override var needsPanelToBecomeKey: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        dragged = false
        super.mouseDown(with: event)
    }

    /// 選択は離したときに決まる
    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        guard !dragged, event.clickCount < 2 else { return }
        let plain = event.modifierFlags.isDisjoint(with: [.command, .shift, .control, .option])
        onClick?(plain ? indexPathForItem(at: convert(event.locationInWindow, from: nil))?.item : nil)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        indexPathForItem(at: convert(event.locationInWindow, from: nil)).flatMap { menuForItem?($0.item) }
    }
}

/// 大きさが変わったことを知らせる、小窓の地
private final class PeekContentView: NSVisualEffectView {
    var onLayout: (() -> Void)?

    override func layout() {
        super.layout()
        onLayout?()
    }
}

/// ゴミ箱に入れる前の確認。小窓の一覧の上にかぶせる
private final class PeekConfirmView: NSBox {
    let message: String
    var onAnswer: ((Bool) -> Void)?
    private let suppression = PeekButton(checkboxWithTitle: L("次回から確認しない", "Don’t ask again"), target: nil, action: nil)
    var suppresses: Bool { suppression.state == .on }

    init(message: String, offersSuppression: Bool) {
        self.message = message
        super.init(frame: .zero)
        boxType = .custom
        borderWidth = 0
        contentViewMargins = .zero
        fillColor = .windowBackgroundColor

        let label = NSTextField(wrappingLabelWithString: message)
        label.font = .systemFont(ofSize: 12, weight: .semibold)
        label.alignment = .center
        label.isSelectable = false
        // 長いファイル名でも、いちばん小さい窓でボタンが押し出されないように
        label.maximumNumberOfLines = 4
        label.cell?.truncatesLastVisibleLine = true
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        let ok = PeekButton(title: L("ゴミ箱に入れる", "Move to Trash"), target: self, action: #selector(confirm))
        ok.bezelColor = .controlAccentColor
        ok.toolTip = "Return"
        let cancel = PeekButton(title: L("キャンセル", "Cancel"), target: self, action: #selector(cancelled))
        cancel.toolTip = "Esc"
        suppression.controlSize = .small
        suppression.font = .systemFont(ofSize: 10)

        let stack = NSStackView(views: [label] + (offersSuppression ? [suppression] : []) + [ok, cancel])
        stack.orientation = .vertical
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 4),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 220),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
            label.widthAnchor.constraint(equalTo: stack.widthAnchor),
            ok.widthAnchor.constraint(equalTo: stack.widthAnchor),
            cancel.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        let wide = stack.widthAnchor.constraint(equalToConstant: 220)
        // 窓の大きさを保つ力（500）より弱くして、小さい窓を押し広げない
        wide.priority = NSLayoutConstraint.Priority(490)
        for b in [ok, cancel, suppression] { b.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
        wide.isActive = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func answer(_ ok: Bool) { onAnswer?(ok) }
    @objc private func confirm() { answer(true) }
    @objc private func cancelled() { answer(false) }

    // 下の一覧にクリックや右クリックを通さない
    override func mouseDown(with event: NSEvent) {}
    override func menu(for event: NSEvent) -> NSMenu? { nil }
}

/// 小窓がキーを受けていないときも、1 回のクリックで押せるボタン
private final class PeekButton: NSButton {
    override var needsPanelToBecomeKey: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
