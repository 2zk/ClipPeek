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

    /// 英数字と記号だけを半角にし、カタカナと日本語の記号は変えない
    func testToHalfwidth() {
        for (from, to) in [("ＡＺａｚ０９", "AZaz09"), ("！＃（）＋－～＼", "!#()+-~\\"), ("Ａ　Ｂ", "A B"), ("￥１００", "\u{A5}100"),
                           ("価格は１，０００円（税込）。", "価格は1,000円(税込)。")] {
            XCTAssertEqual(TextTransform.toHalfwidth.apply(from), to)
        }
        for s in ["アイウ", "ガギグ", "ー", "。、「」・", "〜−", "漢字ひらがな", "ｱｲｳｶﾞ", "abc 123"] {
            XCTAssertEqual(TextTransform.toHalfwidth.apply(s), s)
        }
    }

    /// 半角カナも全角にし、濁点は前の文字と 1 文字にまとめる
    func testToFullwidth() {
        for (from, to) in [("ABC abc 123", "ＡＢＣ　ａｂｃ　１２３"), ("!#()+-~\\", "！＃（）＋－～＼"), ("\u{A5}100", "￥１００"),
                           ("ｱｲｳｰ｡､｢｣", "アイウー。、「」"), ("ｶﾞﾊﾟ", "\u{30AC}\u{30D1}"), ("アイウ。", "アイウ。")] {
            XCTAssertEqual(TextTransform.toFullwidth.apply(from).map { Array($0.unicodeScalars) }, Array(to.unicodeScalars))
        }
    }

    func testCounts() {
        XCTAssertEqual(TextTransforms.counts("あい\nう").chars, 3)
        XCTAssertEqual(TextTransforms.counts("あい\nう").lines, 2)
    }
}
