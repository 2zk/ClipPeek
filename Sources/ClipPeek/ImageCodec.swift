import AppKit
import ClipPeekCore
import ImageIO
import UniformTypeIdentifiers

// MARK: - 画像の書き出し・縮小・描画先（撮影、注釈、形式変換で共通）

nonisolated enum ImageCodec {
    /// 透明を持てる 8bit の描画先。色空間を作れないときは sRGB にする
    static func bitmapContext(width: Int, height: Int, space: CGColorSpace? = nil) -> CGContext? {
        let w = max(1, width), h = max(1, height)
        let info = CGImageAlphaInfo.premultipliedLast.rawValue
        if let space, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: info) {
            return ctx
        }
        return CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                         space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info)
    }

    /// データの中身から調べた画像の形式（UTType の識別子）。画像として読めなければ nil
    static func typeIdentifier(of data: Data) -> String? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceGetType($0) as String? }
    }

    /// 画像のデータを読む（写真の向きは直さない）。immediately を付けると、最初に描くときではなくここで展開する
    static func decode(_ data: Data, immediately: Bool = false) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, immediately ? [kCGImageSourceShouldCacheImmediately: true] as CFDictionary : nil)
    }

    /// PNG にしたデータと大きさ（px）。もともと PNG なら、書き直さずにそのまま使う
    static func png(_ data: Data) -> (data: Data, width: Int, height: Int)? {
        guard let rep = NSBitmapImageRep(data: data),
              let png = data.isPNG ? data : rep.representation(using: .png, properties: [:]) else { return nil }
        return (png, rep.pixelsWide, rep.pixelsHigh)
    }

    /// 画像をファイルの形式で書き出す。dpi を付けると、対応するアプリでは見た目の大きさで出る
    static func encode(_ image: CGImage, typeIdentifier: String, dpi: CGFloat? = nil, quality: Double? = nil) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, typeIdentifier as CFString, 1, nil) else { return nil }
        var props: [CFString: Any] = [:]
        if let dpi {
            props[kCGImagePropertyDPIWidth] = dpi
            props[kCGImagePropertyDPIHeight] = dpi
        }
        if let quality { props[kCGImageDestinationLossyCompressionQuality] = quality }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    /// PNG か JPEG（品質 0.9）で、dpi を付けて書き出す
    static func encode(_ image: CGImage, type: UTType, dpi: CGFloat) -> Data? {
        encode(image, typeIdentifier: type.identifier, dpi: dpi, quality: type == .jpeg ? 0.9 : nil)
    }

    /// factor 倍の大きさに描き直す（見た目の大きさに縮めるときなど）
    static func resample(_ image: CGImage, factor: CGFloat) -> CGImage? {
        let w = max(1, Int((CGFloat(image.width) * factor).rounded()))
        let h = max(1, Int((CGFloat(image.height) * factor).rounded()))
        guard let ctx = bitmapContext(width: w, height: h, space: image.colorSpace) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    /// 長い辺が maxPixels に収まる縮小画像。元の画像を丸ごと読み込まず、写真の向きも直す
    static func thumbnail(_ src: CGImageSource, maxPixels: Int) -> CGImage? {
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceThumbnailMaxPixelSize: maxPixels]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    /// 画像の倍率（Retina で撮ったものは 2）。画像に付いた dpi から読む
    static func scale(of data: Data) -> CGFloat {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return 1 }
        return CGFloat(ImageScale.scale(dpi: (props[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue))
    }
}
