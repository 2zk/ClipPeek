import AppKit

/// メニューバーのアイコン。アプリのアイコン（Resources/AppIcon.svg）と同じ「C のクリップ」を単色で描く。
/// テンプレート画像にするので、色は macOS がメニューバーの明暗や選択に合わせて付ける。
enum MenuBarIcon {
    enum State {
        /// ふだん（瞳を塗りつぶす）
        case normal
        /// 記録の一時停止（瞳を横線にして、目を閉じた形）
        case paused
        /// 一時履歴モード（瞳を輪にして、中を空ける）
        case temporary
    }

    /// メニューバーに出す大きさ（pt）
    static let size = NSSize(width: 18, height: 18)

    static func image(_ state: State, accessibilityDescription: String) -> NSImage {
        let img = NSImage(size: size, flipped: true) { rect in
            draw(state, in: rect)
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = accessibilityDescription
        return img
    }

    /// AppIcon.svg の図形（100 の格子）のうち、x 18〜78・y 20〜80 の範囲を rect に合わせて描く
    static func draw(_ state: State, in rect: NSRect) {
        let scale = min(rect.width, rect.height) / 60
        let t = NSAffineTransform()
        t.translateX(by: rect.minX, yBy: rect.minY)
        t.scale(by: scale)
        t.translateX(by: -18, yBy: -20)

        // 針金のクリップを C の形に曲げたもの（外側の弧 → 下の折り返し → 内側の弧）。上は y が下へ増える向き
        let wire = NSBezierPath()
        let center = NSPoint(x: 48, y: 50)
        wire.appendArc(withCenter: center, radius: 25, startAngle: -45, endAngle: 45, clockwise: true)
        wire.appendArc(withCenter: NSPoint(x: 62.15, y: 64.15), radius: 5, startAngle: 45, endAngle: -135, clockwise: true)
        wire.appendArc(withCenter: center, radius: 15, startAngle: 45, endAngle: 315, clockwise: false)
        wire.transform(using: t as AffineTransform)
        wire.lineWidth = 6 * scale
        wire.lineCapStyle = .round
        wire.lineJoinStyle = .round
        NSColor.black.setStroke()
        wire.stroke()

        // C の切れ目からのぞく瞳。メニューバーの小ささでも状態の違いが見分けられるよう、アプリアイコンより大きめに描く。
        // 大きくした分は右上へ寄せて、下の折り返しにくっつかないようにする
        let eye = NSPoint(x: 69, y: 48)
        let r: CGFloat = 8
        switch state {
        case .normal:
            let pupil = NSBezierPath(ovalIn: NSRect(x: eye.x - r, y: eye.y - r, width: r * 2, height: r * 2))
            pupil.transform(using: t as AffineTransform)
            NSColor.black.setFill()
            pupil.fill()
        case .paused:
            let lid = NSBezierPath()
            lid.move(to: NSPoint(x: eye.x - r, y: eye.y))
            lid.line(to: NSPoint(x: eye.x + r, y: eye.y))
            lid.transform(using: t as AffineTransform)
            // ふだんの塗りつぶした瞳との違いが小さくても見えるよう、太めの線にする
            lid.lineWidth = 6.5 * scale
            lid.lineCapStyle = .round
            lid.stroke()
        case .temporary:
            let ringR = r - 1.5
            let ring = NSBezierPath(ovalIn: NSRect(x: eye.x - ringR, y: eye.y - ringR, width: ringR * 2, height: ringR * 2))
            ring.transform(using: t as AffineTransform)
            ring.lineWidth = 3 * scale
            ring.stroke()
        }
    }
}
