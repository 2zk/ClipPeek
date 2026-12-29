import XCTest
@testable import ClipPeekCore

final class MarkdownTests: XCTestCase {
    func testPlain() {
        let md = """
        # 見出し
        - **太字** と *斜体*
          - 入れ子
        1. 一つ目
        - [ ] やる
        - [x] やった
        > 引用
        [リンク](https://example.com)
        ```
        let a = 1 **x**
        ```
        """
        let expected = """
        見出し
        ・太字 と 斜体
          ・入れ子
        1. 一つ目
        ☐ やる
        ☑ やった
        引用
        リンク (https://example.com)
        let a = 1 **x**
        """
        XCTAssertEqual(Markdown.toPlain(md), expected)
    }

    func testHTMLStructure() {
        let html = Markdown.toHTML("a\n\n- x\n  - y\n- z\n1. n\n**b** <tag>")
        XCTAssertTrue(html.contains("<div>a</div><div><br></div>"))
        XCTAssertTrue(html.contains("<ul style=\"margin:0;padding-left:1.5em\"><li>x<ul style=\"margin:0\"><li>y</li></ul></li><li>z</li></ul>"), html)
        XCTAssertTrue(html.contains("<ol"))
        XCTAssertTrue(html.contains("<b>b</b> &lt;tag&gt;"))
        XCTAssertFalse(html.contains("<p"))
    }

    func testInlineDoesNotTouchSnakeCase() {
        XCTAssertEqual(Markdown.inlinePlain("snake_case_name and 2*3*4"), "snake_case_name and 2*3*4")
    }

    /// エディタの見た目で、コードやリンクの中を強調と取り違えない（変換と同じ決まり）
    func testInlineSpansMaskCodeAndLinks() {
        func bold(_ s: String) -> [NSRange] {
            let masked = Markdown.inlineSpans(s).masked
            XCTAssertEqual((masked as NSString).length, (s as NSString).length)
            return Markdown.regex(MarkdownPattern.boldAsterisk)!.matches(in: masked, range: NSRange(location: 0, length: (masked as NSString).length)).map(\.range)
        }
        XCTAssertEqual(bold("`a**b**c`"), [])
        XCTAssertEqual(Markdown.inlineHTML("`a**b**c`"), "<code style=\"font-family:Menlo,monospace\">a**b**c</code>")
        XCTAssertEqual(bold("[x](https://h/**a**/b) https://h/**c**"), [])
        // 斜体と _ の強調も同じ。外にあるものは、これまでどおり当たる
        func hits(_ pattern: String, _ s: String) -> Int {
            let masked = Markdown.inlineSpans(s).masked
            return Markdown.regex(pattern)!.numberOfMatches(in: masked, range: NSRange(location: 0, length: (masked as NSString).length))
        }
        for s in ["`_a_ *b* __c__`", "[x](https://h/_a_/*b*/__c__)", "https://h/_a_/*b*/__c__"] {
            for p in [MarkdownPattern.italicUnderscore, MarkdownPattern.italicAsterisk, MarkdownPattern.boldUnderscore] {
                XCTAssertEqual(hits(p, s), 0, "\(p) \(s)")
            }
        }
        XCTAssertEqual(hits(MarkdownPattern.italicUnderscore, "`x` _a_"), 1)
        XCTAssertEqual(hits(MarkdownPattern.italicAsterisk, "`x` *a*"), 1)
        XCTAssertEqual(hits(MarkdownPattern.boldUnderscore, "`x` __a__"), 1)
        // 強調の中にコードがあるときは、全体を強調にする。絵文字があっても位置はずれない
        XCTAssertEqual(bold("🍣**a `b` c**"), [NSRange(location: 2, length: 11)])
        let spans = Markdown.inlineSpans("`c` [l](u) https://h []() [a]()")
        XCTAssertEqual(spans.code, [NSRange(location: 0, length: 3)])
        XCTAssertEqual(spans.links, [NSRange(location: 4, length: 6), NSRange(location: 11, length: 9)])
        // 見出しは半角の空白とタブだけ
        XCTAssertNotNil("## 題".range(of: MarkdownPattern.headingMarker, options: .regularExpression))
        XCTAssertNil("#　題".range(of: MarkdownPattern.headingMarker, options: .regularExpression))
        XCTAssertEqual(Markdown.parse("#　題"), [.paragraph("#　題")])
    }

    func testRichTextToMarkdown() {
        let html = "<h1>Title</h1><p>Hello <b>bold</b> and <a href=\"https://e.com\">link</a></p><ul><li>one</li><li>two</li></ul><ol><li>a</li><li>b</li></ol>"
        let attr = RichText.attributed(rtf: nil, html: html)!
        let (md, _) = RichText.markdown(from: attr)
        XCTAssertTrue(md.contains("# Title"), md)
        XCTAssertTrue(md.contains("**bold**"), md)
        XCTAssertTrue(md.contains("[link](https://e.com"), md)
        XCTAssertTrue(md.contains("- one\n- two"), md)
        XCTAssertTrue(md.contains("1. a\n2. b"), md)
    }

    func testUnderscoresInFileNamesAndURLsAreKept() {
        XCTAssertEqual(Markdown.inlinePlain("__init__.py を開く"), "__init__.py を開く")
        XCTAssertEqual(Markdown.inlinePlain("a_b_c.txt"), "a_b_c.txt")
        XCTAssertEqual(Markdown.inlinePlain("https://example.com/_a_/b"), "https://example.com/_a_/b")
        XCTAssertEqual(Markdown.inlineHTML("[x](https://h/_a_/b)"), "<a href=\"https://h/_a_/b\">x</a>")
        XCTAssertEqual(Markdown.inlinePlain("_強調_ です"), "強調 です")
    }

    func testOperatorsAreNotEmphasis() {
        XCTAssertEqual(Markdown.inlinePlain("2 ** 3 ** 4"), "2 ** 3 ** 4")
        // 日本語の文中の ** は強調にする
        XCTAssertEqual(Markdown.inlineHTML("これは**重要**です"), "これは<b>重要</b>です")
    }

    func testControlCharacterDoesNotCrash() {
        XCTAssertEqual(Markdown.inlinePlain("x\u{1}7\u{1}y"), "x7y")
        XCTAssertEqual(Markdown.inlineHTML("`a` \u{1}5\u{1}"), "<code style=\"font-family:Menlo,monospace\">a</code> 5")
    }

    func testHeadingKeepsTrailingHashWithoutSpace() {
        XCTAssertEqual(Markdown.parse("# C#"), [.heading(level: 1, text: "C#")])
        XCTAssertEqual(Markdown.parse("## 見出し ##"), [.heading(level: 2, text: "見出し")])
    }

    func testFenceLine() {
        XCTAssertTrue(Markdown.isFenceLine("```"))
        XCTAssertTrue(Markdown.isFenceLine("  ```swift"))
        XCTAssertTrue(Markdown.isFenceLine("\t```"))
        XCTAssertFalse(Markdown.isFenceLine("a```"))
        XCTAssertFalse(Markdown.isFenceLine("``"))
        XCTAssertFalse(Markdown.isFenceLine(""))
    }

    /// Web の標準の見出し（本文の 2 倍・1.5 倍・1.17 倍）を、同じ段の見出しにする
    func testHeadingLevelsFromHTML() throws {
        let html = "<h1>one</h1><h2>two</h2><h3>three</h3><p>body text is the most common size here</p>"
        let attr = try XCTUnwrap(RichText.attributed(rtf: nil, html: html))
        let lines = RichText.markdown(from: attr).text.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.prefix(3), ["# one", "## two", "### three"])
    }
}
