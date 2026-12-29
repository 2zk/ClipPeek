import AppKit
import ClipPeekCore

// MARK: - 撮影後のサムネイル（SPEC 8.2）

struct Thumbnail {
    let image: NSImage
    let png: Data
    let fileURL: URL?
    /// この撮影で新しく履歴に入った項目。「削除」で消すのはこれだけ
    let historyID: UUID?
    /// 注釈エディタで直す項目（同じ画像がすでに履歴にあったときは、その項目）
    let editID: UUID?

    var hasSomethingToDelete: Bool { fileURL != nil || historyID != nil }
}

/// 画面の隅にサムネイルを積み重ねて出す
final class ThumbnailStack {
    static let shared = ThumbnailStack()
    private var windows: [ThumbnailWindow] = []
    private var screen: NSScreen?
    private let maxCount = 5

    func add(_ thumb: Thumbnail, on screen: NSScreen) {
        self.screen = screen
        let w = ThumbnailWindow(thumb: thumb, stack: self)
        windows.append(w)
        while windows.count > maxCount { remove(windows[0]) }
        layout()
        w.orderFrontRegardless()
        w.view.scheduleHide()
    }

    func remove(_ w: ThumbnailWindow) {
        w.view.cancelHide()
        w.orderOut(nil)
        windows.removeAll { $0 === w }
        layout()
        // ボタンの処理の途中でウインドウを解放しないよう、次の周回まで持っておく
        DispatchQueue.main.async { _ = w }
    }

    /// 新しいものを下に、古いものを上へ積む
    private func layout() {
        // 覚えておいた画面は、外されたり大きさが変わったりしていることがあるので、今の画面から探し直す
        let id = screen.flatMap(ScreenshotController.displayID(of:))
        let current = NSScreen.screens.first { ScreenshotController.displayID(of: $0) == id } ?? NSScreen.main ?? NSScreen.screens.first
        guard let vf = current?.visibleFrame else { return }
        var y = vf.minY + 16
        for w in windows.reversed() {
            let size = w.frame.size
            w.setFrameOrigin(NSPoint(x: vf.maxX - size.width - 16, y: y))
            y += size.height + 10
        }
    }
}

final class ThumbnailWindow: NSPanel {
    let view: ThumbnailView

    init(thumb: Thumbnail, stack: ThumbnailStack) {
        let size = ThumbnailWindow.size(for: thumb.image.size)
        view = ThumbnailView(thumb: thumb, frame: NSRect(origin: .zero, size: size))
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        view.thumbWindow = self
        view.stack = stack
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
        contentView = view
        setAccessibilityLabel(L("スクリーンショットのサムネイル", "Screenshot thumbnail"))
    }

    override var canBecomeKey: Bool { false }

    /// 縦横比を保って、横 200・縦 150 に収める
    static func size(for image: NSSize) -> NSSize {
        guard image.width > 0, image.height > 0 else { return NSSize(width: 160, height: 100) }
        let aspect = image.width / image.height
        var w: CGFloat = 200, h = 200 / aspect
        if h > 150 { h = 150; w = 150 * aspect }
        return NSSize(width: max(60, w.rounded()), height: max(40, h.rounded()))
    }
}

final class ThumbnailView: NSView, NSDraggingSource {
    let thumb: Thumbnail
    weak var thumbWindow: ThumbnailWindow?
    weak var stack: ThumbnailStack?
    private let buttons = NSStackView()
    private var hideWork: DispatchWorkItem?
    private var downPoint: NSPoint?
    private var dragging = false

    init(thumb: Thumbnail, frame: NSRect) {
        self.thumb = thumb
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        // 「コントラストを上げる」のときは、縁をはっきりさせる（SPEC 13.2）
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        layer?.borderWidth = contrast ? 2 : 1
        layer?.borderColor = (contrast ? NSColor.labelColor : NSColor.white.withAlphaComponent(0.8)).cgColor
        let imageView = NSImageView(frame: bounds)
        imageView.image = thumb.image
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.autoresizingMask = [.width, .height]
        imageView.unregisterDraggedTypes()
        addSubview(imageView)

        // ポイントしたときに出すボタン
        buttons.orientation = .horizontal
        buttons.spacing = 4
        buttons.addArrangedSubview(button("doc.on.doc", L("コピー", "Copy"), #selector(copyImage)))
        buttons.addArrangedSubview(button("pencil.tip.crop.circle", L("編集（注釈エディタ）", "Edit (Annotation Editor)"), #selector(editShot)))
        if ImageCodec.scale(of: thumb.png) > 1 {
            buttons.addArrangedSubview(button("arrow.down.right.and.arrow.up.left", L("見た目の大きさでコピー", "Copy at On-Screen Size"), #selector(copySmall)))
        }
        // 保存も履歴への追加もしていないときは、消すものがないので出さない
        if thumb.hasSomethingToDelete {
            buttons.addArrangedSubview(button("trash", L("削除（保存したファイルをゴミ箱に入れ、履歴から消す）", "Delete (move the saved file to the Trash and remove it from history)"), #selector(deleteShot)))
        }
        buttons.addArrangedSubview(button("xmark", L("閉じる", "Close"), #selector(closeThumb)))
        buttons.isHidden = true
        buttons.translatesAutoresizingMaskIntoConstraints = false
        addSubview(buttons)
        NSLayoutConstraint.activate([
            buttons.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            buttons.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
        ])
        setAccessibilityRole(.group)
        setAccessibilityLabel(thumb.fileURL.map { L("スクリーンショット \($0.lastPathComponent)", "Screenshot \($0.lastPathComponent)") } ?? L("スクリーンショット", "Screenshot"))
    }

    required init?(coder: NSCoder) { fatalError() }

    private func button(_ symbol: String, _ label: String, _ action: Selector) -> NSButton {
        let b = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage(), target: self, action: action)
        b.bezelStyle = .circular
        b.controlSize = .small
        b.toolTip = label
        b.setAccessibilityLabel(label)
        return b
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }

    private var isPointerInside: Bool {
        guard let w = window else { return false }
        return NSMouseInRect(NSEvent.mouseLocation, w.frame, false)
    }

    // ポイントしている間は消さない
    override func mouseEntered(with event: NSEvent) {
        cancelHide()
        buttons.isHidden = false
    }

    override func mouseExited(with event: NSEvent) {
        buttons.isHidden = true
        if !dragging { scheduleHide() }
    }

    func scheduleHide() {
        cancelHide()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            // ポインタの下に出たときや積み直しで動いたときは、入ったことが知らされないので、ここで確かめる
            if self.isPointerInside || self.dragging {
                self.buttons.isHidden = false
                self.scheduleHide()
            } else {
                self.closeThumb()
            }
        }
        hideWork = work
        let seconds = max(1, AppModel.shared.settings.screenshot.thumbnailSeconds)
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    func cancelHide() {
        hideWork?.cancel()
        hideWork = nil
    }

    // MARK: クリックとドラッグ

    override func mouseDown(with event: NSEvent) {
        downPoint = event.locationInWindow
    }

    override func mouseDragged(with event: NSEvent) {
        guard let p = downPoint, !dragging, hypot(event.locationInWindow.x - p.x, event.locationInWindow.y - p.y) > 3 else { return }
        dragging = true
        cancelHide()
        let writer: NSPasteboardWriting
        if let url = thumb.fileURL, FileManager.default.fileExists(atPath: url.path) {
            writer = url as NSURL
        } else {
            let item = NSPasteboardItem()
            item.setData(thumb.png, forType: .png)
            writer = item
        }
        let drag = NSDraggingItem(pasteboardWriter: writer)
        drag.setDraggingFrame(bounds, contents: thumb.image)
        beginDraggingSession(with: [drag], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        defer { downPoint = nil }
        guard !dragging, downPoint != nil else { return }
        // クリックは注釈エディタで開く（SPEC 8.2）
        editShot()
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        dragging = false
        if operation.isEmpty { scheduleHide() } else { closeThumb() }
    }

    // MARK: ボタン

    /// 履歴の項目の今の画像。サムネイルを出している間に画像タブから塗りつぶしたとき、塗りつぶす前の画像を渡さないように
    private var currentPNG: Data {
        let model = AppModel.shared
        guard let id = thumb.editID, let item = model.history.item(id: id), item.kind == .image else { return thumb.png }
        return model.imageData(for: item) ?? thumb.png
    }

    @objc private func copyImage() {
        ClipboardMonitor.shared.writeOwnImage(currentPNG)
        HUD.shared.show(L("スクリーンショットをコピーしました", "Copied the screenshot"))
        closeThumb()
    }

    @objc private func editShot() {
        AnnotationEditorController.shared.openCapture(png: thumb.png, itemID: thumb.editID, fileURL: thumb.fileURL)
        closeThumb()
    }

    @objc private func copySmall() {
        let png = currentPNG
        ScreenshotOutput.copyAtDisplaySize(png, scale: ImageCodec.scale(of: png))
        closeThumb()
    }

    /// 保存したファイルをゴミ箱に入れ、この撮影で入った履歴を消す
    @objc private func deleteShot() {
        if let url = thumb.fileURL, FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.recycle([url]) { _, error in
                guard let why = error?.localizedDescription else { return }
                DispatchQueue.main.async { HUD.shared.show(L("ゴミ箱に入れられませんでした（\(why)）", "Couldn't move to the Trash (\(why))"), duration: 4) }
            }
        }
        if let id = thumb.historyID, AppModel.shared.history.item(id: id)?.pinned == false {
            AppModel.shared.delete([id])
        }
        HUD.shared.show(L("スクリーンショットを削除しました", "Deleted the screenshot"))
        closeThumb()
    }

    @objc func closeThumb() {
        guard let w = thumbWindow else { return }
        stack?.remove(w)
    }
}
