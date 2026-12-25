import AppKit
import Carbon.HIToolbox
import ClipPeekCore

/// 順番に貼る（SPEC 5.7）のキーと表示。貼る順番と、クリップボードを戻す決まりは ClipPeekCore の SequencePasteFlow が受け持つ
final class SequencePaster: SequencePasteHost {
    static let shared = SequencePaster()
    let flow = SequencePasteFlow(paster: PasteService.shared.flow)

    private var hotKeys: [UInt32] = []
    private var idleTimer: Timer?
    private var progressWindow: SequenceProgressWindow?

    private init() { flow.host = self }

    /// 始める。1 件目は、すぐに target（パネルを開く前のアプリ）へ貼る
    func start(_ entries: [SequencePasteFlow.Entry], target: NSRunningApplication?) {
        flow.start(entries, target: target.map(RunningAppDestination.init))
    }

    func sequenceWillStart() -> Bool {
        guard registerKeys() else { return false }
        idleTimer = .onMain(every: 30) { [weak self] in self?.flow.checkIdle() }
        progressWindow = SequenceProgressWindow(flow: flow)
        return true
    }

    func sequenceProgress(_ progress: String, next: String?) { progressWindow?.update(progress: progress, next: next) }

    func sequenceEnded() {
        hotKeys.forEach(HotKeyCenter.shared.unregister)
        hotKeys.removeAll()
        SnippetShortcutCenter.shared.suspended = false
        idleTimer?.invalidate()
        idleTimer = nil
        progressWindow?.close()
        progressWindow = nil
    }

    func sequenceNotice(_ notice: SequencePasteFlow.Notice) {
        let (message, duration): (String, TimeInterval) = switch notice {
        case .autoPasteOff:
            (L("「順番に貼る」は、「選んだ後に自動で貼り付ける」がオンのときだけ使えます", "“Paste in Sequence” works only when “Paste automatically after selecting” is on"), 3)
        case .noPermission:
            (L("「順番に貼る」には「\(Permissions.accessibilityName)」の許可が要ります", "“Paste in Sequence” requires “\(Permissions.accessibilityName)” permission"), 3)
        case .keysTaken:
            (L("⌃⌘↓ をほかで使っているため、順番に貼るのを始められませんでした", "Couldn’t start Paste in Sequence because ⌃⌘↓ is already in use"), 4)
        case .permissionRemoved:
            (L("「\(Permissions.accessibilityName)」の許可がなくなったので、順番に貼るのを終えました", "Ended Paste in Sequence because “\(Permissions.accessibilityName)” permission was removed"), 4)
        case .targetNotInFront:
            (L("貼り付け先のアプリを前に出せなかったので、順番に貼るのをやめました", "Stopped Paste in Sequence because the target app couldn’t be brought to the front"), 1.5)
        case .userCopied:
            (L("コピーしたので、順番に貼るのを終えました", "Ended Paste in Sequence because something was copied"), 1.5)
        case .idle:
            (L("10 分間貼らなかったので、順番に貼るのを終えました", "Ended Paste in Sequence after 10 minutes without pasting"), 1.5)
        case .stopped: (L("順番に貼るのを終えました", "Paste in Sequence ended"), 1.5)
        case .completed: (L("すべて貼りました", "All items pasted"), 1.5)
        }
        HUD.shared.show(message, duration: duration)
    }

    /// 「次を貼る」のキーを登録できたら true
    private func registerKeys() -> Bool {
        // スニペットのショートカットは、終えるまで外す（同じキーだと、こちらの登録が黙って失敗するため）
        SnippetShortcutCenter.shared.suspended = true
        let mods = UInt32(controlKey | cmdKey)
        let keys: [(Int, () -> Void)] = [
            (kVK_DownArrow, { [weak self] in self?.flow.pasteNext() }),
            (kVK_UpArrow, { [weak self] in self?.flow.back() }),
            (kVK_Escape, { [weak self] in self?.flow.stop() }),
        ]
        var canAdvance = false
        for (code, action) in keys {
            if let id = HotKeyCenter.shared.register(HotKeyCenter.Combo(keyCode: UInt32(code), modifiers: mods), handler: action) {
                hotKeys.append(id)
                if code == kVK_DownArrow { canAdvance = true }
            }
        }
        return canAdvance
    }
}

/// 画面の隅に出す、順番に貼る進み具合（SPEC 5.7）。ボタンからも飛ばす・戻る・終えるを選べる
final class SequenceProgressWindow: NSPanel {
    private let label = NSTextField(labelWithString: "")
    private weak var flow: SequencePasteFlow?

    init(flow: SequencePasteFlow) {
        self.flow = flow
        super.init(contentRect: NSRect(x: 0, y: 0, width: 360, height: 64), styleMask: [.nonactivatingPanel, .borderless],
                   backing: .buffered, defer: false)
        level = .floating
        isFloatingPanel = true
        hidesOnDeactivate = false
        backgroundColor = .clear
        isOpaque = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        let box = NSVisualEffectView()
        box.material = .hudWindow
        box.state = .active
        box.wantsLayer = true
        box.layer?.cornerRadius = 10
        label.font = .systemFont(ofSize: 12)
        label.lineBreakMode = .byTruncatingTail
        // 次の項目の名前が長くても窓を右へ伸ばさず（画面からはみ出さず）、末尾を省略する
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        func button(_ title: String, _ action: Selector) -> NSButton {
            let b = NSButton(title: title, target: self, action: action)
            b.bezelStyle = .rounded
            b.controlSize = .small
            return b
        }
        let buttons = NSStackView(views: [button(L("1 つ戻る（⌃⌘↑）", "Back (⌃⌘↑)"), #selector(back)), button(L("飛ばす", "Skip"), #selector(skip)),
                                          button(L("終える（⌃⌘Esc）", "End (⌃⌘Esc)"), #selector(stop))])
        buttons.spacing = 6
        let stack = NSStackView(views: [label, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -10),
            stack.topAnchor.constraint(equalTo: box.topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -8),
        ])
        contentView = box
        setAccessibilityLabel(L("順番に貼る", "Paste in Sequence"))
        if let vf = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
            setFrameOrigin(NSPoint(x: vf.maxX - frame.width - 16, y: vf.minY + 16))
        }
        orderFrontRegardless()
    }

    func update(progress: String, next: String?) {
        let text = next.map { L("順番に貼る \(progress)　次（⌃⌘↓）:「\($0)」", "Paste in Sequence \(progress)　Next (⌃⌘↓): “\($0)”") } ?? L("順番に貼る \(progress)", "Paste in Sequence \(progress)")
        label.stringValue = text
        NSAccessibility.post(element: self, notification: .announcementRequested, userInfo: [
            .announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
    }

    @objc private func back() { flow?.back() }
    @objc private func skip() { flow?.skip() }
    @objc private func stop() { flow?.stop() }
}
