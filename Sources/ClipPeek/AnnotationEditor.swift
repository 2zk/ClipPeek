import AppKit
import Carbon.HIToolbox
import ClipPeekCore
import UniformTypeIdentifiers

/// 注釈エディタ（SPEC 9 章）。撮影後のサムネイル、画像タブの項目、フォルダタブの画像から開く。
/// ClipPeek を手前のアプリにしないパネルなので、貼り付け先のアプリは手前に残ったまま
final class AnnotationEditorController: NSObject, NSWindowDelegate {
    static let shared = AnnotationEditorController()
    private var model: AppModel { .shared }

    let window: KeyPanel
    private let canvas = AnnotationCanvas()
    private let toolControl = NSSegmentedControl()
    private let widthControl = NSSegmentedControl()
    private var colorButtons: [NSButton] = []
    private let colorWell = NSColorWell()
    private let hintLabel = NSTextField(labelWithString: "")
    private let statusLabel = NSTextField(labelWithString: "")
    private let primaryButton = NSButton()
    private let dragTile = AnnotationDragTile()
    private var redactButton: NSButton!
    private var qrButton: NSButton!
    private var redactionPopover: NSPopover?
    private var redactionChecks: [NSButton] = []

    private(set) var doc = AnnotationDocument(baseSize: .zero)
    private(set) var baseImage: CGImage?
    /// 元の画像のデータ（編集前の画像として残すため）
    private var baseData: Data?
    private var origin = AnnotationOrigin.freshCapture(fileURL: nil)
    /// パネルから開いたときの貼り付け先（⌘Return で貼る）
    private var pasteTarget: NSRunningApplication?
    private var history = AnnotationHistory()
    /// どこまで書き出したか（書き出していない編集があるかを見分ける）
    private var saveState = AnnotationSaveState(opened: AnnotationDocument(baseSize: .zero), isKept: true)
    private var lastOutput: (png: Data, image: CGImage)?
    private var escArmed = false
    /// 道具や画像を載せる面。枠の色を付けるときは、窓の背景（枠の色）が周りに見えるよう内側に寄せる（SPEC 9 章）
    private let content = NSVisualEffectView()
    private var frameInsets: [NSLayoutConstraint] = []

    private(set) var tool: AnnotationTool = .arrow
    private(set) var color: RGBA = AnnotationPalette.colors[0]
    /// 塗りつぶしの色（既定は黒。SPEC 9.1）
    private(set) var fillColor: RGBA = AnnotationPalette.colors[4]
    private(set) var strokeWidth: StrokeWidth = .medium

    var isVisible: Bool { window.isVisible }

    override init() {
        window = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 900, height: 640),
                          styleMask: [.nonactivatingPanel, .titled, .closable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        super.init()
        build()
    }

    // MARK: - 組み立て

    /// 枠の色（SPEC 9 章）。色を付けるときは、窓の背景を枠の色にして、中身を枠の太さだけ内側に寄せる
    private func applyFrameColor() {
        let s = model.settings
        let width = s.annotationFrameColored ? CGFloat(WindowFrameColor.annotationBorderWidth) : 0
        window.backgroundColor = s.annotationFrameColored ? NSColor(rgba: s.annotationFrameColor) : .windowBackgroundColor
        frameInsets.forEach { $0.constant = width }
        // 窓の角の丸みに合わせ、内側の面の角も丸める（枠の太さが角でも同じに見えるように）。
        // 窓の後ろを透かす面は layer の角丸では切れないことがあるので、マスク画像で切る
        content.maskImage = width > 0 ? Self.roundedMask(radius: Self.innerCornerRadius) : nil
    }

    /// 内側の面の角の丸み。macOS 26 以降は窓の角が大きく丸いので、それに合わせる
    private static var innerCornerRadius: CGFloat {
        let outer: CGFloat = ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26 ? 16 : 10
        return max(0, outer - CGFloat(WindowFrameColor.annotationBorderWidth))
    }

    /// 角を丸めた四角のマスク。真ん中を伸ばして、どの大きさの面にも使う
    private static func roundedMask(radius: CGFloat) -> NSImage {
        let side = radius * 2 + 1
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }

    private func build() {
        window.title = L("注釈エディタ", "Annotation Editor")
        window.titlebarAppearsTransparent = true
        window.level = .floating
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.minSize = NSSize(width: 720, height: 420)
        window.delegate = self
        window.setAccessibilityLabel(L("注釈エディタ", "Annotation Editor"))
        window.keyHandler = { [weak self] e in self?.handleKey(e) ?? false }
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true

        content.material = .windowBackground
        content.state = .active
        content.translatesAutoresizingMaskIntoConstraints = false
        // 窓の背景が枠の色になる。中身の面はその内側に置く
        let base = NSView()
        window.contentView = base
        base.addSubview(content)
        frameInsets = [
            content.topAnchor.constraint(equalTo: base.topAnchor),
            content.leadingAnchor.constraint(equalTo: base.leadingAnchor),
            base.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            base.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ]
        NSLayoutConstraint.activate(frameInsets)
        applyFrameColor()
        NotificationCenter.default.observeOnMain(.settingsChanged) { [weak self] _ in
            self?.applyFrameColor()
        }

        // 道具
        let tools = AnnotationTool.allCases
        toolControl.segmentCount = tools.count
        toolControl.trackingMode = .selectOne
        for (i, t) in tools.enumerated() {
            if let img = NSImage(systemSymbolName: Self.symbol(t), accessibilityDescription: t.localizedTitle) {
                toolControl.setImage(img, forSegment: i)
            } else {
                toolControl.setLabel(t.key, forSegment: i)
            }
            toolControl.setToolTip(L("\(t.title)（\(t.key)）", "\(t.localizedTitle) (\(t.key))"), forSegment: i)
            toolControl.setWidth(28, forSegment: i)
        }
        toolControl.target = self
        toolControl.action = #selector(toolChanged)
        toolControl.refusesFirstResponder = true
        toolControl.setAccessibilityLabel(L("道具", "Tools"))

        // 色（1〜5 キー）と、そのほかの色
        for (i, c) in AnnotationPalette.colors.enumerated() {
            let b = NSButton(title: "", target: self, action: #selector(colorTapped(_:)))
            b.tag = i
            b.isBordered = false
            b.wantsLayer = true
            b.layer?.cornerRadius = 9
            b.layer?.backgroundColor = AnnotationRenderer.cgColor(c)
            b.layer?.borderColor = NSColor.separatorColor.cgColor
            b.layer?.borderWidth = 1
            b.translatesAutoresizingMaskIntoConstraints = false
            b.widthAnchor.constraint(equalToConstant: 18).isActive = true
            b.heightAnchor.constraint(equalToConstant: 18).isActive = true
            b.toolTip = L("\(AnnotationPalette.names[i])（\(i + 1)）", "\(T(AnnotationPalette.names[i])) (\(i + 1))")
            b.setAccessibilityLabel(L("色: \(AnnotationPalette.names[i])", "Color: \(T(AnnotationPalette.names[i]))"))
            b.refusesFirstResponder = true
            colorButtons.append(b)
        }
        colorWell.target = self
        colorWell.action = #selector(colorWellChanged)
        colorWell.toolTip = L("そのほかの色", "Other color")
        colorWell.setAccessibilityLabel(L("そのほかの色", "Other color"))
        if #available(macOS 13.0, *) { colorWell.colorWellStyle = .minimal }

        widthControl.segmentCount = StrokeWidth.allCases.count
        for (i, w) in StrokeWidth.allCases.enumerated() {
            widthControl.setLabel(T(w.rawValue), forSegment: i)
            widthControl.setWidth(Lang.isEnglish ? 50 : 26, forSegment: i)
        }
        widthControl.target = self
        widthControl.action = #selector(widthChanged)
        widthControl.refusesFirstResponder = true
        widthControl.setAccessibilityLabel(L("線の太さ", "Line width"))
        widthControl.toolTip = L("線の太さ（文字の大きさも変わる）", "Line width (also changes text size)")

        func symbolButton(_ symbol: String, _ label: String, _ action: Selector) -> NSButton {
            let b = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage(), target: self, action: action)
            b.bezelStyle = .texturedRounded
            b.toolTip = label
            b.setAccessibilityLabel(label)
            b.refusesFirstResponder = true
            return b
        }
        let rotateL = symbolButton("rotate.left", L("左に 90 度回す（⌘L）", "Rotate left 90° (⌘L)"), #selector(rotateLeft))
        let rotateR = symbolButton("rotate.right", L("右に 90 度回す（⌘R）", "Rotate right 90° (⌘R)"), #selector(rotateRight))
        qrButton = symbolButton("qrcode.viewfinder", L("QR コードを読み取る", "Read QR code"), #selector(readQRCode))
        redactButton = symbolButton("eye.slash", L("隠す候補を探す（メールアドレス・電話番号・URL など）", "Find things to hide (email addresses, phone numbers, URLs, etc.)"), #selector(findRedactions))
        let undo = symbolButton("arrow.uturn.backward", L("取り消す（⌘Z）", "Undo (⌘Z)"), #selector(undoAction))
        let redo = symbolButton("arrow.uturn.forward", L("やり直す（⇧⌘Z）", "Redo (⇧⌘Z)"), #selector(redoAction))

        let copyButton = NSButton(title: L("コピー", "Copy"), target: self, action: #selector(copyAction))
        copyButton.toolTip = L("編集後の画像をコピー（⌘C）", "Copy the edited image (⌘C)")
        let saveButton = NSButton(title: L("保存", "Save"), target: self, action: #selector(saveAction))
        saveButton.toolTip = L("編集後の画像を、元のファイルとは別に保存（⌘S）", "Save the edited image as a separate file (⌘S)")
        primaryButton.target = self
        primaryButton.action = #selector(primaryAction)
        primaryButton.keyEquivalent = ""
        primaryButton.bezelStyle = .rounded
        primaryButton.contentTintColor = .controlAccentColor
        for b in [copyButton, saveButton, primaryButton] { b.bezelStyle = .rounded; b.refusesFirstResponder = true }
        dragTile.editor = self
        dragTile.toolTip = L("ドラッグして、ほかのアプリや Finder へ編集後の画像を渡す", "Drag the edited image to another app or the Finder")
        dragTile.setAccessibilityLabel(L("編集後の画像をドラッグ", "Drag the edited image"))

        let colors = NSStackView(views: colorButtons + [colorWell])
        colors.spacing = 5
        let top = NSStackView(views: [toolControl, colors, widthControl, rotateL, rotateR, qrButton, redactButton, undo, redo, NSView()])
        top.spacing = 10
        top.setHuggingPriority(.defaultLow, for: .horizontal)
        let bottom = NSStackView(views: [hintLabel, statusLabel, NSView(), dragTile, copyButton, saveButton, primaryButton])
        bottom.spacing = 8
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.font = .systemFont(ofSize: 11)
        statusLabel.font = .systemFont(ofSize: 11, weight: .medium)
        statusLabel.textColor = .systemOrange
        // 案内や知らせが長くても窓を広げず、末尾を省略する（知らせは読み上げでも伝える）
        for l in [hintLabel, statusLabel] {
            l.lineBreakMode = .byTruncatingTail
            l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }

        canvas.editor = self
        for v in [top, canvas, bottom] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: content.topAnchor, constant: 30),
            top.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            top.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            canvas.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 8),
            canvas.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            bottom.topAnchor.constraint(equalTo: canvas.bottomAnchor, constant: 8),
            bottom.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            bottom.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            bottom.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10),
            dragTile.widthAnchor.constraint(equalToConstant: 36),
            dragTile.heightAnchor.constraint(equalToConstant: 26),
        ])
    }

    static func symbol(_ t: AnnotationTool) -> String {
        switch t {
        case .select: return "cursorarrow"
        case .rectangle: return "rectangle"
        case .ellipse: return "circle"
        case .line: return "line.diagonal"
        case .fill: return "rectangle.fill"
        case .mosaic: return "checkerboard.rectangle"
        case .arrow: return "arrow.up.right"
        case .text: return "textformat"
        case .callout: return "bubble.left"
        case .number: return "1.circle"
        case .pen: return "pencil.tip"
        case .marker: return "highlighter"
        case .spotlight: return "flashlight.on.fill"
        case .crop: return "crop"
        }
    }

    // MARK: - 開く

    /// ClipPeek で撮った画像（サムネイル）を開く
    func openCapture(png: Data, itemID: UUID?, fileURL: URL?) {
        let item = itemID.flatMap { model.history.item(id: $0) }
        if let item, item.hasEditableAnnotations { return openHistoryItem(item, target: nil) }
        open(data: png, origin: .capture(itemID: itemID, fileURL: fileURL), target: nil, document: nil)
    }

    /// 撮影直後に開く（撮影後の動き「注釈エディタを開く」）。fileURL は撮ったままを保存したファイル（保存していなければ nil）。
    /// クリップボードと履歴には、書き出すまで入れない
    func openFreshCapture(png: Data, fileURL: URL?) {
        open(data: png, origin: .freshCapture(fileURL: fileURL), target: nil, document: nil)
    }

    /// 画像タブの項目を開く。注釈を残している項目は、注釈を直せる状態で開く。
    /// anchor は、開いた元のパネルの枠（その画面に開く）
    func openHistoryItem(_ item: ClipItem, target: NSRunningApplication?, from anchor: CGRect? = nil) {
        if let saved = model.savedAnnotation(for: item) {
            open(data: saved.original, origin: .capture(itemID: item.id, fileURL: item.screenshotPath.map(URL.init(fileURLWithPath:))),
                 target: target, document: saved.document, from: anchor)
            return
        }
        if item.kind == .file, let f = item.files?.first, f.isImageFile, FileManager.default.fileExists(atPath: f.effectivePath) {
            return openFile(URL(fileURLWithPath: f.effectivePath), target: target, from: anchor)
        }
        guard let data = model.imageData(for: item) else {
            HUD.shared.show(L("画像を読めませんでした", "Couldn't read the image"))
            return
        }
        // ClipPeek で撮った画像は、履歴の項目を書き換える。それ以外は元を変えない（SPEC 9.2）
        let ownCapture = item.kind == .image && item.sourceBundleID == Bundle.main.bundleIdentifier && item.editedFrom == nil
            && item.isScreenshot && item.annotationsFinalized != true
        let origin: AnnotationOrigin = ownCapture
            ? .capture(itemID: item.id, fileURL: item.screenshotPath.map(URL.init(fileURLWithPath:)))
            : .historyImage(itemID: item.id)
        open(data: data, origin: origin, target: target, document: nil, from: anchor)
    }

    /// Finder やフォルダタブの画像ファイルを開く
    func openFile(_ url: URL, target: NSRunningApplication?, from anchor: CGRect? = nil) {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let fp = AnnotationOrigin.fingerprint(size: (attrs?[.size] as? Int) ?? 0, modified: attrs?[.modificationDate] as? Date)
        let fileOrigin = AnnotationOrigin.file(url, fingerprint: fp)
        let key = fileOrigin.editedFromKey
        // 前に直したことがあれば、その注釈を開き直す
        if let key, let item = model.history.items.first(where: { $0.editedFrom == key }), let saved = model.savedAnnotation(for: item) {
            open(data: saved.original, origin: fileOrigin, target: target, document: saved.document, from: anchor)
            return
        }
        guard let size = attrs?[.size] as? Int, size <= model.settings.maxImageBytes,
              let data = try? Data(contentsOf: url) else {
            HUD.shared.show(L("画像を読めませんでした（大きすぎるか、読めない形式です）", "Couldn't read the image (too large or unsupported format)"))
            return
        }
        open(data: data, origin: fileOrigin, target: target, document: nil, from: anchor)
    }

    private func open(data: Data, origin: AnnotationOrigin, target: NSRunningApplication?, document: AnnotationDocument?, from anchor: CGRect? = nil) {
        guard let image = ImageCodec.decode(data, immediately: true) else {
            HUD.shared.show(L("画像を読めませんでした", "Couldn't read the image"))
            return
        }
        // 書き出していない編集があるときは、破棄してよいか確かめる
        if window.isVisible, isDirty, !confirmDiscard() { return }
        canvas.cancelInteraction()
        endRedaction()
        baseImage = image
        baseData = data
        self.origin = origin
        pasteTarget = target
        let scale = Double(ImageCodec.scale(of: data))
        var d = document ?? AnnotationDocument(baseSize: CGSize(width: image.width, height: image.height), scale: scale)
        d.baseSize = CGSize(width: image.width, height: image.height)
        doc = d
        history = AnnotationHistory()
        // 撮影直後でファイルにも残っていない画像は、何も描いていなくても、閉じる前に知らせる
        let isKept = if case .freshCapture(nil) = origin { false } else { true }
        saveState = AnnotationSaveState(opened: d, isKept: isKept)
        lastOutput = nil
        escArmed = false
        let s = model.settings
        color = s.annotationColor
        strokeWidth = s.annotationWidth
        canvas.select(nil)
        canvas.baseChanged()
        syncControls()
        setStatus("")
        if !window.isVisible { position(from: anchor) }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(canvas)
        NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [
            .announcement: L("注釈エディタを開きました。道具は文字のキー、色は 1 から 5、⌘Return で\(primaryTitle)", "Annotation editor opened. Letter keys choose tools, 1 to 5 choose colors, ⌘Return to \(primaryTitle)"),
            .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
    }

    /// 開いた元のパネルのある画面（なければポインタのある画面）の中央に、画像の大きさに合わせて開く
    private func position(from anchor: CGRect?) {
        guard let vf = NSScreen.visibleFrame(near: anchor) else { return }
        let pts = CGSize(width: doc.size.width / doc.effectiveScale, height: doc.size.height / doc.effectiveScale)
        let w = min(vf.width * 0.9, max(720, pts.width + 40)), h = min(vf.height * 0.9, max(420, pts.height + 130))
        window.setFrame(NSRect(x: vf.midX - w / 2, y: vf.midY - h / 2, width: w, height: h), display: false)
    }

    // MARK: - 編集

    var isDirty: Bool { saveState.isDirty(doc) }

    /// 中身を変える。record が true なら、取り消せるように前の姿を積む
    func change(record: Bool = true, _ body: (inout AnnotationDocument) -> Void) {
        var d = doc
        body(&d)
        guard d != doc else { return }
        if record { history.record(doc) }
        doc = d
        escArmed = false
        setStatus("")
        canvas.needsDisplay = true
    }

    func recordUndo() { history.record(doc) }

    @objc private func undoAction() {
        canvas.cancelInteraction()
        restore(history.undo(current: doc))
    }

    @objc private func redoAction() {
        canvas.cancelInteraction()
        restore(history.redo(current: doc))
    }

    /// 取り消し・やり直しで得た姿に戻す。戻せるものがなければ鳴らす
    private func restore(_ other: AnnotationDocument?) {
        guard let other else { NSSound.beep(); return }
        let turned = other.quarterTurns != doc.quarterTurns
        doc = other
        canvas.select(nil)
        if turned {
            // 隠す候補の位置は前の向きのものなので、閉じる
            endRedaction()
            canvas.baseChanged()
        }
        canvas.needsDisplay = true
    }

    private func deleteSelected() {
        guard let id = canvas.selectedID else { return }
        change { d in d.annotations.removeAll { $0.id == id } }
        canvas.select(nil)
    }

    @objc private func rotateLeft() { rotate(clockwise: false) }
    @objc private func rotateRight() { rotate(clockwise: true) }

    private func rotate(clockwise: Bool) {
        canvas.cancelInteraction()
        endRedaction()
        change { d in d.rotate(clockwise: clockwise) }
        canvas.baseChanged()
    }

    // MARK: - 道具・色・太さ

    private func syncControls() {
        toolControl.selectedSegment = AnnotationTool.allCases.firstIndex(of: tool) ?? 0
        widthControl.selectedSegment = StrokeWidth.allCases.firstIndex(of: strokeWidth) ?? 1
        let current = tool == .fill ? fillColor : color
        for (i, b) in colorButtons.enumerated() {
            let on = AnnotationPalette.colors[i] == current
            b.layer?.borderWidth = on ? 3 : 1
            b.layer?.borderColor = (on ? NSColor.controlAccentColor : NSColor.separatorColor).cgColor
            b.setAccessibilityValue(on ? L("選択中", "Selected") : nil)
        }
        colorWell.color = NSColor(srgbRed: current.r, green: current.g, blue: current.b, alpha: 1)
        updateHint()
    }

    private var primaryTitle: String {
        if let pasteTarget { return L("\(pasteTarget.localizedName ?? "元のアプリ") に貼る", "Paste into \(pasteTarget.localizedName ?? "the original app")") }
        return L("コピーして閉じる", "Copy and Close")
    }

    private func updateHint() {
        primaryButton.title = "⌘Return  " + primaryTitle
        hintLabel.stringValue = L("\(tool.title)（\(tool.key)）　⇧ で 45 度・正方形　Delete で消す　⌘Z 取り消し", "\(tool.localizedTitle) (\(tool.key))   ⇧ for 45° / square   Delete to remove   ⌘Z to undo")
    }

    func setTool(_ t: AnnotationTool) {
        canvas.cancelInteraction()
        tool = t
        if t != .select { canvas.select(nil) }
        syncControls()
    }

    private func setColor(_ c: RGBA) {
        if tool == .fill {
            fillColor = c
        } else {
            color = c
            model.updateSettings { $0.annotationColor = c }
        }
        // 選んでいる注釈の色も変える
        if let id = canvas.selectedID {
            change { d in if let i = d.annotations.firstIndex(where: { $0.id == id }) { d.annotations[i].color = c } }
        }
        syncControls()
    }

    @objc private func toolChanged() {
        setTool(AnnotationTool.allCases[max(0, toolControl.selectedSegment)])
        window.makeFirstResponder(canvas)
    }

    @objc private func colorTapped(_ sender: NSButton) { setColor(AnnotationPalette.colors[sender.tag]) }

    @objc private func colorWellChanged() {
        let c = colorWell.color.usingColorSpace(.sRGB) ?? colorWell.color
        setColor(RGBA(r: Double(c.redComponent), g: Double(c.greenComponent), b: Double(c.blueComponent)))
    }

    @objc private func widthChanged() {
        strokeWidth = StrokeWidth.allCases[max(0, widthControl.selectedSegment)]
        model.updateSettings { $0.annotationWidth = strokeWidth }
        if let id = canvas.selectedID {
            let w = strokeWidth.points * doc.effectiveScale
            let fs = AnnotationGeometry.fontSize(width: strokeWidth, scale: doc.scale)
            change { d in
                guard let i = d.annotations.firstIndex(where: { $0.id == id }) else { return }
                d.annotations[i].width = w
                if d.annotations[i].fontSize != nil { d.annotations[i].fontSize = fs }
            }
        }
        window.makeFirstResponder(canvas)
    }

    // MARK: - キー

    private func handleKey(_ e: NSEvent) -> Bool {
        // 文字を入力している間は、入力欄に任せる
        if canvas.isEditingText { return false }
        let mods = e.modifierFlags.intersection([.command, .control, .option, .shift])
        let code = Int(e.keyCode)
        switch (code, mods) {
        case (kVK_Escape, []):
            escape(); return true
        case (kVK_Delete, []), (kVK_ForwardDelete, []):
            deleteSelected(); return true
        case (kVK_ANSI_Z, [.command]): undoAction(); return true
        case (kVK_ANSI_Z, [.command, .shift]): redoAction(); return true
        case (kVK_ANSI_C, [.command]): copyAction(); return true
        case (kVK_ANSI_S, [.command]): saveAction(); return true
        case (kVK_Return, [.command]), (kVK_ANSI_KeypadEnter, [.command]): primaryAction(); return true
        case (kVK_ANSI_L, [.command]): rotateLeft(); return true
        case (kVK_ANSI_R, [.command]): rotateRight(); return true
        case (kVK_ANSI_W, [.command]): escape(); return true
        default: break
        }
        guard mods.isEmpty, let ch = e.charactersIgnoringModifiers?.lowercased() else { return false }
        if let t = AnnotationTool(rawValue: ch) { setTool(t); return true }
        if let n = Int(ch), (1...5).contains(n) { setColor(AnnotationPalette.colors[n - 1]); return true }
        return false
    }

    /// Esc: 書き出していない編集があるときは、1 回目で知らせ、2 回目で破棄して閉じる（SPEC 9.2）
    private func escape() {
        if canvas.selectedID != nil, tool == .select {
            canvas.select(nil)
            return
        }
        if isDirty, !escArmed {
            escArmed = true
            setStatus(L("保存もコピーもしていない編集があります。もう一度 Esc で破棄して閉じます", "You have edits that haven't been saved or copied. Press Esc again to discard them and close."))
            NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [
                .announcement: statusLabel.stringValue, .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ])
            return
        }
        close()
    }

    /// 知らせを出す。小さい画像を開いた幅の狭い窓でも読めるよう、出している間は道具の案内を隠す
    private func setStatus(_ message: String) {
        statusLabel.stringValue = message
        hintLabel.isHidden = !message.isEmpty
    }

    private func confirmDiscard() -> Bool {
        let a = NSAlert()
        a.messageText = L("注釈エディタに、保存もコピーもしていない編集があります", "The annotation editor has edits that haven't been saved or copied")
        a.informativeText = L("破棄して、新しい画像を開きますか。", "Discard them and open the new image?")
        a.addButton(withTitle: L("破棄して開く", "Discard and Open"))
        a.addButton(withTitle: L("キャンセル", "Cancel"))
        // ほかの確かめる画面と同じく、ClipPeek を前に出してから出す（後ろに隠れたり、Return が効かなかったりしないように）
        NSApp.activate(ignoringOtherApps: true)
        return a.runModal() == .alertFirstButtonReturn
    }

    func close() {
        canvas.cancelInteraction()
        endRedaction()
        window.orderOut(nil)
        baseImage = nil
        baseData = nil
        lastOutput = nil
        canvas.baseChanged()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        escape()
        return false
    }

    // MARK: - 書き出し（SPEC 9.2）

    /// 編集後の画像を作り、9.2 の決まりどおり、履歴とクリップボードに反映する。ファイルには書かない（書くのは ⌘S だけ）
    func commit() -> (png: Data, image: CGImage)? {
        canvas.finishText(commit: true)
        if let lastOutput, !isDirty { return lastOutput }
        if let untouched = commitUntouched() { return untouched }
        guard let base = canvas.currentBase(),
              let out = AnnotationRenderer.render(doc, rotatedBase: base),
              let png = ImageCodec.encode(out, type: .png, dpi: 72 * doc.effectiveScale) else {
            HUD.shared.show(L("編集後の画像を作れませんでした", "Couldn't create the edited image"))
            return nil
        }
        let size = CGSize(width: out.width, height: out.height)
        let docJSON = (try? JSONEncoder().encode(doc)) ?? Data()
        switch origin {
        case .freshCapture(let fileURL):
            // 撮影後の動き「注釈エディタを開く」: ここで初めて、クリップボードと履歴に入れる（SPEC 8.2）
            let itemID = ScreenshotOutput.deliverEdited(out, png: png, fileURL: fileURL)
            if let id = itemID, let baseData {
                // 履歴に入れたのは編集後の画像なので、編集前の画像は撮ったときのデータから残す
                model.replaceImage(itemID: id, png: png, pixelSize: size, original: baseData, document: docJSON, currentIsOriginal: false)
            }
            origin = .capture(itemID: itemID, fileURL: fileURL)
        case .capture(let itemID, _):
            // 入れ替える前の画像（撮ったままの画像と、前回書き出した画像）。クリップボードに残っていれば入れ替える
            var previous: Set<String> = []
            if let baseData { previous.insert(ClipItem.imageHash(baseData)) }
            if let itemID, let item = model.history.itemOrHeld(id: itemID), item.kind == .image { previous.insert(item.contentHash) }
            if let lastOutput { previous.insert(ClipItem.imageHash(lastOutput.png)) }
            if let itemID {
                // 撮った画像を初めて直すときは、今の画像（撮ったまま）を編集前の画像として残す
                model.replaceImage(itemID: itemID, png: png, pixelSize: size, original: baseData, document: docJSON)
            }
            model.replaceClipboardIfShowing(itemID: itemID, previousHashes: previous, png: png)
            model.updateShrunkCopies(of: previous, image: out, png: png, scale: doc.effectiveScale)
        case .historyImage, .file:
            if let key = origin.editedFromKey, let baseData {
                model.upsertEditedImage(key: key, png: png, pixelSize: size, original: baseData, document: docJSON)
            }
        }
        saveState.didExport(doc)
        escArmed = false
        setStatus("")
        lastOutput = (png, out)
        return (png, out)
    }

    /// ClipPeek で撮った画像を、何も編集せずに書き出すとき: 撮ったままの画像を渡し、履歴の項目は置き換えない
    /// （空の注釈や、編集前の画像の写しを作らないため）。当てはまらなければ nil
    private func commitUntouched() -> (png: Data, image: CGImage)? {
        // PNG でない元の画像（ほかのアプリの画像を直した項目など）は、ふつうに書き出して PNG にする
        guard saveState.isUntouched(doc), let baseData, let baseImage, baseData.isPNG else { return nil }
        switch origin {
        case .freshCapture(let fileURL):
            origin = .capture(itemID: ScreenshotOutput.deliverEdited(baseImage, png: baseData, fileURL: fileURL), fileURL: fileURL)
        case .capture:
            break
        case .historyImage, .file:
            return nil
        }
        saveState.didDeliverUntouched(doc)
        escArmed = false
        setStatus("")
        return (baseData, baseImage)
    }

    @objc func copyAction() {
        guard let out = commit() else { return }
        let change = ClipboardMonitor.shared.writeOwnImage(out.png)
        var message = L("編集後の画像をコピーしました", "Copied the edited image"), duration = 1.2
        if case .capture(let itemID, let fileURL) = origin {
            if let itemID { model.noteRecorded(changeCount: change, itemID: itemID) }
            // 塗りつぶした画像もファイルに反映されたと思わないように
            if saveState.isUntouched(doc) {
                message = L("画像をコピーしました", "Copied the image")
            } else if fileURL != nil, !saveState.isSaved(doc) {
                message = L("編集後の画像をコピーしました（ファイルは撮ったままです。⌘S で別に保存）", "Copied the edited image (the file is unchanged; press ⌘S to save a copy)")
                duration = 2
            }
        }
        HUD.shared.show(message, duration: duration)
    }

    @objc func saveAction() {
        guard let out = commit() else { return }
        do {
            switch origin {
            case .capture(let itemID, let fileURL):
                try saveCapture(out, itemID: itemID, fileURL: fileURL)
            case .file(let url, _):
                // フォルダの画像は「元の名前-edited.png」として隣に保存する（上書きしない）
                let dest = try ScreenshotOutput.saveEdited(png: out.png, beside: url)
                HUD.shared.show(L("「\(dest.lastPathComponent)」として保存しました", "Saved as “\(dest.lastPathComponent)”"), duration: 1.5)
            case .historyImage, .freshCapture:
                // ファイルのない画像は、スクリーンショットの保存先に保存する
                let url = try ScreenshotOutput.saveEdited(out.image, png: out.png, scale: doc.effectiveScale)
                HUD.shared.show(L("「\(url.lastPathComponent)」に保存しました", "Saved to “\(url.lastPathComponent)”"), duration: 1.5)
            }
        } catch {
            HUD.shared.show(L("保存できませんでした（\(error.localizedDescription)）", "Couldn't save (\(error.localizedDescription))"), duration: 4)
        }
    }

    /// ClipPeek で撮った画像を保存する。撮ったファイルは変えず、隣に「元の名前-edited.png」を作る（SPEC 9.2）。
    /// 続けて保存したときは、この画面で作ったファイルを更新する
    private func saveCapture(_ out: (png: Data, image: CGImage), itemID: UUID?, fileURL: URL?) throws {
        let fm = FileManager.default
        if saveState.isUntouched(doc), saveState.savedURL == nil, let fileURL, fm.fileExists(atPath: fileURL.path) {
            HUD.shared.show(L("編集していないため、撮ったときの「\(fileURL.lastPathComponent)」のままです", "No edits to save. The original is “\(fileURL.lastPathComponent)”"), duration: 2)
            return
        }
        func folderExists(_ url: URL) -> Bool { fm.fileExists(atPath: url.deletingLastPathComponent().path) }
        do {
            let url: URL
            if let saved = saveState.savedURL, folderExists(saved) {
                try out.png.write(to: saved, options: .atomic)
                url = saved
            } else if let fileURL, folderExists(fileURL) {
                url = try ScreenshotOutput.saveEdited(png: out.png, beside: fileURL)
            } else {
                url = try ScreenshotOutput.saveEdited(out.image, png: out.png, scale: doc.effectiveScale)
            }
            saveState.didSave(doc, to: url)
            HUD.shared.show(L("「\(url.lastPathComponent)」に保存しました", "Saved to “\(url.lastPathComponent)”"), duration: 1.5)
        } catch {
            saveState.saveFailed(isInHistory: itemID.flatMap(model.history.item(id:)) != nil)
            throw error
        }
    }

    /// ⌘Return: パネルから開いたときは、パネルを開く前のアプリに貼って閉じる。それ以外はコピーして閉じる
    @objc func primaryAction() {
        guard let out = commit() else { return }
        if let target = pasteTarget {
            close()
            PasteService.shared.paste(target: target, after: .restorePrevious) { ItemWriter.writeImage(out.png, to: $0) }
        } else {
            copyAction()
            close()
        }
    }

    /// ドラッグで渡す画像（書き出しと同じく、9.2 の決まりを当てる）
    func dragImageData() -> Data? { commit()?.png }

    // MARK: - 隠す候補を探す（SPEC 9.1）

    /// 写っている文字からメールアドレスなどを探し、候補として枠で示す。勝手には隠さず、選んだものだけを塗りつぶす
    @objc private func findRedactions() {
        guard let base = canvas.currentBase() else { return }
        endRedaction()
        redactButton.isEnabled = false
        let turns = doc.quarterTurns, image = baseImage
        RedactionFinder.findAsync(base) { [weak self] found in
            guard let self else { return }
            self.redactButton.isEnabled = true
            // 探している間に別の画像を開いたり回したりしたら、位置が合わないので捨てる
            guard self.window.isVisible, self.baseImage === image, self.doc.quarterTurns == turns else { return }
            self.showRedactionCandidates(found)
        }
    }

    private func showRedactionCandidates(_ found: [RedactionFinder.Candidate]) {
        guard !found.isEmpty else {
            let a = NSAlert()
            a.messageText = L("隠す候補は見つかりませんでした", "Nothing to hide was found")
            a.informativeText = L("メールアドレス、電話番号、URL、カード番号、IP アドレス、郵便番号の形の文字を探します。ほかの部分は、塗りつぶし（F）やモザイク（M）で隠してください。", "Looks for text shaped like email addresses, phone numbers, URLs, card numbers, IP addresses, and postal codes. Hide anything else with Fill (F) or Mosaic (M).")
            a.addButton(withTitle: "OK")
            a.beginSheetModal(for: window) { [weak self] _ in self?.window.makeFirstResponder(self?.canvas) }
            return
        }
        canvas.redactionCandidates = found.map { ($0.rect, true) }
        let title = NSTextField(labelWithString: L("隠す候補（\(found.count) 件）", "Things to hide (\(found.count))"))
        title.font = .boldSystemFont(ofSize: 13)
        let note = NSTextField(wrappingLabelWithString: L("確かめて、隠すものだけにチェックを付けてください。", "Review the list and check only the items to hide."))
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        redactionChecks = found.enumerated().map { i, c in
            let text = c.text.count > 40 ? String(c.text.prefix(40)) + "…" : c.text
            let b = NSButton(checkboxWithTitle: "\(i + 1). \(T(c.kind.rawValue))　\(text)", target: self, action: #selector(redactionCheckChanged(_:)))
            b.state = .on
            b.tag = i
            return b
        }
        let list = NSStackView(views: redactionChecks)
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 4
        let scroll = NSScrollView()
        scroll.documentView = list
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        list.translatesAutoresizingMaskIntoConstraints = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let hide = NSButton(title: L("隠す", "Hide"), target: self, action: #selector(applyRedaction))
        hide.keyEquivalent = "\r"
        let cancel = NSButton(title: L("やめる", "Cancel"), target: self, action: #selector(cancelRedaction))
        cancel.keyEquivalent = "\u{1b}"
        let buttons = NSStackView(views: [NSView(), cancel, hide])
        let stack = NSStackView(views: [title, note, scroll, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        let listHeight = min(CGFloat(found.count) * 22, 260)
        NSLayoutConstraint.activate([
            scroll.widthAnchor.constraint(equalToConstant: 340),
            scroll.heightAnchor.constraint(equalToConstant: listHeight),
            list.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            list.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            buttons.widthAnchor.constraint(equalTo: scroll.widthAnchor),
        ])
        let vc = NSViewController()
        vc.view = stack
        let pop = NSPopover()
        pop.contentViewController = vc
        pop.behavior = .applicationDefined
        redactionPopover = pop
        pop.show(relativeTo: redactButton.bounds, of: redactButton, preferredEdge: .maxY)
        NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [
            .announcement: L("隠す候補が \(found.count) 件見つかりました。チェックを付けたものを隠します。", "Found \(found.count) \(found.count == 1 ? "item" : "items") to hide. Checked items will be hidden."),
            .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
    }

    @objc private func redactionCheckChanged(_ sender: NSButton) {
        guard canvas.redactionCandidates.indices.contains(sender.tag) else { return }
        canvas.redactionCandidates[sender.tag].on = sender.state == .on
    }

    /// 選んだ候補を塗りつぶしの注釈にする（あとから動かしたり、⌘Z で取り消したりできる）
    @objc private func applyRedaction() {
        let chosen = canvas.redactionCandidates.filter(\.on).map(\.rect)
        let width = strokeWidth.points * doc.effectiveScale
        let color = fillColor
        endRedaction()
        guard !chosen.isEmpty else { return }
        change { d in
            for r in chosen {
                d.annotations.append(Annotation(tool: .fill, points: [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY)],
                                                color: color, width: width))
            }
        }
        HUD.shared.show(L("\(chosen.count) か所を塗りつぶしました（⌘Z で取り消せます）", "Filled \(chosen.count) \(chosen.count == 1 ? "area" : "areas") (⌘Z to undo)"))
    }

    @objc private func cancelRedaction() { endRedaction() }

    private func endRedaction() {
        redactionPopover?.close()
        redactionPopover = nil
        redactionChecks = []
        canvas.redactionCandidates = []
        if window.isVisible { window.makeFirstResponder(canvas) }
    }

    // MARK: - QR コード（SPEC 9.1）

    @objc private func readQRCode() {
        guard let base = canvas.currentBase() else { return }
        qrButton.isEnabled = false
        let image = baseImage
        BarcodeReader.readQRAsync(base) { [weak self] result in
            guard let self else { return }
            self.qrButton.isEnabled = true
            // 読んでいる間に窓を閉じたり別の画像を開いたりしたら、前の画像の結果なので捨てる
            guard self.window.isVisible, self.baseImage === image else { return }
            switch result {
            case .success(let found): self.showQR(found)
            case .failure(let error):
                NSLog("ClipPeek: QR コードの読み取りに失敗 \(error)")
                HUD.shared.show(L("QR コードを読み取れませんでした（\(error.localizedDescription)）", "Couldn't read QR codes (\(error.localizedDescription))"), duration: 4)
            }
        }
    }

    private func showQR(_ found: [String]) {
        let a = NSAlert()
        if found.isEmpty {
            a.messageText = L("QR コードは見つかりませんでした", "No QR code found")
            a.addButton(withTitle: "OK")
        } else {
            a.messageText = found.count == 1 ? L("QR コードの内容", "QR Code Contents") : L("QR コードの内容（\(found.count) 個）", "QR Code Contents (\(found.count))")
            // URL でも自動では開かない。内容を確かめてから使ってもらう
            a.informativeText = found.joined(separator: "\n\n") + L("\n\nURL でも自動では開きません。", "\n\nURLs are not opened automatically.")
            a.addButton(withTitle: L("コピー", "Copy"))
            a.addButton(withTitle: L("閉じる", "Close")).keyEquivalent = "\u{1b}"
        }
        a.beginSheetModal(for: window) { [weak self] resp in
            if !found.isEmpty, resp == .alertFirstButtonReturn, let self {
                let text = found.joined(separator: "\n")
                self.model.copyAndRecord(text)
                HUD.shared.show(L("QR コードの内容をコピーしました", "Copied the QR code contents"), duration: 1.2)
            }
            self?.window.makeFirstResponder(self?.canvas)
        }
    }
}

/// 編集後の画像をドラッグで渡す小さな札
final class AnnotationDragTile: NSView, NSDraggingSource {
    weak var editor: AnnotationEditorController?
    private var down: NSPoint?

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlBackgroundColor.setFill()
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5)
        path.fill()
        NSColor.separatorColor.setStroke()
        path.stroke()
        if let img = NSImage(systemSymbolName: "photo.on.rectangle", accessibilityDescription: nil) {
            let s = NSSize(width: 18, height: 15)
            img.draw(in: NSRect(x: bounds.midX - s.width / 2, y: bounds.midY - s.height / 2, width: s.width, height: s.height))
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { down = event.locationInWindow }

    override func mouseDragged(with event: NSEvent) {
        guard let d = down, hypot(event.locationInWindow.x - d.x, event.locationInWindow.y - d.y) > 3,
              let png = editor?.dragImageData() else { return }
        down = nil
        let item = NSPasteboardItem()
        item.setData(png, forType: .png)
        let drag = NSDraggingItem(pasteboardWriter: item)
        drag.setDraggingFrame(bounds, contents: NSImage(data: png))
        beginDraggingSession(with: [drag], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
}
