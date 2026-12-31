import XCTest
@testable import ClipPeekCore

/// 種類ごとの上限と、0.9.0（合計の件数と全体の保存期間）からの移行（SPEC 5.4）
final class HistoryLimitsTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// 0.9.0 が保存していた形。無制限（nil）はキーごと省かれる
    private struct Limits090: Codable, Equatable {
        var maxCount: Int? = 1000
        var maxAgeDays: Int? = 30
        var maxImageCount: Int? = 200
        var imageMaxAgeDays: Int? = 30
    }

    private func migrated(_ old: Limits090) throws -> HistoryLimits {
        try JSONDecoder().decode(HistoryLimits.self, from: JSONEncoder().encode(old))
    }

    private func item(_ kind: ClipKind, _ n: Int, ago: TimeInterval) -> ClipItem {
        let files = kind == .file ? [FileRef(originalPath: "/tmp/\(n).png")] : nil
        return ClipItem(kind: kind, createdAt: now.addingTimeInterval(-ago), files: files, contentHash: "\(kind.rawValue)-\(n)")
    }

    func testMigratesDefaultsFrom090() throws {
        XCTAssertEqual(try migrated(Limits090()), HistoryLimits())
    }

    func testMigratesCustomValuesFrom090() throws {
        let l = try migrated(Limits090(maxCount: 5000, maxAgeDays: 7, maxImageCount: 50, imageMaxAgeDays: 90))
        // 画像には全体の保存期間（7 日）も効いていた
        XCTAssertEqual(l, HistoryLimits(maxTextCount: 5000, textMaxAgeDays: 7, maxImageCount: 50, imageMaxAgeDays: 7,
                                        maxFileCount: 5000, fileMaxAgeDays: 7))
        XCTAssertEqual(try migrated(Limits090(maxAgeDays: nil, imageMaxAgeDays: 14)).imageMaxAgeDays, 14)
        XCTAssertEqual(try migrated(Limits090(maxAgeDays: 14, imageMaxAgeDays: nil)).imageMaxAgeDays, 14)
    }

    func testUnlimitedSurvivesMigrationAndSaving() throws {
        let none = HistoryLimits(maxTextCount: nil, textMaxAgeDays: nil, maxImageCount: nil, imageMaxAgeDays: nil, maxFileCount: nil, fileMaxAgeDays: nil)
        let old = Limits090(maxCount: nil, maxAgeDays: nil, maxImageCount: nil, imageMaxAgeDays: nil)
        XCTAssertEqual(try migrated(old), none)
        // 保存して読み直しても、0.9.0 の設定と取り違えて別の値にならない
        XCTAssertEqual(try JSONDecoder().decode(HistoryLimits.self, from: JSONEncoder().encode(none)), none)
        let mixed = HistoryLimits(maxTextCount: nil, textMaxAgeDays: 3, maxImageCount: 9, imageMaxAgeDays: nil, maxFileCount: 7, fileMaxAgeDays: nil)
        XCTAssertEqual(try JSONDecoder().decode(HistoryLimits.self, from: JSONEncoder().encode(mixed)), mixed)
    }

    /// 設定全体から読んでも移行され、読めない値が 1 つあっても、ほかの値（無制限など）は既定に戻らない
    func testDamagedValueDoesNotResetOthers() throws {
        let json = #"{"limits":{"maxTextCount":"many","textMaxAgeDays":null,"maxImageCount":9,"imageMaxAgeDays":null,"maxFileCount":null,"fileMaxAgeDays":5}}"#
        let l = try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8)).limits
        XCTAssertEqual(l, HistoryLimits(maxTextCount: 1000, textMaxAgeDays: nil, maxImageCount: 9, imageMaxAgeDays: nil, maxFileCount: nil, fileMaxAgeDays: 5))
        let old = #"{"limits":{"maxCount":300,"maxImageCount":"x"}}"#
        let o = try JSONDecoder().decode(AppSettings.self, from: Data(old.utf8)).limits
        XCTAssertEqual(o, HistoryLimits(maxTextCount: 300, textMaxAgeDays: nil, maxImageCount: 200, imageMaxAgeDays: nil, maxFileCount: 300, fileMaxAgeDays: nil))
    }

    /// 0.9.0 に戻したとき、合計の件数と全体の保存期間は「無制限」と読まれ、履歴が消えない
    func testOlderVersionReadsNewSettingsAsUnlimited() throws {
        let data = try JSONEncoder().encode(HistoryLimits(maxTextCount: 1, textMaxAgeDays: 1))
        let old = try JSONDecoder().decode(Limits090.self, from: data)
        XCTAssertNil(old.maxCount)
        XCTAssertNil(old.maxAgeDays)
        XCTAssertEqual(old.maxImageCount, 200)
    }

    func testPruneCountsEachKindSeparately() {
        let store = HistoryStore(limits: HistoryLimits(maxTextCount: 2, maxImageCount: 1, maxFileCount: 3))
        var all: [ClipItem] = []
        for n in 0..<5 {
            all += [item(.text, n, ago: Double(n)), item(.image, n, ago: Double(n)), item(.file, n, ago: Double(n))]
        }
        store.replaceAll(all)
        store.prune(now: now)
        // 新しいものから残る。画像ファイルの項目は、画像の上限（1）ではなくファイルの上限（3）に従う
        XCTAssertEqual(Set(store.items.map(\.contentHash)), ["text-0", "text-1", "image-0", "file-0", "file-1", "file-2"])
        XCTAssertTrue(store.items.filter { $0.kind == .file }.allSatisfy(\.isAllImageFiles))
    }

    func testPruneAgesEachKindSeparatelyAndKeepsPinned() {
        let store = HistoryStore(limits: HistoryLimits(textMaxAgeDays: 1, imageMaxAgeDays: nil, fileMaxAgeDays: 10))
        let day = 86400.0
        store.replaceAll([item(.text, 1, ago: 2 * day), item(.text, 2, ago: 2 * day), item(.image, 1, ago: 400 * day),
                          item(.file, 1, ago: 5 * day), item(.file, 2, ago: 11 * day)])
        store.togglePin([store.items[1].id])
        XCTAssertEqual(Set(store.prune(now: now).map(\.contentHash)), ["text-1", "file-2"])
        XCTAssertEqual(store.items.count, 3)
    }

    /// 貼って使い続けている項目は、コピーしたのが古くても消えない。期間も件数も、最後に使ったときから数える
    func testPruneCountsFromLastUse() {
        let day = 86400.0
        let store = HistoryStore(limits: HistoryLimits(maxTextCount: 2, textMaxAgeDays: 30))
        store.replaceAll([item(.text, 1, ago: 60 * day), item(.text, 2, ago: 40 * day), item(.text, 3, ago: 5 * day), item(.text, 4, ago: 4 * day)])
        store.markUsed(store.items[0].id, now: now.addingTimeInterval(-day))
        XCTAssertEqual(Set(store.prune(now: now).map(\.contentHash)), ["text-2", "text-3"])
        XCTAssertEqual(Set(store.items.map(\.contentHash)), ["text-1", "text-4"])
    }

    /// 消える件数を先に数えても、履歴は変わらず、実際に消える数と合う
    func testOverLimitMatchesPrune() {
        let store = HistoryStore(limits: .unlimited)
        store.replaceAll((0..<5).map { item(.text, $0, ago: Double($0)) } + [item(.image, 1, ago: 90 * 86400)])
        store.togglePin([store.items[4].id])
        let smaller = HistoryLimits(maxTextCount: 3)
        XCTAssertEqual(HistoryStore.overLimit(store.items, limits: smaller, now: now).count, 2)
        XCTAssertTrue(HistoryStore.overLimit(store.items, limits: .unlimited, now: now).isEmpty)
        XCTAssertEqual(store.items.count, 6)
        store.limits = smaller
        XCTAssertEqual(store.prune(now: now).count, 2)
    }

    /// 設定を読めずに始めた起動では、どれだけ古く多い履歴も片付けない
    func testUnreadableSettingsKeepHistory() {
        let s = AppSettings.afterUnreadable
        let store = HistoryStore(limits: s.limits)
        store.replaceAll((0..<1500).map { item(.text, $0, ago: 400 * 86400) })
        XCTAssertTrue(store.prune(now: now).isEmpty)
        XCTAssertFalse(s.clearOnQuit)
        XCTAssertEqual(s.periodicClear, .off)
        // 次に保存したときも、無制限のまま
        XCTAssertEqual(s.clamped().limits, .unlimited)
    }

    /// 0.9.0 の上限で片付け済みの履歴は、更新した直後に 1 件も消えない
    func testUpdatingFrom090RemovesNothing() throws {
        for old in [Limits090(maxCount: 30, maxAgeDays: 7, maxImageCount: 10, imageMaxAgeDays: 90),
                    Limits090(maxCount: 30, maxAgeDays: nil, maxImageCount: nil, imageMaxAgeDays: 3)] {
            // 0.9.0 の片付けの後に残りうる、いちばん多い組み合わせ（種類の偏りを変える）
            for only in [ClipKind.text, .file, .image] {
                let count = only == .image ? min(old.maxCount!, old.maxImageCount ?? .max) : old.maxCount!
                let days = only == .image ? [old.maxAgeDays, old.imageMaxAgeDays].compactMap { $0 }.min()! : old.maxAgeDays ?? 1000
                let store = HistoryStore(limits: try migrated(old))
                store.replaceAll((0..<count).map { item(only, $0, ago: Double(days) * 86400 - Double($0) - 1) })
                XCTAssertTrue(store.prune(now: now).isEmpty, "\(only)")
            }
        }
    }
}
