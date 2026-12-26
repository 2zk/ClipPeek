import XCTest
@testable import ClipPeekCore

final class TransformTests: XCTestCase {
    func testJoinLines() {
        XCTAssertEqual(TextTransforms.joinLines("日本語の\n文章です\nand English\nwords"), "日本語の文章ですand English words")
        XCTAssertEqual(TextTransforms.joinLines("hello\r\nworld"), "hello world")
    }

    func testLineEndings() {
        XCTAssertEqual(TextTransforms.detectLineEnding("a\r\nb\nc").mixed, true)
        XCTAssertEqual(TextTransforms.normalizeLineEndings("a\r\nb\rc", to: .lf), "a\nb\nc")
        XCTAssertEqual(TextTransforms.normalizeLineEndings("a\nb", to: .crlf), "a\r\nb")
    }

    func testTrimAndCollapse() {
        XCTAssertEqual(TextTransforms.trimTrailing("a  \nb\t\n\n\n"), "a\nb")
        XCTAssertEqual(TextTransforms.collapseBlankLines("a\n\n\n\nb"), "a\n\nb")
        XCTAssertEqual(TextTransform.jsonCompact.apply("{\n \"a\": 1\n}"), "{\"a\":1}")
        XCTAssertEqual(TextTransform.toHalfwidth.apply("ＡＢＣ１２３"), "ABC123")
    }

    func testCounts() {
        XCTAssertEqual(TextTransforms.counts("あい\nう").chars, 3)
        XCTAssertEqual(TextTransforms.counts("あい\nう").lines, 2)
    }
}
