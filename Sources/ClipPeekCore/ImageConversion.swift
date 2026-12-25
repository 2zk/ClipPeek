import CoreGraphics
import Foundation

// MARK: - 画像のリサイズ・形式変換（SPEC 5.8）

/// 変換した画像の形式
public enum ImageOutputFormat: String, CaseIterable, Codable, Sendable {
    case png = "PNG"
    case jpeg = "JPEG"
    case webp = "WebP"
    case heic = "HEIC"

    public var fileExtension: String {
        switch self {
        case .png: return "png"
        case .jpeg: return "jpg"
        case .webp: return "webp"
        case .heic: return "heic"
        }
    }

    /// UTType の識別子
    public var typeIdentifier: String {
        switch self {
        case .png: return "public.png"
        case .jpeg: return "public.jpeg"
        case .webp: return "org.webmproject.webp"
        case .heic: return "public.heic"
        }
    }

    /// 画質を選べる（非可逆の）形式か
    public var hasQuality: Bool { self != .png }
}

/// 変換後の大きさの決め方
public enum ResizeSpec: Equatable, Sendable {
    /// 倍率（1 は元のまま）
    case scale(Double)
    /// 幅を決め、高さは縦横比を保つ
    case width(Int)
    /// 高さを決め、幅は縦横比を保つ
    case height(Int)
    /// 幅と高さの両方を決める（縦横比は変わってよい）
    case size(width: Int, height: Int)

    /// 変換後の大きさ（px）。1 px 未満にはしない
    public func target(for original: CGSize) -> CGSize {
        guard original.width > 0, original.height > 0 else { return .zero }
        let w: Double, h: Double
        switch self {
        case .scale(let s):
            w = Double(original.width) * s
            h = Double(original.height) * s
        case .width(let x):
            w = Double(x)
            h = Double(x) * Double(original.height) / Double(original.width)
        case .height(let y):
            h = Double(y)
            w = Double(y) * Double(original.width) / Double(original.height)
        case .size(let x, let y):
            w = Double(x)
            h = Double(y)
        }
        return CGSize(width: max(1, w.rounded()), height: max(1, h.rounded()))
    }

    /// 大きくしすぎない（メモリを使い切らないように）。1 辺 16,384 px まで
    public static let maxDimension: CGFloat = 16_384

    public func isAcceptable(for original: CGSize) -> Bool {
        let t = target(for: original)
        return t.width <= Self.maxDimension && t.height <= Self.maxDimension
    }
}
