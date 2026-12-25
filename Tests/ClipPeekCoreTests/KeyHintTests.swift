import XCTest
@testable import ClipPeekCore

final class KeyHintTests: XCTestCase {
    func testSymbols() {
        XCTAssertEqual(KeyHint("Return", "貼り付け").symbol, "↩\u{FE0E}")
        XCTAssertEqual(KeySymbols.symbol("⇧⌘Delete"), "⇧⌘⌫")
        XCTAssertEqual(KeySymbols.symbol("Esc"), "⎋")
        XCTAssertEqual(KeySymbols.symbol("Space"), "Space")
        XCTAssertEqual(KeySymbols.symbolWithName("⌘Delete"), "⌘⌫  ⌘Delete")
        XCTAssertEqual(KeySymbols.symbolWithName("⌘C"), "⌘C")
    }

    func testFittingCount() {
        let w = [50.0, 40, 30]
        // ちょうど入る（間隔も数える）
        XCTAssertEqual(KeyHintLayout.fittingCount(widths: w, spacing: 10, available: 140), 3)
        XCTAssertEqual(KeyHintLayout.fittingCount(widths: w, spacing: 10, available: 139), 2)
        XCTAssertEqual(KeyHintLayout.fittingCount(widths: w, spacing: 10, available: 1000), 3)
        // 1 つも入らない・何もない
        XCTAssertEqual(KeyHintLayout.fittingCount(widths: w, spacing: 10, available: 49), 0)
        XCTAssertEqual(KeyHintLayout.fittingCount(widths: [], spacing: 10, available: 100), 0)
        // 大事な順を守る。後ろの短いものだけを拾わない
        XCTAssertEqual(KeyHintLayout.fittingCount(widths: [50, 100, 5], spacing: 10, available: 80), 1)
    }
}
