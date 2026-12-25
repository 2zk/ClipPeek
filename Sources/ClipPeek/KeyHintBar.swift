import AppKit
import ClipPeekCore

/// パネルの足元の、今できる操作のキーの案内（SPEC 4.2）。
/// 大事な順に、幅に丸ごと入る分だけを出す。入りきらない分は、乗せると出る吹き出しと「?」で見られる
final class KeyHintBar: NSView {
    private let label = NSTextField(labelWithString: "")
    private let helpButton = NSButton()
    private var popover: NSPopover?
    private let gap: CGFloat = 11

    /// 大事な順
    var hints: [KeyHint] = [] {
        didSet {
            guard hints != oldValue else { return }
            hidePopover()
            shownCount = -1
            needsLayout = true
            // 省略した分も含めて、記号ではなく名前で読み上げる
            label.setAccessibilityLabel(hints.map { "\($0.name) \($0.label)" }.joined(separator: L("、", ", ")))
        }
    }

    /// 吹き出しの下に添える説明（自動で貼り付けない設定のとき、など）
    var note: String?

    var font: NSFont = .systemFont(ofSize: 10.5) {
        didSet {
            guard font != oldValue else { return }
            shownCount = -1
            invalidateIntrinsicContentSize()
            needsLayout = true
        }
    }

    /// 「?」を押した
    var onHelp: (() -> Void)?

    private var shownCount = -1

    init() {
        super.init(frame: .zero)
        label.lineBreakMode = .byClipping
        helpButton.image = NSImage(systemSymbolName: "questionmark.circle", accessibilityDescription: nil)
        helpButton.imagePosition = .imageOnly
        helpButton.isBordered = false
        helpButton.contentTintColor = .secondaryLabelColor
        helpButton.target = self
        helpButton.action = #selector(helpClicked)
        helpButton.refusesFirstResponder = true
        helpButton.setAccessibilityLabel(L("キーの一覧（⌘/）", "Keyboard shortcuts (⌘/)"))
        addSubview(label)
        addSubview(helpButton)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: max(18, ceil(font.ascender - font.descender) + 4))
    }

    // MARK: - 幅に入る分だけ並べる

    /// キーは太さで見分ける。説明を薄い色にすると、半透明の背景の上で読めなくなる
    private func text(_ h: KeyHint) -> NSAttributedString {
        let s = NSMutableAttributedString(string: h.symbol, attributes: [
            .font: NSFont.systemFont(ofSize: font.pointSize, weight: .semibold), .foregroundColor: NSColor.labelColor,
        ])
        s.append(NSAttributedString(string: " " + h.label, attributes: [.font: font, .foregroundColor: NSColor.labelColor]))
        return s
    }

    override func layout() {
        super.layout()
        let side: CGFloat = 20
        helpButton.frame = NSRect(x: bounds.width - side, y: (bounds.height - side) / 2, width: side, height: side)
        let available = max(0, bounds.width - side - 6)
        let parts = hints.map(text)
        // 4 は、文字の部品（NSTextField）の左右の余白
        let n = KeyHintLayout.fittingCount(widths: parts.map { Double(ceil($0.size().width)) }, spacing: Double(gap), available: Double(available - 4))
        if n != shownCount {
            shownCount = n
            let line = NSMutableAttributedString()
            for (i, p) in parts.prefix(n).enumerated() {
                line.append(p)
                // 間隔は、最後の文字の後ろの空きで作る
                if i < n - 1 { line.addAttribute(.kern, value: gap, range: NSRange(location: line.length - 1, length: 1)) }
            }
            label.attributedStringValue = line
        }
        let h = label.intrinsicContentSize.height
        label.frame = NSRect(x: -2, y: (bounds.height - h) / 2, width: available + 2, height: h)
    }

    @objc private func helpClicked() {
        hidePopover()
        onHelp?()
    }

    // MARK: - 乗せると出る、全部のキー

    /// 足元の上でポインタを動かしたときに出す。入っただけで出すと、パネルがポインタの下に開いたときにも出てしまう
    override func mouseMoved(with event: NSEvent) {
        guard popover == nil else { return }
        // 動かしている間は待ち直す。既定のモードだけで待つので、メニューを出している間やドラッグの最中には出ない
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(showPopover), object: nil)
        perform(#selector(showPopover), with: nil, afterDelay: 0.3)
    }

    override func mouseExited(with event: NSEvent) { hidePopover() }

    func hidePopover() {
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(showPopover), object: nil)
        popover?.close()
        popover = nil
    }

    @objc private func showPopover() {
        guard popover == nil, !hints.isEmpty, let window, window.isVisible, window.attachedSheet == nil, NSEvent.pressedMouseButtons == 0 else { return }
        func cell(_ text: String, _ weight: NSFont.Weight = .regular, secondary: Bool = false) -> NSTextField {
            let f = NSTextField(labelWithString: text)
            f.font = .systemFont(ofSize: 12, weight: weight)
            if secondary { f.textColor = .secondaryLabelColor }
            return f
        }
        // 記号を知らなくても分かるよう、キーの名前を右に添える
        let grid = NSGridView(views: hints.map { h in
            [cell(h.symbol, .semibold), cell(h.label), cell(h.symbol == h.name ? "" : h.name, secondary: true)]
        })
        grid.rowSpacing = 4
        grid.columnSpacing = 14
        let more = cell(L("すべてのキーは「?」か ⌘/", "All shortcuts: “?” or ⌘/"), secondary: true)
        var parts: [NSView] = [grid, more]
        if let note {
            let n = NSTextField(wrappingLabelWithString: note)
            n.font = .systemFont(ofSize: 12)
            n.isSelectable = false
            n.preferredMaxLayoutWidth = 240
            parts.insert(n, at: 1)
        }
        let stack = NSStackView(views: parts)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        let box = NSView()
        box.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: box.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -12),
            stack.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -14),
        ])
        let content = NSViewController()
        content.view = box
        content.preferredContentSize = box.fittingSize
        let pop = NSPopover()
        pop.contentViewController = content
        pop.behavior = .applicationDefined
        pop.animates = false
        pop.show(relativeTo: bounds, of: self, preferredEdge: .maxY)
        popover = pop
    }
}
