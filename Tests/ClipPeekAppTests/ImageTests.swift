import AppKit
import ClipPeekCore
import XCTest
@testable import ClipPeek

/// 画像の書き出しと形式の変換（SPEC 5.8）
@MainActor
final class ImageTests: XCTestCase {
    func testEncodeAndDecodeKeepSizeAndScale() throws {
        let png = try XCTUnwrap(ImageCodec.encode(solidImage(.red, 10, 6), type: .png, dpi: 144))
        let back = try XCTUnwrap(ImageCodec.decode(png))
        XCTAssertEqual([back.width, back.height], [10, 6])
        XCTAssertEqual(ImageCodec.scale(of: png), 2)
    }

    func testConvertToHalfSizeJPEG() throws {
        let png = try XCTUnwrap(ImageCodec.encode(solidImage(.red, 200, 100), type: .png, dpi: 72))
        let out = try XCTUnwrap(ImageConverter.convert(png, spec: .scale(0.5), format: .jpeg, quality: 0.8))
        XCTAssertEqual(out.size, CGSize(width: 100, height: 50))
        let image = try XCTUnwrap(ImageCodec.decode(out.data))
        XCTAssertEqual([image.width, image.height], [100, 50])
        XCTAssertFalse(out.data.isPNG)
    }

    /// JPEG は透明を持てないので、白を敷く（黒くならない）
    func testTransparentPNGBecomesWhiteInJPEG() throws {
        let png = try XCTUnwrap(ImageCodec.encode(solidImage(nil, 40, 40), type: .png, dpi: 72))
        let jpeg = try XCTUnwrap(ImageConverter.convert(png, spec: .scale(1), format: .jpeg, quality: 0.9))
        XCTAssertTrue(try pixels(XCTUnwrap(ImageCodec.decode(jpeg.data))).allSatisfy { $0 > 250 })
        let same = try XCTUnwrap(ImageConverter.convert(png, spec: .scale(1), format: .png, quality: 1))
        XCTAssertTrue(try pixels(XCTUnwrap(ImageCodec.decode(same.data))).allSatisfy { $0 == 0 }, "PNG では透明を残す")
    }

    func testConvertRefusesTooLargeImage() throws {
        let png = try XCTUnwrap(ImageCodec.encode(solidImage(.red, 10, 10), type: .png, dpi: 72))
        XCTAssertNil(ImageConverter.convert(png, spec: .width(Int(ResizeSpec.maxDimension) + 1), format: .png, quality: 1))
    }

    /// 形式を変えてコピーした画像は、PNG でないまま履歴にある。貼るときに PNG の名札を付けない
    func testPasteboardTypeFollowsActualFormat() throws {
        let png = try XCTUnwrap(ImageCodec.encode(solidImage(.red, 20, 20), type: .png, dpi: 72))
        let jpeg = try XCTUnwrap(ImageCodec.encode(solidImage(.red, 20, 20), type: .jpeg, dpi: 72))
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        for (data, type, other) in [(png, NSPasteboard.PasteboardType.png, "public.jpeg"), (jpeg, .init("public.jpeg"), "public.png")] {
            pb.clearContents()
            ItemWriter.writeImage(data, to: pb)
            XCTAssertEqual(pb.data(forType: type), data)
            XCTAssertFalse(pb.pasteboardItems?.first?.types.contains(.init(other)) ?? true, other)
            XCTAssertNotNil(pb.data(forType: .tiff))
        }
    }

    func testTypeIdentifierOfUnknownDataIsNil() {
        XCTAssertNil(ImageCodec.typeIdentifier(of: Data("abc".utf8)))
    }
}
