import AppKit
import XCTest
@testable import ClipPeek

/// 一時フォルダを作り、試験が終わったら消す
func makeTemporaryDirectory(_ test: XCTestCase) throws -> URL {
    // /var は /private/var への近道なので、本当の場所にそろえる
    let dir = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent("ClipPeekAppTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    test.addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
    return dir
}

/// 1 色で塗った画像（color が nil なら透明）
func solidImage(_ color: NSColor?, _ width: Int, _ height: Int) throws -> CGImage {
    let ctx = try XCTUnwrap(ImageCodec.bitmapContext(width: width, height: height))
    if let color {
        ctx.setFillColor(color.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    }
    return try XCTUnwrap(ctx.makeImage())
}

/// 画素の並び（RGBA、sRGB）
func pixels(_ image: CGImage) throws -> [UInt8] {
    let ctx = try XCTUnwrap(ImageCodec.bitmapContext(width: image.width, height: image.height))
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let data = try XCTUnwrap(ctx.data)
    return Array(UnsafeRawBufferPointer(start: data, count: ctx.bytesPerRow * ctx.height))
}
