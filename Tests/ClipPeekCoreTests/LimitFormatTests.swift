import XCTest
@testable import ClipPeekCore

/// 履歴数の上限や保存期間の欄（SPEC 11.2）
final class LimitFormatTests: XCTestCase {
    private func read(_ s: String) -> Int? { LimitFormat.value(from: s, current: 77) }

    func testReadsNumbers() {
        XCTAssertEqual(read("500"), 500)
        XCTAssertEqual(read(" 1,000 "), 1000)
        XCTAssertEqual(read("５００"), 500)
        XCTAssertEqual(read("１，０００"), 1000)
    }

    func testEmptyAndZeroMeanUnlimited() {
        for s in ["", " ", "0", "-5"] { XCTAssertNil(read(s), s) }
    }

    /// 読めないものを無制限と取り違えない
    func testKeepsCurrentValueForOtherText() {
        for s in ["abc", "10件", "1.5", "99999999999999999999"] {
            XCTAssertEqual(read(s), 77, s)
            XCTAssertNil(LimitFormat.value(from: s, current: nil), s)
        }
    }

    func testRoundTrip() {
        for v in [nil, 1, 1000, 1_000_000] as [Int?] { XCTAssertEqual(read(LimitFormat.text(v)), v) }
    }
}
