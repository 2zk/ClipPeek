import XCTest
@testable import ClipPeekCore

/// 画像のリサイズ（SPEC 5.8）
final class ImageConversionTests: XCTestCase {
    func testResizeTargets() {
        let o = CGSize(width: 1000, height: 500)
        XCTAssertEqual(ResizeSpec.scale(0.5).target(for: o), CGSize(width: 500, height: 250))
        XCTAssertEqual(ResizeSpec.width(300).target(for: o), CGSize(width: 300, height: 150))
        XCTAssertEqual(ResizeSpec.height(100).target(for: o), CGSize(width: 200, height: 100))
        XCTAssertEqual(ResizeSpec.size(width: 10, height: 10).target(for: o), CGSize(width: 10, height: 10))
        // 1 px 未満にはしない
        XCTAssertEqual(ResizeSpec.scale(0.0001).target(for: o), CGSize(width: 1, height: 1))
        XCTAssertFalse(ResizeSpec.scale(20).isAcceptable(for: o))
        XCTAssertTrue(ResizeSpec.scale(2).isAcceptable(for: o))
        XCTAssertEqual(ImageOutputFormat.jpeg.fileExtension, "jpg")
        XCTAssertFalse(ImageOutputFormat.png.hasQuality)
    }
}
