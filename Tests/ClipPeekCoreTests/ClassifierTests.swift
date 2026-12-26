import XCTest
@testable import ClipPeekCore

final class ClassifierTests: XCTestCase {
    func testURL() {
        if case .url(let u) = TextClassifier.classify("https://www.example.com/a/b?x=1") {
            XCTAssertEqual(TextClassifier.displayURL(u), "example.com/a/b")
        } else { XCTFail() }
        XCTAssertEqual(TextClassifier.classify("example.com を見て"), .plain)
    }

    func testColors() {
        XCTAssertEqual(TextClassifier.parseColor("#FF9500")?.hex, "#FF9500")
        XCTAssertEqual(TextClassifier.parseColor("#f00")?.hex, "#FF0000")
        XCTAssertEqual(TextClassifier.parseColor("rgb(255, 0, 0)")?.hex, "#FF0000")
        XCTAssertEqual(TextClassifier.parseColor("hsl(120, 100%, 50%)")?.hex, "#00FF00")
        XCTAssertNil(TextClassifier.parseColor("FF9500"))
        XCTAssertEqual(TextClassifier.parseColor("FF9500", allowBareHex: true)?.hex, "#FF9500")
        XCTAssertNil(TextClassifier.parseColor("#xyz"))
    }

    /// 全角の 16 進数は色とみなさない（isHexDigit は全角も通すため、以前は強制アンラップで落ちていた）
    func testFullWidthHexIsNotAColor() {
        XCTAssertNil(TextClassifier.parseColor("#ｆｆｆ"))
        XCTAssertNil(TextClassifier.parseColor("#１２３４５６"))
        XCTAssertNil(TextClassifier.parseColor("ｆｆｆｆｆｆ", allowBareHex: true))
        XCTAssertEqual(TextClassifier.classify("#ｆｆｆ"), .plain)
        XCTAssertEqual(TextClassifier.classify("ａｂｃｄｅｆ", allowBareHex: true), .plain)
    }

    func testColorOptions() {
        XCTAssertEqual(TextClassifier.classify("FF9500", allowBareHex: false, cssNames: false), .plain)
        XCTAssertEqual(TextClassifier.classify("FF9500", allowBareHex: true, cssNames: false), .color(RGBA(r: 1, g: 149.0 / 255, b: 0)))
        XCTAssertEqual(TextClassifier.classify("tomato", allowBareHex: false, cssNames: false), .plain)
        XCTAssertEqual(TextClassifier.classify("Tomato", allowBareHex: false, cssNames: true), .color(RGBA(r: 1, g: 99.0 / 255, b: 71.0 / 255)))
        XCTAssertEqual(TextClassifier.classify("tomato soup", allowBareHex: false, cssNames: true), .plain)
        XCTAssertEqual(CSSColorNames.table.count, 148)
    }
}
