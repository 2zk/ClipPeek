import AppKit
import ClipPeekCore

/// 窓の周りの色の枠（SPEC 4.7）。中身の配置は変えず、窓のいちばん手前に枠だけを重ねる
final class FrameRingView: NSView {
    let ring = CAShapeLayer()
    private(set) var look: WindowFrameLook?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        ring.fillRule = .evenOdd
        layer?.addSublayer(ring)
        // macOS が後から土台にビューを足しても、枠が隠れないようにする
        layer?.zPosition = 1000
        autoresizingMask = [.width, .height]
        setAccessibilityElement(false)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// クリックもドラッグも、下の中身に通す
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ look: WindowFrameLook) {
        guard look != self.look else { return }
        self.look = look
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard let look else { return }
        // 外側は窓の形で切られるので四角のまま。内側だけ角を丸め、角でも太さをそろえる
        let inner = bounds.insetBy(dx: look.width, dy: look.width)
        guard inner.width > 0, inner.height > 0 else { return }
        let radius = min(CGFloat(look.innerCornerRadius), inner.width / 2, inner.height / 2)
        let path = CGMutablePath()
        path.addRect(bounds)
        path.addRoundedRect(in: inner, cornerWidth: radius, cornerHeight: radius)
        // 窓の大きさを変えている間も、遅れずに付いてくるようにする
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ring.frame = bounds
        ring.path = path
        ring.fillColor = NSColor(rgba: look.color).cgColor
        CATransaction.commit()
    }
}

/// ClipPeek の窓に、設定に合わせた色の枠を付ける（SPEC 4.7）。
/// 付ける窓は、窓を作る所で install を呼んで決める（一時的な知らせや、macOS の確認の窓には付けない）
enum WindowFrameBorder {
    /// 枠を付けると決めた窓と、その枠。窓が消えれば一緒に消える
    private static let rings = NSMapTable<NSWindow, FrameRingView>.weakToStrongObjects()
    private static var observing = false
    /// 枠を決める設定。試験では差し替える
    static var settings: () -> AppSettings = { AppModel.shared.settings }

    /// 窓に枠を付ける。何度呼んでもよい（いちばん手前への出し直しを兼ねる）
    static func install(on window: NSWindow) {
        observe()
        refresh(window)
    }

    /// look の枠を付ける。nil なら隠す（窓は覚えておき、設定を戻したときにまた出す）
    static func apply(_ look: WindowFrameLook?, to window: NSWindow) {
        let ring = rings.object(forKey: window) ?? FrameRingView()
        rings.setObject(ring, forKey: window)
        // タイトルバーやツールバーの上にも出すため、中身ではなく、それらを載せている土台に重ねる
        guard let look, let host = window.contentView?.superview else {
            ring.removeFromSuperview()
            return
        }
        if ring.superview !== host || host.subviews.last !== ring {
            ring.frame = host.bounds
            host.addSubview(ring, positioned: .above, relativeTo: nil)
        }
        ring.show(look)
    }

    private static func refresh(_ window: NSWindow) {
        let s = settings()
        apply(WindowFrameColor.look(colored: s.windowFrameColored, color: s.windowFrameColor,
                                    fullScreen: window.styleMask.contains(.fullScreen),
                                    osMajorVersion: ProcessInfo.processInfo.operatingSystemVersion.majorVersion), to: window)
    }

    /// 設定の変更とフルスクリーンの出入りを、付けた窓すべてに反映する。アプリが終わるまで見続ける
    private static func observe() {
        guard !observing else { return }
        observing = true
        let center = NotificationCenter.default
        center.observeOnMain(.settingsChanged) { _ in
            for case let w as NSWindow in rings.keyEnumerator().allObjects { refresh(w) }
        }
        // 広がる動きの間に枠が残らないよう、入る前に外す
        center.observeOnMain(NSWindow.willEnterFullScreenNotification) { note in
            guard let w = note.object as? NSWindow, rings.object(forKey: w) != nil else { return }
            apply(nil, to: w)
        }
        for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
            center.observeOnMain(name) { note in
                guard let w = note.object as? NSWindow, rings.object(forKey: w) != nil else { return }
                refresh(w)
            }
        }
    }
}
