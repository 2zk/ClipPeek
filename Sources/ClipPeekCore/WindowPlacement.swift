import CoreGraphics

/// 窓を出す場所の判定（SPEC 4.2、4.6）。座標は AppKit の画面座標（左下が原点）で、画面は visibleFrame で渡す
public enum WindowPlacement {
    /// 画面の端とのすき間（パネルと同じ）
    public static let edgeMargin: CGFloat = 4
    /// 固定ウィンドウの横に並べるときのすき間
    public static let gap: CGFloat = 12

    /// rect といちばん広く重なる画面。どれにも重ならなければ nil
    public static func screen(containing rect: CGRect, in visibleFrames: [CGRect]) -> CGRect? {
        func overlap(_ area: CGRect) -> CGFloat {
            let r = area.intersection(rect)
            return r.isNull ? 0 : r.width * r.height
        }
        return visibleFrames.filter { overlap($0) > 0 }.max { overlap($0) < overlap($1) }
    }

    /// 開いた元（anchor）のある画面。開いた元がないか、どの画面にも重ならなければ fallback
    public static func screen(anchor: CGRect?, visibleFrames: [CGRect], fallback: CGRect?) -> CGRect? {
        anchor.flatMap { screen(containing: $0, in: visibleFrames) } ?? fallback
    }

    /// rect を area の内側に収める。大きすぎれば縮め、はみ出した分は内側へずらす
    public static func fitted(_ rect: CGRect, in area: CGRect, margin: CGFloat = 0, minimumSize: CGSize = .zero) -> CGRect {
        let inner = area.insetBy(dx: margin, dy: margin)
        var r = rect
        r.size.width = min(max(r.width, minimumSize.width), inner.width)
        r.size.height = min(max(r.height, minimumSize.height), inner.height)
        r.origin.x = min(max(r.minX, inner.minX), inner.maxX - r.width)
        r.origin.y = min(max(r.minY, inner.minY), inner.maxY - r.height)
        return r
    }

    /// area の中央に置いた枠。lift だけ上へ寄せる
    public static func centered(_ size: CGSize, in area: CGRect, lift: CGFloat = 0) -> CGRect {
        fitted(CGRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2 + lift, width: size.width, height: size.height), in: area)
    }

    /// エディタを開く枠（SPEC 4.6）。出せる画面がなければ nil。
    /// - Parameters:
    ///   - saved: 前回の枠
    ///   - anchor: 開いた元のパネルの枠。ショートカットやメニューから開いたときは nil
    ///   - anchorStays: 開いた後もパネルが残る（固定ウィンドウ）
    public static func editorFrame(saved: CGRect?, defaultSize: CGSize, minimumSize: CGSize,
                                   anchor: CGRect?, anchorStays: Bool,
                                   pointer: CGPoint, pointerScreen: CGRect?, visibleFrames: [CGRect]) -> CGRect? {
        // 小さすぎる枠と、今ある画面に重ならない枠は使わない
        let savedScreen = saved.flatMap { $0.width > 200 ? screen(containing: $0, in: visibleFrames) : nil }
        let valid = savedScreen == nil ? nil : saved

        if let anchor, let area = screen(containing: anchor, in: visibleFrames) {
            // 固定ウィンドウと並べて使っている配置は崩さない
            if anchorStays, let valid, savedScreen == area { return valid }
            let size = fitted(CGRect(origin: area.origin, size: valid?.size ?? defaultSize), in: area,
                              margin: edgeMargin, minimumSize: minimumSize).size
            let x = anchorStays ? besideX(anchor, width: size.width, in: area) : anchor.minX
            return fitted(CGRect(origin: CGPoint(x: x, y: anchor.maxY - size.height), size: size), in: area, margin: edgeMargin)
        }
        if let valid { return valid }
        // 初めて開くときは、ポインタの近く
        guard let area = pointerScreen else { return nil }
        let origin = CGPoint(x: pointer.x - defaultSize.width / 2, y: pointer.y - defaultSize.height / 2)
        return fitted(CGRect(origin: origin, size: defaultSize), in: area, margin: edgeMargin)
    }

    /// 残っているパネルの横に置くときの左端。右に入れば右、だめなら左。どちらにも入らなければ、広く空いているほう
    private static func besideX(_ anchor: CGRect, width: CGFloat, in area: CGRect) -> CGFloat {
        let inner = area.insetBy(dx: edgeMargin, dy: edgeMargin)
        let right = inner.maxX - (anchor.maxX + gap), left = (anchor.minX - gap) - inner.minX
        let usesRight = right >= width || (left < width && right >= left)
        return usesRight ? anchor.maxX + gap : anchor.minX - gap - width
    }
}
