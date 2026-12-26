import CoreGraphics
import Foundation

// MARK: - 注釈エディタ（SPEC 9 章）

/// 道具。rawValue は切り替えのキー
public enum AnnotationTool: String, CaseIterable, Codable, Sendable {
    case select = "v"
    case rectangle = "r"
    case ellipse = "o"
    case line = "l"
    case fill = "f"
    case mosaic = "m"
    case arrow = "a"
    case text = "t"
    case callout = "b"
    case number = "n"
    case pen = "p"
    case marker = "h"
    case spotlight = "s"
    case crop = "c"

    public var title: String {
        switch self {
        case .select: return "選択・移動"
        case .rectangle: return "矩形"
        case .ellipse: return "楕円"
        case .line: return "直線"
        case .fill: return "塗りつぶし"
        case .mosaic: return "モザイク"
        case .arrow: return "矢印"
        case .text: return "文字"
        case .callout: return "吹き出し"
        case .number: return "番号"
        case .pen: return "ペン"
        case .marker: return "マーカー"
        case .spotlight: return "スポットライト"
        case .crop: return "切り抜き"
        }
    }

    public var key: String { rawValue.uppercased() }

    /// 範囲（2 点）で決める道具
    public var isBoxLike: Bool { [.rectangle, .ellipse, .fill, .mosaic, .spotlight, .crop].contains(self) }
    /// 線（2 点）で決める道具
    public var isSegment: Bool { [.line, .arrow].contains(self) }
    /// 手書きの道具
    public var isFreehand: Bool { [.pen, .marker].contains(self) }
}

/// 線の太さ（画像の見た目のポイント。Retina では 2 倍の px で描く）
public enum StrokeWidth: String, CaseIterable, Codable, Sendable {
    case thin = "細"
    case medium = "中"
    case thick = "太"

    public var points: Double {
        switch self {
        case .thin: return 2
        case .medium: return 4
        case .thick: return 8
        }
    }
}

/// 注釈の色。1〜5 キーで切り替える 5 色（赤、黄、青、緑、黒）
public enum AnnotationPalette {
    public static let colors: [RGBA] = [
        RGBA(r: 1, g: 0.231, b: 0.188),      // 赤
        RGBA(r: 1, g: 0.8, b: 0),            // 黄
        RGBA(r: 0, g: 0.478, b: 1),          // 青
        RGBA(r: 0.204, g: 0.78, b: 0.349),   // 緑
        RGBA(r: 0, g: 0, b: 0),              // 黒
    ]
    public static let names = ["赤", "黄", "青", "緑", "黒"]
}

extension RGBA: Codable {
    private enum CodingKeys: String, CodingKey { case r, g, b, a }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(r: try c.decode(Double.self, forKey: .r), g: try c.decode(Double.self, forKey: .g),
                  b: try c.decode(Double.self, forKey: .b), a: (try? c.decode(Double.self, forKey: .a)) ?? 1)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(r, forKey: .r)
        try c.encode(g, forKey: .g)
        try c.encode(b, forKey: .b)
        try c.encode(a, forKey: .a)
    }
}

/// 書き込んだ注釈 1 つ。座標は画像の px（左上原点）
public struct Annotation: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var tool: AnnotationTool
    /// 範囲・線の道具は 2 点（始点と終点）、手書きは通った点、文字・番号は 1 点（左上・中心）、吹き出しは [指す先, 文字の左上]
    public var points: [CGPoint]
    public var color: RGBA
    /// 線の太さ（px）
    public var width: Double
    public var text: String?
    public var number: Int?
    /// 文字の大きさ（px）
    public var fontSize: Double?

    public init(tool: AnnotationTool, points: [CGPoint], color: RGBA, width: Double, text: String? = nil, number: Int? = nil, fontSize: Double? = nil) {
        self.tool = tool
        self.points = points
        self.color = color
        self.width = width
        self.text = text
        self.number = number
        self.fontSize = fontSize
    }

    /// 範囲の道具の長方形
    public var rect: CGRect {
        guard points.count >= 2 else { return CGRect(origin: points.first ?? .zero, size: .zero) }
        let a = points[0], b = points[points.count - 1]
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    public mutating func translate(by d: CGVector) {
        points = points.map { CGPoint(x: $0.x + d.dx, y: $0.y + d.dy) }
    }
}

/// 編集の中身。元の画像に、回転・注釈・切り抜きを重ねる
public struct AnnotationDocument: Codable, Equatable, Sendable {
    /// 元の画像の大きさ（px。回転する前）
    public var baseSize: CGSize
    /// 右回りの 90 度の回数（0〜3）
    public var quarterTurns = 0
    public var annotations: [Annotation] = []
    /// 切り抜く範囲（回転した後の画像の px）
    public var crop: CGRect?
    /// 画像の倍率（Retina は 2）。線や文字の太さを見た目に合わせる
    public var scale: Double = 1
    /// 線の太さや書き出しの解像度に使う倍率。1 より小さくはしない
    public var effectiveScale: CGFloat { CGFloat(max(1, scale)) }

    public init(baseSize: CGSize, scale: Double = 1) {
        self.baseSize = baseSize
        self.scale = scale
    }

    /// 回転した後の画像の大きさ
    public var size: CGSize {
        quarterTurns % 2 == 0 ? baseSize : CGSize(width: baseSize.height, height: baseSize.width)
    }

    /// 書き出す画像の範囲
    public var outputRect: CGRect {
        let full = CGRect(origin: .zero, size: size)
        guard let crop, crop.width >= 1, crop.height >= 1 else { return full }
        let r = crop.intersection(full).integral
        return r.isNull || r.width < 1 || r.height < 1 ? full : r
    }

    /// 何も書き込んでおらず、回しても切り抜いてもいない（元の画像のまま）
    public var isPristine: Bool { annotations.isEmpty && quarterTurns == 0 && crop == nil }

    /// 次に置く番号
    public var nextNumber: Int {
        (annotations.compactMap(\.number).max() ?? 0) + 1
    }

    /// 90 度回す（clockwise なら右回り）。注釈と切り抜きの位置も一緒に回す。文字は横書きのまま
    public mutating func rotate(clockwise: Bool) {
        let before = size
        func turn(_ p: CGPoint) -> CGPoint {
            // 左上原点。右回り: (x, y) → (H - y, x)、左回り: (x, y) → (y, W - x)
            clockwise ? CGPoint(x: before.height - p.y, y: p.x) : CGPoint(x: p.y, y: before.width - p.x)
        }
        // どの道具も、決めた点をすべて回せばよい（文字や番号は置いた点、吹き出しは先端と本体の 2 点）
        annotations = annotations.map { a in
            var a = a
            a.points = a.points.map(turn)
            return a
        }
        if let crop {
            let p1 = turn(CGPoint(x: crop.minX, y: crop.minY)), p2 = turn(CGPoint(x: crop.maxX, y: crop.maxY))
            self.crop = CGRect(x: min(p1.x, p2.x), y: min(p1.y, p2.y), width: abs(p1.x - p2.x), height: abs(p1.y - p2.y))
        }
        quarterTurns = (quarterTurns + (clockwise ? 1 : 3)) % 4
    }
}

/// 注釈の当たり判定と形（SPEC 9.1）
public enum AnnotationGeometry {
    /// ⇧ を押しながらドラッグしたときの終点。線と矢印は 45 度ごと、ほかの範囲は正方形・正円にする
    public static func constrained(from s: CGPoint, to p: CGPoint, tool: AnnotationTool) -> CGPoint {
        let dx = p.x - s.x, dy = p.y - s.y
        if tool.isSegment {
            let angle = (atan2(dy, dx) / (.pi / 4)).rounded() * (.pi / 4)
            let len = hypot(dx, dy)
            return CGPoint(x: s.x + cos(angle) * len, y: s.y + sin(angle) * len)
        }
        let side = max(abs(dx), abs(dy))
        return CGPoint(x: s.x + (dx < 0 ? -side : side), y: s.y + (dy < 0 ? -side : side))
    }

    /// ドラッグで描いた注釈が、残すのに十分な大きさか（クリックしただけのものは残さない）。
    /// 手描きは点があれば、線・矢印・吹き出しは長さが、ほかは幅と高さがどちらも minSize 以上なら残す
    public static func isLargeEnough(_ a: Annotation, minSize: CGFloat) -> Bool {
        if a.tool.isFreehand { return !a.points.isEmpty }
        if a.tool.isSegment || a.tool == .callout {
            guard a.points.count >= 2 else { return false }
            return hypot(a.points[0].x - a.points[1].x, a.points[0].y - a.points[1].y) >= minSize
        }
        return a.rect.width >= minSize && a.rect.height >= minSize
    }

    /// 点から線分までの距離
    public static func distance(_ p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let len2 = dx * dx + dy * dy
        guard len2 > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    /// 矢じりの 2 点（終点 b に向かう矢印）
    public static func arrowHead(from a: CGPoint, to b: CGPoint, width: CGFloat) -> (CGPoint, CGPoint) {
        let angle = atan2(b.y - a.y, b.x - a.x)
        let len = max(10, width * 4.5)
        let spread: CGFloat = .pi / 7
        return (CGPoint(x: b.x - len * cos(angle - spread), y: b.y - len * sin(angle - spread)),
                CGPoint(x: b.x - len * cos(angle + spread), y: b.y - len * sin(angle + spread)))
    }

    /// 当たっているか。bounds は文字・番号・吹き出しの表示範囲（描いた側で測ったもの）
    public static func hits(_ a: Annotation, at p: CGPoint, tolerance: CGFloat, bounds: CGRect? = nil) -> Bool {
        if let bounds, bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(p) { return true }
        let tol = tolerance + CGFloat(a.width) / 2
        switch a.tool {
        case .rectangle:
            let r = a.rect
            return r.insetBy(dx: -tol, dy: -tol).contains(p) && !r.insetBy(dx: tol, dy: tol).contains(p)
        case .ellipse:
            let r = a.rect
            guard r.width > 0, r.height > 0 else { return false }
            let nx = (p.x - r.midX) / (r.width / 2), ny = (p.y - r.midY) / (r.height / 2)
            let d = sqrt(nx * nx + ny * ny)
            return abs(d - 1) * min(r.width, r.height) / 2 <= tol
        case .fill, .mosaic, .spotlight, .crop:
            return a.rect.insetBy(dx: -tol, dy: -tol).contains(p)
        case .line, .arrow:
            guard a.points.count >= 2 else { return false }
            return distance(p, toSegment: a.points[0], a.points[a.points.count - 1]) <= tol
        case .pen, .marker:
            return zip(a.points, a.points.dropFirst()).contains { distance(p, toSegment: $0, $1) <= tol }
        case .text, .number, .callout, .select:
            return false
        }
    }

    /// モザイクの 1 マスの大きさ（px）。元の内容を読めないよう、粗くする（SPEC 9.2）
    public static func mosaicBlock(for rect: CGRect, scale: Double) -> Int {
        let short = min(rect.width, rect.height)
        return max(Int(12 * max(1, scale)), Int((short / 5).rounded()))
    }

    /// 文字の大きさ（px）。線の太さに合わせる
    public static func fontSize(width: StrokeWidth, scale: Double) -> Double {
        let pts: Double
        switch width {
        case .thin: pts = 14
        case .medium: pts = 18
        case .thick: pts = 26
        }
        return pts * max(1, scale)
    }
}

/// 注釈の取り消し・やり直し
public struct AnnotationHistory: Sendable {
    private var undoStack: [AnnotationDocument] = []
    private var redoStack: [AnnotationDocument] = []
    public static let limit = 100

    public init() {}

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    /// 変える前の姿を積む
    public mutating func record(_ doc: AnnotationDocument) {
        undoStack.append(doc)
        if undoStack.count > Self.limit { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    public mutating func undo(current: AnnotationDocument) -> AnnotationDocument? {
        guard let prev = undoStack.popLast() else { return nil }
        redoStack.append(current)
        return prev
    }

    public mutating func redo(current: AnnotationDocument) -> AnnotationDocument? {
        guard let next = redoStack.popLast() else { return nil }
        undoStack.append(current)
        return next
    }
}

/// 注釈エディタで開いている画像を、どこまで書き出したか（SPEC 9.2）
public struct AnnotationSaveState: Equatable, Sendable {
    private let opened: AnnotationDocument
    /// 最後に書き出した姿（コピー・貼り付け・ドラッグ・保存）。どこにも残っていなければ nil
    private var exported: AnnotationDocument?
    /// 最後にファイルへ保存した姿
    private var saved: AnnotationDocument?
    /// 編集後の画像を、一度でも書き出した
    private var hasOutput = false
    /// この画面で保存したファイル。続けて保存したときは、ファイルを増やさずにこれを更新する
    public private(set) var savedURL: URL?

    /// isKept: 開いた画像が、すでにファイルや履歴に残っている
    public init(opened: AnnotationDocument, isKept: Bool) {
        self.opened = opened
        exported = isKept ? opened : nil
    }

    /// 閉じると失う編集がある
    public func isDirty(_ doc: AnnotationDocument) -> Bool { exported != doc }

    /// 開いてから、元の画像のまま。編集後の画像を作らず、履歴の項目も置き換えなくてよい。
    /// 注釈付きで開き直したときや、書き出してから編集を取り消したときは、項目やファイルが元の画像と違うので当てはまらない
    public func isUntouched(_ doc: AnnotationDocument) -> Bool { !hasOutput && opened.isPristine && doc.isPristine }

    public func isSaved(_ doc: AnnotationDocument) -> Bool { saved == doc }

    /// 編集後の画像を書き出した
    public mutating func didExport(_ doc: AnnotationDocument) {
        exported = doc
        hasOutput = true
    }

    /// 元の画像のまま、クリップボードや履歴に入れた
    public mutating func didDeliverUntouched(_ doc: AnnotationDocument) { exported = doc }

    public mutating func didSave(_ doc: AnnotationDocument, to url: URL) {
        exported = doc
        saved = doc
        savedURL = url
    }

    /// ファイルに書けなかった。履歴にも残っていなければ、閉じる前に知らせるよう、書き出していないことにする
    public mutating func saveFailed(isInHistory: Bool) {
        if !isInHistory { exported = nil }
    }
}

/// 編集した画像を、どこへ書き出すか（SPEC 9.2）
public enum AnnotationOrigin: Equatable, Sendable {
    /// ClipPeek で撮った画像（履歴の項目と、撮ったままを保存したファイル）
    case capture(itemID: UUID?, fileURL: URL?)
    /// 撮影直後に開いた（撮影後の動き「注釈エディタを開く」）。残っているのは撮ったままのファイルだけで、
    /// クリップボードと履歴には、書き出したときに入れる
    case freshCapture(fileURL: URL?)
    /// 履歴のほかの画像
    case historyImage(itemID: UUID)
    /// Finder やフォルダタブの画像ファイル。fingerprint はファイルの大きさと更新日時（中身が変わったら別の画像として扱う）
    case file(URL, fingerprint: String)

    /// ファイルのある画像を直したときの保存名（元の名前-edited.png）
    public static func editedFileName(for url: URL) -> String {
        url.deletingPathExtension().lastPathComponent + "-edited.png"
    }

    /// ファイルの大きさと更新日時から作る印
    public static func fingerprint(size: Int, modified: Date?) -> String {
        "\(size)-\(Int((modified?.timeIntervalSince1970 ?? 0) * 1000))"
    }

    /// 編集した項目を見分けるための、元の画像の印
    public var editedFromKey: String? {
        switch self {
        case .historyImage(let id): return "item:" + id.uuidString
        case .file(let url, let fp): return "file:" + url.path + "@" + fp
        case .capture, .freshCapture: return nil
        }
    }
}
