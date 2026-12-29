import Foundation
import XCTest
@testable import ClipPeekCore

/// 穴埋めテンプレート（SPEC 7.3）
final class SnippetTemplateTests: XCTestCase {
    static let tokyo = TimeZone(identifier: "Asia/Tokyo")!

    static func calendar() -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = tokyo
        c.locale = Locale(identifier: "ja_JP")
        return c
    }

    static func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 10, _ min: Int = 5, _ s: Int = 30) -> Date {
        calendar().date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min, second: s))!
    }

    /// 2026-01-31（土）10:05:30、東京
    func context(now: Date = date(2026, 1, 31),
                 dateFormat: String = TemplateContext.defaultDateFormat,
                 clipboard: [String] = ["いま", "ひとつ前"],
                 snippets: [String: (String, Bool)] = [:]) -> TemplateContext {
        var n = 0
        return TemplateContext(now: now, calendar: Self.calendar(), locale: Locale(identifier: "ja_JP"), dateFormat: dateFormat,
                               clipboardText: { i in i >= 1 && i <= clipboard.count ? clipboard[i - 1] : nil },
                               snippet: { title in snippets[title].map { (body: $0.0, raw: $0.1) } },
                               makeUUID: { n += 1; return "UUID-\(n)" })
    }

    /// 読み取って書き出し、edits を元の本文に当てると text になることも確かめる
    @discardableResult
    func run(_ body: String, raw: Bool = false, title: String? = nil, context ctx: TemplateContext? = nil,
             text: [String: String] = [:], sections: [String: Bool] = [:],
             file: StaticString = #filePath, line: UInt = #line) -> (PreparedTemplate, TemplateOutput) {
        let p = SnippetTemplate.prepare(body: body, raw: raw, title: title, context: ctx ?? context())
        let out = p.render(text: text, sections: sections)
        var last = 0
        for e in out.edits {
            XCTAssertGreaterThanOrEqual(e.range.location, last, "edits が重なっているか、並んでいない", file: file, line: line)
            last = e.range.location + e.range.length
        }
        XCTAssertLessThanOrEqual(last, (body as NSString).length, file: file, line: line)
        let m = NSMutableString(string: body)
        for e in out.edits.reversed() { m.replaceCharacters(in: e.range, with: e.replacement) }
        XCTAssertEqual(m as String, out.text, "edits を当てた結果が text と違う", file: file, line: line)
        XCTAssertEqual(out.problems, p.problems, file: file, line: line)
        return (p, out)
    }

    func text(_ body: String, _ values: [String: String] = [:], sections: [String: Bool] = [:], context ctx: TemplateContext? = nil,
              file: StaticString = #filePath, line: UInt = #line) -> String {
        run(body, context: ctx, text: values, sections: sections, file: file, line: line).1.text
    }

    // MARK: 入力欄

    func testSingleLineField() {
        let (p, out) = run("拝啓 {{宛名}} 様", text: ["宛名": "山田"])
        XCTAssertEqual(p.fields, [TemplateField(name: "宛名", kind: .singleLine)])
        XCTAssertEqual(out.text, "拝啓 山田 様")
        XCTAssertEqual(out.edits, [TemplateEdit(range: NSRange(location: 3, length: 6), replacement: "山田")])
        XCTAssertNil(out.cursorOffsetFromEnd)
        XCTAssertTrue(p.problems.isEmpty)
    }

    func testInitialValuesAndMissingValues() {
        let (p, out) = run("{{宛名=山田 太郎}}/{{件名}}")
        XCTAssertEqual(p.fields, [TemplateField(name: "宛名", kind: .singleLine, initialText: "山田 太郎"),
                                  TemplateField(name: "件名", kind: .singleLine)])
        XCTAssertEqual(out.text, "山田 太郎/")
        XCTAssertEqual(text("{{宛名=山田}}", ["宛名": ""]), "")
    }

    func testMultiLineField() {
        let (p, _) = run("{{補足:複数行}}{{備考:複数行=特になし}}")
        XCTAssertEqual(p.fields, [TemplateField(name: "補足", kind: .multiLine),
                                  TemplateField(name: "備考", kind: .multiLine, initialText: "特になし")])
        XCTAssertEqual(text("[{{補足:複数行}}]", ["補足": "1\n2"]), "[1\n2]")
        XCTAssertEqual(text("{{備考:複数行=特になし}}"), "特になし")
    }

    func testChoiceField() {
        let (p, out) = run("{{宛名}}{{敬称:選択=様| さん |御中}}")
        XCTAssertEqual(p.fields[1], TemplateField(name: "敬称", kind: .choice(["様", "さん", "御中"]), initialText: "様"))
        XCTAssertEqual(out.text, "様")
        XCTAssertEqual(text("{{宛名}}{{敬称:選択=様|さん|御中}}", ["宛名": "田中", "敬称": "さん"]), "田中さん")
    }

    func testRepeatedNameIsAskedOnceAndFirstDefines() {
        let (p, out) = run("{{名前}}と{{名前:複数行=x}}と{{名前}}", text: ["名前": "A"])
        XCTAssertEqual(p.fields, [TemplateField(name: "名前", kind: .singleLine)])
        XCTAssertEqual(out.text, "AとAとA")
        XCTAssertEqual(out.edits.count, 3)
    }

    func testFieldOrderIsFirstAppearance() {
        let (p, _) = run("{{b}}{{a}}{{b}}{{#c}}{{d}}{{/c}}{{e:選択=1|2}}")
        XCTAssertEqual(p.fields.map(\.name), ["b", "a", "c", "d", "e"])
        XCTAssertEqual(p.fields[2], TemplateField(name: "c", kind: .section))
    }

    func testNamesAreTrimmed() {
        let (p, out) = run("{{ 宛名 }}/{{宛名}}", text: ["宛名": "X"])
        XCTAssertEqual(p.fields.map(\.name), ["宛名"])
        XCTAssertEqual(out.text, "X/X")
    }

    // MARK: そのままの文字

    func testEscape() {
        let (p, out) = run(#"\{{名前}} と {{名前}}"#, text: ["名前": "A"])
        XCTAssertEqual(out.text, "{{名前}} と A")
        XCTAssertEqual(p.fields.map(\.name), ["名前"])
        XCTAssertEqual(out.edits[0], TemplateEdit(range: NSRange(location: 0, length: 1), replacement: ""))
        XCTAssertEqual(text(#"${\{{ secrets.TOKEN }}"#), "${{{ secrets.TOKEN }}")
    }

    func testLiteralBraces() {
        for body in ["{{", "a {{ b", "{{}}", "{{ }}", "x}}", "{{a\nb}}", "}}{{", "{", "\\{", "a\\{b"] {
            let (p, out) = run(body)
            XCTAssertEqual(out.text, body, body)
            XCTAssertTrue(p.fields.isEmpty, body)
            XCTAssertTrue(p.problems.isEmpty, body)
            XCTAssertFalse(SnippetTemplate.usesFields(body), body)
        }
    }

    func testTripleBraceKeepsOuterBraces() {
        XCTAssertEqual(text("{{{x}}}", ["x": "1"]), "{1}")
    }

    func testRawSnippetIsNotParsed() {
        let body = "{{a}} ${{ github.sha }} {{date}} \\{{"
        let (p, out) = run(body, raw: true)
        XCTAssertTrue(p.fields.isEmpty)
        XCTAssertEqual(out.text, body)
        XCTAssertTrue(out.edits.isEmpty)
        XCTAssertEqual(run("", raw: true).1.text, "")
    }

    func testUsesFields() {
        XCTAssertTrue(SnippetTemplate.usesFields("{{a}}"))
        XCTAssertTrue(SnippetTemplate.usesFields("今日は {{date}}"))
        XCTAssertTrue(SnippetTemplate.usesFields("{{#a}}x{{/a}}"))
        XCTAssertTrue(SnippetTemplate.usesFields("{{snippet:署名}}"))
        XCTAssertFalse(SnippetTemplate.usesFields("ふつうの文"))
        XCTAssertFalse(SnippetTemplate.usesFields(#"\{{a}}"#))
        XCTAssertFalse(SnippetTemplate.usesFields("{{date=1}}"))
    }

    /// 履歴から登録するとき、\\{{ だけを含む本文も、そのまま貼る設定にする
    func testNeedsRaw() {
        XCTAssertTrue(SnippetTemplate.needsRaw(#"\{{a}}"#))
        XCTAssertTrue(SnippetTemplate.needsRaw("{{a}}"))
        XCTAssertFalse(SnippetTemplate.needsRaw("ふつうの文"))
    }

    // MARK: 問題

    func testReservedNamesAreReported() {
        let (p, out) = run("{{date=明日}} {{#Time}}x{{/Time}} {{uuid:選択=a|b}}")
        XCTAssertEqual(p.problems.map(\.ja), [
            "date は自動で入る値の名前なので、入力欄の名前には使えません",
            "Time は自動で入る値の名前なので、入力欄の名前には使えません",
            "uuid は自動で入る値の名前なので、入力欄の名前には使えません",
        ])
        XCTAssertTrue(p.fields.isEmpty)
        XCTAssertEqual(out.text, "{{date=明日}} {{#Time}}x{{/Time}} {{uuid:選択=a|b}}")
        XCTAssertEqual(SnippetTemplate.problems(in: "{{snippet:複数行}} {{CURSOR=1}}").map(\.ja), [
            "snippet は自動で入る値の名前なので、入力欄の名前には使えません",
            "CURSOR は自動で入る値の名前なので、入力欄の名前には使えません",
        ])
    }

    func testUnclosedAndUnmatchedSections() {
        let (p, out) = run("{{#a}}x")
        XCTAssertEqual(p.problems.map(\.ja), ["{{#a}} を閉じる {{/a}} がありません"])
        XCTAssertEqual(out.text, "{{#a}}x")
        XCTAssertTrue(p.fields.isEmpty)

        XCTAssertEqual(SnippetTemplate.problems(in: "x{{/a}}").map(\.ja), ["{{/a}} に対応する {{#a}} がありません"])
        // 交差: a は組になり、b は閉じていない・対応がない
        let (q, qo) = run("{{#a}}1{{#b}}2{{/a}}3{{/b}}", sections: ["a": true])
        XCTAssertEqual(Set(q.problems.map(\.ja)), ["{{#b}} を閉じる {{/b}} がありません", "{{/b}} に対応する {{#b}} がありません"])
        XCTAssertEqual(qo.text, "1{{#b}}23{{/b}}")
    }

    func testOtherProblems() {
        XCTAssertEqual(SnippetTemplate.problems(in: "{{a:日付}}").map(\.ja), ["入力欄の種類「日付」は使えません（使えるのは「複数行」と「選択」）: {{a:日付}}"])
        XCTAssertEqual(SnippetTemplate.problems(in: "{{a:選択}}").map(\.ja), ["{{a:選択}} に選択肢がありません。{{a:選択=様|さん}} のように書いてください"])
        XCTAssertEqual(SnippetTemplate.problems(in: "{{date:+3x}}").map(\.ja), ["日付の指定「+3x」は読めません（使えるのは +3d、-2w、+1m、+1y、月初、月末）: {{date:+3x}}"])
        XCTAssertEqual(SnippetTemplate.problems(in: "{{clipboard:0}}").map(\.ja), ["{{clipboard:0}} の番号は 1 以上の数にしてください"])
        XCTAssertEqual(SnippetTemplate.problems(in: "{{time:x}}{{uuid|x}}").map(\.ja), ["{{time:x}} は読めません", "{{uuid|x}} は読めません"])
        XCTAssertEqual(SnippetTemplate.problems(in: "{{snippet}}").count, 1)
        XCTAssertEqual(SnippetTemplate.problems(in: "{{=1}}").map(\.ja), ["名前のない入力欄 {{=1}} があります"])
        XCTAssertEqual(SnippetTemplate.problems(in: "{{#a=たぶん}}x{{/a}}").map(\.ja), ["{{#a=たぶん}} の初期値は「オン」か「オフ」にしてください"])
        // 同じ問題は 1 回だけ
        XCTAssertEqual(SnippetTemplate.problems(in: "{{date=1}}{{date=2}}").count, 1)
        // 読めない {{…}} はそのまま出す
        XCTAssertEqual(text("{{date:+3x}}"), "{{date:+3x}}")
        // 題があるかどうかは編集画面では見ない
        XCTAssertEqual(SnippetTemplate.problems(in: "{{snippet:ないもの}}").map(\.ja), [])
        XCTAssertEqual(SnippetTemplate.problems(in: "ふつうの {{宛名}} 様").map(\.ja), [])
    }

    func testSameNameForFieldAndSectionIsReported() {
        let (p, out) = run("{{#a}}x{{/a}}{{a}}", sections: ["a": true])
        XCTAssertEqual(p.problems.map(\.ja), ["「a」が、入力欄と段落の出し入れの両方に使われています"])
        XCTAssertEqual(p.fields, [TemplateField(name: "a", kind: .section)])
        XCTAssertEqual(out.text, "x{{a}}")
        let (q, qo) = run("{{a}}{{#a}}x{{/a}}", text: ["a": "1"])
        XCTAssertEqual(q.fields.map(\.kind), [.singleLine])
        XCTAssertEqual(qo.text, "1{{#a}}x{{/a}}")
    }

    // MARK: 段落の出し入れ

    func testSectionInline() {
        let body = "本文{{#追記}}追記です{{/追記}}。"
        let (p, off) = run(body)
        XCTAssertEqual(p.fields, [TemplateField(name: "追記", kind: .section, initiallyOn: false)])
        XCTAssertEqual(off.text, "本文。")
        XCTAssertEqual(off.edits.count, 1)
        let on = run(body, sections: ["追記": true]).1
        XCTAssertEqual(on.text, "本文追記です。")
        XCTAssertEqual(on.edits.count, 2)
    }

    func testSectionInitiallyOn() {
        let (p, out) = run("A{{#a=オン}}B{{/a}}{{#b=on}}C{{/b}}{{#c=オフ}}D{{/c}}")
        XCTAssertEqual(p.fields.map(\.initiallyOn), [true, true, false])
        XCTAssertEqual(out.text, "ABC")
        XCTAssertEqual(text("A{{#a=オン}}B{{/a}}", sections: ["a": false]), "A")
    }

    func testSectionBlankLineRule() {
        let paragraph = "前\n{{#a}}\n中\n{{/a}}\n後"
        XCTAssertEqual(text(paragraph), "前\n後")
        XCTAssertEqual(text(paragraph, sections: ["a": true]), "前\n中\n後")
        // 1 行の段落
        XCTAssertEqual(text("前\n{{#a}}中{{/a}}\n後"), "前\n後")
        XCTAssertEqual(text("前\n{{#a}}中{{/a}}\n後", sections: ["a": true]), "前\n中\n後")
        // 文末と文頭
        XCTAssertEqual(text("前\n{{#a}}中{{/a}}"), "前")
        XCTAssertEqual(text("前\n{{#a}}\n中\n{{/a}}", sections: ["a": true]), "前\n中")
        XCTAssertEqual(text("{{#a}}中{{/a}}\n後"), "後")
        XCTAssertEqual(text("{{#a}}中{{/a}}"), "")
        // 消す改行は 1 つだけ。空行で区切った段落は、空行も段落の中に入れて書く
        XCTAssertEqual(text("前\n\n{{#a}}中{{/a}}\n\n後"), "前\n\n\n後")
        XCTAssertEqual(text("前\n\n{{#a}}中\n\n{{/a}}後"), "前\n\n後")
        XCTAssertEqual(text("前\n\n{{#a}}中\n\n{{/a}}後", sections: ["a": true]), "前\n\n中\n\n後")
        // 行の途中なら改行は消さない
        XCTAssertEqual(text("前{{#a}}中{{/a}}\n後"), "前\n後")
        XCTAssertEqual(text("前\n{{#a}}中{{/a}}後"), "前\n後")
        // \r\n
        XCTAssertEqual(text("前\r\n{{#a}}中{{/a}}\r\n後"), "前\r\n後")
        XCTAssertEqual(text("前\r\n{{#a}}中{{/a}}"), "前")
    }

    func testConsecutiveRemovedSections() {
        XCTAssertEqual(text("A\n{{#a}}x{{/a}}\n{{#b}}y{{/b}}\nB"), "A\nB")
        XCTAssertEqual(text("A\n{{#a}}x{{/a}}\n{{#b}}y{{/b}}"), "A")
        XCTAssertEqual(text("A\n{{#a}}x{{/a}}\n{{#b}}y{{/b}}\nB", sections: ["b": true]), "A\ny\nB")
        XCTAssertEqual(text("前\n{{#a}}x{{/a}}{{#b}}y{{/b}}\n後"), "前\n後")
    }

    func testNestedSections() {
        let body = "{{#外}}外1\n{{#内}}内\n{{/内}}外2{{/外}}"
        XCTAssertEqual(text(body), "")
        XCTAssertEqual(text(body, sections: ["外": true]), "外1\n外2")
        XCTAssertEqual(text(body, sections: ["外": true, "内": true]), "外1\n内\n外2")
        XCTAssertEqual(text(body, sections: ["内": true]), "")
        let (p, _) = run(body)
        XCTAssertEqual(p.fields.map(\.name), ["外", "内"])
    }

    func testFieldsInsideSection() {
        let body = "{{宛名}}様\n{{#添付}}添付の{{ファイル名}}をご確認ください。\n{{/添付}}以上"
        let (p, off) = run(body, text: ["宛名": "山田", "ファイル名": "見積書"])
        XCTAssertEqual(p.fields.map(\.name), ["宛名", "添付", "ファイル名"])
        XCTAssertEqual(off.text, "山田様\n以上")
        let on = run(body, text: ["宛名": "山田", "ファイル名": "見積書"], sections: ["添付": true]).1
        XCTAssertEqual(on.text, "山田様\n添付の見積書をご確認ください。\n以上")
    }

    func testSectionSameNameTwice() {
        let (p, out) = run("{{#a}}1{{/a}}-{{#a}}2{{/a}}", sections: ["a": true])
        XCTAssertEqual(p.fields.count, 1)
        XCTAssertEqual(out.text, "1-2")
    }

    // MARK: 自動で入る値

    func testDate() {
        XCTAssertEqual(text("{{date}}"), "2026-01-31")
        XCTAssertEqual(text("{{DATE}}"), "2026-01-31")
        XCTAssertEqual(text("{{date}}", context: context(dateFormat: "yyyy年M月d日(E)")), "2026年1月31日(土)")
        XCTAssertEqual(text("{{date:+3d}}"), "2026-02-03")
        XCTAssertEqual(text("{{date:-2w}}"), "2026-01-17")
        XCTAssertEqual(text("{{date:+1y}}"), "2027-01-31")
        XCTAssertEqual(text("{{date:-1d}}"), "2026-01-30")
        XCTAssertEqual(text("{{date:月初}}"), "2026-01-01")
        XCTAssertEqual(text("{{date:月末}}"), "2026-01-31")
        XCTAssertEqual(text("{{date:+1m 月初}}"), "2026-02-01")
        XCTAssertEqual(text("{{date:+1m 月末}}"), "2026-02-28")
        XCTAssertEqual(text("{{date:月初 -1d}}"), "2025-12-31")
        XCTAssertEqual(text("{{date:+3日}}"), "2026-02-03")
    }

    func testDateMonthClamping() {
        XCTAssertEqual(text("{{date:+1m}}"), "2026-02-28")
        XCTAssertEqual(text("{{date:+1m}}", context: context(now: Self.date(2028, 1, 31))), "2028-02-29")
        XCTAssertEqual(text("{{date:+1y}}", context: context(now: Self.date(2028, 2, 29))), "2029-02-28")
        XCTAssertEqual(text("{{date:+1m}}", context: context(now: Self.date(2026, 3, 31))), "2026-04-30")
        XCTAssertEqual(text("{{date:月末}}", context: context(now: Self.date(2028, 2, 3))), "2028-02-29")
    }

    func testDateFormatOverride() {
        XCTAssertEqual(text("{{date:+3d|M月d日}}"), "2月3日")
        XCTAssertEqual(text("{{date|M/d}}"), "1/31")
        XCTAssertEqual(text("{{date|}}"), "2026-01-31")
        XCTAssertEqual(text("{{date:月初|yyyy/MM/dd HH:mm}}"), "2026/01/01 10:05")
    }

    func testTime() {
        XCTAssertEqual(text("{{time}}"), "10:05")
        XCTAssertEqual(text("{{time|HH:mm:ss}}"), "10:05:30")
        XCTAssertEqual(text("{{Time}}"), "10:05")
    }

    func testClipboard() {
        XCTAssertEqual(text("[{{clipboard}}][{{clipboard:1}}][{{clipboard:2}}][{{clipboard:3}}]"), "[いま][いま][ひとつ前][]")
        XCTAssertEqual(text("{{clipboard}}", context: context(clipboard: [])), "")
    }

    func testUUIDIsNewForEachToken() {
        XCTAssertEqual(text("{{uuid}} {{uuid}}"), "UUID-1 UUID-2")
        let real = SnippetTemplate.prepare(body: "{{uuid}}", raw: false).render().text
        XCTAssertNotNil(UUID(uuidString: real))
    }

    func testAutoValuesAreNotFields() {
        let (p, _) = run("{{date}}{{time}}{{clipboard}}{{cursor}}{{uuid}}")
        XCTAssertTrue(p.fields.isEmpty)
        XCTAssertTrue(p.problems.isEmpty)
    }

    // MARK: カーソル

    func testCursor() {
        let (_, out) = run("ab{{cursor}}cd")
        XCTAssertEqual(out.text, "abcd")
        XCTAssertEqual(out.cursorOffsetFromEnd, 2)
        XCTAssertEqual(run("abcd{{cursor}}").1.cursorOffsetFromEnd, 0)
        XCTAssertEqual(run("{{cursor}}abcd").1.cursorOffsetFromEnd, 4)
        XCTAssertNil(run("abcd").1.cursorOffsetFromEnd)
    }

    func testCursorCountsCharacters() {
        // 絵文字（ZWJ でつないだ家族）、結合文字、国旗はそれぞれ 1 文字
        let (_, out) = run("a{{cursor}}👨‍👩‍👧e\u{301}🇯🇵\n{{名前}}", text: ["名前": "🍣x"])
        XCTAssertEqual(out.text, "a👨‍👩‍👧e\u{301}🇯🇵\n🍣x")
        XCTAssertEqual(out.cursorOffsetFromEnd, 6)
    }

    func testOnlyFirstCursorCounts() {
        let (_, out) = run("a{{cursor}}b{{cursor}}c")
        XCTAssertEqual(out.text, "abc")
        XCTAssertEqual(out.cursorOffsetFromEnd, 2)
    }

    func testCursorInRemovedSectionIsIgnored() {
        XCTAssertNil(run("a{{#s}}{{cursor}}b{{/s}}c").1.cursorOffsetFromEnd)
        XCTAssertEqual(run("a{{#s}}{{cursor}}b{{/s}}c", sections: ["s": true]).1.cursorOffsetFromEnd, 2)
        // カーソルの後ろの段落が消えても、位置は合う
        let (_, out) = run("前\n{{cursor}}中\n{{#s}}x{{/s}}\n後")
        XCTAssertEqual(out.text, "前\n中\n後")
        XCTAssertEqual(out.cursorOffsetFromEnd, 3)
    }

    // MARK: 入れ子のスニペット

    func testNestedSnippet() {
        let ctx = context(snippets: ["署名": ("山田\n{{date}}", false)])
        let (p, out) = run("本文\n{{snippet:署名}}", context: ctx)
        XCTAssertEqual(out.text, "本文\n山田\n2026-01-31")
        XCTAssertEqual(out.edits, [TemplateEdit(range: NSRange(location: 3, length: 14), replacement: "山田\n2026-01-31")])
        XCTAssertTrue(p.problems.isEmpty)
        XCTAssertTrue(p.fields.isEmpty)
    }

    func testNestedRawSnippetIsInsertedAsIs() {
        let ctx = context(snippets: ["CI": ("${{ github.sha }} {{date}}", true)])
        XCTAssertEqual(text("{{snippet:CI}}", context: ctx), "${{ github.sha }} {{date}}")
    }

    func testNestedSnippetFieldsJoinTheForm() {
        let ctx = context(snippets: ["締め": ("{{担当}}より {{宛名}}様{{#追伸}}\n追伸{{/追伸}}{{cursor}}", false)])
        let (p, out) = run("{{宛名}}様\n{{snippet:締め}}\n{{件名}}", context: ctx,
                           text: ["宛名": "山田", "担当": "佐藤", "件名": "見積"], sections: ["追伸": true])
        XCTAssertEqual(p.fields.map(\.name), ["宛名", "担当", "追伸", "件名"])
        XCTAssertEqual(out.text, "山田様\n佐藤より 山田様\n追伸\n見積")
        XCTAssertEqual(out.cursorOffsetFromEnd, 3)
        XCTAssertEqual(out.edits.count, 3)
    }

    func testMissingNestedSnippet() {
        let (p, out) = run("A{{snippet:ない}}B")
        XCTAssertEqual(out.text, "AB")
        XCTAssertEqual(p.problems.map(\.ja), ["スニペット「ない」が見つかりません"])
    }

    func testNestedSnippetCycle() {
        let ctx = context(snippets: ["A": ("a{{snippet:B}}", false), "B": ("b{{snippet:A}}", false)])
        let (p, out) = run("a{{snippet:B}}", title: "A", context: ctx)
        XCTAssertEqual(out.text, "ab")
        XCTAssertEqual(p.problems.map(\.ja), ["スニペット「B」: スニペット「A」を入れると堂々めぐりになるため、入れられません"])
        // 題を渡さなくても、2 回目で止まる
        let (q, qo) = run("{{snippet:A}}", context: ctx)
        XCTAssertEqual(qo.text, "ab")
        XCTAssertEqual(q.problems.count, 1)
        // 自分自身
        let selfCtx = context(snippets: ["S": ("s{{snippet:S}}", false)])
        XCTAssertEqual(text("{{snippet:S}}", context: selfCtx), "s")
    }

    func testNestedSnippetDepthLimit() {
        var snippets: [String: (String, Bool)] = [:]
        for i in 1...7 { snippets["s\(i)"] = ("\(i){{snippet:s\(i + 1)}}", false) }
        snippets["s8"] = ("8", false)
        let ctx = context(snippets: snippets)
        // 5 段までは入る
        let (p, out) = run("{{snippet:s1}}", context: ctx)
        XCTAssertEqual(out.text, "12345")
        XCTAssertEqual(p.problems.map(\.ja), ["スニペット「s5」: {{snippet:s6}} は入れ子が深すぎるため入れられません（5 段まで）"])
        snippets["s5"] = ("5", false)
        XCTAssertTrue(run("{{snippet:s1}}", context: context(snippets: snippets)).0.problems.isEmpty)
    }

    func testNestedSnippetProblemsArePrefixed() {
        let ctx = context(snippets: ["x": ("{{date=1}}", false)])
        let (p, out) = run("{{snippet:x}}", context: ctx)
        XCTAssertEqual(p.problems.map(\.ja), ["スニペット「x」: date は自動で入る値の名前なので、入力欄の名前には使えません"])
        XCTAssertEqual(out.text, "{{date=1}}")
    }

    func testNestedSnippetSectionBlankLineRuleIsLocal() {
        let ctx = context(snippets: ["締め": ("{{#追伸}}追伸\n{{/追伸}}以上", false)])
        XCTAssertEqual(text("本文\n{{snippet:締め}}", context: ctx), "本文\n以上")
    }

    // MARK: DateExpression

    func testDateExpressionParse() throws {
        XCTAssertEqual(try DateExpression("").steps, [])
        XCTAssertEqual(try DateExpression("+3d -2w +1m +1y 月初 月末").steps,
                       [.days(3), .weeks(-2), .months(1), .years(1), .startOfMonth, .endOfMonth])
        XCTAssertEqual(try DateExpression("3D　+2週 -1か月 +1ヶ月 +1年").steps,
                       [.days(3), .weeks(2), .months(-1), .months(1), .years(1)])
        XCTAssertThrowsError(try DateExpression("+3x")) { XCTAssertEqual($0 as? DateExpression.ParseError, .unknown("+3x")) }
        XCTAssertThrowsError(try DateExpression("+d"))
        XCTAssertThrowsError(try DateExpression("月中"))
        XCTAssertThrowsError(try DateExpression("+1m+1d"))
    }

    func testDateExpressionApply() throws {
        let cal = Self.calendar()
        let jan31 = Self.date(2026, 1, 31)
        func day(_ d: Date) -> String {
            let c = cal.dateComponents([.year, .month, .day, .hour, .minute], from: d)
            return "\(c.year!)-\(c.month!)-\(c.day!) \(c.hour!):\(c.minute!)"
        }
        XCTAssertEqual(day(try DateExpression("+1m").apply(to: jan31, calendar: cal)), "2026-2-28 10:5")
        XCTAssertEqual(day(try DateExpression("+1m +1m").apply(to: jan31, calendar: cal)), "2026-3-28 10:5")
        XCTAssertEqual(day(try DateExpression("+2m").apply(to: jan31, calendar: cal)), "2026-3-31 10:5")
        XCTAssertEqual(day(try DateExpression("月末 +1m 月末").apply(to: Self.date(2026, 2, 10), calendar: cal)), "2026-3-31 10:5")
        XCTAssertEqual(day(try DateExpression("-1m 月初").apply(to: Self.date(2026, 1, 15), calendar: cal)), "2025-12-1 10:5")
        XCTAssertEqual(day(try DateExpression("+1w").apply(to: Self.date(2026, 12, 28), calendar: cal)), "2027-1-4 10:5")
    }

    // MARK: 編集の当て方（書式付きの本文用）

    func testEditsApplyToAttributedString() {
        let body = "{{宛名}}様\n{{#a}}消える{{/a}}\n😀{{cursor}}"
        let (_, out) = run(body, text: ["宛名": "山田"])
        let attr = NSMutableAttributedString(string: body)
        attr.addAttribute(.link, value: "x", range: NSRange(location: (body as NSString).length - 2 - 10, length: 2))
        for e in out.edits.reversed() { attr.replaceCharacters(in: e.range, with: e.replacement) }
        XCTAssertEqual(attr.string, out.text)
        XCTAssertEqual(out.text, "山田様\n😀")
        XCTAssertEqual(out.cursorOffsetFromEnd, 0)
    }
}

/// スニペットの項目追加
final class SnippetModelTests: XCTestCase {
    // MARK: 編集画面のツリー（SPEC 7.1）

    func testOutlineRevealsSelectedSnippet() {
        let lib = panelLibrary()
        let shell = lib.folders[0], template = lib.folders[4]
        var outline = SnippetOutline()
        // フォルダを選んだだけでは開かない
        outline.reveal(shell.id, in: lib)
        outline.reveal(nil, in: lib)
        outline.reveal(UUID(), in: lib)
        XCTAssertEqual(outline.expanded, [])
        outline.reveal(template.snippets[1].id, in: lib)
        XCTAssertEqual(outline.expanded, [template.id])
    }

    func testCollapsingFolderSelectsItWhenSelectionIsInside() {
        let lib = panelLibrary()
        let shell = lib.folders[0], template = lib.folders[4]
        var outline = SnippetOutline()
        XCTAssertEqual(outline.setExpanded(true, folder: shell.id, selection: shell.id, in: lib), shell.id)
        XCTAssertEqual(outline.setExpanded(true, folder: template.id, selection: nil, in: lib), nil)
        XCTAssertEqual(outline.expanded, [shell.id, template.id])
        // 中のスニペットを選んでいるフォルダをたたむと、フォルダを選ぶ
        XCTAssertEqual(outline.setExpanded(false, folder: shell.id, selection: shell.snippets[0].id, in: lib), shell.id)
        // ほかのフォルダを選んでいるときは、選択を変えない
        XCTAssertEqual(outline.setExpanded(false, folder: template.id, selection: shell.snippets[0].id, in: lib), shell.snippets[0].id)
        XCTAssertEqual(outline.expanded, [])
    }

    // MARK: パネルの一覧（SPEC 7.2）

    private func panelLibrary() -> SnippetLibrary {
        SnippetLibrary(folders: [
            SnippetFolder(title: "shell", snippets: [Snippet(title: "一覧", body: "ls -la"), Snippet(title: "隠す", body: "ls", enabled: false)]),
            SnippetFolder(title: "無効", enabled: false, snippets: [Snippet(title: "x", body: "ls")]),
            SnippetFolder(title: "空"),
            SnippetFolder(title: "中身がすべて無効", snippets: [Snippet(title: "y", body: "ls", enabled: false)]),
            SnippetFolder(title: "template", snippets: [Snippet(title: "begin - end", body: "begin"), Snippet(title: "表示", body: "ls -1")]),
        ])
    }

    private func titles(_ entries: [SnippetLibrary.PanelEntry]) -> [String] {
        entries.map {
            switch $0 {
            case .folder(let f): return "[\(f.title)]"
            case .snippet(let f, let s): return "\(f.title)/\(s.title)"
            }
        }
    }

    func testPanelListsFoldersFirst() {
        // 無効なフォルダと、出せるスニペットのないフォルダは並べない
        XCTAssertEqual(titles(panelLibrary().panelEntries(in: nil)), ["[shell]", "[template]"])
        XCTAssertEqual(SnippetLibrary().panelEntries(in: nil), [])
    }

    func testPanelListsSnippetsInsideFolder() {
        let lib = panelLibrary()
        XCTAssertEqual(titles(lib.panelEntries(in: lib.folders[0].id)), ["shell/一覧"])
        XCTAssertEqual(titles(lib.panelEntries(in: lib.folders[4].id)), ["template/begin - end", "template/表示"])
        // 無効なフォルダや、消したフォルダの中は空
        XCTAssertEqual(lib.panelEntries(in: lib.folders[1].id), [])
        XCTAssertEqual(lib.panelEntries(in: UUID()), [])
    }

    func testPanelSearchListsSnippetsNotFolders() {
        let lib = panelLibrary()
        XCTAssertEqual(titles(lib.panelEntries(in: nil, query: "ls")), ["shell/一覧", "template/表示"])
        XCTAssertEqual(titles(lib.panelEntries(in: lib.folders[4].id, query: "ls")), ["template/表示"])
    }

    /// 画面からは id で書き換える（編集の途中で並びが変わっても、別のスニペットを書き換えない）
    func testUpdateByID() {
        let a = Snippet(title: "a", body: "1"), b = Snippet(title: "b", body: "2")
        let f1 = SnippetFolder(title: "F1", snippets: [a]), f2 = SnippetFolder(title: "F2", snippets: [b])
        var lib = SnippetLibrary(folders: [f1, f2])
        XCTAssertTrue(lib.updateSnippet(b.id) { $0.title = "B" })
        // 並びが変わった後も、同じスニペットに当たる
        lib.moveSnippet(b.id, toFolder: f1.id, at: 0)
        XCTAssertTrue(lib.updateSnippet(b.id) { $0.body = "3" })
        XCTAssertEqual(lib.snippet(id: b.id)?.title, "B")
        XCTAssertEqual(lib.snippet(id: b.id)?.body, "3")
        XCTAssertEqual(lib.snippet(id: a.id), a)
        XCTAssertTrue(lib.updateFolder(f2.id) { $0.title = "空" })
        XCTAssertEqual(lib.folders.map(\.title), ["F1", "空"])
        // 消えたものには何もしない
        let before = lib
        XCTAssertFalse(lib.updateSnippet(UUID()) { $0.title = "x" })
        XCTAssertFalse(lib.updateFolder(a.id) { $0.title = "x" })
        XCTAssertEqual(lib, before)
    }

    func testOldDataDecodesWithDefaults() throws {
        let old = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","title":"s","body":"b","enabled":true}"#
        let s = try JSONDecoder().decode(Snippet.self, from: Data(old.utf8))
        XCTAssertFalse(s.raw)
        XCTAssertNil(s.rtf)
        XCTAssertNil(s.imagePNG)
        XCTAssertEqual(s.title, "s")
        // 型が違っても読める
        let odd = #"{"title":"s","body":"b","raw":"yes","rtf":12,"imagePNG":false}"#
        let t = try JSONDecoder().decode(Snippet.self, from: Data(odd.utf8))
        XCTAssertFalse(t.raw)
        XCTAssertNil(t.rtf)
        XCTAssertNil(t.imagePNG)
    }

    func testNewFieldsRoundTrip() throws {
        let s = Snippet(title: "ロゴ", body: "x", raw: true, rtf: Data("{\\rtf1 x}".utf8), imagePNG: Data([0x89, 0x50]))
        let back = try JSONDecoder().decode(Snippet.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back, s)
    }

    func testTransferCarriesNewFields() throws {
        let k = KeyShortcut(keyCode: 1, modifiers: KeyShortcut.control, keyLabel: "S")
        let s = Snippet(title: "コード", body: "${{ x }}", shortcut: k, raw: true, rtf: Data("{\\rtf1 a}".utf8), imagePNG: Data([1, 2, 3]))
        let lib = SnippetLibrary(folders: [SnippetFolder(title: "F", snippets: [s])])
        let back = try SnippetTransfer.importing(SnippetTransfer.export(lib))[0].snippets[0]
        XCTAssertTrue(back.raw)
        XCTAssertEqual(back.rtf, s.rtf)
        XCTAssertEqual(back.imagePNG, s.imagePNG)
        XCTAssertNil(back.shortcut)
        XCTAssertNotEqual(back.id, s.id)
    }

    func testSnippetTitled() {
        let disabled = Snippet(title: "署名", body: "無効", enabled: false)
        let inDisabledFolder = Snippet(title: "署名", body: "無効なフォルダ")
        let good = Snippet(title: "署名", body: "有効")
        let lib = SnippetLibrary(folders: [
            SnippetFolder(title: "A", snippets: [disabled]),
            SnippetFolder(title: "B", enabled: false, snippets: [inDisabledFolder]),
            SnippetFolder(title: "C", snippets: [good]),
        ])
        XCTAssertEqual(lib.snippet(titled: "署名")?.body, "有効")
        let onlyDisabled = SnippetLibrary(folders: [SnippetFolder(title: "A", snippets: [disabled])])
        XCTAssertEqual(onlyDisabled.snippet(titled: "署名")?.body, "無効")
        XCTAssertNil(lib.snippet(titled: "ない"))
    }

    private func library() -> (SnippetLibrary, a: UUID, b: UUID, a1: UUID, a2: UUID, b1: UUID) {
        let a1 = Snippet(title: "a1", body: ""), a2 = Snippet(title: "a2", body: ""), b1 = Snippet(title: "b1", body: "")
        let a = SnippetFolder(title: "A", snippets: [a1, a2]), b = SnippetFolder(title: "B", snippets: [b1])
        return (SnippetLibrary(folders: [a, b]), a.id, b.id, a1.id, a2.id, b1.id)
    }

    func testMoveSnippetWithinFolder() {
        var (lib, _, _, a1, a2, _) = library()
        lib.move(a1, by: 1)
        XCTAssertEqual(lib.folders[0].snippets.map(\.id), [a2, a1])
    }

    func testMoveSnippetAcrossFolders() {
        var (lib, _, _, a1, a2, b1) = library()
        // 下の端を越えると、次のフォルダの先頭へ
        lib.move(a2, by: 1)
        XCTAssertEqual(lib.folders[0].snippets.map(\.id), [a1])
        XCTAssertEqual(lib.folders[1].snippets.map(\.id), [a2, b1])
        // 上の端を越えると、前のフォルダの末尾へ
        lib.move(a2, by: -1)
        XCTAssertEqual(lib.folders[0].snippets.map(\.id), [a1, a2])
        XCTAssertEqual(lib.folders[1].snippets.map(\.id), [b1])
        // 先頭のフォルダの上には動かない
        lib.move(a1, by: -1)
        XCTAssertEqual(lib.folders[0].snippets.map(\.id), [a1, a2])
    }

    func testMoveFolder() {
        var (lib, a, b, _, _, _) = library()
        lib.move(b, by: -1)
        XCTAssertEqual(lib.folders.map(\.id), [b, a])
        // 端より外には動かない
        lib.move(b, by: -1)
        XCTAssertEqual(lib.folders.map(\.id), [b, a])
    }

    func testMoveSnippetBetweenFolders() {
        let a = Snippet(title: "a", body: "a"), b = Snippet(title: "b", body: "b"), c = Snippet(title: "c", body: "c")
        var lib = SnippetLibrary(folders: [SnippetFolder(title: "F1", snippets: [a, b]), SnippetFolder(title: "F2", snippets: [c])])
        lib.moveSnippet(a.id, toFolder: lib.folders[1].id)
        XCTAssertEqual(lib.folders[0].snippets.map(\.title), ["b"])
        XCTAssertEqual(lib.folders[1].snippets.map(\.title), ["c", "a"])
        lib.moveSnippet(a.id, toFolder: lib.folders[1].id, at: 0)
        XCTAssertEqual(lib.folders[1].snippets.map(\.title), ["a", "c"])
        lib.moveSnippet(a.id, toFolder: lib.folders[1].id, at: 2)
        XCTAssertEqual(lib.folders[1].snippets.map(\.title), ["c", "a"])
    }

    func testSnippetsAndDraftsDecodeWithMissingFields() throws {
        let lib = try JSONDecoder().decode(SnippetLibrary.self, from: Data(#"{"folders":[{"title":"f","snippets":[{"title":"s","body":"b"}]}]}"#.utf8))
        XCTAssertTrue(lib.folders[0].enabled)
        XCTAssertTrue(lib.folders[0].snippets[0].enabled)
        let drafts = try JSONDecoder().decode(DraftBook.self, from: Data(#"{"current":"x"}"#.utf8))
        XCTAssertEqual(drafts.current, "x")
        XCTAssertTrue(drafts.pasted.isEmpty)
    }
}

/// スニペットの同期（SPEC 7.4）
final class SnippetSyncTests: XCTestCase {
    /// ほかの Mac が base から remote に変えて書いたファイルとまとめる（消したものの一覧も、その Mac が書いたとおりに付ける）
    private func merge(base: SnippetLibrary?, local: SnippetLibrary, remote: SnippetLibrary) -> SnippetSync.Result {
        func ids(_ l: SnippetLibrary?) -> [UUID] { (l?.folders ?? []).flatMap { [$0.id] + $0.snippets.map(\.id) } }
        let left = Set(ids(remote))
        return SnippetSync.merge(base: base, local: local, remote: remote, remoteDeleted: ids(base).filter { !left.contains($0) })
    }

    /// 消したものの一覧がないファイル（書き出しのファイルを同期のフォルダに置いたときなど）では、手元のものを消さない
    func testFileWithoutDeletedListNeverDeletes() throws {
        let file = try SnippetSync.readFile(SnippetTransfer.export(remove(base, S3)))
        XCTAssertEqual(file.deleted, [])
        let r = SnippetSync.merge(base: base, local: base, remote: file.library, remoteDeleted: file.deleted)
        XCTAssertNotNil(r.merged.snippet(id: S3))
        XCTAssertTrue(r.changedRemote)
    }

    /// 同期の間に手元が変わったときの重ね直しでも、相手が消したものは消えたままになる
    func testRemergeKeepsRemoteDeletion() {
        let first = merge(base: base, local: base, remote: remove(base, S3))
        let editedMeanwhile = edit(base, S1) { $0.body = "同期の間に変えた" }
        let again = SnippetSync.merge(base: base, local: editedMeanwhile, remote: first.merged, remoteDeleted: first.deleted)
        XCTAssertNil(again.merged.snippet(id: S3))
        XCTAssertEqual(again.merged.snippet(id: S1)?.body, "同期の間に変えた")
    }

    /// スニペットを開けなかった起動の次: 手元と基準は古いまま、ファイルだけが新しい。
    /// ほかの Mac の追加と、手元でまだ送っていない変更の両方を残す（基準まで新しくすると「消した」になる）
    func testStaleLocalAndBaseKeepRemoteAdditions() {
        let a = Snippet(title: "a", body: "1"), added = Snippet(title: "追加", body: "2")
        let f = SnippetFolder(title: "F", snippets: [a])
        let base = SnippetLibrary(folders: [f])
        var local = base, remote = base
        local.updateSnippet(a.id) { $0.body = "手元の変更" }
        remote.folders[0].snippets.append(added)
        let r = merge(base: base, local: local, remote: remote)
        XCTAssertEqual(r.merged.snippet(id: added.id)?.body, "2")
        XCTAssertEqual(r.merged.snippet(id: a.id)?.body, "手元の変更")
        // 基準だけが新しいと、手元で消したことになる（だから、開けない起動では基準を書かない）
        let wrong = merge(base: remote, local: local, remote: remote)
        XCTAssertNil(wrong.merged.snippet(id: added.id))
    }

    static func id(_ n: Int) -> UUID { UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", n))! }
    let F1 = id(901), F2 = id(902), F3 = id(903)
    let S1 = id(1), S2 = id(2), S3 = id(3), S4 = id(4), S5 = id(5)

    func s(_ id: UUID, _ title: String, _ body: String = "本文", shortcut: KeyShortcut? = nil) -> Snippet {
        Snippet(id: id, title: title, body: body, shortcut: shortcut)
    }

    /// F1: [S1, S2, S3]、F2: [S4]
    var base: SnippetLibrary {
        SnippetLibrary(folders: [
            SnippetFolder(id: F1, title: "あいさつ", snippets: [s(S1, "a"), s(S2, "b"), s(S3, "c")]),
            SnippetFolder(id: F2, title: "署名", snippets: [s(S4, "d")]),
        ])
    }

    func titles(_ lib: SnippetLibrary) -> [String] {
        lib.folders.map { f in f.title + ":" + f.snippets.map(\.title).joined(separator: ",") }
    }

    func edit(_ lib: SnippetLibrary, _ id: UUID, _ change: (inout Snippet) -> Void) -> SnippetLibrary {
        var lib = lib
        for fi in lib.folders.indices {
            for si in lib.folders[fi].snippets.indices where lib.folders[fi].snippets[si].id == id {
                change(&lib.folders[fi].snippets[si])
            }
        }
        return lib
    }

    func remove(_ lib: SnippetLibrary, _ id: UUID) -> SnippetLibrary {
        var lib = lib
        for fi in lib.folders.indices { lib.folders[fi].snippets.removeAll { $0.id == id } }
        lib.folders.removeAll { $0.id == id }
        return lib
    }

    func testNoChanges() {
        let r = merge(base: base, local: base, remote: base)
        XCTAssertEqual(r.merged, base)
        XCTAssertEqual(r.conflicts, 0)
        XCTAssertFalse(r.changedLocal)
        XCTAssertFalse(r.changedRemote)
    }

    func testOneSidedChangeIsTaken() {
        let local = edit(base, S2) { $0.body = "手元で変えた" }
        let r = merge(base: base, local: local, remote: base)
        XCTAssertEqual(r.merged, local)
        XCTAssertFalse(r.changedLocal)
        XCTAssertTrue(r.changedRemote)

        let remote = edit(base, S2) { $0.enabled = false; $0.raw = true }
        let q = merge(base: base, local: base, remote: remote)
        XCTAssertEqual(q.merged, remote)
        XCTAssertTrue(q.changedLocal)
        XCTAssertFalse(q.changedRemote)
        XCTAssertEqual(q.conflicts, 0)
    }

    func testChangesToDifferentSnippetsAreCombined() {
        let local = edit(base, S1) { $0.body = "L" }
        let remote = edit(base, S3) { $0.rtf = Data([1]) }
        let r = merge(base: base, local: local, remote: remote)
        XCTAssertEqual(r.merged.snippet(id: S1)?.body, "L")
        XCTAssertEqual(r.merged.snippet(id: S3)?.rtf, Data([1]))
        XCTAssertTrue(r.changedLocal)
        XCTAssertTrue(r.changedRemote)
    }

    func testSameChangeOnBothSidesIsNotAConflict() {
        let both = edit(base, S1) { $0.body = "同じ" }
        let r = merge(base: base, local: both, remote: both)
        XCTAssertEqual(r.merged, both)
        XCTAssertEqual(r.conflicts, 0)
    }

    func testConflictKeepsLocalAndAddsRemoteCopy() {
        let local = edit(base, S2) { $0.body = "手元" }
        let remote = edit(base, S2) { $0.body = "別の Mac"; $0.imagePNG = Data([9]) }
        let r = merge(base: base, local: local, remote: remote)
        XCTAssertEqual(r.conflicts, 1)
        XCTAssertEqual(titles(r.merged), ["あいさつ:a,b,b（別の Mac）,c", "署名:d"])
        let snippets = r.merged.folders[0].snippets
        XCTAssertEqual(snippets[1].id, S2)
        XCTAssertEqual(snippets[1].body, "手元")
        XCTAssertNotEqual(snippets[2].id, S2)
        XCTAssertEqual(snippets[2].body, "別の Mac")
        XCTAssertEqual(snippets[2].imagePNG, Data([9]))
        XCTAssertTrue(r.changedLocal)
        XCTAssertTrue(r.changedRemote)
        // 同じ食い違いなら、同じ id になる
        XCTAssertEqual(merge(base: base, local: local, remote: remote).merged, r.merged)
    }

    func testConflictCopyGoesToLocalFolderWhenMovedRemotely() {
        let local = edit(base, S2) { $0.body = "手元" }
        var remote = remove(base, S2)
        remote.folders[1].snippets.append(Snippet(id: S2, title: "b", body: "本文"))
        let r = merge(base: base, local: local, remote: remote)
        XCTAssertEqual(r.conflicts, 1)
        XCTAssertEqual(titles(r.merged), ["あいさつ:a,b,b（別の Mac）,c", "署名:d"])
    }

    func testConflictConvergesAcrossTwoMacs() {
        let a = edit(base, S2) { $0.body = "Mac A" }
        let b = edit(base, S2) { $0.body = "Mac B" }
        // Mac A が先にまとめてファイルに書く（ファイルには Mac B の版）
        let first = merge(base: base, local: a, remote: b)
        XCTAssertEqual(first.conflicts, 1)
        // Mac B は、まとめた結果をファイルから読む
        let second = merge(base: base, local: b, remote: first.merged)
        XCTAssertEqual(second.conflicts, 0)
        XCTAssertEqual(second.merged, first.merged)
        XCTAssertFalse(second.changedRemote)
    }

    func testDeletedOnOneSideAndUnchangedOnOtherIsDeleted() {
        let local = remove(base, S1)
        let r = merge(base: base, local: local, remote: base)
        XCTAssertEqual(r.merged, local)
        XCTAssertTrue(r.changedRemote)
        let q = merge(base: base, local: base, remote: remove(base, S3))
        XCTAssertEqual(titles(q.merged), ["あいさつ:a,b", "署名:d"])
        XCTAssertTrue(q.changedLocal)
    }

    func testDeletedOnOneSideButChangedOnOtherIsKept() {
        let r = merge(base: base, local: remove(base, S1), remote: edit(base, S1) { $0.body = "変えた" })
        XCTAssertEqual(r.merged.snippet(id: S1)?.body, "変えた")
        XCTAssertEqual(titles(r.merged), ["あいさつ:a,b,c", "署名:d"])
        let q = merge(base: base, local: edit(base, S1) { $0.title = "A" }, remote: remove(base, S1))
        XCTAssertEqual(q.merged.snippet(id: S1)?.title, "A")
        XCTAssertEqual(q.conflicts, 0)
    }

    func testAddedOnEitherSide() {
        var local = base
        local.folders[0].snippets.insert(s(S5, "手元で追加"), at: 1)
        var remote = base
        remote.folders[1].snippets.insert(s(Self.id(6), "別の Mac で追加"), at: 0)
        remote.folders.append(SnippetFolder(id: F3, title: "新しいフォルダ", snippets: [s(Self.id(7), "x")]))
        let r = merge(base: base, local: local, remote: remote)
        XCTAssertEqual(titles(r.merged), ["あいさつ:a,手元で追加,b,c", "署名:別の Mac で追加,d", "新しいフォルダ:x"])
        XCTAssertEqual(r.conflicts, 0)
    }

    func testFirstSyncWithoutBase() {
        let local = SnippetLibrary(folders: [SnippetFolder(id: F1, title: "共通", snippets: [s(S1, "同じ"), s(S2, "違う", "手元")]),
                                             SnippetFolder(id: F2, title: "手元だけ", snippets: [s(S3, "l")])])
        let remote = SnippetLibrary(folders: [SnippetFolder(id: F1, title: "共通", snippets: [s(S1, "同じ"), s(S2, "違う", "別")]),
                                              SnippetFolder(id: F3, title: "別だけ", snippets: [s(S4, "r")])])
        let r = merge(base: nil, local: local, remote: remote)
        XCTAssertEqual(titles(r.merged), ["共通:同じ,違う,違う（別の Mac）", "手元だけ:l", "別だけ:r"])
        XCTAssertEqual(r.merged.folders[0].snippets[1].body, "手元")
        XCTAssertEqual(r.merged.folders[0].snippets[2].body, "別")
        XCTAssertEqual(r.conflicts, 1)
        // ファイルがまだ空
        let empty = merge(base: nil, local: local, remote: SnippetLibrary())
        XCTAssertEqual(empty.merged, local)
        XCTAssertFalse(empty.changedLocal)
        XCTAssertTrue(empty.changedRemote)
    }

    func testMovingSnippetToAnotherFolder() {
        var remote = remove(base, S2)
        remote.folders[1].snippets.insert(s(S2, "b"), at: 0)
        let r = merge(base: base, local: base, remote: remote)
        XCTAssertEqual(titles(r.merged), ["あいさつ:a,c", "署名:b,d"])
        // 手元で移し、別の Mac でほかを変えた
        var local = remove(base, S1)
        local.folders[1].snippets.append(s(S1, "a"))
        let q = merge(base: base, local: local, remote: edit(base, S3) { $0.body = "x" })
        XCTAssertEqual(titles(q.merged), ["あいさつ:b,c", "署名:d,a"])
    }

    func testDeletedFolderIsKeptWhenOtherSideChangedItsSnippets() {
        var local = base
        local.folders.remove(at: 1)
        var remote = edit(base, S4) { $0.body = "変えた" }
        remote.folders[1].snippets.append(s(S5, "追加"))
        let r = merge(base: base, local: local, remote: remote)
        XCTAssertEqual(titles(r.merged), ["あいさつ:a,b,c", "署名:d,追加"])
        // 変えていないスニペットだけ消える
        var remote2 = base
        remote2.folders[1].snippets.append(s(S5, "追加"))
        let q = merge(base: base, local: local, remote: remote2)
        XCTAssertEqual(titles(q.merged), ["あいさつ:a,b,c", "署名:追加"])
    }

    func testDeletedFolderWithUnchangedSnippetsIsDeleted() {
        let r = merge(base: base, local: base, remote: remove(base, F2))
        XCTAssertEqual(titles(r.merged), ["あいさつ:a,b,c"])
    }

    func testFolderFieldsAreMergedSeparately() {
        var local = base
        local.folders[0].title = "新しい名前"
        var remote = base
        remote.folders[0].enabled = false
        let r = merge(base: base, local: local, remote: remote)
        XCTAssertEqual(r.merged.folders[0].title, "新しい名前")
        XCTAssertFalse(r.merged.folders[0].enabled)
        XCTAssertEqual(r.conflicts, 0)
        // 両方で名前を変えたら手元
        var remote2 = base
        remote2.folders[0].title = "別の名前"
        XCTAssertEqual(merge(base: base, local: local, remote: remote2).merged.folders[0].title, "新しい名前")
    }

    func testOrderUsesLocalWhenReorderedLocally() {
        var local = base
        local.folders[0].snippets.reverse()
        local.folders.reverse()
        var remote = base
        remote.folders[0].snippets.swapAt(0, 1)
        let r = merge(base: base, local: local, remote: remote)
        XCTAssertEqual(titles(r.merged), ["署名:d", "あいさつ:c,b,a"])
    }

    func testOrderUsesRemoteWhenNotReorderedLocally() {
        var local = base
        local.folders[0].snippets.append(s(S5, "追加"))
        var remote = base
        remote.folders[0].snippets.reverse()
        remote.folders.reverse()
        let r = merge(base: base, local: local, remote: remote)
        // 手元で足したものは、手元で直前にあったもの（c）の後ろ
        XCTAssertEqual(titles(r.merged), ["署名:d", "あいさつ:c,追加,b,a"])
    }

    func testAddedItemsPlacedNextToTheirNeighbors() {
        var local = base
        local.folders[0].snippets.swapAt(1, 2) // a, c, b
        var remote = base
        remote.folders[0].snippets.insert(s(S5, "先頭に追加"), at: 0)
        remote.folders[0].snippets.insert(s(Self.id(6), "b の後に追加"), at: 3)
        let r = merge(base: base, local: local, remote: remote)
        XCTAssertEqual(titles(r.merged), ["あいさつ:先頭に追加,a,c,b,b の後に追加", "署名:d"])
    }

    func testShortcutsAreIgnoredAndKept() {
        let k = KeyShortcut(keyCode: 1, modifiers: KeyShortcut.control, keyLabel: "S")
        var local = edit(base, S1) { $0.shortcut = k }
        local.folders[1].shortcut = k
        let remote = edit(base, S2) { $0.body = "x" }
        let r = merge(base: base, local: local, remote: remote)
        XCTAssertEqual(r.merged.snippet(id: S1)?.shortcut, k)
        XCTAssertEqual(r.merged.folders[1].shortcut, k)
        XCTAssertTrue(r.changedLocal)
        XCTAssertFalse(r.changedRemote)
        // ショートカットだけの違いは変化とみなさない
        let q = merge(base: base, local: local, remote: base)
        XCTAssertFalse(q.changedLocal)
        XCTAssertFalse(q.changedRemote)
        XCTAssertEqual(q.merged, local)
    }

    func testReadWriteKeepsIDsAndDropsShortcuts() throws {
        let k = KeyShortcut(keyCode: 1, modifiers: KeyShortcut.control, keyLabel: "S")
        let lib = edit(base, S1) { $0.shortcut = k; $0.raw = true; $0.rtf = Data([1]) }
        let back = try SnippetSync.read(SnippetSync.write(lib))
        XCTAssertEqual(back, edit(lib, S1) { $0.shortcut = nil })
        XCTAssertThrowsError(try SnippetSync.read(Data("<folders/>".utf8))) {
            XCTAssertEqual($0 as? SnippetTransfer.ImportError, .unreadable)
        }
        XCTAssertEqual(SnippetSync.fileName, "ClipPeek Snippets.json")
    }

    // MARK: 消したものの一覧

    /// ほかの Mac が古い内容でファイルを上書きしても（一覧に載っていなければ）、こちらで足したものは消さない
    func testStaleOverwriteDoesNotDeleteAddedSnippet() {
        var added = base
        added.folders[0].snippets.append(s(S5, "足した"))
        added.folders.append(SnippetFolder(id: F3, title: "空のフォルダ"))
        // 前回こちらが S5 と F3 を書いた（base）。その後、ほかの Mac が古い内容で上書きした（remote）
        let r = SnippetSync.merge(base: added, local: added, remote: base, remoteDeleted: [])
        XCTAssertEqual(r.merged, added)
        XCTAssertFalse(r.changedLocal)
        XCTAssertTrue(r.changedRemote)
        XCTAssertEqual(r.deleted, [])
    }

    func testDeletionListedInFileIsApplied() {
        let r = SnippetSync.merge(base: base, local: base, remote: remove(base, S3), remoteDeleted: [S3])
        XCTAssertEqual(titles(r.merged), ["あいさつ:a,b", "署名:d"])
        XCTAssertEqual(r.deleted, [S3])
        XCTAssertFalse(r.changedRemote)
        // 手元で変えていれば残す（一覧からも外す）
        let q = SnippetSync.merge(base: base, local: edit(base, S3) { $0.body = "変えた" }, remote: remove(base, S3), remoteDeleted: [S3])
        XCTAssertEqual(q.merged.snippet(id: S3)?.body, "変えた")
        XCTAssertEqual(q.deleted, [])
        XCTAssertTrue(q.changedRemote)
    }

    func testLocalDeletionIsRecorded() {
        let r = SnippetSync.merge(base: base, local: remove(base, F2), remote: base, remoteDeleted: [])
        XCTAssertEqual(titles(r.merged), ["あいさつ:a,b,c"])
        XCTAssertEqual(Set(r.deleted), [S4, F2])
        XCTAssertTrue(r.changedRemote)
        // 古い形式のファイル（一覧なし）でも、手元で消したものは一覧に入れて書く
        let q = merge(base: base, local: remove(base, S1), remote: base)
        XCTAssertEqual(q.deleted, [S1])
    }

    /// 消したものが古い内容での上書きで戻ってきても、前回書いた一覧から消したと分かる
    func testDeletedSnippetComingBackIsRemovedAgain() {
        let afterDelete = remove(base, S1)
        let r = SnippetSync.merge(base: afterDelete, local: afterDelete, remote: base, remoteDeleted: [], baseDeleted: [S1])
        XCTAssertEqual(r.merged, afterDelete)
        XCTAssertFalse(r.changedLocal)
        XCTAssertTrue(r.changedRemote)
        XCTAssertEqual(r.deleted, [S1])
    }

    func testDeletedListIsLimited() {
        let old = (0..<SnippetSync.deletedLimit).map { Self.id(10_000 + $0) }
        let r = SnippetSync.merge(base: base, local: remove(base, S1), remote: base, remoteDeleted: old)
        XCTAssertEqual(r.deleted.count, SnippetSync.deletedLimit)
        XCTAssertEqual(r.deleted.last, S1)
        XCTAssertFalse(r.deleted.contains(old[0]))
    }

    func testReadWriteKeepsDeletedList() throws {
        let file = try SnippetSync.readFile(SnippetSync.write(base, deleted: [S5, F3]))
        XCTAssertEqual(file, SnippetSync.File(library: base, deleted: [S5, F3]))
        // 書き出し（同期ではない）のファイルには入れない。読むと一覧は空になる
        let exported = try SnippetTransfer.export(base)
        XCTAssertFalse(String(decoding: exported, as: UTF8.self).contains("deleted"))
        XCTAssertEqual(try SnippetSync.readFile(exported).deleted, [])
    }

    /// Snippet に項目を足したのに同期や読み込みの写しに足し忘れると、その項目が黙って消える。
    /// ここの数が合わなくなったら、SnippetSync の SnippetRecord にも足し、下の full に既定でない値を入れる
    func testSyncAndImportKeepEveryField() throws {
        let full = Snippet(title: "題", body: "本文", enabled: false, shortcut: KeyShortcut(keyCode: 0, modifiers: KeyShortcut.control, keyLabel: "a"),
                           raw: true, rtf: Data([1]), imagePNG: Data([2]))
        XCTAssertEqual(Mirror(reflecting: full).children.count, 8)
        let lib = SnippetLibrary(folders: [SnippetFolder(title: "F", snippets: [full])])
        XCTAssertEqual(SnippetSync.merge(base: nil, local: lib, remote: SnippetLibrary(), remoteDeleted: []).merged, lib)
        // 読み込みでは、id を振り直してショートカットを外すだけ
        var imported = try XCTUnwrap(SnippetTransfer.importing(SnippetTransfer.export(lib)).first?.snippets.first)
        XCTAssertNotEqual(imported.id, full.id)
        XCTAssertNil(imported.shortcut)
        imported.id = full.id
        imported.shortcut = full.shortcut
        XCTAssertEqual(imported, full)
    }
}
