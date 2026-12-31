import AppKit
import Carbon.HIToolbox
import ClipPeekCore

/// 貼る前に書いて整えるエディタ（SPEC 4.6）。
/// ClipPeek を手前のアプリにしないパネルなので、貼り付け先のアプリは手前に残ったまま。
final class EditorController: NSObject {
    static let shared = EditorController()
    private var model: AppModel { .shared }

    let window: KeyPanel
    let textView = MarkdownTextView()
    private let scroll = NSScrollView()
    private let targetButton = NSButton()
    private let restoreButton = NSButton()
    private let formatPopup = NSPopUpButton()
    private let collapseCheck = NSButton(checkboxWithTitle: L("空行をまとめる", "Collapse blank lines"), target: nil, action: nil)
    private let trimCheck = NSButton(checkboxWithTitle: L("末尾の空白を削る", "Trim trailing spaces"), target: nil, action: nil)
    private let lineEndingButton = NSButton()
    private let archivePopup = NSPopUpButton(frame: .zero, pullsDown: true)
    private let transformPopup = NSPopUpButton(frame: .zero, pullsDown: true)
    private let countLabel = NSTextField(labelWithString: "")
    private let noticeLabel = NSTextField(labelWithString: "")
    private let hintLabel = NSTextField(labelWithString: "")

    private(set) var target: PasteTarget?
    private var targetLocked = false
    /// ウィンドウ名が変わったことを知らせた後、もう一度 ⌘Return を待っている
    private var pendingTitleConfirm = false
    private var saveWork: DispatchWorkItem?
    private var isRestyling = false
    /// まだ見た目を付け直していない、編集した範囲（nil なら全文を付け直す）
    private var pendingStyleRange: NSRange?
    /// 前回数えた ``` の区切りの数（MarkdownStyler が、全文を付け直すかどうかを決めるのに使う）
    private var fenceCount: Int?
    private var isRenumbering = false
    /// 書式付きの見た目の確認（⌘⇧P）
    private let previewScroll = NSScrollView()
    private let previewView = NSTextView()
    private var previewing = false

    var isVisible: Bool { window.isVisible }

    override init() {
        window = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 620, height: 460),
                          styleMask: [.nonactivatingPanel, .titled, .closable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        super.init()
        build()
    }

    // MARK: - 組み立て

    private func build() {
        window.title = L("ClipPeek エディタ", "ClipPeek Editor")
        window.titlebarAppearsTransparent = true
        window.level = .floating
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.minSize = NSSize(width: 460, height: 300)
        window.delegate = self
        window.keyHandler = { [weak self] e in self?.handleWindowKey(e) ?? false }
        window.setAccessibilityLabel(L("ClipPeek エディタ", "ClipPeek Editor"))
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true

        let content = NSVisualEffectView()
        content.material = .windowBackground
        content.state = .active
        window.contentView = content
        WindowFrameBorder.install(on: window)

        targetButton.bezelStyle = .inline
        targetButton.target = self
        targetButton.action = #selector(showTargetMenu)
        targetButton.toolTip = L("クリックで貼り付け先を選び直す", "Click to choose a different paste target")
        targetButton.refusesFirstResponder = true
        targetButton.lineBreakMode = .byTruncatingMiddle
        targetButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        restoreButton.title = L("前の下書きを戻す", "Restore Previous Draft")
        restoreButton.bezelStyle = .inline
        restoreButton.target = self
        restoreButton.action = #selector(restorePrevious)
        restoreButton.isHidden = true
        restoreButton.refusesFirstResponder = true

        textView.controller = self
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        MarkdownStyler.baseSize = CGFloat(model.settings.editorTextSize.editorSize)
        textView.font = MarkdownStyler.baseFont
        textView.textContainerInset = NSSize(width: 10, height: 10)
        textView.delegate = self
        textView.textStorage?.delegate = self
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.setAccessibilityLabel(L("エディタの本文", "Editor text"))
        scroll.documentView = textView
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder

        previewView.isEditable = false
        previewView.isSelectable = true
        previewView.textContainerInset = NSSize(width: 10, height: 10)
        previewView.isVerticallyResizable = true
        previewView.autoresizingMask = [.width]
        previewView.textContainer?.widthTracksTextView = true
        previewView.setAccessibilityLabel(L("書式付きの見た目", "Rich text preview"))
        previewScroll.documentView = previewView
        previewScroll.hasVerticalScroller = true
        previewScroll.borderType = .noBorder
        previewScroll.isHidden = true

        formatPopup.addItems(withTitles: AppSettings.EditorPasteFormat.allCases.map { T($0.rawValue) })
        formatPopup.target = self
        formatPopup.action = #selector(formatChanged)
        formatPopup.controlSize = .small
        formatPopup.refusesFirstResponder = true
        formatPopup.toolTip = L("貼り付け形式", "Paste format")

        for c in [collapseCheck, trimCheck] {
            c.controlSize = .small
            c.target = self
            c.action = #selector(optionsChanged)
            c.refusesFirstResponder = true
        }

        lineEndingButton.bezelStyle = .inline
        lineEndingButton.target = self
        lineEndingButton.action = #selector(toggleLineEnding)
        lineEndingButton.toolTip = L("改行コード（クリックで切り替え）", "Line endings (click to switch)")
        lineEndingButton.refusesFirstResponder = true

        archivePopup.controlSize = .small
        archivePopup.refusesFirstResponder = true
        archivePopup.menu?.delegate = self
        archivePopup.addItem(withTitle: L("控え", "Saved Drafts"))

        transformPopup.controlSize = .small
        transformPopup.refusesFirstResponder = true
        transformPopup.addItem(withTitle: L("整える", "Transform"))
        for t in TextTransform.allCases where t.availableInEditor {
            transformPopup.menu?.addItem(ClosureMenuItem(title: T(t.rawValue)) { [weak self] in self?.applyTransform(t) })
        }

        countLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        countLabel.textColor = .secondaryLabelColor
        noticeLabel.font = .systemFont(ofSize: 11)
        noticeLabel.textColor = .systemOrange
        noticeLabel.lineBreakMode = .byTruncatingTail
        hintLabel.font = .systemFont(ofSize: 11, weight: .medium)
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.lineBreakMode = .byTruncatingMiddle
        // 貼り付け先の名前や知らせが長くても窓を広げず、省略する
        noticeLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        hintLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let top = NSStackView(views: [targetButton, NSView(), restoreButton])
        top.orientation = .horizontal
        let options = NSStackView(views: [formatPopup, collapseCheck, trimCheck, lineEndingButton, NSView(), transformPopup, archivePopup])
        options.orientation = .horizontal
        options.spacing = 8
        let status = NSStackView(views: [countLabel, noticeLabel, NSView()])
        status.orientation = .horizontal
        for v in [top, scroll, previewScroll, options, status, hintLabel] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: content.topAnchor, constant: 28),
            top.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            top.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            scroll.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 4),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            previewScroll.topAnchor.constraint(equalTo: scroll.topAnchor),
            previewScroll.bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
            previewScroll.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            previewScroll.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            options.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 6),
            options.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            options.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            status.topAnchor.constraint(equalTo: options.bottomAnchor, constant: 4),
            status.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            status.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            hintLabel.topAnchor.constraint(equalTo: status.bottomAnchor, constant: 2),
            hintLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            hintLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            hintLabel.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -8),
        ])
    }

    // MARK: - 開く・閉じる

    /// エディタを開くショートカットとメニュー。手前にあるときは閉じる（下書きは残る）。
    func toggle() {
        if window.isKeyWindow {
            close()
            return
        }
        openCurrentDraft()
    }

    /// 今の下書き（なければ空）で開く
    func openCurrentDraft() {
        let front = FocusTracker.shared.currentExternalFrontmost()
        showWindow(target: front.map(PasteTarget.capture))
        if textView.string != model.drafts.current { setText(model.drafts.current) }
    }

    /// ⌘N: 空で開く。今の下書きは控えに移す。
    func openNew(target: NSRunningApplication?, from anchor: CGRect? = nil) {
        open(text: "", target: target, notice: nil, from: anchor)
    }

    /// ⌘E: 中身を入れて開く。今の下書きは控えに移す。
    /// anchor は、開いた元のパネルの枠（パネルを閉じる前に読む）
    func open(text: String, target: NSRunningApplication?, notice: String?, from anchor: CGRect? = nil) {
        syncDraftFromView()
        let hadDraft = !model.drafts.current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        var notices: [String] = []
        // 書きかけの控えが上限を超えそうなときは、どれを消すかを選んでもらう（SPEC 4.6）
        if model.drafts.unfinishedIsFull(limit: model.settings.draftUnfinishedLimit), hadDraft {
            guard chooseUnfinishedToRemove() else { return }
            if model.drafts.unfinishedIsFull(limit: model.settings.draftUnfinishedLimit) {
                notices.append(L("書きかけの控えが \(model.settings.draftUnfinishedLimit) 件を超えています", "More than \(model.settings.draftUnfinishedLimit) unfinished drafts saved"))
            }
        }
        model.drafts.archiveCurrentAsUnfinished()
        model.drafts.current = text
        model.saveDrafts()
        showWindow(target: target.map(PasteTarget.capture), from: anchor)
        setText(text)
        restoreButton.isHidden = !hadDraft
        if let notice { notices.append(notice) }
        let le = TextTransforms.detectLineEnding(text)
        if le.mixed { notices.append(L("改行コードが混ざっていたので、そろえました", "Mixed line endings were unified")) }
        noticeLabel.stringValue = notices.joined(separator: "　")
    }

    /// 書きかけの控えから消すものを選ぶ。古いものに初めからチェックを付ける。やめたら false
    private func chooseUnfinishedToRemove() -> Bool {
        let drafts = model.drafts.unfinished
        let limit = model.settings.draftUnfinishedLimit
        let a = NSAlert()
        a.messageText = L("書きかけの控えが \(limit) 件を超えます", "More than \(limit) unfinished drafts")
        a.informativeText = L("今の下書きを控えに移すと上限を超えます。消す控えを選んでください（チェックしたものを消します）。", "Saving the current draft would exceed the limit. Choose drafts to delete (checked drafts will be deleted).")
        let checks = drafts.enumerated().map { i, d -> NSButton in
            let b = NSButton(checkboxWithTitle: "\(d.savedAt.localized(date: .abbreviated, time: .shortened))　\(TextClassifier.excerpt(d.text, limit: 40))",
                             target: nil, action: nil)
            // いちばん古いものを消す候補にする（移した後にちょうど上限になる数だけ）
            b.state = i >= limit - 1 ? .on : .off
            return b
        }
        let list = NSStackView(views: checks)
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 4
        list.frame = NSRect(origin: .zero, size: NSSize(width: 420, height: list.fittingSize.height))
        a.accessoryView = list
        a.addButton(withTitle: L("選んだものを消して続ける", "Delete Selected and Continue"))
        a.addButton(withTitle: L("やめる", "Cancel"))
        NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertFirstButtonReturn else { return false }
        for (d, b) in zip(drafts, checks) where b.state == .on { model.drafts.remove(d.id) }
        model.saveDrafts(removed: true)
        return true
    }

    /// パネルから選んだものを、カーソルの位置に入れる（SPEC 4.6）
    func insertAtCursor(_ text: String) {
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(textView)
        // 変換中の文字は確定してから入れる（変換の途中に差し込むと崩れるため）
        if textView.hasMarkedText() { textView.unmarkText() }
        textView.insertText(TextTransforms.normalizeLineEndings(text, to: .lf), replacementRange: textView.selectedRange())
    }

    private func showWindow(target: PasteTarget?, from anchor: CGRect? = nil) {
        if !targetLocked, let target { setTarget(target, flash: false) }
        pendingTitleConfirm = false
        if !window.isVisible { position(from: anchor) }
        // 見た目の確認のまま閉じていたら、書く画面に戻して開く
        if previewing { togglePreview() }
        applyTextSize()
        syncControls()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(textView)
    }

    /// yieldingKey: 貼るために閉じる。ClipPeek のほかの窓（固定ウィンドウなど）にキーを渡さない
    func close(yieldingKey: Bool = false) {
        FocusTracker.shared.clearEditorFocus()
        syncDraftFromView()
        model.saveDrafts()
        saveFrame()
        if yieldingKey { window.orderOutYieldingKey() } else { window.orderOut(nil) }
        restoreButton.isHidden = true
        noticeLabel.stringValue = ""
    }

    /// 位置と大きさを覚える（次に開くときに使う。SPEC 4.6）
    private func saveFrame() {
        guard window.isVisible else { return }
        let f = NSStringFromRect(window.frame)
        model.updateSettings { $0.editorFrame = f }
    }

    /// パネルから開いたときはパネルのあった位置、そのほかは前回の位置に出す（SPEC 4.6）
    private func position(from anchor: CGRect?) {
        let frame = WindowPlacement.editorFrame(
            saved: model.settings.editorFrame.map(NSRectFromString),
            defaultSize: window.frame.size, minimumSize: window.minSize,
            anchor: anchor, anchorStays: PanelController.shared.fixed,
            pointer: NSEvent.mouseLocation, pointerScreen: NSScreen.underMouse?.visibleFrame,
            visibleFrames: NSScreen.screens.map(\.visibleFrame))
        if let frame { window.setFrame(frame, display: true) }
    }

    private func setText(_ text: String) {
        let normalized = TextTransforms.normalizeLineEndings(text, to: .lf)
        textView.string = normalized
        textView.undoManager?.removeAllActions()
        restyle()
        textView.setSelectedRange(NSRange(location: (normalized as NSString).length, length: 0))
        textView.scrollRangeToVisible(textView.selectedRange())
        updateCounts()
    }

    /// 一時履歴モードを切り替える前に、書いている内容を今の下書きに入れる
    func syncDraftForModeChange() {
        saveWork?.cancel()
        syncDraftFromView()
    }

    /// 一時履歴モードを切り替えた後に、入れ替わった下書きを表示する（SPEC 4.6）
    func reloadDraftForModeChange() {
        setText(model.drafts.current)
        restoreButton.isHidden = true
        noticeLabel.stringValue = model.temporaryMode ? L("一時履歴モード: この下書きはモードを終えると消えます", "Temporary history mode: this draft will be discarded when you leave the mode") : ""
    }

    /// 終了の前に、書いている内容を今の下書きに入れる（まとめ書きを待っている分を失わないように）
    func syncDraftForTermination() {
        saveWork?.cancel()
        syncDraftFromView()
        saveFrame()
    }

    /// 一度も開いていないエディタの空の本文で、保存してある下書きを消さない
    private func syncDraftFromView() {
        if window.isVisible || !textView.string.isEmpty {
            model.drafts.current = textView.string
        }
    }

    // MARK: - 貼り付け先

    private func setTarget(_ t: PasteTarget, flash: Bool) {
        let changed = target.map { !$0.isSameWindow(as: t) || $0.windowTitle != t.windowTitle } ?? true
        target = t
        updateTargetLabel()
        if flash, changed { flashTarget() }
    }

    private func updateTargetLabel() {
        let lock = targetLocked ? "🔒 " : ""
        if let target {
            targetButton.title = L("\(lock)貼り付け先: \(target.displayName)", "\(lock)Paste to: \(target.displayName)")
        } else {
            targetButton.title = L("貼り付け先: なし（クリックで選ぶ）", "Paste to: none (click to choose)")
        }
        updateHint()
    }

    private func flashTarget() {
        targetButton.wantsLayer = true
        targetButton.layer?.backgroundColor = NSColor.systemYellow.withAlphaComponent(0.5).cgColor
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            self?.targetButton.layer?.backgroundColor = nil
        }
    }

    @objc private func showTargetMenu() {
        let menu = NSMenu()
        let me = ProcessInfo.processInfo.processIdentifier
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && app.processIdentifier != me {
            let windows = AX.isTrusted ? AX.windows(pid: app.processIdentifier) : []
            if windows.isEmpty {
                menu.addItem(ClosureMenuItem(title: app.localizedName ?? "?") { [weak self] in
                    self?.lockTarget(PasteTarget(app: app, window: nil, windowTitle: nil))
                })
            }
            for w in windows {
                let title = AX.title(w)
                let name = [app.localizedName, title].compactMap { $0 }.joined(separator: " — ")
                menu.addItem(ClosureMenuItem(title: name) { [weak self] in
                    self?.lockTarget(PasteTarget(app: app, window: w, windowTitle: title))
                })
            }
        }
        if targetLocked {
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem(title: L("固定をやめる（自動で追う）", "Unlock (follow automatically)")) { [weak self] in
                self?.targetLocked = false
                self?.updateTargetLabel()
            })
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: targetButton.bounds.height + 2), in: targetButton)
    }

    private func lockTarget(_ t: PasteTarget) {
        targetLocked = true
        pendingTitleConfirm = false
        setTarget(t, flash: true)
    }

    // MARK: - 貼り付け（SPEC 4.6）

    enum Commit {
        case paste(AppSettings.EditorPasteFormat)
        case copy
    }

    /// 書式付きにする間（HTML の取り込みで一巡が回る）に、⌘Return が続けて届いても 2 回貼らないため
    private var isCommitting = false

    func commit(_ kind: Commit) {
        guard !isCommitting else { return }
        isCommitting = true
        defer { isCommitting = false }
        let raw = textView.string
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            NSSound.beep()
            return
        }
        let format: AppSettings.EditorPasteFormat
        switch kind {
        case .paste(let f): format = f
        case .copy: format = model.settings.editorPasteFormat
        }
        let output = prepare(raw, format: format)
        let writer: (NSPasteboard) -> Void = { pb in
            let item = NSPasteboardItem()
            item.setString(output.plain, forType: .string)
            if let html = output.html { item.setString(html, forType: .html) }
            if let rtf = output.rtf { item.setData(rtf, forType: .rtf) }
            pb.writeObjects([item])
        }

        // コピーだけ（⌘⇧Return、または自動で貼り付けない設定）
        if case .copy = kind {
            copyOnly(raw: raw, output: output.recorded, writer: writer, message: L("クリップボードにコピーしました", "Copied to the clipboard"))
            return
        }
        if !model.settings.autoPaste {
            copyOnly(raw: raw, output: output.recorded, writer: writer, message: L("クリップボードにコピーしました（自動で貼り付けない設定です）", "Copied to the clipboard (automatic pasting is off)"))
            return
        }
        guard var target, !target.app.isTerminated else {
            copyKeepingEditor(writer, message: L("貼り付け先のアプリが閉じているため、クリップボードにコピーしました", "The target app was closed, so the text was copied to the clipboard"))
            return
        }
        if AX.isTrusted, let w = target.window {
            guard AX.isAlive(w) else {
                copyKeepingEditor(writer, message: L("貼り付け先のウィンドウが見つからないため、クリップボードにコピーしました", "The target window wasn't found, so the text was copied to the clipboard"))
                return
            }
            let nowTitle = AX.title(w)
            if WindowTitleCheck.changed(from: target.windowTitle, to: nowTitle, confirming: pendingTitleConfirm) {
                target.windowTitle = nowTitle
                self.target = target
                pendingTitleConfirm = true
                updateTargetLabel()
                flashTarget()
                copyKeepingEditor(writer, message: L("ウィンドウ名が変わりました（\(nowTitle ?? "名前なし")）。クリップボードにコピーしました。もう一度 ⌘Return で、このウィンドウに貼ります", "The window title changed (\(nowTitle ?? "untitled")). Copied to the clipboard. Press ⌘Return again to paste into this window."))
                return
            }
        }
        pendingTitleConfirm = false

        // 貼った文章は履歴に記録する（除外アプリへ貼るときは記録しない）
        let excluded = target.app.bundleIdentifier.map { model.settings.excludedBundleIDs.contains($0) } ?? false
        if model.settings.recordEditorOutput, !excluded {
            recordInHistory(output.recorded)
        }
        finishAfterOutput(raw)

        target.app.activate()
        if let w = target.window { AX.raise(w) }
        let app = target.app
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            PasteService.shared.paste(target: app, after: .restorePrevious, write: writer)
        }
    }

    private struct Output {
        var plain: String
        var html: String?
        var rtf: Data?
        /// 履歴に記録する文章（書いた Markdown）
        var recorded: String
    }

    private func prepare(_ raw: String, format: AppSettings.EditorPasteFormat) -> Output {
        var t = raw
        if trimCheck.state == .on { t = TextTransforms.trimTrailing(t) }
        if collapseCheck.state == .on { t = TextTransforms.collapseBlankLines(t) }
        let ending = model.settings.editorLineEnding
        func le(_ s: String) -> String { TextTransforms.normalizeLineEndings(s, to: ending) }
        switch format {
        case .markdown:
            return Output(plain: le(t), recorded: t)
        case .stripped:
            return Output(plain: le(Markdown.toPlain(t)), recorded: t)
        case .rich:
            let html = Markdown.toHTML(t)
            // 書式を受け付けない入力欄では「記号を外したテキスト」が入るようにする
            return Output(plain: le(Markdown.toPlain(t)), html: html, rtf: RichText.rtf(fromHTML: html), recorded: t)
        }
    }

    private func recordInHistory(_ text: String) {
        model.recordOwnText(text, source: ClipItem.editorSourceName, changeCount: nil)
    }

    private func copyOnly(raw: String, output: String, writer: (NSPasteboard) -> Void, message: String) {
        let change = ClipboardMonitor.shared.writeOwn { pb in
            pb.clearContents()
            writer(pb)
        }
        // クリップボードに残すためのコピーは、普通のコピーと同じく履歴に記録する（SPEC 5.7）
        model.recordOwnText(output, source: ClipItem.editorSourceName, changeCount: change)
        finishAfterOutput(raw)
        HUD.shared.show(message)
    }

    /// 貼った・コピーした後の片付け。控えに残し、本文を空にして閉じる。
    /// 取り消しの記録も消す（残すと、次に開いたときの ⌘Z が空の本文に古い範囲を当てて落ちるため）
    private func finishAfterOutput(_ raw: String) {
        model.drafts.recordPasted(raw, limit: model.settings.draftPastedLimit,
                                  lifetime: TimeInterval(model.settings.draftPastedDays) * 86400)
        model.saveDrafts()
        setText("")
        close(yieldingKey: true)
    }

    private func copyKeepingEditor(_ writer: (NSPasteboard) -> Void, message: String) {
        ClipboardMonitor.shared.writeOwn { pb in
            pb.clearContents()
            writer(pb)
        }
        noticeLabel.stringValue = message
        HUD.shared.show(message, duration: 4)
    }

    // MARK: - 下書き・控え

    @objc private func restorePrevious() {
        syncDraftFromView()
        guard let last = model.drafts.unfinished.first else { return }
        model.drafts.restore(last.id)
        model.saveDrafts()
        setText(model.drafts.current)
        restoreButton.isHidden = true
    }

    private func rebuildArchiveMenu(_ menu: NSMenu) {
        model.expireDrafts()
        menu.removeAllItems()
        menu.addItem(withTitle: L("控え", "Saved Drafts"), action: nil, keyEquivalent: "")
        func section(_ title: String, _ drafts: [Draft]) {
            menu.addItem(.separator())
            let header = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
            if drafts.isEmpty {
                let none = NSMenuItem(title: L("（なし）", "(None)"), action: nil, keyEquivalent: "")
                none.isEnabled = false
                menu.addItem(none)
            }
            for d in drafts {
                let label = "\(TextClassifier.excerpt(d.text, limit: 40))　\(Formatters.ago(d.savedAt))"
                let item = NSMenuItem(title: label, action: nil, keyEquivalent: "")
                let sub = NSMenu()
                sub.addItem(ClosureMenuItem(title: L("今の下書きに戻す", "Restore as Current Draft")) { [weak self] in
                    guard let self else { return }
                    self.syncDraftFromView()
                    self.model.drafts.restore(d.id)
                    self.model.saveDrafts()
                    self.setText(self.model.drafts.current)
                })
                sub.addItem(ClosureMenuItem(title: L("この控えを消す", "Delete This Draft")) { [weak self] in
                    self?.model.drafts.remove(d.id)
                    self?.model.saveDrafts(removed: true)
                })
                item.submenu = sub
                menu.addItem(item)
            }
        }
        section(L("書きかけ", "Unfinished"), model.drafts.unfinished)
        let days = model.settings.draftPastedDays
        section(L("貼った後（\(days) 日で消えます）", days == 1 ? "Pasted (deleted after 1 day)" : "Pasted (deleted after \(days) days)"), model.drafts.pasted)
    }

    // MARK: - 整える

    private func applyTransform(_ t: TextTransform) {
        let sel = textView.selectedRange()
        let ns = textView.string as NSString
        let range = sel.length > 0 ? sel : NSRange(location: 0, length: ns.length)
        guard let result = t.apply(ns.substring(with: range)) else {
            HUD.shared.show(L("「\(t.rawValue)」を適用できませんでした", "Couldn't apply “\(T(t.rawValue))”"))
            return
        }
        textView.replaceText(in: range, with: result)
    }

    // MARK: - 設定の表示

    private func syncControls() {
        let s = model.settings
        formatPopup.selectItem(withTitle: T(s.editorPasteFormat.rawValue))
        collapseCheck.state = s.editorCollapseBlankLines ? .on : .off
        trimCheck.state = s.editorTrimTrailing ? .on : .off
        lineEndingButton.title = s.editorLineEnding.rawValue
        updateTargetLabel()
        updateCounts()
    }

    @objc private func formatChanged() {
        let f = AppSettings.EditorPasteFormat.allCases[formatPopup.indexOfSelectedItem]
        model.updateSettings { $0.editorPasteFormat = f }
        updateHint()
    }

    @objc private func optionsChanged() {
        let c = collapseCheck.state == .on, t = trimCheck.state == .on
        model.updateSettings {
            $0.editorCollapseBlankLines = c
            $0.editorTrimTrailing = t
        }
    }

    @objc private func toggleLineEnding() {
        model.updateSettings { $0.editorLineEnding = $0.editorLineEnding == .lf ? .crlf : .lf }
        lineEndingButton.title = model.settings.editorLineEnding.rawValue
    }

    private func updateHint() {
        let format = T(model.settings.editorPasteFormat.rawValue)
        let dest = target?.displayName ?? L("（貼り付け先なし）", "(no paste target)")
        if model.settings.autoPaste {
            hintLabel.stringValue = L("⌘Return で貼り付け — \(dest) ／ \(format)　　⌘⇧Return コピー　Esc 閉じる", "⌘Return to paste — \(dest) / \(format)    ⌘⇧Return Copy   Esc Close")
        } else {
            hintLabel.stringValue = L("⌘Return でコピー（自動で貼り付けない設定）／ \(format)　Esc 閉じる", "⌘Return to copy (automatic pasting is off) / \(format)   Esc Close")
        }
    }

    fileprivate func updateCounts() {
        let c = TextTransforms.counts(textView.string)
        countLabel.stringValue = L("\(c.chars) 文字　\(c.lines) 行", "\(c.chars) chars   \(c.lines) \(c.lines == 1 ? "line" : "lines")")
    }

    // MARK: - 書式付きの見た目の確認（⌘⇧P。SPEC 4.6）

    func togglePreview() {
        if previewing {
            previewing = false
            previewScroll.isHidden = true
            scroll.isHidden = false
            window.makeFirstResponder(textView)
            noticeLabel.stringValue = ""
            return
        }
        let raw = textView.string
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { NSSound.beep(); return }
        let output = prepare(raw, format: .rich)
        guard let html = output.html, let attr = RichText.attributed(rtf: nil, html: html) else {
            HUD.shared.show(L("書式付きの見た目を作れませんでした", "Couldn't create the rich text preview"))
            return
        }
        previewView.textStorage?.setAttributedString(attr)
        previewing = true
        scroll.isHidden = true
        previewScroll.isHidden = false
        window.makeFirstResponder(previewView)
        noticeLabel.stringValue = L("書式付きで貼ったときの見た目です（⌘⇧P か Esc で書く画面に戻る）", "This is how it looks when pasted as rich text (⌘⇧P or Esc to go back to editing)")
        NSAccessibility.post(element: window as Any, notification: .announcementRequested, userInfo: [
            .announcement: L("書式付きの見た目を表示しています。⌘⇧P か Esc で戻ります", "Showing the rich text preview. Press ⌘⇧P or Esc to go back."), .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
    }

    /// 本文以外（見た目の確認、検索欄）にいるときのキー。
    /// エディタは手前のアプリにならないので、編集メニューのキー（⌘V など）がここに届く
    private func handleWindowKey(_ e: NSEvent) -> Bool {
        let mods = e.modifierFlags.intersection([.command, .control, .option, .shift])
        let code = Int(e.keyCode)
        if previewing {
            switch (code, mods) {
            case (kVK_Escape, []), (kVK_ANSI_P, [.command, .shift]):
                togglePreview(); return true
            case (kVK_Return, [.command]):
                togglePreview()
                commit(.paste(model.settings.editorPasteFormat)); return true
            case (kVK_Return, [.command, .option]):
                togglePreview()
                commit(.paste(.rich)); return true
            case (kVK_Return, [.command, .shift]):
                togglePreview()
                commit(.copy); return true
            default:
                break
            }
        }
        // 検索欄（フィールドエディタ）での編集のキー
        if let fieldEditor = window.firstResponder as? NSTextView, fieldEditor !== textView, fieldEditor.isFieldEditor, !fieldEditor.hasMarkedText() {
            switch (code, mods) {
            case (kVK_ANSI_V, [.command]): fieldEditor.paste(nil); return true
            case (kVK_ANSI_C, [.command]): fieldEditor.copy(nil); return true
            case (kVK_ANSI_X, [.command]): fieldEditor.cut(nil); return true
            case (kVK_ANSI_A, [.command]): fieldEditor.selectAll(nil); return true
            case (kVK_ANSI_Z, [.command]): fieldEditor.undoManager?.undo(); return true
            case (kVK_ANSI_Z, [.command, .shift]): fieldEditor.undoManager?.redo(); return true
            default: break
            }
        }
        return false
    }

    /// 文字の大きさ（SPEC 11.1）を本文に当てる
    fileprivate func applyTextSize() {
        let size = CGFloat(model.settings.editorTextSize.editorSize)
        guard MarkdownStyler.baseSize != size else { return }
        MarkdownStyler.baseSize = size
        textView.font = MarkdownStyler.baseFont
        restyle()
    }

    // MARK: - Markdown の見た目

    /// onlyEdited なら、編集した行だけを付け直す。変換中は付け直さず、編集した範囲を覚えておく
    fileprivate func restyle(onlyEdited: Bool = false) {
        guard model.settings.editorMarkdownStyling, let storage = textView.textStorage, !textView.hasMarkedText() else { return }
        let edited = onlyEdited ? pendingStyleRange : nil
        pendingStyleRange = nil
        isRestyling = true
        MarkdownStyler.apply(to: storage, edited: edited, fenceCount: &fenceCount)
        isRestyling = false
    }

    /// 編集した範囲を、まだ付け直していない範囲に足す
    fileprivate func noteEdited(_ range: NSRange, delta: Int) {
        pendingStyleRange = EditorLogic.mergedStyleRange(pending: pendingStyleRange, edited: range, delta: delta)
    }

    /// 番号付きリストの番号を振り直す
    fileprivate func renumber() {
        guard !isRenumbering, !textView.hasMarkedText() else { return }
        if let um = textView.undoManager, um.isUndoing || um.isRedoing { return }
        let ns = textView.string as NSString
        let edits = EditorLogic.renumberEdits(ns)
        guard !edits.isEmpty else { return }
        // 後ろから当てた結果を作り、変わった範囲を 1 回で置き換える（取り消しも 1 回で戻る）
        let start = edits.map(\.range.location).min()!
        let end = edits.map { $0.range.location + $0.range.length }.max()!
        var segment = ns.substring(with: NSRange(location: start, length: end - start)) as NSString
        for e in edits {
            segment = segment.replacingCharacters(in: NSRange(location: e.range.location - start, length: e.range.length), with: e.number) as NSString
        }
        let range = NSRange(location: start, length: end - start)
        isRenumbering = true
        defer { isRenumbering = false }
        let sel = textView.selectedRange()
        if textView.replaceText(in: range, with: segment as String) {
            // カーソルより前で桁数が変わった分だけ、カーソルをずらす（9. → 10. など）
            let delta = edits.filter { $0.range.location + $0.range.length <= sel.location }
                .reduce(0) { $0 + ($1.number as NSString).length - $1.range.length }
            if delta != 0 { textView.setSelectedRange(NSRange(location: sel.location + delta, length: sel.length)) }
        }
    }
}

extension EditorController: NSWindowDelegate {
    func windowDidBecomeKey(_ notification: Notification) {
        FocusTracker.shared.noteEditorFocus()
        // エディタに戻ってきたときは、貼り付け先をその直前のアプリとウィンドウに更新する
        guard !targetLocked, let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        let t = PasteTarget.capture(front)
        if let cur = target, cur.isSameWindow(as: t), cur.windowTitle == t.windowTitle { return }
        pendingTitleConfirm = false
        setTarget(t, flash: true)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        close()
        return false
    }
}

extension EditorController: NSTextViewDelegate {
    func textDidChange(_ notification: Notification) {
        renumber()
        updateCounts()
        model.drafts.current = textView.string
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.model.saveDrafts() }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }
}

extension EditorController: NSTextStorageDelegate {
    func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions, range editedRange: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters), !isRestyling else { return }
        noteEdited(editedRange, delta: delta)
        DispatchQueue.main.async { [weak self] in self?.restyle(onlyEdited: true) }
    }
}

extension EditorController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === archivePopup.menu { rebuildArchiveMenu(menu) }
    }
}
