import XCTest
@testable import ClipPeekCore

/// 英語で表示したときに日本語が残らないかを、ソースを読んで確かめる（SPEC 13.1）
final class LocalizationTests: XCTestCase {
    private struct Literal {
        var file: String
        var line: Int
        var text: String
        /// 外側の呼び出しの名前（内側から順）と、その何番目の引数か
        var calls: [(name: String, argument: Int)]

        func isInside(_ names: Set<String>) -> Bool { calls.contains { names.contains($0.name) } }
        var place: String { "\(file):\(line): \(text)" }
    }

    private static let sources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources")

    private static func hasJapanese(_ s: String) -> Bool {
        // かな、漢字、「、。「」」。全角の空白は、英語でも区切りに使う
        s.unicodeScalars.contains { (0x3001...0x3002).contains($0.value) || (0x300C...0x300F).contains($0.value)
            || (0x3040...0x30FF).contains($0.value) || (0x4E00...0x9FFF).contains($0.value) }
    }

    /// ソースの文字列を、どの呼び出しの中にあるかと合わせて取り出す
    private static func literals(_ source: String, file: String) -> [Literal] {
        let c = Array(source)
        var out: [Literal] = []
        var i = 0, line = 1

        func isWord(_ ch: Character) -> Bool { ch.isLetter || ch.isNumber || ch == "_" }
        func at(_ s: String, _ k: Int) -> Bool {
            let t = Array(s)
            return k + t.count <= c.count && Array(c[k..<(k + t.count)]) == t
        }

        /// stop の閉じ括弧（式展開の終わり）か、ファイルの終わりまで読む
        func code(_ outer: [(name: String, argument: Int)], untilParen: Bool) {
            var calls = outer
            let base = outer.count
            while i < c.count {
                if c[i] == "\n" { line += 1; i += 1; continue }
                if at("//", i) { while i < c.count, c[i] != "\n" { i += 1 }; continue }
                if at("/*", i) { while i < c.count, !at("*/", i) { if c[i] == "\n" { line += 1 }; i += 1 }; i += 2; continue }
                var hashes = 0
                while i + hashes < c.count, c[i + hashes] == "#" { hashes += 1 }
                if i + hashes < c.count, c[i + hashes] == "\"" { i += hashes; string(calls, hashes: hashes); continue }
                if hashes > 0 { i += hashes; continue }
                switch c[i] {
                case "(", "[", "{":
                    var k = i
                    while c[i] == "(", k > 0, isWord(c[k - 1]) { k -= 1 }
                    calls.append((String(c[k..<i]), 0))
                case ")", "]", "}":
                    if calls.count == base { if untilParen { i += 1; return } } else { calls.removeLast() }
                case ",":
                    if calls.count > base { calls[calls.count - 1].argument += 1 }
                default: break
                }
                i += 1
            }
        }

        func string(_ calls: [(name: String, argument: Int)], hashes: Int) {
            let start = line
            let close = (at("\"\"\"", i) ? "\"\"\"" : "\"") + String(repeating: "#", count: hashes)
            let escape = "\\" + String(repeating: "#", count: hashes)
            i += close.count - hashes
            var text = ""
            while i < c.count, !at(close, i) {
                if at(escape + "(", i) {
                    i += escape.count + 1
                    code(calls, untilParen: true)
                    text += "…"
                } else if at(escape, i) {
                    i += escape.count + 1
                } else {
                    if c[i] == "\n" { line += 1 }
                    text.append(c[i])
                    i += 1
                }
            }
            i += close.count
            out.append(Literal(file: file, line: start, text: text, calls: calls.reversed()))
        }

        code([], untilParen: false)
        return out
    }

    private static func literals(in target: String) throws -> [Literal] {
        let dir = sources.appendingPathComponent(target)
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(files.count, 10, "ソースが見つからない: \(dir.path)")
        return try files.flatMap { literals(try String(contentsOf: $0, encoding: .utf8), file: $0.lastPathComponent) }
    }

    /// 読み取りのしくみ自体が、見落としも取り違えもしないこと
    func testScannerFindsLiterals() {
        let source = #"""
        // "コメント"
        a(L("外 \(b("内", 1)) 側", "out")) /* "これも" */
        let r = #"正規 " 表現"#
        x("一", y: "二")
        """#
        let found = Self.literals(source, file: "t")
        XCTAssertEqual(found.map(\.text), ["内", "外 … 側", "out", "正規 \" 表現", "一", "二"])
        XCTAssertEqual(found.map(\.line), [2, 2, 2, 3, 4, 4])
        XCTAssertEqual(found.map { $0.calls.map(\.name) }, [["b", "L", "a"], ["L", "a"], ["L", "a"], [], ["x"], ["x"]])
        XCTAssertEqual(found.map { $0.calls.first?.argument }, [0, 0, 1, nil, 0, 1])
    }

    /// アプリ側: 画面に出る日本語は L か Bilingual で英語と並べて書く
    func testAppStringsHaveEnglish() throws {
        // 日英を並べて書いた文と、言語の名前
        let allowed: Set<String> = ["ClipPeek を開き直すと反映されます / Relaunch ClipPeek to apply", "開き直す / Relaunch", "日本語"]
        let missing = try Self.literals(in: "ClipPeek").filter {
            Self.hasJapanese($0.text) && !allowed.contains($0.text)
                && !$0.isInside(["L", "Bilingual", "NSLog"]) // 記録（NSLog）は開発者向け
                && !$0.file.hasSuffix("SelfTest.swift") && $0.file != "main.swift" && $0.file != "TestRun.swift" // 開発用の書き出しと、試験の仕掛け
        }
        XCTAssertEqual(missing.map(\.place), [])
    }

    /// Core: 日本語の表示名には、表（EnglishLabels）か Bilingual で英語を用意する
    func testCoreStringsHaveEnglish() throws {
        // 画面に出す文ではなく、利用者が書いたものを読むための言葉
        let keywords: Set<String> = ["か月", "ヶ月", "カ月", "ヵ月", "日", "週", "月", "年", "月初", "月末",
                                     "オン", "オフ", "複数行", "1行", "一行", "１行", "選択", "・"]
        let missing = try Self.literals(in: "ClipPeekCore").filter {
            Self.hasJapanese($0.text) && $0.file != "EnglishLabels.swift" && !keywords.contains($0.text)
                && !$0.isInside(["Bilingual", "NSRegularExpression"]) && !$0.text.contains("(?") // 正規表現
                && EnglishLabels.table[$0.text] == nil
        }
        XCTAssertEqual(missing.map(\.place), [])
    }

    /// 英語の側に日本語が混ざっていないこと。書き方の例として日本語を出すものだけは除く
    func testEnglishSideHasNoJapanese() throws {
        for (ja, en) in EnglishLabels.table { XCTAssertFalse(Self.hasJapanese(en), ja) }
        let mixed = try (Self.literals(in: "ClipPeek") + Self.literals(in: "ClipPeekCore")).filter { l in
            guard let call = l.calls.first, ["L", "Bilingual"].contains(call.name), call.argument == 1 else { return false }
            return Self.hasJapanese(l.text)
        }
        XCTAssertEqual(mixed.map(\.place), [])
    }

    func testEnglishTemplateKeywords() {
        // スニペットの題は、種類の言葉で始まっていてもよい
        for title in ["Single sign-on", "Choice", "選択肢の説明"] {
            XCTAssertEqual(SnippetTemplate.problems(in: "{{snippet:\(title)}}"), [], title)
        }
        let utc = TimeZone(identifier: "UTC")!
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = utc
        let date = Date(timeIntervalSince1970: 1_766_620_800) // 2025-12-25
        for (en, ja) in [("+1m month-start", "+1m 月初"), ("Month-End", "月末")] {
            XCTAssertEqual(try DateExpression(en).apply(to: date, calendar: cal), try DateExpression(ja).apply(to: date, calendar: cal))
        }
        for (en, ja) in [("{{a:multiline=x}}", "{{a:複数行=x}}"), ("{{a:Choice=x|y}}", "{{a:選択=x|y}}"), ("{{a:single}}", "{{a:1行}}")] {
            XCTAssertEqual(SnippetTemplate.problems(in: en), [])
            XCTAssertEqual(SnippetTemplate.prepare(body: en, raw: false).fields,
                           SnippetTemplate.prepare(body: ja, raw: false).fields, en)
        }
        XCTAssertEqual(SnippetTemplate.problems(in: "{{a:date}}").map(\.en), ["“date” isn’t a field type (use “multiline” or “choice”): {{a:date}}"])
        XCTAssertEqual(SnippetTemplate.problems(in: "{{date:choice}}").map(\.en), ["date is reserved for an automatic value and can’t be used as a field name"])
    }

    func testEnglishSampleAndConflictSuffix() {
        let sample = SnippetLibrary.sample(english: true)
        for (s, fields) in zip(sample.folders[0].snippets, [["name"], [], ["meeting", "attendees"]]) {
            XCTAssertEqual(SnippetTemplate.prepare(body: s.body, raw: false).fields.map(\.name), fields, s.title)
        }
        for s in (sample.folders + SnippetLibrary.sample().folders).flatMap(\.snippets) {
            XCTAssertEqual(SnippetTemplate.problems(in: s.body), [], s.title)
            XCTAssertTrue(SnippetTemplate.usesFields(s.body), s.title)
        }
        XCTAssertFalse(sample.folders.contains { f in Self.hasJapanese(f.title) || f.snippets.contains { Self.hasJapanese($0.title + $0.body) } })
        let id = UUID(), folder = UUID()
        func library(_ body: String) -> SnippetLibrary {
            SnippetLibrary(folders: [SnippetFolder(id: folder, title: "F", snippets: [Snippet(id: id, title: "a", body: body)])])
        }
        let r = SnippetSync.merge(base: library("0"), local: library("1"), remote: library("2"), remoteDeleted: [], english: true)
        XCTAssertEqual(r.merged.folders[0].snippets.map(\.title), ["a", "a (other Mac)"])
    }
}
