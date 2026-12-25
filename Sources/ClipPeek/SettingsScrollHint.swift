import AppKit
import SwiftUI

/// 設定の 1 ペイン。macOS の標準（スクロールバーはスクロール中だけ表示）では、下にまだ項目があることに気づきにくい。
/// そこで、ペインを開いたときにスクロールバーを一瞬だけ見せ、下に続きがあるあいだは下端をぼかして ▼ を出す
final class SettingsPaneController: NSViewController {
    /// SwiftUI の設定の中身。▼ を押せるように、ぼかしはこの上ではなく、入れ物の中で兄弟として重ねる
    let host: NSHostingController<SettingsView>
    private var hint: ScrollMoreHint?
    private weak var scrollView: NSScrollView?
    /// メインスレッドだけで変える。片付け（deinit）からも読む
    nonisolated(unsafe) private var observers: [NSObjectProtocol] = []

    init(rootView: SettingsView) {
        host = NSHostingController(rootView: rootView)
        // 中身の高さで窓の大きさを変えない（長いペインは中でスクロールする）
        host.sizingOptions = []
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    override func loadView() {
        let container = NSView()
        addChild(host)
        host.view.frame = container.bounds
        host.view.autoresizingMask = [.width, .height]
        container.addSubview(host.view)
        view = container
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        // SwiftUI のフォームの中身は、表示の後に組み立てられることがあるので、一巡待ってから探す
        DispatchQueue.main.async { [weak self] in
            guard let self, self.view.window != nil else { return }
            self.attachIfNeeded()
            self.layoutHint()
            self.hint?.update(animated: false)
            self.scrollView?.flashScrollers()
        }
    }

    private func attachIfNeeded() {
        if let sv = scrollView, sv.window != nil, hint != nil { return }
        guard let sv = Self.mainScrollView(in: host.view) else { return }
        scrollView = sv
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []

        let h = hint ?? ScrollMoreHint()
        h.scrollView = sv
        if h.superview == nil { view.addSubview(h, positioned: .above, relativeTo: host.view) }
        hint = h

        // スクロールしたとき、中身の高さが変わったとき（フォルダを足したなど）、窓の高さを変えたときに出し直す
        let clip = sv.contentView
        clip.postsBoundsChangedNotifications = true
        sv.postsFrameChangedNotifications = true
        sv.documentView?.postsFrameChangedNotifications = true
        let nc = NotificationCenter.default
        let refresh: @MainActor (Notification) -> Void = { [weak self] _ in
            self?.layoutHint()
            self?.hint?.update(animated: true)
        }
        observers.append(nc.observeOnMain(NSView.boundsDidChangeNotification, object: clip, refresh))
        observers.append(nc.observeOnMain(NSView.frameDidChangeNotification, object: sv, refresh))
        if let doc = sv.documentView {
            observers.append(nc.observeOnMain(NSView.frameDidChangeNotification, object: doc, refresh))
        }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        layoutHint()
    }

    /// 下端に、スクロールバーの上を空けて置く（スクロールバーをつかんで動かせるように）
    private func layoutHint() {
        guard let h = hint else { return }
        let b = view.bounds
        let y = view.isFlipped ? b.maxY - ScrollMoreHint.height : b.minY
        let frame = NSRect(x: b.minX, y: y, width: max(0, b.width - 16), height: ScrollMoreHint.height)
        if h.frame != frame { h.frame = frame }
    }

    /// ペインの中でいちばん大きいスクロールの部品（フォーム全体を動かすもの）
    private static func mainScrollView(in root: NSView) -> NSScrollView? {
        var best: NSScrollView?
        var stack = [root]
        while let v = stack.popLast() {
            if let sv = v as? NSScrollView, sv.documentView != nil,
               sv.frame.height * sv.frame.width > (best.map { $0.frame.height * $0.frame.width } ?? 0) {
                best = sv
            }
            stack.append(contentsOf: v.subviews)
        }
        return best
    }
}

/// 下に続きがあることを示す、下端のぼかしと ▼。▼ を押すと 1 画面分ほど下へ進む
final class ScrollMoreHint: NSView {
    static let height: CGFloat = 44
    weak var scrollView: NSScrollView?
    private let button = NSButton()
    private var shown = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        alphaValue = 0
        isHidden = true
        button.image = NSImage(systemSymbolName: "chevron.down.circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 18, weight: .regular))
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.contentTintColor = .secondaryLabelColor
        button.target = self
        button.action = #selector(scrollDown)
        button.toolTip = L("下にほかの設定があります", "More settings below")
        button.setAccessibilityLabel(L("下へスクロール", "Scroll down"))
        addSubview(button)
    }

    override func layout() {
        super.layout()
        // ▼ は窓の中央（スクロールバーの分を足して）、下端から少し上に置く
        let size = button.fittingSize
        let x = (bounds.width + 16 - size.width) / 2
        let y = isFlipped ? bounds.maxY - 6 - size.height : 6
        button.frame = NSRect(x: x, y: y, width: size.width, height: size.height)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// ▼ のほかは、押した操作を下の設定の項目へ通す
    override func hitTest(_ point: NSPoint) -> NSView? {
        let v = super.hitTest(point)
        return v === self ? nil : v
    }

    override func draw(_ dirtyRect: NSRect) {
        // 下へ行くほど背景の色に溶かし、項目が下に続いていることを見せる
        let bg = NSColor.windowBackgroundColor
        NSGradient(colors: [bg.withAlphaComponent(0), bg.withAlphaComponent(0.85), bg], atLocations: [0, 0.6, 1],
                   colorSpace: .sRGB)?.draw(in: bounds, angle: isFlipped ? 90 : -90)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    /// 下に、まだ見えていない中身がどれだけあるか
    private var remaining: CGFloat {
        guard let sv = scrollView, let doc = sv.documentView else { return 0 }
        let visible = sv.contentView.documentVisibleRect
        return doc.isFlipped ? doc.bounds.maxY - visible.maxY : visible.minY - doc.bounds.minY
    }

    func update(animated: Bool) {
        let show = remaining > 4
        guard show != shown else { return }
        shown = show
        if show { isHidden = false }
        let target: CGFloat = show ? 1 : 0
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if animated, !reduceMotion {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.15
                animator().alphaValue = target
            }, completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, !self.shown else { return }
                    self.isHidden = true
                }
            })
        } else {
            alphaValue = target
            isHidden = !show
        }
    }

    @objc private func scrollDown() {
        guard let sv = scrollView, let doc = sv.documentView else { return }
        let clip = sv.contentView
        let step = min(remaining, max(clip.bounds.height - 60, 60))
        var origin = clip.bounds.origin
        origin.y += doc.isFlipped ? step : -step
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            clip.setBoundsOrigin(origin)
        } else {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.25
                clip.animator().setBoundsOrigin(origin)
            }
        }
        sv.reflectScrolledClipView(clip)
    }
}
