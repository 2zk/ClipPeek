#if DEBUG
import AppKit
import ClipPeekCore

/// 開発時の確認用: すべての道具で描いた画像を書き出す（目で確かめるため）
enum AnnotationSelfTest {
    static func run(output: String) {
        // 元の画像: 文字と縞模様（モザイクで読めなくなるかを見る）
        let w = 800, h = 500
        guard let ctx = AnnotationRenderer.makeContext(w, h) else { return }
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        for i in stride(from: 0, to: w, by: 20) {
            ctx.setFillColor(NSColor(calibratedHue: CGFloat(i) / CGFloat(w), saturation: 0.5, brightness: 0.95, alpha: 1).cgColor)
            ctx.fill(CGRect(x: i, y: 0, width: 10, height: h))
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSAttributedString(string: "secret@example.com 090-1234-5678", attributes: [.font: NSFont.systemFont(ofSize: 28)])
            .draw(at: NSPoint(x: 420, y: 420))
        NSGraphicsContext.restoreGraphicsState()
        guard let base = ctx.makeImage() else { return }

        let red = AnnotationPalette.colors[0], blue = AnnotationPalette.colors[2], green = AnnotationPalette.colors[3]
        var doc = AnnotationDocument(baseSize: CGSize(width: w, height: h), scale: 1)
        func add(_ t: AnnotationTool, _ pts: [CGPoint], _ c: RGBA = red, text: String? = nil, number: Int? = nil) {
            doc.annotations.append(Annotation(tool: t, points: pts, color: c, width: 4, text: text, number: number, fontSize: 18))
        }
        add(.rectangle, [CGPoint(x: 20, y: 20), CGPoint(x: 180, y: 110)])
        add(.ellipse, [CGPoint(x: 200, y: 20), CGPoint(x: 360, y: 110)], blue)
        add(.line, [CGPoint(x: 380, y: 30), CGPoint(x: 520, y: 110)], green)
        add(.arrow, [CGPoint(x: 540, y: 110), CGPoint(x: 760, y: 30)])
        add(.fill, [CGPoint(x: 20, y: 140), CGPoint(x: 180, y: 220)], AnnotationPalette.colors[4])
        add(.mosaic, [CGPoint(x: 415, y: 45), CGPoint(x: 600, y: 95)])
        // 塗りつぶしの右半分に重ねたモザイクも、黒いままになる（下の文字の色が出ない）
        add(.fill, [CGPoint(x: 610, y: 45), CGPoint(x: 790, y: 95)], AnnotationPalette.colors[4])
        add(.mosaic, [CGPoint(x: 700, y: 40), CGPoint(x: 795, y: 100)])
        add(.text, [CGPoint(x: 200, y: 150)], text: "文字の注釈 Text")
        add(.callout, [CGPoint(x: 420, y: 250), CGPoint(x: 470, y: 150)], blue, text: "吹き出し")
        add(.number, [CGPoint(x: 660, y: 180)], number: 1)
        add(.number, [CGPoint(x: 720, y: 180)], number: 2)
        add(.pen, (0..<30).map { CGPoint(x: 30 + Double($0) * 8, y: 300 + sin(Double($0) / 3) * 30) })
        add(.marker, [CGPoint(x: 300, y: 330), CGPoint(x: 560, y: 330)], AnnotationPalette.colors[1])
        add(.spotlight, [CGPoint(x: 10, y: 10), CGPoint(x: 790, y: 360)])
        doc.rotate(clockwise: true)
        doc.rotate(clockwise: false)
        let rotated = AnnotationRenderer.rotated(base, turns: doc.quarterTurns)
        guard let out = AnnotationRenderer.render(doc, rotatedBase: rotated),
              let png = ImageCodec.encode(out, type: .png, dpi: 72) else { return }
        try? png.write(to: URL(fileURLWithPath: output))
        checkHidden(base)
        // 回した画像も書き出す
        var turned = doc
        turned.rotate(clockwise: true)
        turned.crop = CGRect(x: 0, y: 0, width: 400, height: 600)
        if let out2 = AnnotationRenderer.render(turned, rotatedBase: AnnotationRenderer.rotated(base, turns: turned.quarterTurns)),
           let png2 = ImageCodec.encode(out2, type: .png, dpi: 72) {
            try? png2.write(to: URL(fileURLWithPath: (output as NSString).deletingPathExtension + "-rotated.png"))
        }
    }

    /// 隠した上にモザイクを重ねても、元の内容に左右されないこと。
    /// 中身の違う 2 枚に同じ注釈を描き、隠した範囲が同じ絵になるかを比べる
    private static func checkHidden(_ base: CGImage) {
        let w = base.width, h = base.height
        guard let ctx = AnnotationRenderer.makeContext(w, h) else { return }
        ctx.setFillColor(NSColor.green.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        guard let other = ctx.makeImage() else { return }
        let area = CGRect(x: 400, y: 30, width: 380, height: 80), inner = CGRect(x: 440, y: 45, width: 300, height: 50)
        func box(_ t: AnnotationTool, _ r: CGRect) -> Annotation {
            Annotation(tool: t, points: [r.origin, CGPoint(x: r.maxX, y: r.maxY)], color: AnnotationPalette.colors[4], width: 4)
        }
        func pixels(_ image: CGImage, _ annotations: [Annotation], turns: Int) -> Data? {
            var doc = AnnotationDocument(baseSize: CGSize(width: w, height: h), scale: 1)
            doc.annotations = annotations
            doc.crop = inner
            for _ in 0..<turns { doc.rotate(clockwise: true) }
            guard let out = AnnotationRenderer.render(doc, rotatedBase: AnnotationRenderer.rotated(image, turns: turns)),
                  let c = AnnotationRenderer.makeContext(out.width, out.height) else { return nil }
            c.draw(out, in: CGRect(x: 0, y: 0, width: out.width, height: out.height))
            return c.data.map { Data(bytes: $0, count: c.bytesPerRow * c.height) }
        }
        func check(_ name: String, _ annotations: [Annotation], same: Bool) {
            for turns in 0..<4 {
                let a = pixels(base, annotations, turns: turns), b = pixels(other, annotations, turns: turns)
                print("\(a != nil && b != nil && (a == b) == same ? "OK" : "NG") \(name)（\(turns * 90) 度）")
            }
        }
        check("塗りつぶしの上のモザイク", [box(.fill, area), box(.mosaic, inner)], same: true)
        check("塗りつぶしの上に重ねた 2 つのモザイク", [box(.fill, area), box(.mosaic, inner), box(.mosaic, inner.insetBy(dx: 20, dy: 5))], same: true)
        check("モザイクの上の塗りつぶし", [box(.mosaic, inner), box(.fill, area)], same: true)
        // 比べ方が効いていることの確認: 塗りつぶしがなければ違う絵になる
        check("モザイクだけ（違う絵になる）", [box(.mosaic, inner)], same: false)
    }
}
#endif
