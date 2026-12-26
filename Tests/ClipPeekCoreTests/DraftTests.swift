import XCTest
@testable import ClipPeekCore

final class DraftTests: XCTestCase {
    func testArchiveAndPasted() {
        var book = DraftBook()
        book.current = "書きかけ"
        book.archiveCurrentAsUnfinished()
        XCTAssertEqual(book.current, "")
        XCTAssertEqual(book.unfinished.first?.text, "書きかけ")
        for i in 0..<7 { book.recordPasted("p\(i)") }
        for i in 0..<12 { book.current = "u\(i)"; book.archiveCurrentAsUnfinished() }
        XCTAssertEqual(book.unfinished.count, 13, "書きかけは自動では消さない")
        book.unfinished = Array(book.unfinished.suffix(1))
        XCTAssertEqual(book.pasted.count, 5)
        XCTAssertEqual(book.pasted.first?.text, "p6")
        book.current = "今"
        book.restore(book.unfinished.first!.id)
        XCTAssertEqual(book.current, "書きかけ")
        XCTAssertEqual(book.unfinished.first?.text, "今")
        // 期限
        var b2 = DraftBook()
        b2.recordPasted("old", now: Date().addingTimeInterval(-8 * 86400))
        b2.expire()
        XCTAssertTrue(b2.pasted.isEmpty)
    }

    func testSettingsDecodeMissingKeys() throws {
        let s = try JSONDecoder().decode(AppSettings.self, from: Data("{\"autoPaste\": false}".utf8))
        XCTAssertFalse(s.autoPaste)
        XCTAssertEqual(s.restoreDelay, 0.5)
    }

    func testDraftLimitsFromSettings() {
        var book = DraftBook()
        let now = Date()
        for i in 0..<4 { book.recordPasted("t\(i)", now: now.addingTimeInterval(Double(i)), limit: 2, lifetime: 86400) }
        XCTAssertEqual(book.pasted.map(\.text), ["t3", "t2"])
        book.expire(now: now.addingTimeInterval(2 * 86400), limit: 2, lifetime: 86400)
        XCTAssertTrue(book.pasted.isEmpty)
        book.unfinished = [Draft(text: "a"), Draft(text: "b")]
        XCTAssertTrue(book.unfinishedIsFull(limit: 2))
        XCTAssertFalse(book.unfinishedIsFull(limit: 3))
    }
}
