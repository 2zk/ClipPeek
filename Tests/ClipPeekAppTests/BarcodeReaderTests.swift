import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import XCTest
@testable import ClipPeek

/// QR コードの読み取り（SPEC 9.1）。
/// 読むのは macOS の Vision なので、ここでは余裕を持って読めるはずのものだけを確かめる。
/// どこまでの汚れ・欠け・ぼけを読めるかの境目は macOS の版で動くため、試験にしない
@MainActor
final class BarcodeReaderTests: XCTestCase {
    private let url = "https://example.com/path?id=10&lang=ja"

    /// 1 マス 8 px、余白 4 マス、誤り訂正 M の QR コード
    private func qr(_ text: String) throws -> CIImage {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        let code = try XCTUnwrap(filter.outputImage).transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        return code.composited(over: CIImage(color: .white).cropped(to: code.extent.insetBy(dx: -32, dy: -32)))
    }

    private func bitmap(_ image: CIImage) throws -> CGImage {
        try XCTUnwrap(CIContext().createCGImage(image, from: image.extent.integral))
    }

    func testReadsASCIIAndJapanese() throws {
        for text in [url, "クリップボードの見本 テスト"] {
            XCTAssertEqual(try BarcodeReader.readQR(bitmap(qr(text))), [text])
        }
    }

    func testReadsAllCodesInOneImage() throws {
        let a = try qr(url), b = try qr("ふたつめの見本")
        let both = a.composited(over: b.transformed(by: CGAffineTransform(translationX: a.extent.width + 40, y: 0)))
        let white = CIImage(color: .white).cropped(to: both.extent)
        XCTAssertEqual(try Set(BarcodeReader.readQR(bitmap(both.composited(over: white)))), [url, "ふたつめの見本"])
    }

    /// QR コードがないのは失敗ではない（知らせを分けるため）
    func testImageWithoutCodeIsEmpty() throws {
        XCTAssertEqual(try BarcodeReader.readQR(solidImage(.white, 300, 300)), [])
    }

    func testReadsRotatedImage() throws {
        let image = try bitmap(qr(url))
        for turns in 1...3 {
            XCTAssertEqual(try BarcodeReader.readQR(AnnotationRenderer.rotated(image, turns: turns)), [url], "\(turns * 90) 度")
        }
    }

    func testReadsSlightlyDegradedImages() throws {
        let code = try qr(url)
        let blurred = code.clampedToExtent().applyingGaussianBlur(sigma: 2).cropped(to: code.extent)
        XCTAssertEqual(try BarcodeReader.readQR(bitmap(blurred)), [url], "ぼけ")
        XCTAssertEqual(try BarcodeReader.readQR(XCTUnwrap(ImageCodec.resample(bitmap(code), factor: 0.5))), [url], "半分に縮小")
        let pale = CIFilter.colorControls()
        pale.inputImage = code
        pale.contrast = 0.5
        XCTAssertEqual(try BarcodeReader.readQR(bitmap(XCTUnwrap(pale.outputImage))), [url], "低いコントラスト")
    }
}
