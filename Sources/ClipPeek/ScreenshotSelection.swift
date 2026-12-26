import AppKit
import ClipPeekCore

/// 止まった画面を出し、その上で範囲を選ぶウインドウ。画面ごとに 1 つ。
final class SelectionWindow: NSPanel {
    let selectionView: SelectionView
    private weak var controller: ScreenshotController?

    init(shot: ScreenshotController.Shot, controller: ScreenshotController) {
        self.controller = controller
        selectionView = SelectionView(shot: shot, controller: controller)
        super.init(contentRect: shot.screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        setFrame(shot.screen.frame, display: false)
        level = .screenSaver
        isOpaque = true
        hasShadow = false
        backgroundColor = .black
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        acceptsMouseMovedEvents = true
        isReleasedWhenClosed = false

        // 止まった画面はレイヤーに 1 度だけ置き、動かすたびに描き直すのは暗幕・枠・大きさだけにする
        let backdrop = NSView(frame: NSRect(origin: .zero, size: shot.screen.frame.size))
        backdrop.wantsLayer = true
        backdrop.layer?.contents = shot.image
        backdrop.layer?.contentsGravity = .resize
        selectionView.frame = backdrop.bounds
        selectionView.autoresizingMask = [.width, .height]
        backdrop.addSubview(selectionView)
        contentView = backdrop
        initialFirstResponder = selectionView
        setAccessibilityLabel(L("スクリーンショットの範囲選択", "Screenshot area selection"))
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func resignKey() {
        super.resignKey()
        controller?.overlayResignedKey()
    }
}

/// 暗幕・選択枠・大きさ・拡大鏡の表示と、マウスとキーの操作
final class SelectionView: NSView {
    let shot: ScreenshotController.Shot
    private weak var controller: ScreenshotController?
    private var start: NSPoint?
    /// ドラッグで決まった範囲（微調整の前）
    private var dragged: CGRect = .zero
    /// 矢印キーの微調整
    private var move = CGVector.zero
    private var grow = CGSize.zero
    /// 範囲を選び終え、Return を待っている（設定「範囲を選んだ後、Return で撮る」）
    private var pending = false
    /// ポインタの位置（十字のガイドと拡大鏡）
    private var pointer: NSPoint?
    /// ウィンドウの撮影で、ポイントしているウィンドウ
    private var hovered: ScreenshotController.WindowTarget?

    private var selection: CGRect {
        SelectionGeometry.adjusted(dragged, move: move, grow: grow, bounds: bounds, step: 1 / shot.scale)
    }

    init(shot: ScreenshotController.Shot, controller: ScreenshotController) {
        self.shot = shot
        self.controller = controller
        super.init(frame: NSRect(origin: .zero, size: shot.screen.frame.size))
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect, .cursorUpdate],
                                       owner: self, userInfo: nil))
    }

    private var windowMode: Bool { controller?.mode == .window }
    /// 文字を読み取るときは、案内の「撮る」を「読み取る」にする
    private var verb: Bilingual { controller?.purpose == .text ? Bilingual("読み取る", "read text") : Bilingual("撮る", "capture") }

    override func resetCursorRects() { addCursorRect(bounds, cursor: windowMode ? .pointingHand : .crosshair) }
    override func cursorUpdate(with event: NSEvent) { (windowMode ? NSCursor.pointingHand : NSCursor.crosshair).set() }

    func clearSelection() {
        start = nil
        dragged = .zero
        move = .zero
        grow = .zero
        pending = false
        pointer = nil
        needsDisplay = true
    }

    func modeChanged() {
        clearSelection()
        if let w = window {
            let p = w.convertPoint(fromScreen: NSEvent.mouseLocation)
            if bounds.contains(p) { pointer = p }
        }
        updateHovered()
        window?.invalidateCursorRects(for: self)
        cursorUpdate(with: NSEvent())
        needsDisplay = true
    }

    /// 選んだ範囲を、この画面の画像の px に直す
    func pixelRect(for rect: CGRect) -> CGRect {
        SelectionGeometry.pixelRect(for: rect, viewHeight: bounds.height, scale: shot.scale,
                                    imageSize: CGSize(width: shot.image.width, height: shot.image.height))
    }

    private func updateHovered() {
        guard windowMode, let p = pointer, let controller else { hovered = nil; return }
        let screenPoint = CGPoint(x: p.x + shot.screen.frame.minX, y: p.y + shot.screen.frame.minY)
        hovered = controller.windowTarget(at: screenPoint)
    }

    // MARK: 描画

    override func draw(_ dirtyRect: NSRect) {
        if windowMode { return drawWindowMode() }
        let sel = selection
        let dim = NSBezierPath(rect: bounds)
        let hasSelection = sel.width > 0 && sel.height > 0
        if hasSelection {
            dim.appendRect(sel)
            dim.windingRule = .evenOdd
        }
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        NSColor.black.withAlphaComponent(contrast ? 0.45 : 0.28).setFill()
        dim.fill()

        if hasSelection {
            NSColor.white.setStroke()
            let border = NSBezierPath(rect: sel.insetBy(dx: -0.5, dy: -0.5))
            border.lineWidth = 1
            border.stroke()
            drawSizeLabel(sel)
            if pending { drawHint(L("Return で\(verb.ja)　矢印で移動・⇧矢印で大きさ（1px）　Esc でやめる", "Return to \(verb.en)   Arrows move · ⇧Arrows resize (1 px)   Esc to cancel"), near: sel) }
        } else if let g = pointer {
            NSColor.white.withAlphaComponent(0.7).setStroke()
            let lines = NSBezierPath()
            lines.move(to: NSPoint(x: g.x, y: 0)); lines.line(to: NSPoint(x: g.x, y: bounds.maxY))
            lines.move(to: NSPoint(x: 0, y: g.y)); lines.line(to: NSPoint(x: bounds.maxX, y: g.y))
            lines.lineWidth = 0.5
            lines.setLineDash([4, 4], count: 2, phase: 0)
            lines.stroke()
            if controller?.purpose == .text {
                drawHint(L("文字を読み取る範囲を選んでください", "Select the area to read text from"), near: NSRect(x: g.x, y: g.y - 40, width: 1, height: 1))
            }
        }
        // 範囲を選んでいる間と、選ぶ前は、ポインタの近くに拡大鏡を出す（SPEC 8.1）
        if let p = pointer, !pending { drawMagnifier(at: p) }
    }

    private func drawWindowMode() {
        NSColor.black.withAlphaComponent(0.28).setFill()
        let dim = NSBezierPath(rect: bounds)
        if let h = hovered {
            let r = h.frame.offsetBy(dx: -shot.screen.frame.minX, dy: -shot.screen.frame.minY)
            dim.appendRect(r)
            dim.windingRule = .evenOdd
            dim.fill()
            NSColor.controlAccentColor.withAlphaComponent(0.25).setFill()
            r.fill()
            NSColor.controlAccentColor.setStroke()
            let border = NSBezierPath(rect: r.insetBy(dx: 1, dy: 1))
            border.lineWidth = 2
            border.stroke()
            drawHint(controller?.purpose == .text ? L("クリックで文字を読み取る　\(h.title)", "Click to read text   \(h.title)") : L("クリックで撮る（⌥ を押しながらで影を\(AppModel.shared.settings.screenshot.windowShadow ? "なしに" : "付けて")）　\(h.title)", "Click to capture (hold ⌥ to \(AppModel.shared.settings.screenshot.windowShadow ? "omit" : "include") the shadow)   \(h.title)"), near: r.intersection(bounds))
        } else {
            dim.fill()
            drawHint(L("\(verb.ja)ウィンドウにポインタを合わせてください　Space で範囲選択", "Point to the window to \(verb.en)   Space to select an area"), near: NSRect(x: bounds.midX - 1, y: bounds.midY, width: 2, height: 2))
        }
    }

    /// 拡大鏡: ポインタのまわり 15×15 px を 8 倍で映し、真ん中の 1px を枠で示す
    private func drawMagnifier(at p: NSPoint) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let radius = 7, zoom: CGFloat = 8
        let side = CGFloat(radius * 2 + 1) * zoom
        let centerPx = CGPoint(x: p.x * shot.scale, y: (bounds.height - p.y) * shot.scale)
        let src = SelectionGeometry.magnifierSource(center: centerPx, radius: radius,
                                                    imageSize: CGSize(width: shot.image.width, height: shot.image.height))
        guard let piece = shot.image.cropping(to: src) else { return }
        var box = NSRect(x: p.x + 24, y: p.y - 24 - side, width: side, height: side)
        if box.maxX > bounds.maxX - 4 { box.origin.x = p.x - 24 - side }
        if box.minY < bounds.minY + 4 { box.origin.y = p.y + 24 }
        ctx.saveGState()
        let clip = NSBezierPath(roundedRect: box, xRadius: 8, yRadius: 8)
        clip.addClip()
        ctx.interpolationQuality = .none
        ctx.draw(piece, in: CGRect(x: box.minX, y: box.minY, width: CGFloat(piece.width) * zoom, height: CGFloat(piece.height) * zoom)
            .offsetBy(dx: 0, dy: side - CGFloat(piece.height) * zoom))
        ctx.restoreGState()
        // 真ん中（ポインタの px）を示す枠。画像の端で寄せたときは、その分ずらす
        let cx = (centerPx.x.rounded(.down) - src.minX) * zoom
        let cy = (centerPx.y.rounded(.down) - src.minY) * zoom
        let cell = NSRect(x: box.minX + cx, y: box.maxY - cy - zoom, width: zoom, height: zoom)
        NSColor.white.setStroke()
        let c = NSBezierPath(rect: cell.insetBy(dx: -0.5, dy: -0.5))
        c.lineWidth = 1
        c.stroke()
        NSColor.black.withAlphaComponent(0.6).setStroke()
        NSBezierPath(rect: cell.insetBy(dx: -1.5, dy: -1.5)).stroke()
        NSColor.white.withAlphaComponent(0.9).setStroke()
        let frame = NSBezierPath(roundedRect: box, xRadius: 8, yRadius: 8)
        frame.lineWidth = 2
        frame.stroke()
        // ポインタの位置（画像の px）
        let label = NSAttributedString(string: "\(Int(centerPx.x)), \(Int(centerPx.y))", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium), .foregroundColor: NSColor.white,
        ])
        let ls = label.size()
        let lbox = NSRect(x: box.midX - ls.width / 2 - 4, y: box.minY + 4, width: ls.width + 8, height: ls.height + 2)
        NSColor.black.withAlphaComponent(0.7).setFill()
        NSBezierPath(roundedRect: lbox, xRadius: 3, yRadius: 3).fill()
        label.draw(at: NSPoint(x: lbox.minX + 4, y: lbox.minY + 1))
    }

    /// 角に大きさを出す。できあがる画像の px を大きく、見た目の大きさを小さく添える（SPEC 8.1）
    private func drawSizeLabel(_ sel: CGRect) {
        let label = SelectionGeometry.sizeLabel(pixelSize: pixelRect(for: sel).size, scale: shot.scale)
        let text = NSMutableAttributedString(string: label.pixels, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.white,
        ])
        if let pts = label.points {
            text.append(NSAttributedString(string: "  " + L("見た目 \(pts)", "On screen \(pts)"), attributes: [
                .font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.white.withAlphaComponent(0.8),
            ]))
        }
        let size = text.size()
        let pad: CGFloat = 5
        var box = NSRect(x: sel.maxX - size.width - pad * 2, y: sel.minY - size.height - pad * 2 - 6,
                         width: size.width + pad * 2, height: size.height + pad * 2)
        if box.minY < bounds.minY + 4 { box.origin.y = sel.minY + 6 }
        box.origin.x = max(bounds.minX + 4, min(box.origin.x, bounds.maxX - box.width - 4))
        NSColor.black.withAlphaComponent(0.7).setFill()
        NSBezierPath(roundedRect: box, xRadius: 5, yRadius: 5).fill()
        text.draw(at: NSPoint(x: box.minX + pad, y: box.minY + pad))
    }

    /// 範囲の上に、操作の案内を出す
    private func drawHint(_ s: String, near r: CGRect) {
        let text = NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.white])
        let size = text.size()
        var box = NSRect(x: r.midX - size.width / 2 - 8, y: r.maxY + 8, width: size.width + 16, height: size.height + 8)
        if box.maxY > bounds.maxY - 4 { box.origin.y = max(bounds.minY + 4, r.maxY - box.height - 8) }
        box.origin.x = max(bounds.minX + 4, min(box.origin.x, bounds.maxX - box.width - 4))
        NSColor.black.withAlphaComponent(0.75).setFill()
        NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6).fill()
        text.draw(at: NSPoint(x: box.minX + 8, y: box.minY + 4))
    }

    // MARK: 操作

    override func mouseMoved(with event: NSEvent) {
        pointer = convert(event.locationInWindow, from: nil)
        if windowMode { updateHovered() }
        guard start == nil else { return }
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        guard start == nil, !pending else { return }
        pointer = nil
        hovered = nil
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if windowMode {
            pointer = p
            updateHovered()
            if let h = hovered { controller?.finishWindow(h, invertShadow: event.modifierFlags.contains(.option)) }
            return
        }
        // 待っている範囲の中をダブルクリックしたら撮る
        if pending, event.clickCount >= 2, selection.contains(p) { return confirm() }
        start = p
        pointer = p
        dragged = .zero
        move = .zero
        grow = .zero
        pending = false
        controller?.selectionBegan(in: self)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start, !windowMode else { return }
        let p = convert(event.locationInWindow, from: nil)
        pointer = p
        dragged = SelectionGeometry.rect(from: start, to: p, bounds: bounds)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard start != nil, !windowMode else { return }
        if SelectionGeometry.isUsable(selection), SelectionGeometry.isCroppable(pixelRect(for: selection)) {
            if AppModel.shared.settings.screenshot.confirmSelection {
                // Return を待つ。その間は矢印キーで微調整できる
                pending = true
                start = nil
                needsDisplay = true
                NSAccessibility.post(element: window as Any, notification: .announcementRequested, userInfo: [
                    .announcement: L("Return で撮ります。矢印キーで位置、Shift と矢印キーで大きさを 1 ピクセルずつ変えられます。", "Press Return to capture. Use the arrow keys to move and Shift-arrow keys to resize, 1 pixel at a time."),
                    .priority: NSAccessibilityPriorityLevel.medium.rawValue,
                ])
            } else {
                confirm()
            }
        } else {
            // クリックだけでは撮らない
            clearSelection()
            pointer = convert(event.locationInWindow, from: nil)
        }
    }

    private func confirm() {
        // 矢印キーで 1px まで縮めた範囲も撮れるよう、isUsable（ドラッグしたときの下限）は見ない
        let sel = selection
        guard SelectionGeometry.isCroppable(pixelRect(for: sel)) else { return }
        controller?.finish(self, selection: sel)
    }

    override func rightMouseDown(with event: NSEvent) { controller?.cancel() }

    override func keyDown(with event: NSEvent) {
        let code = Int(event.keyCode)
        let shift = event.modifierFlags.contains(.shift)
        let step = 1 / shot.scale
        switch code {
        case 53: controller?.cancel()
        case 49: controller?.toggleMode()  // Space
        case 36, 76: if pending { confirm() }  // Return、テンキーの Enter
        case 123, 124, 125, 126:
            // 範囲を選んでいる間（ドラッグ中、または Return 待ち）は 1px ずつ微調整する
            guard dragged.width > 0, !windowMode else { return }
            let dx: CGFloat = code == 123 ? -step : code == 124 ? step : 0
            let dy: CGFloat = code == 125 ? -step : code == 126 ? step : 0
            if shift {
                // ⇧→ で幅を広げ、⇧↓ で高さを伸ばす（左上の角は動かさない）
                grow.width += dx
                grow.height -= dy
            } else {
                move.dx += dx
                move.dy += dy
            }
            needsDisplay = true
        default:
            super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) { controller?.cancel() }
}

/// 数秒後に撮るときの、画面の隅のカウントダウン（SPEC 8.1）
final class CountdownWindow: NSPanel {
    private let label = NSTextField(labelWithString: "")
    private var remaining: Int
    private var timer: Timer?
    private let done: (Bool) -> Void

    init(seconds: Int, done: @escaping (Bool) -> Void) {
        remaining = seconds
        self.done = done
        super.init(contentRect: NSRect(x: 0, y: 0, width: 230, height: 44), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        level = .statusBar
        isOpaque = false
        backgroundColor = .clear
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        isReleasedWhenClosed = false
        let box = NSVisualEffectView()
        box.material = .hudWindow
        box.state = .active
        box.wantsLayer = true
        box.layer?.cornerRadius = 10
        label.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        let stop = NSButton(title: L("やめる", "Cancel"), target: nil, action: nil)
        stop.bezelStyle = .rounded
        stop.controlSize = .small
        let stack = NSStackView(views: [label, stop])
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: box.trailingAnchor, constant: -12),
        ])
        contentView = box
        stop.target = self
        stop.action = #selector(stopTapped)
        setAccessibilityLabel(L("スクリーンショットまでのカウントダウン", "Screenshot countdown"))
        if let vf = NSScreen.underMouse?.visibleFrame {
            setFrameOrigin(NSPoint(x: vf.maxX - frame.width - 16, y: vf.maxY - frame.height - 12))
        }
        refreshLabel()
        orderFrontRegardless()
        timer = .onMain(every: 1) { [weak self] in self?.tick() }
    }

    private func refreshLabel() {
        label.stringValue = L("\(remaining) 秒後に撮ります", "Capturing in \(remaining) s")
        NSAccessibility.post(element: self, notification: .announcementRequested, userInfo: [
            .announcement: "\(remaining)", .priority: NSAccessibilityPriorityLevel.low.rawValue,
        ])
    }

    private func tick() {
        remaining -= 1
        if remaining <= 0 { return end(true) }
        refreshLabel()
    }

    @objc private func stopTapped() { end(false) }

    private func end(_ finished: Bool) {
        timer?.invalidate()
        timer = nil
        orderOut(nil)
        // カウントダウンの表示が写り込まないよう、消えてから撮る
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [done] in done(finished) }
    }
}
