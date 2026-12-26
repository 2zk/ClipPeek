import AppKit
import ClipPeekCore

/// 注釈を描き込む面（SPEC 9.1）。画像をウィンドウに収めて表示し、マウスで注釈を書き込む
final class AnnotationCanvas: NSView, NSTextFieldDelegate {
    weak var editor: AnnotationEditorController?

    /// 回転した後の元の画像（回すたびに作り直す）
    private var rotatedBase: CGImage?
    private var rotatedTurns = -1

    /// 書いている途中の注釈
    private var draft: Annotation?
    private var dragStart: CGPoint?
    /// 選択・移動の道具で選んでいる注釈
    private(set) var selectedID: UUID?
    private enum DragMode { case none, create, move(CGPoint), handle(Int) }
    private var dragMode = DragMode.none
    private var recordedForDrag = false

    /// 文字を入れている途中
    private var textField: NSTextField?
    /// 隠す候補（画像の px、左上原点）。on は「隠す」を選んでいるもの（SPEC 9.1）
    var redactionCandidates: [(rect: CGRect, on: Bool)] = [] { didSet { needsDisplay = true } }
    private var editingID: UUID?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var doc: AnnotationDocument { editor?.doc ?? AnnotationDocument(baseSize: .zero) }

    // MARK: 座標

    /// 画像を表示する倍率と位置。画像の 1 px を、見た目のポイントより大きくはしない
    private var layout: (scale: CGFloat, origin: CGPoint) {
        let size = doc.size
        guard size.width > 0, size.height > 0 else { return (1, .zero) }
        let pad: CGFloat = 12
        let avail = CGSize(width: max(1, bounds.width - pad * 2), height: max(1, bounds.height - pad * 2))
        let s = min(avail.width / size.width, avail.height / size.height, 1 / doc.effectiveScale)
        let origin = CGPoint(x: (bounds.width - size.width * s) / 2, y: (bounds.height - size.height * s) / 2)
        return (s, origin)
    }

    func toImage(_ p: CGPoint) -> CGPoint {
        let l = layout
        return CGPoint(x: (p.x - l.origin.x) / l.scale, y: (p.y - l.origin.y) / l.scale)
    }

    func toView(_ p: CGPoint) -> CGPoint {
        let l = layout
        return CGPoint(x: p.x * l.scale + l.origin.x, y: p.y * l.scale + l.origin.y)
    }

    private func clampToImage(_ p: CGPoint) -> CGPoint {
        let s = doc.size
        return CGPoint(x: min(max(0, p.x), s.width), y: min(max(0, p.y), s.height))
    }

    // MARK: 描画

    func baseChanged() {
        rotatedTurns = -1
        // 回した画像も手放す（閉じた後も元の大きさの画像がメモリに残らないように。
        // また、別の画像を開いた直後に、前の画像で書き出したり読み取ったりしないように）
        rotatedBase = nil
        needsDisplay = true
    }

    /// 今の向きに回した元の画像。書き出しや読み取りにも、描いているものと同じ画像を使う
    func currentBase() -> CGImage? {
        guard let editor, let base = editor.baseImage else { return nil }
        if rotatedTurns != doc.quarterTurns || rotatedBase == nil {
            rotatedBase = AnnotationRenderer.rotated(base, turns: doc.quarterTurns)
            rotatedTurns = doc.quarterTurns
        }
        return rotatedBase
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.underPageBackgroundColor.setFill()
        bounds.fill()
        guard let ctx = NSGraphicsContext.current?.cgContext, let base = currentBase() else { return }
        let l = layout
        let size = doc.size
        ctx.saveGState()
        ctx.translateBy(x: l.origin.x, y: l.origin.y)
        ctx.scaleBy(x: l.scale, y: l.scale)
        // 画像の影
        ctx.setShadow(offset: CGSize(width: 0, height: 2 / l.scale), blur: 8 / l.scale, color: NSColor.black.withAlphaComponent(0.3).cgColor)
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(CGRect(origin: .zero, size: size))
        ctx.setShadow(offset: .zero, blur: 0)
        ctx.clip(to: CGRect(origin: .zero, size: size))
        var scene = doc
        if let draft, draft.tool == .crop { scene.crop = draft.rect }
        AnnotationRenderer.drawScene(scene, base: base, in: ctx, skip: editingID, extra: draft?.tool == .crop ? nil : draft)
        // 切り抜く範囲: 外を暗くして枠を出す（書き出すときに切り抜く）
        if let crop = scene.crop, crop.width >= 1, crop.height >= 1 {
            let path = CGMutablePath()
            path.addRect(CGRect(origin: .zero, size: size))
            path.addRect(crop)
            ctx.addPath(path)
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.5).cgColor)
            ctx.fillPath(using: .evenOdd)
            ctx.setStrokeColor(NSColor.white.cgColor)
            ctx.setLineWidth(1.5 / l.scale)
            ctx.setLineDash(phase: 0, lengths: [6 / l.scale, 4 / l.scale])
            ctx.stroke(crop)
            ctx.setLineDash(phase: 0, lengths: [])
        }
        // 隠す候補: 番号付きの点線の枠。選んでいるものは中を薄く塗る
        for (i, c) in redactionCandidates.enumerated() {
            let color = c.on ? NSColor.systemRed : NSColor.systemGray
            if c.on {
                ctx.setFillColor(color.withAlphaComponent(0.25).cgColor)
                ctx.fill(c.rect)
            }
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(2 / l.scale)
            ctx.setLineDash(phase: 0, lengths: [5 / l.scale, 3 / l.scale])
            ctx.stroke(c.rect)
            ctx.setLineDash(phase: 0, lengths: [])
            let label = "\(i + 1)" as NSString
            let font = NSFont.boldSystemFont(ofSize: 11 / l.scale)
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
            let ts = label.size(withAttributes: attrs)
            let tag = CGRect(x: c.rect.minX, y: c.rect.minY - ts.height - 2 / l.scale, width: ts.width + 6 / l.scale, height: ts.height + 2 / l.scale)
            ctx.setFillColor(color.cgColor)
            ctx.fill(tag)
            NSGraphicsContext.saveGraphicsState()
            label.draw(at: CGPoint(x: tag.minX + 3 / l.scale, y: tag.minY + 1 / l.scale), withAttributes: attrs)
            NSGraphicsContext.restoreGraphicsState()
        }
        // 選んでいる注釈の枠と、大きさを変える取っ手
        if let id = selectedID, let a = doc.annotations.first(where: { $0.id == id }) {
            let frame = selectionFrame(a).insetBy(dx: -4 / l.scale, dy: -4 / l.scale)
            ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
            ctx.setLineWidth(1.5 / l.scale)
            ctx.setLineDash(phase: 0, lengths: [5 / l.scale, 3 / l.scale])
            ctx.stroke(frame)
            ctx.setLineDash(phase: 0, lengths: [])
            for h in handles(a) {
                let r = 5 / l.scale
                let box = CGRect(x: h.x - r, y: h.y - r, width: r * 2, height: r * 2)
                ctx.setFillColor(NSColor.white.cgColor)
                ctx.fillEllipse(in: box)
                ctx.strokeEllipse(in: box)
            }
        }
        ctx.restoreGState()
    }

    private func selectionFrame(_ a: Annotation) -> CGRect {
        if let b = AnnotationRenderer.bounds(a) { return b }
        let xs = a.points.map(\.x), ys = a.points.map(\.y)
        guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { return .zero }
        let pad = CGFloat(a.width) / 2
        return CGRect(x: minX - pad, y: minY - pad, width: maxX - minX + pad * 2, height: maxY - minY + pad * 2)
    }

    /// 取っ手: 範囲と線の道具は始点と終点
    private func handles(_ a: Annotation) -> [CGPoint] {
        guard (a.tool.isBoxLike || a.tool.isSegment), a.points.count >= 2 else { return [] }
        return [a.points[0], a.points[a.points.count - 1]]
    }

    // MARK: 当たり判定

    private func hit(at p: CGPoint) -> Annotation? {
        let tol = 6 / layout.scale
        return doc.annotations.reversed().first { a in
            AnnotationGeometry.hits(a, at: p, tolerance: tol, bounds: AnnotationRenderer.bounds(a))
        }
    }

    func select(_ id: UUID?) {
        selectedID = id
        needsDisplay = true
    }

    // MARK: マウス

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if textField != nil { finishText(commit: true) }
        guard let editor else { return }
        let vp = convert(event.locationInWindow, from: nil)
        let p = toImage(vp)
        recordedForDrag = false
        let tool = editor.tool

        // 選択・移動（ほかの道具でも、選んでいる注釈の取っ手は動かせる）
        if let id = selectedID, let a = doc.annotations.first(where: { $0.id == id }) {
            let tol = 8 / layout.scale
            if let i = handles(a).firstIndex(where: { hypot($0.x - p.x, $0.y - p.y) <= tol }) {
                dragMode = .handle(i == 0 ? 0 : a.points.count - 1)
                return
            }
        }
        if tool == .select {
            if let a = hit(at: p) {
                select(a.id)
                if event.clickCount >= 2, a.tool == .text || a.tool == .callout { return beginText(editing: a) }
                dragMode = .move(p)
            } else {
                select(nil)
                dragMode = .none
            }
            return
        }
        select(nil)
        let start = clampToImage(p)
        dragStart = start
        dragMode = .create
        let color = tool == .fill ? editor.fillColor : editor.color
        let width = editor.strokeWidth.points * doc.effectiveScale
        switch tool {
        case .number:
            editor.change { d in
                d.annotations.append(Annotation(tool: .number, points: [start], color: color, width: width, number: d.nextNumber,
                                                fontSize: AnnotationGeometry.fontSize(width: editor.strokeWidth, scale: d.scale)))
            }
            dragMode = .none
        case .text:
            dragMode = .none
            let a = Annotation(tool: .text, points: [start], color: color, width: width, text: "",
                               fontSize: AnnotationGeometry.fontSize(width: editor.strokeWidth, scale: doc.scale))
            beginText(new: a)
        default:
            draft = Annotation(tool: tool, points: [start, start], color: color, width: width,
                               fontSize: AnnotationGeometry.fontSize(width: editor.strokeWidth, scale: doc.scale))
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let editor else { return }
        let p = clampToImage(toImage(convert(event.locationInWindow, from: nil)))
        switch dragMode {
        case .create:
            guard var d = draft else { return }
            if d.tool.isFreehand {
                d.points.append(p)
            } else if event.modifierFlags.contains(.shift), let s = dragStart {
                d.points = [s, constrained(from: s, to: p, tool: d.tool)]
            } else {
                d.points[d.points.count - 1] = p
            }
            draft = d
        case .move(let last):
            guard let id = selectedID else { return }
            if !recordedForDrag { editor.recordUndo(); recordedForDrag = true }
            let delta = CGVector(dx: p.x - last.x, dy: p.y - last.y)
            editor.change(record: false) { d in
                if let i = d.annotations.firstIndex(where: { $0.id == id }) { d.annotations[i].translate(by: delta) }
            }
            dragMode = .move(p)
        case .handle(let index):
            guard let id = selectedID else { return }
            if !recordedForDrag { editor.recordUndo(); recordedForDrag = true }
            editor.change(record: false) { d in
                if let i = d.annotations.firstIndex(where: { $0.id == id }), d.annotations[i].points.indices.contains(index) {
                    d.annotations[i].points[index] = p
                }
            }
        case .none:
            break
        }
        needsDisplay = true
    }

    /// ⇧ を押しながら: 線は 45 度ごと、範囲は正方形・正円にする
    private func constrained(from s: CGPoint, to p: CGPoint, tool: AnnotationTool) -> CGPoint {
        clampToImage(AnnotationGeometry.constrained(from: s, to: p, tool: tool))
    }

    override func mouseUp(with event: NSEvent) {
        defer { dragMode = .none; dragStart = nil }
        guard let editor, case .create = dragMode, let d = draft else { return }
        draft = nil
        let minSize = 3 / layout.scale
        if d.tool == .crop {
            // 小さすぎる範囲（クリックだけ）は、切り抜きを外す
            editor.change { doc in doc.crop = (d.rect.width >= minSize * 2 && d.rect.height >= minSize * 2) ? d.rect.integral : nil }
            return
        }
        let big = AnnotationGeometry.isLargeEnough(d, minSize: minSize)
        guard big || d.tool == .callout else { needsDisplay = true; return }
        if d.tool == .callout {
            // 吹き出し: ドラッグの始点が指す先、終点に文字の箱を置く。文字を入れてから確定する
            var a = d
            if !big { a.points[1] = CGPoint(x: a.points[0].x + 30 * CGFloat(doc.scale), y: a.points[0].y - 30 * CGFloat(doc.scale)) }
            a.text = ""
            return beginText(new: a)
        }
        editor.change { doc in doc.annotations.append(d) }
        if d.tool != .pen && d.tool != .marker { select(d.id) }
    }

    // MARK: 文字の入力

    private var pendingNew: Annotation?

    private func beginText(new a: Annotation) {
        pendingNew = a
        editingID = nil
        showField(for: a, initial: "")
    }

    private func beginText(editing a: Annotation) {
        pendingNew = nil
        editingID = a.id
        showField(for: a, initial: a.text ?? "")
        needsDisplay = true
    }

    private func showField(for a: Annotation, initial: String) {
        let l = layout
        let fontSize = AnnotationRenderer.fontSize(a) * l.scale
        let origin: CGPoint
        if a.tool == .callout {
            let box = AnnotationRenderer.calloutBox(a)
            let pad = AnnotationRenderer.calloutPadding(a)
            origin = toView(CGPoint(x: box.minX + pad, y: box.minY + pad))
        } else {
            origin = toView(a.points.first ?? .zero)
        }
        let field = NSTextField(frame: NSRect(x: origin.x - 2, y: origin.y - 2, width: max(160, bounds.maxX - origin.x - 16), height: fontSize * 1.5))
        field.stringValue = initial
        field.font = .systemFont(ofSize: max(9, fontSize), weight: .bold)
        field.textColor = a.tool == .callout ? .black : NSColor(srgbRed: a.color.r, green: a.color.g, blue: a.color.b, alpha: 1)
        field.backgroundColor = NSColor.white.withAlphaComponent(0.85)
        field.drawsBackground = true
        field.isBordered = true
        field.focusRingType = .default
        field.placeholderString = L("文字を入力（Return で確定、Esc でやめる）", "Enter text (Return to confirm, Esc to cancel)")
        field.delegate = self
        field.setAccessibilityLabel(a.tool == .callout ? L("吹き出しの文字", "Callout text") : L("書き込む文字", "Text"))
        addSubview(field)
        textField = field
        window?.makeFirstResponder(field)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.insertNewline(_:)) { finishText(commit: true); return true }
        if sel == #selector(NSResponder.cancelOperation(_:)) { finishText(commit: false); return true }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        if textField != nil { finishText(commit: true) }
    }

    func finishText(commit: Bool) {
        guard let field = textField else { return }
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        textField = nil
        field.delegate = nil
        field.removeFromSuperview()
        defer {
            pendingNew = nil
            editingID = nil
            window?.makeFirstResponder(self)
            needsDisplay = true
        }
        guard commit, let editor else { return }
        if var a = pendingNew {
            guard !text.isEmpty else { return }
            a.text = text
            editor.change { d in d.annotations.append(a) }
            select(a.id)
        } else if let id = editingID {
            editor.change { d in
                guard let i = d.annotations.firstIndex(where: { $0.id == id }) else { return }
                if text.isEmpty { d.annotations.remove(at: i) } else { d.annotations[i].text = text }
            }
        }
    }

    var isEditingText: Bool { textField != nil }

    func cancelInteraction() {
        if textField != nil { finishText(commit: false) }
        draft = nil
        dragMode = .none
    }
}
