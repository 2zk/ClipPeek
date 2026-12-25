import XCTest
@testable import ClipPeekCore

/// 読み取った行の並べ方（SPEC 8.4）
final class OCRLayoutTests: XCTestCase {
    private func line(_ t: String, x: CGFloat, y: CGFloat, w: CGFloat = 100, h: CGFloat = 10) -> RecognizedLine {
        RecognizedLine(text: t, rect: CGRect(x: x, y: y, width: w, height: h))
    }

    func testArrangeTopToBottomAndLeftToRight() {
        let lines = [
            line("二行目", x: 0, y: 80),
            line("右", x: 200, y: 101),
            line("一行目", x: 0, y: 100),
        ]
        XCTAssertEqual(OCRLayout.arrange(lines), "一行目 右\n二行目")
    }

    func testArrangeInsertsBlankLineBetweenParagraphs() {
        let lines = [
            line("a", x: 0, y: 100),
            line("b", x: 0, y: 86),
            line("c", x: 0, y: 40),
        ]
        XCTAssertEqual(OCRLayout.arrange(lines), "a\nb\n\nc")
    }

    func testArrangeSkipsEmptyAndHandlesNone() {
        XCTAssertEqual(OCRLayout.arrange([]), "")
        XCTAssertEqual(OCRLayout.arrange([line("  ", x: 0, y: 0), line("x", x: 0, y: 10)]), "x")
    }

    func testApplyLineBreaks() {
        XCTAssertEqual(OCRLayout.apply("今日は\n晴れ", lineBreaks: .join), "今日は晴れ")
        XCTAssertEqual(OCRLayout.apply("hello\nworld", lineBreaks: .join), "hello world")
        XCTAssertEqual(OCRLayout.apply("a\nb", lineBreaks: .keep), "a\nb")
    }
}

/// 隠す候補（SPEC 9.1）
final class RedactionDetectorTests: XCTestCase {
    private func kinds(_ s: String) -> [RedactionDetector.Kind] { RedactionDetector.matches(in: s).map(\.kind) }
    private func texts(_ s: String) -> [String] { RedactionDetector.matches(in: s).map(\.text) }

    func testDetectsEmailWithoutDoubleCountingDomain() {
        XCTAssertEqual(texts("連絡先: taro.yamada@example.co.jp まで"), ["taro.yamada@example.co.jp"])
        XCTAssertEqual(kinds("taro@example.com"), [.email])
    }

    func testDetectsURLs() {
        XCTAssertEqual(texts("詳しくは https://example.com/a?b=1 を見てください"), ["https://example.com/a?b=1"])
        XCTAssertEqual(kinds("www.example.org"), [.url])
        XCTAssertEqual(kinds("see example.com/path"), [.url])
    }

    func testDetectsPhoneNumbers() {
        XCTAssertEqual(texts("TEL 03-1234-5678"), ["03-1234-5678"])
        XCTAssertEqual(kinds("携帯 090-1234-5678"), [.phone])
        XCTAssertEqual(kinds("09012345678"), [.phone])
        XCTAssertEqual(kinds("+81 90-1234-5678"), [.phone])
        // 短い数字や日付は拾わない
        XCTAssertEqual(kinds("2024-12-01"), [])
        XCTAssertEqual(kinds("1-2 3"), [])
    }

    func testDetectsCardOnlyWithValidChecksum() {
        XCTAssertEqual(kinds("4111 1111 1111 1111"), [.card])
        XCTAssertEqual(kinds("4111 1111 1111 1112"), [])
    }

    func testDetectsIPAndPostalCode() {
        XCTAssertEqual(kinds("server 192.168.0.10"), [.ipAddress])
        XCTAssertEqual(kinds("〒100-0001 東京都"), [.postalCode])
        XCTAssertEqual(kinds("version 1.2.3"), [])
    }

    func testMatchesAreSortedAndRangesPointIntoText() {
        let s = "a@b.jp と 03-1234-5678"
        let m = RedactionDetector.matches(in: s)
        XCTAssertEqual(m.map(\.kind), [.email, .phone])
        XCTAssertEqual(String(s[m[1].range]), "03-1234-5678")
    }
}
