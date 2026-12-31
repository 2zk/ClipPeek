import AppKit
import ClipPeekCore

/// 一覧が空のときに、一覧の真ん中に出す案内。
/// 何もないのか・見つからないのか・読めないのかと、次にできることを示す（Nielsen Norman Group の「空の状態」）
final class EmptyStateView: NSView {
    private let icon = NSImageView()
    private let title = NSTextField(wrappingLabelWithString: "")
    private let message = NSTextField(wrappingLabelWithString: "")
    private let button = NSButton()
    private var action: (() -> Void)?

    init() {
        super.init(frame: .zero)
        icon.symbolConfiguration = .init(pointSize: 28, weight: .light)
        icon.contentTintColor = .secondaryLabelColor
        // 飾りの記号は読み上げない（中身は題と説明で伝える）
        icon.setAccessibilityElement(false)
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.textColor = .labelColor
        title.alignment = .center
        message.font = .systemFont(ofSize: 12)
        message.textColor = .secondaryLabelColor
        message.alignment = .center
        button.bezelStyle = .rounded
        button.controlSize = .regular
        button.target = self
        button.action = #selector(run)
        button.refusesFirstResponder = true
        let stack = NSStackView(views: [icon, title, message, button])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 6
        stack.setCustomSpacing(10, after: icon)
        stack.setCustomSpacing(12, after: message)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -24),
            title.widthAnchor.constraint(lessThanOrEqualToConstant: 360),
            message.widthAnchor.constraint(lessThanOrEqualToConstant: 360),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// 空の一覧の上でも、クリックや右クリックは下の一覧に通す（ボタンだけは押せる）
    override func hitTest(_ point: NSPoint) -> NSView? {
        let v = super.hitTest(point)
        return v === button || v?.isDescendant(of: button) == true ? v : nil
    }

    func configure(symbol: String, title t: String, message m: String, buttonTitle: String? = nil, action a: (() -> Void)? = nil) {
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        title.stringValue = t
        message.stringValue = m
        message.isHidden = m.isEmpty
        button.title = buttonTitle ?? ""
        button.isHidden = buttonTitle == nil
        action = a
        setAccessibilityLabel(m.isEmpty ? t : L("\(t)。\(m)", "\(t). \(m)"))
    }

    @objc private func run() { action?() }
}

extension PanelController {
    /// 一覧が空なら、理由と次にできることを出す。空でなければ隠す
    func updateEmptyState() {
        guard rows.isEmpty else {
            emptyState.isHidden = true
            return
        }
        emptyState.isHidden = false
        let query = searchField.stringValue.trimmingCharacters(in: .whitespaces)

        // フォルダが読めない・見つからない
        if let m = folderMessage {
            let lines = m.components(separatedBy: "\n")
            emptyState.configure(symbol: "exclamationmark.triangle", title: lines.first ?? m, message: lines.dropFirst().joined(separator: "\n"),
                                 buttonTitle: L("設定を開く", "Open Settings")) { [window] in WindowManager.shared.showSettings(pane: .folders, from: window.frame) }
            return
        }
        // 探したが見つからない
        if !query.isEmpty {
            let title = L("「\(query)」に一致するものはありません", "No results for “\(query)”")
            if !searchAll, tab.registeredFolder == nil {
                emptyState.configure(symbol: "magnifyingglass", title: title,
                                     message: L("⌘⇧F で、すべてのタブから探せます。", "Press ⌘⇧F to search all tabs."),
                                     buttonTitle: L("すべてのタブから探す", "Search All Tabs")) { [weak self] in self?.setSearchScope(all: true) }
            } else {
                emptyState.configure(symbol: "magnifyingglass", title: title,
                                     message: filter.isActive ? L("絞り込みの条件（⌥⌘F）も確かめてください。", "Also check the filter options (⌥⌘F).") : L("ほかの言葉で探してみてください。", "Try a different search."))
            }
            return
        }
        // 絞り込みで何も残らない
        if filter.isActive {
            emptyState.configure(symbol: "line.3.horizontal.decrease.circle", title: L("条件に合うものはありません", "Nothing matches the filter"),
                                 message: L("絞り込みの条件（⌥⌘F）を変えるか、外してください。", "Change or clear the filter options (⌥⌘F)."),
                                 buttonTitle: L("条件をすべて外す", "Clear All Filters")) { [weak self] in
                self?.filter = HistoryFilter()
                self?.filterChanged()
            }
            return
        }
        // まだ何もない
        let temporary = model.temporaryMode ? L("一時履歴モードの間にコピーしたものだけが並びます。", "Only items copied during temporary history mode appear here.") + "\n" : ""
        switch tab {
        case .history(.text):
            emptyState.configure(symbol: "doc.on.clipboard", title: L("まだ履歴はありません", "No history yet"),
                                 message: temporary + L("テキストをコピーすると、ここに新しい順に並びます。", "Text you copy appears here, newest first."))
        case .history(.image):
            emptyState.configure(symbol: "photo", title: L("まだ画像はありません", "No images yet"),
                                 message: temporary + L("画像をコピーするか、スクリーンショット\(GlobalShortcutCenter.hint(.screenshotRegion))を撮ると、ここに並びます。", "Images you copy and screenshots you take\(GlobalShortcutCenter.hint(.screenshotRegion)) appear here."))
        case .history(.file):
            emptyState.configure(symbol: "doc", title: L("まだファイルはありません", "No files yet"),
                                 message: temporary + L("Finder でファイルをコピーすると、ここに並びます。", "Files you copy in Finder appear here."))
        case .snippets:
            emptyState.configure(symbol: "text.quote", title: L("スニペットはまだありません", "No snippets yet"),
                                 message: L("よく使う文章を登録しておくと、ここから貼れます。", "Save text you use often, then paste it from here."),
                                 buttonTitle: L("スニペットを編集…", "Edit Snippets…")) { [window] in WindowManager.shared.showSnippets(from: window.frame) }
        case .folder:
            emptyState.configure(symbol: "folder", title: L("表示できるファイルはありません", "No files to show"),
                                 message: L("このフォルダに画像を置くと、ここに並びます。表示する種類は設定で変えられます。", "Images in this folder appear here. You can change which file types are shown in Settings."))
        }
    }

    /// 検索の結果の件数を VoiceOver に伝える（画面の変化を音声でも分かるように。WCAG 4.1.3）。
    /// 打っている間は何度も読み上げないよう、手が止まってから 1 回だけ
    func announceSearchResults() {
        announceWork?.cancel()
        guard NSWorkspace.shared.isVoiceOverEnabled, !searchField.stringValue.isEmpty else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.window.isVisible else { return }
            let n = self.rows.count
            let text = n == 0 ? L("見つかりません", "No results") : L("\(n) 件", n == 1 ? "1 result" : "\(n) results")
            NSAccessibility.post(element: self.window, notification: .announcementRequested,
                                 userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
        announceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }
}
