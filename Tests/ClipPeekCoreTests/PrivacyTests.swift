import XCTest
@testable import ClipPeekCore

final class PrivacyTests: XCTestCase {
    func testSensitive() {
        XCTAssertTrue(PrivacyFilter.looksSensitive("-----BEGIN OPENSSH PRIVATE KEY-----\nabc\n-----END OPENSSH PRIVATE KEY-----"))
        XCTAssertTrue(PrivacyFilter.looksSensitive("AKIAIOSFODNN7EXAMPLE"))
        XCTAssertTrue(PrivacyFilter.looksSensitive(" ghp_" + String(repeating: "a", count: 36) + "\n"))
        XCTAssertTrue(PrivacyFilter.looksSensitive("4111 1111 1111 1111"))
        XCTAssertFalse(PrivacyFilter.looksSensitive("4111 1111 1111 1112"))
        XCTAssertFalse(PrivacyFilter.looksSensitive("注文番号 1234567890123"))
        XCTAssertFalse(PrivacyFilter.looksSensitive("トークンは AKIAIOSFODNN7EXAMPLE です"))
    }

    func testTypes() {
        XCTAssertEqual(PrivacyFilter.check(types: ["public.utf8-plain-text", "org.nspasteboard.ConcealedType"], skipConcealed: true, skipTransient: true, recordRemote: true), .concealed)
        XCTAssertNil(PrivacyFilter.check(types: ["org.nspasteboard.ConcealedType"], skipConcealed: false, skipTransient: true, recordRemote: true))
        XCTAssertEqual(PrivacyFilter.check(types: ["com.apple.is-remote-clipboard"], skipConcealed: true, skipTransient: true, recordRemote: false), .remote)
    }

    func testCustomPatternsMatchWholeContent() {
        let pats = PrivacyFilter.parsePatterns("# 社内の ID\nEMP-[0-9]{6}\n\n(")
        XCTAssertEqual(pats, ["EMP-[0-9]{6}", "("])
        XCTAssertEqual(PrivacyFilter.invalidPatterns(pats), ["("])
        XCTAssertTrue(PrivacyFilter.looksSensitive("EMP-123456", extraPatterns: pats))
        XCTAssertFalse(PrivacyFilter.looksSensitive("社員番号は EMP-123456 です", extraPatterns: pats))
        // 「|」を含むパターンでも全体に当てる
        XCTAssertFalse(PrivacyFilter.looksSensitive("xa", extraPatterns: ["a|b"]))
        XCTAssertTrue(PrivacyFilter.looksSensitive("b", extraPatterns: ["a|b"]))
    }

    func testClearedContentWatch() {
        let t0 = Date(timeIntervalSince1970: 0)
        let id = UUID()
        var w = ClearedContentWatch()
        w.recorded(id, at: t0)
        XCTAssertEqual(w.cleared(now: t0.addingTimeInterval(90)), id)
        // 一度消したら、次に空になっても何もしない
        XCTAssertNil(w.cleared(now: t0.addingTimeInterval(91)))
        w.recorded(id, at: t0)
        XCTAssertNil(w.cleared(now: t0.addingTimeInterval(121)))
        w.recorded(id, at: t0)
        w.otherChange()
        XCTAssertNil(w.cleared(now: t0.addingTimeInterval(10)))
    }

    func testEmptyClipboard() {
        XCTAssertTrue(ClearedContentWatch.isEmpty(types: [], string: nil))
        XCTAssertTrue(ClearedContentWatch.isEmpty(types: ["public.utf8-plain-text"], string: ""))
        XCTAssertFalse(ClearedContentWatch.isEmpty(types: ["public.utf8-plain-text"], string: "a"))
        XCTAssertFalse(ClearedContentWatch.isEmpty(types: ["public.png"], string: nil))
    }
}
