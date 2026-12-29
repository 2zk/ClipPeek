import AppKit

// MARK: - 知らせ（HUD）

/// 画面の上部に短く出す知らせ。必要なら「取り消す」などのボタンを 1 つ付ける。
/// ボタンの付いた知らせは、ほかの知らせが出ても残し、新しいほうをその下に出す（押す前に消えないように）
final class HUD {
    static let shared = HUD()

    private final class Slot {
        var panel: NSPanel?
        var hideWork: DispatchWorkItem?
        var action: (() -> Void)?

        func hide() {
            hideWork?.cancel()
            panel?.orderOut(nil)
            panel = nil
            action = nil
        }
    }

    private let plain = Slot()
    /// ボタンの付いた知らせ
    private let actionable = Slot()

    func show(_ message: String, actionTitle: String? = nil, duration: TimeInterval = 2.5, action: (() -> Void)? = nil) {
        plain.hide()
        let slot = action == nil ? plain : actionable
        slot.hide()
        slot.action = action

        let label = NSTextField(wrappingLabelWithString: message)
        label.font = .systemFont(ofSize: 13)
        label.textColor = .labelColor
        label.preferredMaxLayoutWidth = 420
        let stack = NSStackView(views: [label])
        stack.orientation = .horizontal
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 16, bottom: 10, right: 16)
        if let actionTitle {
            let b = NSButton(title: actionTitle, target: self, action: #selector(runAction))
            b.bezelStyle = .rounded
            stack.addArrangedSubview(b)
        }
        let effect = NSVisualEffectView()
        effect.material = .hudWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            stack.topAnchor.constraint(equalTo: effect.topAnchor),
            stack.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
        ])
        let size = stack.fittingSize
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.level = .statusBar
        p.hasShadow = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.contentView = effect
        if slot === plain, let above = actionable.panel?.frame {
            p.setFrameOrigin(NSPoint(x: above.midX - size.width / 2, y: above.minY - size.height - 8))
        } else if let vf = NSScreen.underMouse?.visibleFrame {
            p.setFrameOrigin(NSPoint(x: vf.midX - size.width / 2, y: vf.maxY - size.height - 24))
        }
        p.setAccessibilityLabel(message)
        p.orderFrontRegardless()
        slot.panel = p
        NSAccessibility.post(element: p, notification: .announcementRequested, userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue])

        let work = DispatchWorkItem { slot.hide() }
        slot.hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    /// ボタンの付いた知らせを消す（もう取り消せなくなったときなど）
    func hideAction() { actionable.hide() }

    @objc private func runAction() {
        let a = actionable.action
        actionable.hide()
        a?()
    }
}
