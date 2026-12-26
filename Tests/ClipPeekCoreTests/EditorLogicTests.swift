import XCTest
@testable import ClipPeekCore

final class EditorLogicTests: XCTestCase {
    func testContinuation() {
        XCTAssertEqual(EditorLogic.newlineAction(lineBeforeCursor: "- abc"), .continueWith("- "))
        XCTAssertEqual(EditorLogic.newlineAction(lineBeforeCursor: "  * abc"), .continueWith("  * "))
        XCTAssertEqual(EditorLogic.newlineAction(lineBeforeCursor: "・項目"), .continueWith("・"))
        XCTAssertEqual(EditorLogic.newlineAction(lineBeforeCursor: "9. abc"), .continueWith("10. "))
        XCTAssertEqual(EditorLogic.newlineAction(lineBeforeCursor: "- [x] done"), .continueWith("- [ ] "))
        XCTAssertEqual(EditorLogic.newlineAction(lineBeforeCursor: "> quote"), .continueWith("> "))
        XCTAssertEqual(EditorLogic.newlineAction(lineBeforeCursor: "  - "), .endList(markerLength: 4))
        XCTAssertEqual(EditorLogic.newlineAction(lineBeforeCursor: "plain"), .plain)
        XCTAssertEqual(EditorLogic.newlineAction(lineBeforeCursor: "-not list"), .plain)
    }

    func testShiftLines() {
        let text = "- a\n- b\nc" as NSString
        let r = EditorLogic.shiftLines(text, selection: NSRange(location: 2, length: 5), unit: "  ", outdent: false)
        XCTAssertEqual(r.replacement, "  - a\n  - b\n")
        let back = EditorLogic.shiftLines("  - a" as NSString, selection: NSRange(location: 4, length: 0), unit: "  ", outdent: true)
        XCTAssertEqual(back.replacement, "- a")
        XCTAssertEqual(back.newSelection.location, 2)
    }

    func testCodeBlockDetection() {
        let t = "a\n```\ncode\n" as NSString
        XCTAssertTrue(EditorLogic.isInsideCodeBlock(t, location: t.length))
        XCTAssertFalse(EditorLogic.isInsideCodeBlock(t, location: 1))
    }

    func testRenumber() {
        let t = "1. a\n1. b\n  1. x\n  5. y\n3. c\n\n4. new" as NSString
        var s = t as String
        for e in EditorLogic.renumberEdits(t) {
            s = (s as NSString).replacingCharacters(in: e.range, with: e.number)
        }
        XCTAssertEqual(s, "1. a\n2. b\n  1. x\n  2. y\n3. c\n\n4. new")
    }

    func testCheckboxToggle() {
        XCTAssertEqual(EditorLogic.toggleCheckbox(line: "- [ ] a"), "- [x] a")
        XCTAssertEqual(EditorLogic.toggleCheckbox(line: "- [x] a"), "- [ ] a")
        XCTAssertNil(EditorLogic.toggleCheckbox(line: "- a"))
    }

    func testRenumberReplacesAllDigits() {
        let text = "1. a\n007. b" as NSString
        let edits = EditorLogic.renumberEdits(text)
        XCTAssertEqual(edits.count, 1)
        XCTAssertEqual(edits[0].range, NSRange(location: 5, length: 3))
        XCTAssertEqual(edits[0].number, "2")
    }

    func testRenumberAfterJapaneseAndEmoji() {
        let text = "日本語😀\n1. a\n5. b" as NSString
        let edits = EditorLogic.renumberEdits(text)
        XCTAssertEqual(edits.first?.range.location, ("日本語😀\n1. a\n" as NSString).length)
    }

    func testCheckboxTogglesOnlyTheLeadingBox() {
        XCTAssertEqual(EditorLogic.toggleCheckbox(line: "- [x] see [ ] here"), "- [ ] see [ ] here")
        XCTAssertEqual(EditorLogic.toggleCheckbox(line: "1. [ ] x"), "1. [x] x")
        XCTAssertEqual(EditorLogic.checkboxRange(line: "  -  [X]  a"), NSRange(location: 5, length: 3))
        XCTAssertNil(EditorLogic.toggleCheckbox(line: "本文の [ ] だけ"))
    }

    func testMergedStyleRange() {
        func merged(_ pending: NSRange?, _ edited: NSRange, _ delta: Int) -> NSRange {
            EditorLogic.mergedStyleRange(pending: pending, edited: edited, delta: delta)
        }
        let p = NSRange(location: 10, length: 5)
        XCTAssertEqual(merged(nil, NSRange(location: 3, length: 2), 2), NSRange(location: 3, length: 2))
        // 前に 2 文字入れると、後ろの範囲が 2 文字ずれる
        XCTAssertEqual(merged(p, NSRange(location: 3, length: 2), 2), NSRange(location: 3, length: 14))
        // 前で 2 文字消す
        XCTAssertEqual(merged(p, NSRange(location: 3, length: 0), -2), NSRange(location: 3, length: 10))
        // 範囲の中と、範囲のすぐ後ろでは、長さが変わる
        XCTAssertEqual(merged(p, NSRange(location: 12, length: 3), 3), NSRange(location: 10, length: 8))
        XCTAssertEqual(merged(p, NSRange(location: 15, length: 1), 1), NSRange(location: 10, length: 6))
        // 離れた後ろでは、間も含めてつなぐ
        XCTAssertEqual(merged(p, NSRange(location: 20, length: 1), 1), NSRange(location: 10, length: 11))
        // たくさん消しても、負にならない
        XCTAssertEqual(merged(p, NSRange(location: 0, length: 0), -30), NSRange(location: 0, length: 5))
        XCTAssertEqual(merged(p, NSRange(location: 11, length: 0), -30).length, 1)
    }
}
