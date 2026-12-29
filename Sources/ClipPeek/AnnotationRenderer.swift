import AppKit
import ClipPeekCore

/// 注釈を描く（SPEC 9 章）。画面の表示と書き出しで同じ描き方を使う。
/// 座標は画像の px で、左上が原点（上下を反転した CGContext に描く）
enum AnnotationRenderer {
    static func makeContext(_ w: Int, _ h: Int) -> CGContext? {
        ImageCodec.bitmapContext(width: w, height: h)
    }

    /// 元の画像を右回りに turns × 90 度回す
    static func rotated(_ image: CGImage, turns: Int) -> CGImage {
        let t = ((turns % 4) + 4) % 4
        guard t != 0 else { return image }
        let w = image.width, h = image.height
        let (nw, nh) = t % 2 == 0 ? (w, h) : (h, w)
        guard let ctx = makeContext(nw, nh) else { return image }
        ctx.translateBy(x: CGFloat(nw) / 2, y: CGFloat(nh) / 2)
        // CGContext は上が正なので、右回りは負の角度
        ctx.rotate(by: -CGFloat(t) * .pi / 2)
        ctx.draw(image, in: CGRect(x: -CGFloat(w) / 2, y: -CGFloat(h) / 2, width: CGFloat(w), height: CGFloat(h)))
        return ctx.makeImage() ?? image
    }

    /// 書き出す画像（切り抜きまで当てたもの）
    static func render(_ doc: AnnotationDocument, rotatedBase: CGImage) -> CGImage? {
        let size = doc.size
        guard let ctx = makeContext(Int(size.width), Int(size.height)) else { return nil }
        ctx.translateBy(x: 0, y: size.height)
        ctx.scaleBy(x: 1, y: -1)
        drawScene(doc, base: rotatedBase, in: ctx)
        guard let full = ctx.makeImage() else { return nil }
        let out = doc.outputRect
        return out.size == size ? full : full.cropping(to: out)
    }

    /// 元の画像と注釈を描く。ctx は左上原点。skip の注釈は描かない（文字を入力している最中など）
    static func drawScene(_ doc: AnnotationDocument, base: CGImage, in ctx: CGContext, skip: UUID? = nil, extra: Annotation? = nil) {
        let size = doc.size
        drawImage(base, in: CGRect(origin: .zero, size: size), ctx: ctx)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        var all = doc.annotations.filter { $0.id != skip }
        if let extra { all.append(extra) }
        let lastMosaic = all.lastIndex { $0.tool == .mosaic }
        let source = lastMosaic == nil ? nil : MosaicSource(all, size: size, base: base)
        for (i, a) in all.enumerated() where a.tool != .spotlight && a.tool != .crop {
            if a.tool == .mosaic {
                drawMosaic(a.rect, doc: doc, source: source, ctx: ctx)
            } else {
                draw(a, doc: doc, ctx: ctx)
                if let lastMosaic, i < lastMosaic { source?.paint { draw(a, doc: doc, ctx: $0) } }
            }
        }
        // スポットライト: 選んだ範囲の外側を暗くする
        let spots = all.filter { $0.tool == .spotlight && $0.rect.width > 0 && $0.rect.height > 0 }
        if !spots.isEmpty {
            let path = CGMutablePath()
            path.addRect(CGRect(origin: .zero, size: size))
            for s in spots { path.addRoundedRect(in: s.rect, cornerWidth: min(12, s.rect.width / 2), cornerHeight: min(12, s.rect.height / 2)) }
            ctx.addPath(path)
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.55).cgColor)
            ctx.fillPath(using: .evenOdd)
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    /// 上下を反転した ctx に、画像を正しい向きで描く
    static func drawImage(_ image: CGImage, in rect: CGRect, ctx: CGContext, interpolation: CGInterpolationQuality = .high) {
        ctx.saveGState()
        ctx.interpolationQuality = interpolation
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(origin: .zero, size: rect.size))
        ctx.restoreGState()
    }

    static func cgColor(_ c: RGBA, alpha: Double? = nil) -> CGColor {
        CGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: alpha ?? c.a)
    }

    private static func draw(_ a: Annotation, doc: AnnotationDocument, ctx: CGContext) {
        let w = CGFloat(a.width)
        let color = cgColor(a.color)
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        switch a.tool {
        case .rectangle:
            ctx.setStrokeColor(color)
            ctx.setLineWidth(w)
            ctx.stroke(a.rect)
        case .ellipse:
            ctx.setStrokeColor(color)
            ctx.setLineWidth(w)
            ctx.strokeEllipse(in: a.rect)
        case .fill:
            // 元の内容が透けないよう、不透明で塗る
            ctx.setFillColor(cgColor(a.color, alpha: 1))
            ctx.fill(a.rect)
        case .line, .arrow:
            guard a.points.count >= 2 else { return }
            let p0 = a.points[0], p1 = a.points[a.points.count - 1]
            ctx.setStrokeColor(color)
            ctx.setFillColor(color)
            ctx.setLineWidth(w)
            if a.tool == .arrow, hypot(p1.x - p0.x, p1.y - p0.y) > w * 2 {
                let (h1, h2) = AnnotationGeometry.arrowHead(from: p0, to: p1, width: w)
                // 線は矢じりの根元までにして、先が太らないようにする
                let base = CGPoint(x: (h1.x + h2.x) / 2, y: (h1.y + h2.y) / 2)
                ctx.move(to: p0)
                ctx.addLine(to: base)
                ctx.strokePath()
                ctx.move(to: p1)
                ctx.addLine(to: h1)
                ctx.addLine(to: h2)
                ctx.closePath()
                ctx.fillPath()
            } else {
                ctx.move(to: p0)
                ctx.addLine(to: p1)
                ctx.strokePath()
            }
        case .pen, .marker:
            guard let first = a.points.first else { return }
            if a.tool == .marker {
                ctx.setBlendMode(.multiply)
                ctx.setStrokeColor(cgColor(a.color, alpha: 0.4))
                ctx.setLineWidth(max(w * 3, 12 * CGFloat(doc.scale)))
                ctx.setLineCap(.square)
            } else {
                ctx.setStrokeColor(color)
                ctx.setLineWidth(w)
            }
            ctx.move(to: first)
            if a.points.count == 1 { ctx.addLine(to: first) }
            for p in a.points.dropFirst() { ctx.addLine(to: p) }
            ctx.strokePath()
        case .text:
            guard let text = a.text, let origin = a.points.first else { return }
            // 縁取りを先に、文字を後に描く。1 回で描くと縁取りが上に来て、線の重なる字（e や a）の内側にも縁が出る
            textString(text, a, outline: true).draw(at: origin)
            textString(text, a).draw(at: origin)
        case .number:
            guard let center = a.points.first, let n = a.number else { return }
            let r = numberRadius(a)
            ctx.setFillColor(color)
            ctx.fillEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
            ctx.setStrokeColor(NSColor.white.cgColor)
            ctx.setLineWidth(max(1.5, r * 0.12))
            ctx.strokeEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
            let s = NSAttributedString(string: "\(n)", attributes: [
                .font: NSFont.systemFont(ofSize: r * 1.1, weight: .bold), .foregroundColor: NSColor.white,
            ])
            let size = s.size()
            s.draw(at: CGPoint(x: center.x - size.width / 2, y: center.y - size.height / 2))
        case .callout:
            guard a.points.count >= 2 else { return }
            let box = calloutBox(a)
            let tip = a.points[0]
            let fill = NSColor.white.cgColor
            ctx.setLineWidth(max(2, w / 2))
            ctx.setStrokeColor(color)
            ctx.setFillColor(fill)
            // しっぽ（指す先へ向かう三角）を先に描き、箱で根元を隠す
            if !box.contains(tip) {
                let c = CGPoint(x: box.midX, y: box.midY)
                let ang = atan2(tip.y - c.y, tip.x - c.x) + .pi / 2
                let half = min(box.width, box.height) * 0.28
                ctx.move(to: tip)
                ctx.addLine(to: CGPoint(x: c.x + cos(ang) * half, y: c.y + sin(ang) * half))
                ctx.addLine(to: CGPoint(x: c.x - cos(ang) * half, y: c.y - sin(ang) * half))
                ctx.closePath()
                ctx.drawPath(using: .fillStroke)
            }
            let path = CGPath(roundedRect: box, cornerWidth: 8 * CGFloat(doc.scale), cornerHeight: 8 * CGFloat(doc.scale), transform: nil)
            ctx.addPath(path)
            ctx.drawPath(using: .fillStroke)
            if let text = a.text {
                let pad = calloutPadding(a)
                calloutString(text, a).draw(at: CGPoint(x: box.minX + pad, y: box.minY + pad))
            }
        case .mosaic, .spotlight, .crop, .select:
            break
        }
    }

    /// モザイクのマスを作るための絵。元の画像に、そのモザイクより下の注釈を重ねたもの。
    /// 元の画像だけから作ると、塗りつぶしの上にモザイクを重ねたときに、隠した内容のマスが出てしまう（SPEC 9.2）。
    /// 画面に描くときの ctx からは絵を取り出せないので、モザイクのある範囲だけを別に描いておく
    private struct MosaicSource {
        let area: CGRect
        let ctx: CGContext

        init?(_ annotations: [Annotation], size: CGSize, base: CGImage) {
            let rects = annotations.filter { $0.tool == .mosaic }.map { mosaicRect($0.rect, size: size) }.filter { !$0.isEmpty }
            guard let first = rects.first else { return nil }
            area = rects.dropFirst().reduce(first) { $0.union($1) }
            guard let ctx = makeContext(Int(area.width), Int(area.height)) else { return nil }
            self.ctx = ctx
            ctx.translateBy(x: 0, y: area.height)
            ctx.scaleBy(x: 1, y: -1)
            ctx.translateBy(x: -area.minX, y: -area.minY)
            drawImage(base, in: CGRect(origin: .zero, size: size), ctx: ctx, interpolation: .none)
        }

        func paint(_ body: (CGContext) -> Void) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
            body(ctx)
            NSGraphicsContext.restoreGraphicsState()
        }

        func piece(_ r: CGRect) -> CGImage? { ctx.makeImage()?.cropping(to: r.offsetBy(dx: -area.minX, dy: -area.minY)) }
    }

    private static func mosaicRect(_ rect: CGRect, size: CGSize) -> CGRect {
        let r = rect.integral.intersection(CGRect(origin: .zero, size: size))
        return r.width >= 1 && r.height >= 1 ? r : .zero
    }

    /// モザイク: 下に見えている絵を粗いマスにして塗る（細かいモザイクやぼかしは使わない。SPEC 9.2）
    private static func drawMosaic(_ rect: CGRect, doc: AnnotationDocument, source: MosaicSource?, ctx: CGContext) {
        let r = mosaicRect(rect, size: doc.size)
        guard !r.isEmpty else { return }
        let block = CGFloat(AnnotationGeometry.mosaicBlock(for: r, scale: doc.scale))
        let cols = max(1, Int((r.width / block).rounded(.up))), rows = max(1, Int((r.height / block).rounded(.up)))
        guard let source, let piece = source.piece(r), let small = makeContext(cols, rows) else { return cover(r, ctx: ctx) }
        small.interpolationQuality = .medium
        small.draw(piece, in: CGRect(x: 0, y: 0, width: cols, height: rows))
        guard let tiles = small.makeImage() else { return cover(r, ctx: ctx) }
        // 縮めた絵（1 マス 1 px）を、補間せずに範囲いっぱいへ引き伸ばす
        func put(_ ctx: CGContext) {
            ctx.saveGState()
            ctx.clip(to: r)
            drawImage(tiles, in: r, ctx: ctx, interpolation: .none)
            ctx.restoreGState()
        }
        put(ctx)
        // 上に重ねる次のモザイクは、このモザイクから作る
        source.paint(put)
    }

    /// マスを作れなかったとき。隠したつもりの内容が見えたままにならないよう、塗ってしまう
    private static func cover(_ r: CGRect, ctx: CGContext) {
        ctx.saveGState()
        ctx.setFillColor(NSColor.gray.cgColor)
        ctx.fill(r)
        ctx.restoreGState()
    }

    // MARK: 文字の形

    static func fontSize(_ a: Annotation) -> CGFloat { CGFloat(a.fontSize ?? 18) }

    /// 注釈の文字。outline なら、読みやすくするための縁取り（反対の色の線だけ）
    static func textString(_ text: String, _ a: Annotation, outline: Bool = false) -> NSAttributedString {
        let c = a.color
        var attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize(a), weight: .bold),
            .foregroundColor: NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: 1),
        ]
        if outline {
            let light = 0.299 * c.r + 0.587 * c.g + 0.114 * c.b > 0.6
            attributes[.strokeColor] = light ? NSColor.black.withAlphaComponent(0.7) : NSColor.white
            attributes[.strokeWidth] = 4
        }
        return NSAttributedString(string: text, attributes: attributes)
    }

    static func calloutString(_ text: String, _ a: Annotation) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: fontSize(a), weight: .semibold), .foregroundColor: NSColor.black,
        ])
    }

    static func calloutPadding(_ a: Annotation) -> CGFloat { fontSize(a) * 0.5 }

    static func calloutBox(_ a: Annotation) -> CGRect {
        let origin = a.points.count >= 2 ? a.points[1] : (a.points.first ?? .zero)
        let pad = calloutPadding(a)
        let size = calloutString((a.text?.isEmpty ?? true) ? "　" : a.text!, a).size()
        return CGRect(x: origin.x, y: origin.y, width: size.width + pad * 2, height: size.height + pad * 2)
    }

    static func numberRadius(_ a: Annotation) -> CGFloat { fontSize(a) * 0.8 }

    /// 文字・番号・吹き出しの範囲（当たり判定と選択の枠に使う）
    static func bounds(_ a: Annotation) -> CGRect? {
        switch a.tool {
        case .text:
            guard let p = a.points.first else { return nil }
            let size = textString((a.text?.isEmpty ?? true) ? "　" : a.text!, a).size()
            return CGRect(origin: p, size: size)
        case .number:
            guard let p = a.points.first else { return nil }
            let r = numberRadius(a)
            return CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)
        case .callout:
            return calloutBox(a)
        default:
            return nil
        }
    }
}

extension NSColor {
    /// 設定に保存した色（sRGB）
    convenience init(rgba c: RGBA) {
        self.init(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a)
    }
}
