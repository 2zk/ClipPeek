import AppKit
import ClipPeekCore
import QuickLookUI

final class PanelController: NSObject {
    static let shared = PanelController()
    var model: AppModel { .shared }

    let window: KeyPanel
    let tabBar = TabBar()
    let searchField = NSSearchField()
    let fixButton = NSButton()
    let moreButton = NSButton()
    let bannerLabel = NSTextField(wrappingLabelWithString: "")
    let bannerButton = NSButton()
    let bannerBox = NSView()
    let modeLabel = NSTextField(labelWithString: "")
    let table = NSTableView()
    let tableScroll = NSScrollView()
    /// フォルダタブと画像タブのグリッド表示。選択の元は table（見えないまま残す）
    let grid = GridCollectionView()
    let gridScroll = NSScrollView()
    let gridLayout = NSCollectionViewFlowLayout()
    let viewModeButton = NSButton()
    /// table の選択を grid に写している最中（grid の知らせで table を書き換えない）
    var syncingGrid = false
    let previewText = NSTextView()
    let previewTextScroll = NSScrollView()
    let previewImage = NSImageView()
    /// 選んだファイルの名前（省略しない場所。SPEC 6.3）
    let previewTitle = NSTextField(wrappingLabelWithString: "")
    let previewInfo = NSTextField(labelWithString: "")
    let previewBox = NSView()
    var previewHeight: NSLayoutConstraint!
    let footer = KeyHintBar()
    /// 一覧が空のときの案内
    let emptyState = EmptyStateView()
    /// 検索の結果の件数を読み上げるまでの待ち
    var announceWork: DispatchWorkItem?

    var tab: PanelTab = .history(.text)
    var rows: [PanelRow] = [] {
        didSet { indexRows() }
    }
    /// 行の id → 位置（1 万件を範囲選択しても、選択の扱いが重くならないように）
    var rowIndex: [String: Int] = [:]
    /// 行の番号（1〜9、0）。ピン留めには振らない（SPEC 5.1）
    var rowNumbers: [Int?] = []

    func indexRows() {
        rowIndex.removeAll(keepingCapacity: true)
        for (i, r) in rows.enumerated() { rowIndex[r.id] = i }
        rowNumbers = RowNumbering.numbers(pinned: rows.map {
            if case .item(let item) = $0 { return item.pinned }
            return false
        })
    }
    var selectionOrder: [String] = []
    /// サムネイルのクリックで選択を 1 つに絞ったときの、絞った先の行、絞る前の selectionOrder、時刻
    var narrowedSelection: (id: String, previous: [String], at: TimeInterval)?
    /// 履歴の項目を、どのタブで消したか（⌘Z で戻したときに、そのタブを見せるため）
    var deletedFrom: [UUID: HistoryTab] = [:]
    /// ゴミ箱から戻したファイル。フォルダは裏で読むので、一覧に出てきたときに選ぶ
    var awaitedFiles: (paths: [String], until: Date)?
    /// フォルダタブで一覧を出せないときの説明（読めない・見つからない）
    var folderMessage: String?
    var target: NSRunningApplication?
    var fixed = false
    /// 固定ウィンドウを自動で隠すまでの待ち
    var autoHideWork: DispatchWorkItem?
    /// 検索欄へ入力したときの、取り消しの記録の通し番号を積んだもの（⌘Z で、入力と削除のどちらが新しいかを見分けるため）。
    /// 続けて打った文字は同じ番号になるので、番号が変わったときだけ積む
    var searchEditSerials: [Int] = []
    /// ⌘Z を検索欄に渡した直後（その変化は入力ではなく取り消しとして数える）
    var undoingSearch = false
    /// 固定したまま一時的に隠している理由。隠していなければ nil。次に開くときは、位置もタブもそのままで前に出す
    enum FixedHiding {
        /// ⌘W で隠したか、操作しないので自動で隠した
        case idle
        /// 撮影のため（撮影を終えたら戻す）
        case capture
        /// 貼るため（貼り終えたら戻す）
        case paste
    }
    var fixedHiding: FixedHiding?
    /// エディタへ入れるためのパネル（SPEC 4.6）
    var insertMode = false
    var largePreview = false
    var suppressClose = false
    /// グリッドの選択の変化を、次の一巡でまとめて扱うまでの間 true
    var gridSelectionPending = false
    var bannerAction: (() -> Void)?

    /// 矢印キーで最後に動いた行（⇧↑↓ で選択を広げる・縮めるときの起点）
    var cursorRow: Int?
    /// スニペットのフォルダの中を見ているとき、そのフォルダ。nil ならフォルダの一覧（SPEC 7.2）
    var snippetFolderFilter: UUID?
    let quickLook = QuickLookSource()
    /// Quick Look に見せているもの、または用意しているもの。見せていなければ nil、確かめている途中は空
    var quickLookContents: [QuickLookContent]?
    /// ファイルがあるかを確かめ終えるのを待っている行（選び直したら待つのをやめるため）。待っていなければ nil
    var quickLookWaitingRows: [String]?
    /// quickLookContents を見せるために、Quick Look の窓を出した
    var quickLookPresented = false
    /// Quick Look を開いた回数。閉じた知らせが遅れて届いたとき、次に開いたものを片付けないため
    var quickLookSession = 0
    /// Quick Look を出している間、ほかのアプリでのクリックを見張る。
    /// （ClipPeek は手前のアプリにならないため、Quick Look の窓がキーを持っているかどうかでは判断できない）
    var outsideClickMonitor: Any?
    /// Quick Look の窓がキーを持っている間、矢印キーなどを Quick Look より先にパネルの操作に回す
    var quickLookKeyMonitor: Any?
    /// Quick Look の窓の大きさや位置が変わったときに、パネルと重ならないよう動かす
    var quickLookFrameObservers: [NSObjectProtocol] = []
    /// プレビューを作り直した回数。書式の取り込み中に次の選択が来たとき、古いほうで上書きしないため
    var previewGeneration = 0
    var attributedCache: (id: UUID, value: NSAttributedString?)?

    /// すべてのタブから探している（⌘⇧F。SPEC 5.6）
    var searchAll = false
    /// 絞り込みの条件（⌥⌘F。SPEC 5.6）
    var filter = HistoryFilter()
    let filterButton = NSButton()
    /// URL のページ情報を取るボタン（SPEC 5.3）。本文と重ならないよう、プレビューの下の情報行の右端に置く
    let linkButton = NSButton()
    var knownTextSize: PanelTextSize?

    var isVisible: Bool { window.isVisible }

    override init() {
        window = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 600),
                          styleMask: [.nonactivatingPanel, .titled, .resizable, .fullSizeContentView, .closable],
                          backing: .buffered, defer: false)
        super.init()
        buildWindow()
        NotificationCenter.default.addObserver(self, selector: #selector(historyChanged), name: .historyChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(statusChanged), name: .statusChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: .settingsChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(folderListLoaded), name: .folderListLoaded, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(snippetsChanged), name: .snippetsChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(editorFocusChanged), name: .editorFocusChanged, object: nil)
        // 「コントラストを上げる」などを切り替えたら、色を合わせ直す（SPEC 13.2）
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(displayOptionsChanged),
                                                          name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    /// 案内の背景。「コントラストを上げる」のときは濃くする
    static var bannerColor: CGColor {
        NSColor.systemYellow.withAlphaComponent(NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 0.35 : 0.15).cgColor
    }

    @objc func displayOptionsChanged() {
        bannerBox.layer?.backgroundColor = Self.bannerColor
        if window.isVisible, gridActive { grid.reloadData(); syncGridSelection() }
    }

    var knownFolders: [RegisteredFolder] = []
    var knownTabs: [String] = []
    var knownThumbSize: ThumbnailSize?
    var knownDisplay: PanelDisplaySettings?

    /// 出したまま（固定中など）スニペットを編集・同期しても、古い中身を見せたり貼ったりしない（SPEC 4.3）
    @objc func snippetsChanged() {
        guard window.isVisible, showsSnippetTab || searchAll else { return }
        // 編集の画面では 1 文字ごとに届くので、少しまとめる
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(reloadForSnippets), object: nil)
        perform(#selector(reloadForSnippets), with: nil, afterDelay: 0.2)
    }

    @objc private func reloadForSnippets() {
        guard window.isVisible, showsSnippetTab || searchAll else { return }
        reload(selectFirst: false)
    }

    /// 固定中は、直前に使っていたのがエディタかどうかで入れ先が変わるので、足元の案内を合わせる（SPEC 4.3）
    @objc func editorFocusChanged() {
        if fixed, window.isVisible { updateFooter() }
    }

    /// 設定でフォルダやタブを足す・外す・並べ替える・隠す・名前を変えると、表示中のタブにも反映する
    @objc func settingsChanged() {
        let folders = model.settings.folders
        let tabs = PanelTab.all.map { $0.key + "\u{1}" + $0.title }
        let thumbSize = model.settings.folderThumbnailSize
        if model.settings.panelTextSize != knownTextSize {
            knownTextSize = model.settings.panelTextSize
            applyTextSize()
        }
        if thumbSize != knownThumbSize {
            knownThumbSize = thumbSize
            if window.isVisible, gridActive { updateGridVisibility(); grid.reloadData(); syncGridSelection() }
        }
        let display = PanelDisplaySettings(model.settings)
        let displayChanged = knownDisplay != nil && display != knownDisplay
        knownDisplay = display
        guard folders != knownFolders || tabs != knownTabs else {
            if displayChanged, window.isVisible { reload(selectFirst: false) }
            return
        }
        knownFolders = folders
        knownTabs = tabs
        guard window.isVisible else { return }
        if !PanelTab.all.contains(tab) {
            select(tab: PanelTab.fallback)
        } else {
            rebuildTabs()
            if displayChanged || tab.registeredFolder != nil { reload(selectFirst: false) }
        }
    }

    // MARK: - 画面の組み立て

    func buildWindow() {
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.level = .floating
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        window.minSize = NSSize(width: 420, height: 380)
        window.delegate = self
        window.keyHandler = { [weak self] e in
            self?.noteFixedActivity()
            self?.footer.hidePopover()
            return self?.handleKey(e) ?? false
        }
        // 固定中にクリックやスクロールをしたら、自動で隠すまでの時間を数え直す
        NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .scrollWheel]) { [weak self] e in
            if let self, self.fixed, e.window === self.window { self.noteFixedActivity() }
            return e
        }
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        window.setAccessibilityLabel(L("ClipPeek パネル", "ClipPeek Panel"))

        let content = PanelContentView()
        content.material = .popover
        content.state = .active
        content.onDropFolders = { [weak self] urls in self?.registerDroppedFolders(urls) ?? false }
        window.contentView = content
        WindowFrameBorder.install(on: window)

        rebuildTabs()
        tabBar.onSelect = { [weak self] i in self?.tabClicked(i) }

        searchField.placeholderString = L("検索", "Search")
        searchField.delegate = self
        searchField.sendsSearchStringImmediately = true
        searchField.focusRingType = .none
        searchField.setAccessibilityLabel(L("検索", "Search"))

        fixButton.title = L("固定", "Keep Open")
        fixButton.setButtonType(.pushOnPushOff)
        fixButton.bezelStyle = .rounded
        fixButton.target = self
        fixButton.action = #selector(toggleFixed)
        fixButton.toolTip = L("固定ウィンドウにする（⌘L）", "Keep the panel open as a window (⌘L)")
        fixButton.refusesFirstResponder = true

        viewModeButton.bezelStyle = .rounded
        viewModeButton.target = self
        viewModeButton.action = #selector(toggleViewMode)
        viewModeButton.refusesFirstResponder = true

        gridLayout.minimumInteritemSpacing = 8
        gridLayout.minimumLineSpacing = 8
        gridLayout.sectionInset = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        grid.collectionViewLayout = gridLayout
        grid.register(GridCell.self, forItemWithIdentifier: GridCell.id)
        grid.isSelectable = true
        grid.allowsMultipleSelection = true
        grid.allowsEmptySelection = true
        grid.dataSource = self
        grid.delegate = self
        grid.onClick = { [weak self] narrowed in
            guard let self else { return }
            // 続けて 2 回目のクリックが来たら（ダブルクリック）、選んでいた全部を開く・貼る
            self.narrowedSelection = nil
            guard let narrowed, self.rows.indices.contains(narrowed) else { return }
            self.narrowedSelection = (self.rows[narrowed].id, self.selectionOrder, ProcessInfo.processInfo.systemUptime)
            self.gridSelectionChanged()
        }
        grid.backgroundColors = [.clear]
        grid.setDraggingSourceOperationMask(.copy, forLocal: false)
        grid.setAccessibilityLabel(L("一覧（サムネイル）", "List (thumbnails)"))
        gridScroll.documentView = grid
        gridScroll.hasVerticalScroller = true
        gridScroll.drawsBackground = false
        gridScroll.isHidden = true

        // 「…」の文字ではなく、macOS で「そのほかの操作」を表す記号にする
        moreButton.image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: L("メニュー", "Menu"))
        moreButton.imagePosition = .imageOnly
        moreButton.bezelStyle = .rounded
        moreButton.target = self
        moreButton.action = #selector(showMoreMenu)
        moreButton.toolTip = L("メニュー（⌘J）", "Menu (⌘J)")
        moreButton.refusesFirstResponder = true
        moreButton.setAccessibilityLabel(L("メニュー", "Menu"))

        bannerLabel.font = .systemFont(ofSize: 11)
        bannerLabel.textColor = .secondaryLabelColor
        bannerButton.bezelStyle = .rounded
        bannerButton.controlSize = .small
        bannerButton.target = self
        bannerButton.action = #selector(bannerClicked)
        bannerButton.refusesFirstResponder = true
        let bannerStack = NSStackView(views: [bannerLabel, bannerButton])
        bannerStack.orientation = .horizontal
        bannerStack.alignment = .centerY
        bannerStack.translatesAutoresizingMaskIntoConstraints = false
        bannerBox.wantsLayer = true
        bannerBox.layer?.backgroundColor = Self.bannerColor
        bannerBox.layer?.cornerRadius = 6
        bannerBox.addSubview(bannerStack)
        NSLayoutConstraint.activate([
            bannerStack.leadingAnchor.constraint(equalTo: bannerBox.leadingAnchor, constant: 8),
            bannerStack.trailingAnchor.constraint(equalTo: bannerBox.trailingAnchor, constant: -8),
            bannerStack.topAnchor.constraint(equalTo: bannerBox.topAnchor, constant: 4),
            bannerStack.bottomAnchor.constraint(equalTo: bannerBox.bottomAnchor, constant: -4),
        ])

        modeLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        // 利用者が選んだアクセントカラーに合わせる
        modeLabel.textColor = .controlAccentColor
        // 状態が重なって長くなってもパネルを広げず、末尾を省略する
        modeLabel.lineBreakMode = .byTruncatingTail
        modeLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let col = NSTableColumn(identifier: .init("main"))
        col.resizingMask = .autoresizingMask
        table.addTableColumn(col)
        table.headerView = nil
        table.allowsMultipleSelection = true
        table.allowsEmptySelection = true
        table.style = .inset
        table.intercellSpacing = NSSize(width: 0, height: 2)
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(doubleClicked)
        table.refusesFirstResponder = true
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        // ピン留めした項目は、表の中でドラッグして並べ替えられる（SPEC 5.5）
        table.setDraggingSourceOperationMask([.move, .copy], forLocal: true)
        table.registerForDraggedTypes([.string, .png, .fileURL])
        table.draggingDestinationFeedbackStyle = .gap
        let menu = NSMenu()
        menu.delegate = self
        table.menu = menu
        grid.menu = menu
        table.setAccessibilityLabel(L("一覧", "List"))
        tableScroll.documentView = table
        tableScroll.hasVerticalScroller = true
        tableScroll.drawsBackground = false

        previewText.isEditable = false
        previewText.isSelectable = true
        previewText.drawsBackground = false
        previewText.textContainerInset = NSSize(width: 6, height: 6)
        previewText.font = .systemFont(ofSize: 12)
        previewText.isVerticallyResizable = true
        previewText.autoresizingMask = [.width]
        previewText.textContainer?.widthTracksTextView = true
        previewTextScroll.documentView = previewText
        previewTextScroll.hasVerticalScroller = true
        previewTextScroll.drawsBackground = false
        previewImage.imageScaling = .scaleProportionallyDown
        // 画像の大きさ（本来の大きさ）でパネルを押し広げず、今の大きさに縮めて見せる
        previewImage.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        previewImage.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        previewInfo.font = .systemFont(ofSize: 11)
        previewInfo.textColor = .secondaryLabelColor
        previewInfo.lineBreakMode = .byTruncatingMiddle
        // 長いパスでパネルを広げず、真ん中を省略する
        previewInfo.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // 名前は 2 行まで折り返す。空白のない長い名前でも行を使い切るよう、文字の単位で折る
        previewTitle.font = .systemFont(ofSize: 11.5, weight: .semibold)
        previewTitle.maximumNumberOfLines = 2
        previewTitle.lineBreakMode = .byCharWrapping
        previewTitle.cell?.truncatesLastVisibleLine = true
        previewTitle.isHidden = true
        previewTitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        previewTitle.setContentCompressionResistancePriority(.required, for: .vertical)
        // 幅が足りないときは、ボタンではなく情報の文字を縮める。切れた文字は、ポインタを重ねると全部出る
        previewInfo.allowsExpansionToolTips = true
        previewInfo.setContentHuggingPriority(.init(1), for: .horizontal)
        linkButton.setContentHuggingPriority(.required, for: .horizontal)
        linkButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        let infoRow = NSStackView(views: [previewInfo, linkButton])
        infoRow.orientation = .horizontal
        infoRow.alignment = .centerY
        infoRow.spacing = 8
        // 行の高さは中身に合わせる（付けないと縦に伸びて、本文の領域を押しつぶす）。
        // 文字の欄の 750 より弱くする。強いと文字の欄がボタンの高さまで伸び、文字がボタンより上にずれる
        infoRow.setHuggingPriority(.init(600), for: .vertical)
        let captions = NSStackView(views: [previewTitle, infoRow])
        captions.orientation = .vertical
        captions.alignment = .leading
        captions.spacing = 1
        captions.setHuggingPriority(.required, for: .vertical)
        for v in [previewTextScroll, previewImage, captions] {
            v.translatesAutoresizingMaskIntoConstraints = false
            previewBox.addSubview(v)
        }
        NSLayoutConstraint.activate([
            previewTextScroll.leadingAnchor.constraint(equalTo: previewBox.leadingAnchor),
            previewTextScroll.trailingAnchor.constraint(equalTo: previewBox.trailingAnchor),
            previewTextScroll.topAnchor.constraint(equalTo: previewBox.topAnchor),
            previewTextScroll.bottomAnchor.constraint(equalTo: captions.topAnchor, constant: -2),
            previewImage.leadingAnchor.constraint(equalTo: previewBox.leadingAnchor),
            previewImage.trailingAnchor.constraint(equalTo: previewBox.trailingAnchor),
            previewImage.topAnchor.constraint(equalTo: previewBox.topAnchor),
            previewImage.bottomAnchor.constraint(equalTo: captions.topAnchor, constant: -2),
            captions.leadingAnchor.constraint(equalTo: previewBox.leadingAnchor, constant: 6),
            captions.trailingAnchor.constraint(equalTo: previewBox.trailingAnchor, constant: -6),
            captions.bottomAnchor.constraint(equalTo: previewBox.bottomAnchor, constant: -2),
            previewTitle.widthAnchor.constraint(equalTo: captions.widthAnchor),
            infoRow.widthAnchor.constraint(equalTo: captions.widthAnchor),
        ])
        previewBox.wantsLayer = true
        previewBox.layer?.backgroundColor = NSColor.textBackgroundColor.withAlphaComponent(0.5).cgColor
        previewBox.layer?.cornerRadius = 6

        footer.onHelp = { [weak self] in self?.showKeyHelp() }

        // タブは入りきらなければ折り返す。状態表示は 1 行目の右端に置く
        let topRow = NSView()
        for v in [tabBar, modeLabel] {
            v.translatesAutoresizingMaskIntoConstraints = false
            topRow.addSubview(v)
        }
        modeLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        NSLayoutConstraint.activate([
            tabBar.topAnchor.constraint(equalTo: topRow.topAnchor),
            tabBar.bottomAnchor.constraint(equalTo: topRow.bottomAnchor),
            tabBar.leadingAnchor.constraint(equalTo: topRow.leadingAnchor),
            tabBar.trailingAnchor.constraint(equalTo: modeLabel.leadingAnchor, constant: -8),
            modeLabel.trailingAnchor.constraint(equalTo: topRow.trailingAnchor),
            modeLabel.centerYAnchor.constraint(equalTo: topRow.topAnchor, constant: TabBar.rowHeight / 2),
        ])
        filterButton.setButtonType(.pushOnPushOff)
        filterButton.imagePosition = .imageOnly
        filterButton.bezelStyle = .rounded
        filterButton.target = self
        filterButton.action = #selector(showFilterMenu)
        filterButton.toolTip = L("絞り込みの条件（⌥⌘F）", "Filter options (⌥⌘F)")
        filterButton.refusesFirstResponder = true

        linkButton.title = L("ページ情報を取得", "Get Page Info")
        linkButton.bezelStyle = .rounded
        linkButton.controlSize = .small
        linkButton.target = self
        linkButton.action = #selector(fetchLinkInfoTapped)
        linkButton.refusesFirstResponder = true
        linkButton.isHidden = true
        NotificationCenter.default.addObserver(self, selector: #selector(linkPreviewUpdated), name: .linkPreviewUpdated, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(captureSessionEnded), name: .captureSessionEnded, object: nil)
        // 画像ファイルの中身を保存し終えたら、プレビューを画像にする
        NotificationCenter.default.addObserver(self, selector: #selector(linkPreviewUpdated), name: .fileImageSaved, object: nil)

        let searchRow = NSStackView(views: [searchField, filterButton, viewModeButton, moreButton, fixButton])
        searchRow.orientation = .horizontal
        searchRow.spacing = 6

        emptyState.isHidden = true
        let views: [NSView] = [topRow, bannerBox, searchRow, tableScroll, gridScroll, emptyState, previewBox, footer]
        for v in views {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        previewHeight = previewBox.heightAnchor.constraint(equalToConstant: 170)
        NSLayoutConstraint.activate([
            topRow.topAnchor.constraint(equalTo: content.topAnchor, constant: 30),
            topRow.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            topRow.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            bannerBox.topAnchor.constraint(equalTo: topRow.bottomAnchor, constant: 6),
            bannerBox.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            bannerBox.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            searchRow.topAnchor.constraint(equalTo: bannerBox.bottomAnchor, constant: 6),
            searchRow.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            searchRow.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            tableScroll.topAnchor.constraint(equalTo: searchRow.bottomAnchor, constant: 6),
            tableScroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 4),
            tableScroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -4),
            gridScroll.topAnchor.constraint(equalTo: tableScroll.topAnchor),
            gridScroll.bottomAnchor.constraint(equalTo: tableScroll.bottomAnchor),
            gridScroll.leadingAnchor.constraint(equalTo: tableScroll.leadingAnchor),
            gridScroll.trailingAnchor.constraint(equalTo: tableScroll.trailingAnchor),
            emptyState.topAnchor.constraint(equalTo: tableScroll.topAnchor),
            emptyState.bottomAnchor.constraint(equalTo: tableScroll.bottomAnchor),
            emptyState.leadingAnchor.constraint(equalTo: tableScroll.leadingAnchor),
            emptyState.trailingAnchor.constraint(equalTo: tableScroll.trailingAnchor),
            previewBox.topAnchor.constraint(equalTo: tableScroll.bottomAnchor, constant: 6),
            previewBox.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            previewBox.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            previewHeight,
            footer.topAnchor.constraint(equalTo: previewBox.bottomAnchor, constant: 4),
            footer.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            footer.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            footer.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -6),
        ])
    }

    /// 登録フォルダの増減や名前の変更をタブに反映する
    func rebuildTabs() {
        let all = PanelTab.all
        tabBar.items = all.enumerated().map { i, t in TabBar.Item(title: t.title, toolTip: i < 9 ? "⌃\(i + 1)" : nil, isFolder: t.isFolder) }
        // すべてのタブから探しているときは、どのタブも選ばない
        tabBar.selectedIndex = searchAll ? -1 : (all.firstIndex(of: tab) ?? 0)
    }

    // MARK: - 開く・閉じる

    /// パネルを開く。tab が nil のときは設定に従う（前回のタブ / 常にテキスト）。
    func show(tab requested: PanelTab? = nil, insertMode: Bool = false, snippetFolder: UUID? = nil) {
        if knownDisplay == nil { knownDisplay = PanelDisplaySettings(model.settings) }
        if fixed, window.isVisible || fixedHiding != nil {
            fixedHiding = nil
            var reloaded = false
            // 固定中は、新しいパネルを開かず、固定ウィンドウを前に出して検索欄にフォーカスを移す
            if let requested {
                if PanelTab.all.contains(requested) {
                    // 読み直すときに、入れ先に合わせた行を出す
                    self.insertMode = insertMode
                    snippetFolderFilter = snippetFolder
                    select(tab: requested)
                    reloaded = true
                } else {
                    HUD.shared.show(requested.hiddenNotice)
                }
            }
            // エディタから開いたときは、固定中でもエディタへ入れる（貼り付け先を取り違えない）
            let modeChanged = self.insertMode != insertMode
            self.insertMode = insertMode
            if modeChanged, !reloaded { reload(selectFirst: true) }
            updateModeLabel()
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(searchField)
            noteFixedActivity()
            return
        }
        // フォルダのショートカットで開いたときは、そのフォルダの中を出す（SPEC 7.2）
        snippetFolderFilter = snippetFolder
        self.insertMode = insertMode
        ClipboardMonitor.shared.pollNow()
        // 閉じている間はフォルダを見張っていないので、開くときに読み直す
        FolderService.shared.invalidateLists()
        target = FocusTracker.shared.currentExternalFrontmost()
        var t: PanelTab
        if let requested { t = requested }
        else if model.settings.panelStartTab == .text { t = .history(.text) }
        else { t = PanelTab(key: model.settings.lastTab) ?? .history(.text) }
        // 登録を外したフォルダや、設定で隠したタブは、表示している先頭のタブに戻す
        if !PanelTab.all.contains(t) {
            if let requested, requested == t, PanelTab.allIncludingHidden.contains(requested) {
                HUD.shared.show(requested.hiddenNotice)
            }
            t = PanelTab.fallback
        }
        tab = t
        // ショートカットで開いたタブも、次に開くときの「前回のタブ」にする（隠したタブの代わりに出したものは覚えない）
        if requested == t { rememberTab(t) }
        rebuildTabs()
        searchField.stringValue = ""
        searchEditSerials = []
        searchAll = false
        filter = HistoryFilter()
        largePreview = false
        previewHeight.constant = 170
        updateModeLabel()
        updateBanner()
        model.resetSkipped()
        reload(selectFirst: true)
        position()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(searchField)
        updateFooter()
    }

    func close() {
        fixedHiding = nil
        guard window.isVisible else { return }
        closeQuickLook()
        saveFrame()
        footer.hidePopover()
        window.orderOut(nil)
        insertMode = false
        stopFolderWatching()
    }

    func stopFolderWatching() {
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(reloadKeepingSelection), object: nil)
        FolderService.shared.stopWatching(except: [])
    }

    func position() {
        var size = savedSize() ?? NSSize(width: 560, height: 600)
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.underMouse else { return }
        let vf = screen.visibleFrame
        // 大きな画面で広げた大きさのまま、小さな画面ではみ出さないように
        size.width = min(size.width, vf.width - 8)
        size.height = min(size.height, vf.height - 8)
        var origin: NSPoint
        switch model.settings.panelPosition {
        case .mouse:
            origin = NSPoint(x: mouse.x - 20, y: mouse.y - size.height + 20)
        case .center:
            origin = NSPoint(x: vf.midX - size.width / 2, y: vf.midY - size.height / 2)
        case .last:
            if let s = model.settings.lastPanelFrame {
                origin = NSRectFromString(s).origin
            } else {
                origin = NSPoint(x: vf.midX - size.width / 2, y: vf.midY - size.height / 2)
            }
        }
        // 画面の端では、はみ出さないように内側へずらす
        origin.x = min(max(origin.x, vf.minX + 4), vf.maxX - size.width - 4)
        origin.y = min(max(origin.y, vf.minY + 4), vf.maxY - size.height - 4)
        window.setFrame(NSRect(origin: origin, size: size), display: true)
    }

    func savedSize() -> NSSize? {
        guard let s = model.settings.lastPanelFrame else { return nil }
        let r = NSRectFromString(s)
        return r.width > 300 ? r.size : nil
    }

    func saveFrame() {
        let f = NSStringFromRect(window.frame)
        model.updateSettings { $0.lastPanelFrame = f }
    }

    // MARK: - 一覧

    /// すべてのタブから探している間は、フォルダの見張りを外しているので、裏で読み終えた一覧はここで出し直す
    @objc func folderListLoaded() {
        guard window.isVisible, searchAll else { return }
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(reloadKeepingSelection), object: nil)
        perform(#selector(reloadKeepingSelection), with: nil, afterDelay: 0.2)
    }

    @objc func historyChanged() {
        // スニペット・フォルダのタブは履歴と関係ないので、読み込み直さない
        guard window.isVisible else { return }
        guard searchAll || tab.isHistory else { return }
        reload(selectFirst: false)
    }

    @objc func statusChanged() {
        if window.isVisible { updateBanner() }
    }

    func reload(selectFirst: Bool) {
        let previous = selectionOrder
        let query = searchField.stringValue
        if searchAll {
            rows = allTabRows(query: query)
        } else {
            reloadTab(query: query)
        }
        afterReload(previous: previous, selectFirst: selectFirst)
    }

    private func reloadTab(query: String) {
        switch tab {
        case .history(let t):
            let now = Date()
            rows = model.history.list(tab: t, query: query).filter { filter.matches($0, now: now) }.map(PanelRow.item)
        case .snippets:
            rows = snippetTabRows(query: query)
        case .folder:
            rows = folderRows(query: query)
        }
    }

    private func afterReload(previous: [String], selectFirst: Bool) {
        if tab.registeredFolder == nil || searchAll { FolderService.shared.stopWatching(except: []) }
        updateFilterButton()
        // フォルダは 1 つずつ開くので、まとめて選ばせない
        table.allowsMultipleSelection = !listsSnippetFolders
        table.reloadData()
        updateModeLabel()
        updateGridVisibility()
        if gridActive { grid.reloadData() }
        let awaited = (awaitedFiles.map { $0.until > Date() ? $0.paths : [] } ?? []).compactMap { rowIndex[$0] }
        if !awaited.isEmpty {
            awaitedFiles = nil
            selectRows(awaited)
        } else if selectFirst || previous.isEmpty {
            selectRows([firstSelectableRow()].compactMap { $0 })
        } else {
            let idx = previous.compactMap { rowIndex[$0] }
            selectRows(idx.isEmpty ? [firstSelectableRow()].compactMap { $0 } : idx)
        }
        syncGridSelection()
        updatePreview()
        // 選んでいる場所が同じでも、中身が変わったり、ファイルがあるか分かったりしたとき
        refreshQuickLook()
    }

    // MARK: - タブ

    func tabClicked(_ index: Int) {
        let all = PanelTab.all
        guard all.indices.contains(index) else { rebuildTabs(); return }
        // スニペットタブをもう一度選んだら、フォルダの一覧に戻る
        if all[index] == .snippets, leaveSnippetFolder() { return }
        select(tab: all[index])
    }

    func updateModeLabel() {
        updateSearchPlaceholder()
        var parts: [String] = []
        if searchAll { parts.append(L("すべてのタブから検索", "Searching all tabs")) }
        // 件数の上限で切ったときは知らせる（SPEC 6.2）
        if showsFolderTab, let f = tab.registeredFolder, FolderService.shared.truncated.contains(f.id) {
            parts.append(L("\(RegisteredFolder.subfolderLimit) 件まで表示", "First \(RegisteredFolder.subfolderLimit) shown"))
        }
        if filter.isActive { parts.append(L("絞り込み中", "Filtered")) }
        if insertMode { parts.append(L("エディタに入れる", "Inserting into editor")) }
        modeLabel.stringValue = parts.joined(separator: "　")
    }

    func select(tab t: PanelTab) {
        if t != tab { closeQuickLook() }
        awaitedFiles = nil
        searchAll = false
        // ほかのタブに切り替えたら、スニペットのフォルダでの絞り込みはやめる
        if t != .snippets { snippetFolderFilter = nil }
        tab = t
        rebuildTabs()
        rememberTab(t)
        reload(selectFirst: true)
        updateModeLabel()
        updateFooter()
    }

    /// 最後に見ていたタブとして覚える（SPEC 4.2）
    private func rememberTab(_ t: PanelTab) {
        model.updateSettings { s in
            s.lastTab = t.key
            if t.registeredFolder != nil { s.lastFolderTab = t.key }
        }
    }

    func cycleTab(_ delta: Int) {
        let i = PanelTab.all.firstIndex(of: tab) ?? 0
        let n = PanelTab.all.count
        select(tab: PanelTab.all[(i + delta + n) % n])
    }
}
