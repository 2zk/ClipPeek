import AppKit
import CryptoKit
import XCTest
@testable import ClipPeekCore

final class HistoryStoreTests: XCTestCase {
    /// 読み込んだ項目は、用意している間に入った同じ内容を重ねず、ピン留めを今のものの後ろに並べる
    func testAddImported() {
        func item(_ s: String, pin: Int? = nil) -> ClipItem {
            var i = ClipItem(kind: .text, text: s, contentHash: s)
            i.pinned = pin != nil
            i.pinOrder = pin ?? 0
            return i
        }
        let store = HistoryStore(items: [item("今", pin: 3), item("同じ")])
        let added = store.addImported([item("後", pin: 9), item("同じ"), item("普通"), item("先", pin: 1)])
        XCTAssertEqual(added.map(\.text), ["後", "普通", "先"])
        XCTAssertEqual(store.items.count, 5)
        XCTAssertEqual(store.items.filter(\.pinned).sorted { $0.pinOrder < $1.pinOrder }.map(\.text), ["今", "先", "後"])
    }

    /// 裏で変換してから加えた画像は、コピーした時刻の位置に並ぶ
    func testLateItemKeepsCopiedOrder() {
        let store = HistoryStore()
        let t = Date(timeIntervalSince1970: 1_000)
        store.add(ClipItem(kind: .text, text: "後でコピー", contentHash: "2"), now: t.addingTimeInterval(1))
        store.add(ClipItem(kind: .image, contentHash: "1"), now: t)
        XCTAssertEqual(store.list(tab: nil).map(\.contentHash), ["2", "1"])
    }

    /// 「直近を消す」を取り消した後にまた消した項目は、⌘Z で戻せる間、画像を残す対象に入る
    func testIDsInUseIncludesItemsHeldForUndo() {
        let a = ClipItem(kind: .text, text: "a", contentHash: "a")
        let store = HistoryStore(items: [a])
        let removed = store.clear(since: nil)
        XCTAssertFalse(store.idsInUse.contains(a.id))
        store.restore(removed)
        XCTAssertTrue(store.idsInUse.contains(a.id))
        store.delete([a.id])
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertTrue(store.idsInUse.contains(a.id))
        store.discardUndo()
        XCTAssertFalse(store.idsInUse.contains(a.id))
    }

    func text(_ s: String, at date: Date = Date()) -> ClipItem {
        ClipItem(kind: .text, createdAt: date, text: s, contentHash: "t:" + s)
    }

    func testDuplicateMovesToTop() {
        let store = HistoryStore()
        let t0 = Date(timeIntervalSince1970: 1000)
        let r1 = store.add(text("a"), now: t0)
        store.add(text("b"), now: t0.addingTimeInterval(1))
        let r3 = store.add(text("a"), now: t0.addingTimeInterval(2))
        guard case .added(let id1) = r1, case .movedExisting(let id3) = r3 else { return XCTFail() }
        XCTAssertEqual(id1, id3)
        XCTAssertEqual(store.items.count, 2)
        XCTAssertEqual(store.list(tab: .text).map(\.text), ["a", "b"])
    }

    func testDuplicateOfPinnedKeepsPinned() {
        let store = HistoryStore()
        guard case .added(let id) = store.add(text("a")) else { return XCTFail() }
        store.add(text("b"))
        store.togglePin([id])
        store.rename(id, to: "名前")
        let r = store.add(text("a"))
        XCTAssertEqual(r, .matchedPinned(id))
        XCTAssertEqual(store.items.count, 2)
        XCTAssertEqual(store.item(id: id)?.name, "名前")
        XCTAssertEqual(store.list(tab: .text).first?.id, id)
    }

    func testKeepDuplicates() {
        let store = HistoryStore(keepDuplicates: true)
        store.add(text("a"))
        store.add(text("a"))
        XCTAssertEqual(store.items.count, 2)
    }

    func testTabsAndImageFiles() {
        let store = HistoryStore()
        store.add(text("x"))
        store.add(ClipItem(kind: .file, files: [FileRef(originalPath: "/tmp/写真.png")], contentHash: "f1"))
        store.add(ClipItem(kind: .file, files: [FileRef(originalPath: "/tmp/資料.pdf")], contentHash: "f2"))
        store.add(ClipItem(kind: .image, contentHash: "i1"))
        XCTAssertEqual(store.list(tab: .text).count, 1)
        XCTAssertEqual(store.list(tab: .image).count, 2)
        XCTAssertEqual(store.list(tab: .file).count, 2)
    }

    func testSearchByPathAndKana() {
        let store = HistoryStore()
        store.add(ClipItem(kind: .file, files: [FileRef(originalPath: "/Users/me/Documents/案件A/見積書_v3.pdf")], contentHash: "f"))
        store.add(text("カタカナのテキスト"))
        XCTAssertEqual(store.list(tab: .file, query: "案件A").count, 1)
        XCTAssertEqual(store.list(tab: .text, query: "かたかな").count, 1)
        XCTAssertEqual(store.list(tab: .text, query: "ＴＥＸＴ テキスト").count, 0)
        XCTAssertEqual(store.list(tab: .text, query: "テキスト カタ").count, 1)
    }

    func testPruneKeepsPinned() {
        let store = HistoryStore(limits: HistoryLimits(maxTextCount: 2))
        let now = Date()
        guard case .added(let old) = store.add(text("old"), now: now.addingTimeInterval(-100)) else { return XCTFail() }
        store.togglePin([old])
        store.add(text("1"), now: now.addingTimeInterval(-3))
        store.add(text("2"), now: now.addingTimeInterval(-2))
        store.add(text("3"), now: now.addingTimeInterval(-1))
        let removed = store.prune(now: now)
        XCTAssertEqual(removed.map(\.text), ["1"])
        XCTAssertNotNil(store.item(id: old))
        // 期間
        store.add(text("ancient"), now: now.addingTimeInterval(-40 * 86400))
        XCTAssertEqual(store.prune(now: now).map(\.text), ["ancient"])
    }

    func testDeleteUndo() {
        let store = HistoryStore()
        guard case .added(let id) = store.add(text("a")) else { return XCTFail() }
        let now = Date()
        store.delete([id], now: now)
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertEqual(store.undoDelete(now: now.addingTimeInterval(60))?.count, 1)
        XCTAssertEqual(store.items.count, 1)
        store.delete([id], now: now)
        XCTAssertNil(store.undoDelete(now: now.addingTimeInterval(11 * 60)))
    }

    /// 消した後に同じ内容をまたコピーしてから取り消しても、重複を作らない
    func testUndoDoesNotCreateDuplicates() {
        let store = HistoryStore()
        guard case .added(let a) = store.add(text("同じ")) else { return XCTFail() }
        store.delete([a])
        guard case .added(let again) = store.add(text("同じ")) else { return XCTFail() }
        let r = store.undoDeleteMerging()
        XCTAssertEqual(r?.restored.count, 0)
        XCTAssertEqual(r?.dropped.map(\.id), [a])
        XCTAssertEqual(store.items.map(\.id), [again])

        // 名前を付けた項目は戻し、今ある同じ内容の項目を外す
        guard case .added(let named) = store.add(text("名前付き")) else { return XCTFail() }
        store.rename(named, to: "大事")
        store.delete([named])
        guard case .added(let copy) = store.add(text("名前付き")) else { return XCTFail() }
        let q = store.undoDeleteMerging()
        XCTAssertEqual(q?.restored.map(\.id), [named])
        XCTAssertEqual(q?.dropped.map(\.id), [copy])
        XCTAssertEqual(store.items.filter { $0.text == "名前付き" }.map(\.id), [named])

        // 直後の「取り消す」も同じ
        let removed = store.clear(since: nil)
        _ = store.add(text("同じ"))
        let dropped = store.restore(removed)
        XCTAssertEqual(store.items.filter { $0.text == "同じ" }.count, 1)
        XCTAssertTrue(dropped.contains { $0.id == again })

        // 重複を残す設定では、そのまま戻す
        let keep = HistoryStore(keepDuplicates: true)
        guard case .added(let k) = keep.add(text("x")) else { return XCTFail() }
        keep.delete([k])
        _ = keep.add(text("x"))
        XCTAssertEqual(keep.undoDelete()?.count, 1)
        XCTAssertEqual(keep.items.count, 2)
    }

    func testClearRecentKeepsPinnedAndOlder() {
        let store = HistoryStore()
        let now = Date()
        store.add(text("old"), now: now.addingTimeInterval(-3600))
        guard case .added(let pinned) = store.add(text("pinned"), now: now.addingTimeInterval(-10)) else { return XCTFail() }
        store.togglePin([pinned])
        store.add(text("new"), now: now.addingTimeInterval(-5))
        let removed = store.clear(since: now.addingTimeInterval(-300))
        XCTAssertEqual(removed.map(\.text), ["new"])
        XCTAssertEqual(Set(store.items.compactMap(\.text)), ["old", "pinned"])
    }

    func testMovePinned() {
        let store = HistoryStore()
        let items = (0..<4).map { ClipItem(kind: .text, text: "t\($0)", contentHash: ClipItem.textHash("t\($0)")) }
        for i in items { store.add(i) }
        store.togglePin(items.map(\.id))
        func order() -> [String] { store.list(tab: .text).filter(\.pinned).compactMap(\.text) }
        XCTAssertEqual(order(), ["t0", "t1", "t2", "t3"])
        store.movePinned([items[3].id], before: items[0].id)
        XCTAssertEqual(order(), ["t3", "t0", "t1", "t2"])
        store.movePinned([items[0].id, items[1].id], before: nil)
        XCTAssertEqual(order(), ["t3", "t2", "t0", "t1"])
        // 自分の前へは動かさない
        store.movePinned([items[2].id], before: items[2].id)
        XCTAssertEqual(order(), ["t3", "t2", "t0", "t1"])
    }

    func testClearAllDiscardsUndo() {
        let store = HistoryStore()
        let a = store.add(ClipItem(kind: .text, text: "a", contentHash: "t:a"))
        guard case .added(let id) = a else { return XCTFail() }
        store.delete([id])
        XCTAssertTrue(store.hasUndoableDelete())
        XCTAssertEqual(store.discardUndo().map(\.id), [id])
        XCTAssertNil(store.undoDelete())
    }

    func testTouchMovesToTopForCopiedOrder() {
        let store = HistoryStore(sortOrder: .copied)
        store.add(ClipItem(kind: .text, text: "a", contentHash: "t:a"), now: Date(timeIntervalSince1970: 1))
        guard case .added(let b) = store.add(ClipItem(kind: .text, text: "b", contentHash: "t:b"), now: Date(timeIntervalSince1970: 2)),
              case .added(let a) = store.add(ClipItem(kind: .text, text: "c", contentHash: "t:c"), now: Date(timeIntervalSince1970: 3)) else { return XCTFail() }
        _ = a
        store.touch(b, now: Date(timeIntervalSince1970: 10))
        XCTAssertEqual(store.list(tab: .text).first?.text, "b")
    }

    func testRemoveLeavesNoUndo() {
        let store = HistoryStore()
        guard case .added(let id) = store.add(ClipItem(kind: .text, text: "a", contentHash: "t:a")) else { return XCTFail() }
        store.remove([id])
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertFalse(store.hasUndoableDelete())
    }

    func testClearRangeStart() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let now = ISO8601DateFormatter().date(from: "2026-07-20T01:30:00+09:00")!
        XCTAssertEqual(ClearRange.last(300).since(now: now, calendar: cal), now.addingTimeInterval(-300))
        XCTAssertEqual(ClearRange.today.since(now: now, calendar: cal), ISO8601DateFormatter().date(from: "2026-07-20T00:00:00+09:00")!)
        // nil になるのは「すべて」だけ（取り消せない消し方になるため）
        XCTAssertNil(ClearRange.all.since(now: now, calendar: cal))
    }
}

final class ClassifierTests: XCTestCase {
    func testURL() {
        if case .url(let u) = TextClassifier.classify("https://www.example.com/a/b?x=1") {
            XCTAssertEqual(TextClassifier.displayURL(u), "example.com/a/b")
        } else { XCTFail() }
        XCTAssertEqual(TextClassifier.classify("example.com を見て"), .plain)
    }

    func testColors() {
        XCTAssertEqual(TextClassifier.parseColor("#FF9500")?.hex, "#FF9500")
        XCTAssertEqual(TextClassifier.parseColor("#f00")?.hex, "#FF0000")
        XCTAssertEqual(TextClassifier.parseColor("rgb(255, 0, 0)")?.hex, "#FF0000")
        XCTAssertEqual(TextClassifier.parseColor("hsl(120, 100%, 50%)")?.hex, "#00FF00")
        XCTAssertNil(TextClassifier.parseColor("FF9500"))
        XCTAssertEqual(TextClassifier.parseColor("FF9500", allowBareHex: true)?.hex, "#FF9500")
        XCTAssertNil(TextClassifier.parseColor("#xyz"))
    }

    /// ClipPeek 自身が出した文字も、一時停止・大きさの上限・秘密に見える形に従う
    func testOwnTextSkipReason() {
        func reason(_ text: String, _ pause: PauseState = .none, sensitive: Bool = true) -> PrivacyFilter.Reason? {
            CaptureRules.ownTextSkipReason(text, pause: pause, now: Date(timeIntervalSince1970: 1000), maxLength: 10,
                                           excludeSensitive: sensitive, extraPatterns: ["社外秘.*"])
        }
        XCTAssertNil(reason("こんにちは"))
        XCTAssertEqual(reason("こんにちは", .indefinite), .paused)
        XCTAssertEqual(reason("こんにちは", .once), .paused)
        XCTAssertEqual(reason("こんにちは", .until(Date(timeIntervalSince1970: 2000))), .paused)
        XCTAssertNil(reason("こんにちは", .until(Date(timeIntervalSince1970: 500))))
        XCTAssertEqual(reason("12345678901"), .tooLarge)
        XCTAssertEqual(reason("社外秘です"), .pattern)
        XCTAssertNil(reason("社外秘です", sensitive: false))
    }

    /// 起動し直しても続ける一時停止の保存と復元
    func testPauseStoredValue() {
        let now = Date(timeIntervalSince1970: 1000)
        XCTAssertEqual(PauseState(storedValue: PauseState.indefinite.storedValue, now: now), .indefinite)
        let until = PauseState.until(Date(timeIntervalSince1970: 2000))
        XCTAssertEqual(PauseState(storedValue: until.storedValue, now: now), until)
        // 時間が過ぎたもの、「次の 1 回だけ」、止めていないもの、読めないものは戻さない
        XCTAssertNil(PauseState(storedValue: until.storedValue, now: Date(timeIntervalSince1970: 3000)))
        XCTAssertNil(PauseState.once.storedValue)
        XCTAssertNil(PauseState.none.storedValue)
        XCTAssertNil(PauseState(storedValue: "until:abc", now: now))
        XCTAssertNil(PauseState(storedValue: nil, now: now))
    }

    /// 設定を読み込むと記録や送り先がゆるくなるものを、読み込む前に知らせる
    func testSettingsPrivacyChanges() {
        let current = AppSettings()
        XCTAssertEqual(SettingsTransfer.privacyChanges(from: current, to: current), [])
        var loose = current
        loose.excludeSensitivePatterns = false
        loose.skipConcealed = false
        loose.excludedBundleIDs = Array(current.excludedBundleIDs.dropFirst())
        loose.linkPreview = .automatic
        loose.snippetSyncFolder = "/Volumes/共有"
        let changes = SettingsTransfer.privacyChanges(from: current, to: loose)
        XCTAssertTrue(changes.contains(.sensitivePatternsOff))
        XCTAssertTrue(changes.contains(.concealedRecorded))
        XCTAssertTrue(changes.contains(.linkPreviewAutomatic))
        XCTAssertTrue(changes.contains(.snippetSyncFolder("/Volumes/共有")))
        if !current.excludedBundleIDs.isEmpty { XCTAssertTrue(changes.contains(.excludedAppsRemoved(1))) }
        // きびしくなる向きの変化は知らせない
        XCTAssertEqual(SettingsTransfer.privacyChanges(from: loose, to: current).filter {
            if case .snippetSyncFolder = $0 { return false }
            if case .customPatternsChanged = $0 { return false }
            return true
        }, [])
    }

    /// 全角の 16 進数は色とみなさない（isHexDigit は全角も通すため、以前は強制アンラップで落ちていた）
    func testFullWidthHexIsNotAColor() {
        XCTAssertNil(TextClassifier.parseColor("#ｆｆｆ"))
        XCTAssertNil(TextClassifier.parseColor("#１２３４５６"))
        XCTAssertNil(TextClassifier.parseColor("ｆｆｆｆｆｆ", allowBareHex: true))
        XCTAssertEqual(TextClassifier.classify("#ｆｆｆ"), .plain)
        XCTAssertEqual(TextClassifier.classify("ａｂｃｄｅｆ", allowBareHex: true), .plain)
    }

    func testColorOptions() {
        XCTAssertEqual(TextClassifier.classify("FF9500", allowBareHex: false, cssNames: false), .plain)
        XCTAssertEqual(TextClassifier.classify("FF9500", allowBareHex: true, cssNames: false), .color(RGBA(r: 1, g: 149.0 / 255, b: 0)))
        XCTAssertEqual(TextClassifier.classify("tomato", allowBareHex: false, cssNames: false), .plain)
        XCTAssertEqual(TextClassifier.classify("Tomato", allowBareHex: false, cssNames: true), .color(RGBA(r: 1, g: 99.0 / 255, b: 71.0 / 255)))
        XCTAssertEqual(TextClassifier.classify("tomato soup", allowBareHex: false, cssNames: true), .plain)
        XCTAssertEqual(CSSColorNames.table.count, 148)
    }
}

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

final class EncryptedStoreTests: XCTestCase {
    func testRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let key = SymmetricKey(size: .bits256)
        let store = try EncryptedStore(directory: dir, key: key)
        let item = ClipItem(kind: .text, text: "秘密", contentHash: "h")
        try store.write([item], name: "history")
        let raw = try Data(contentsOf: dir.appendingPathComponent("history.enc"))
        XCTAssertNil(String(data: raw, encoding: .utf8)?.range(of: "秘密"))
        guard case .loaded(let v) = store.load([ClipItem].self, name: "history") else { return XCTFail() }
        XCTAssertEqual(v.first?.text, "秘密")
        let id = UUID()
        try store.writeBlob(Data([1, 2, 3]), id: id)
        XCTAssertEqual(store.readBlob(id: id), Data([1, 2, 3]))
        // 別の鍵では読めない
        let other = try EncryptedStore(directory: dir, key: SymmetricKey(size: .bits256))
        XCTAssertNil(other.readBlob(id: id))
        guard case .setAside = other.load([ClipItem].self, name: "history") else { return XCTFail() }
    }

    func testRemoveOrphanBlobs() throws {
        try withStore { store, _ in
            let unused = UUID(), used = UUID()
            for id in [unused, used] { try store.writeBlob(Data([1]), id: id) }
            store.removeOrphanBlobs(keeping: [used])
            XCTAssertNil(store.readBlob(id: unused))
            XCTAssertNotNil(store.readBlob(id: used))
        }
    }

    // MARK: 読めないファイルの扱い

    private func withDirectory(_ body: (URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try body(dir)
    }

    private func withStore(_ body: (EncryptedStore, URL) throws -> Void) throws {
        try withDirectory { try body(EncryptedStore(directory: $0, key: SymmetricKey(size: .bits256)), $0) }
    }

    /// unreadable/ に残したもの（unreadable/ からの位置）
    private func asideFiles(_ dir: URL) throws -> [String] {
        let root = dir.appendingPathComponent("unreadable")
        guard FileManager.default.fileExists(atPath: root.path) else { return [] }
        return try FileManager.default.subpathsOfDirectory(atPath: root.path).filter { $0.hasSuffix(".enc") }.sorted()
    }

    private let broken = Data("壊れたファイル".utf8)

    func testLoadMissingAndLoaded() throws {
        try withStore { store, dir in
            guard case .missing = store.load([Int].self, name: "a") else { return XCTFail() }
            try store.write([1, 2], name: "a")
            guard case .loaded(let v) = store.load([Int].self, name: "a") else { return XCTFail() }
            XCTAssertEqual(v, [1, 2])
            XCTAssertEqual(try asideFiles(dir), [])
            XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("a.enc.tmp").path))
        }
    }

    // MARK: 読めなかったデータを消す

    /// unreadable/ だけを消し、使っている履歴・画像・スニペットは残す
    func testRemoveUnreadableKeepsCurrentData() throws {
        try withDirectory { dir in
            let key = SymmetricKey(size: .bits256)
            // 別の鍵で書いたデータ（履歴・画像・スニペット）を、丸ごと残させる
            guard case .ready(let old) = try EncryptedStore.open(directory: dir, key: SymmetricKey(size: .bits256)) else { return XCTFail() }
            try old.saveItems([ClipItem(kind: .text, text: "前の履歴", contentHash: "1")])
            try old.writeBlob(Data(count: 1000), id: UUID())
            try old.write(["前のスニペット"], name: "snippets")
            XCTAssertNil(EncryptedStore.unreadableSize(in: dir))

            guard case .startedOver(let store) = try EncryptedStore.open(directory: dir, key: key) else { return XCTFail() }
            let item = ClipItem(kind: .text, text: "今の履歴", contentHash: "2"), blob = UUID()
            try store.saveItems([item])
            try store.writeBlob(Data("画像".utf8), id: blob)
            try store.write(["今のスニペット"], name: "snippets")
            XCTAssertGreaterThan(try XCTUnwrap(EncryptedStore.unreadableSize(in: dir)), 1000)

            try EncryptedStore.removeUnreadable(in: dir)
            XCTAssertNil(EncryptedStore.unreadableSize(in: dir))
            XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("unreadable").path))

            guard case .ready(let again) = try EncryptedStore.open(directory: dir, key: key) else { return XCTFail() }
            XCTAssertEqual(again.loadItems().items.map(\.id), [item.id])
            XCTAssertEqual(again.readBlob(id: blob), Data("画像".utf8))
            guard case .loaded(let snippets) = again.load([String].self, name: "snippets") else { return XCTFail() }
            XCTAssertEqual(snippets, ["今のスニペット"])
        }
    }

    /// 消した後にまた読めないものが出ても、残せる。何もないときに消しても失敗しない
    func testRemoveUnreadableTwiceAndSetAsideAgain() throws {
        try withStore { store, dir in
            try EncryptedStore.removeUnreadable(in: dir)
            for _ in 0..<2 {
                try broken.write(to: dir.appendingPathComponent("a.enc"))
                guard case .setAside = store.load([Int].self, name: "a") else { return XCTFail() }
                XCTAssertEqual(EncryptedStore.unreadableSize(in: dir), broken.count)
                try EncryptedStore.removeUnreadable(in: dir)
                XCTAssertNil(EncryptedStore.unreadableSize(in: dir))
            }
        }
    }

    /// 消せなかったら知らせ、残っているものとして数える
    func testRemoveUnreadableFailure() throws {
        try withDirectory { dir in
            let fm = FileManager.default
            let folder = dir.appendingPathComponent("unreadable/100")
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            XCTAssertNil(EncryptedStore.unreadableSize(in: dir), "空のフォルダだけなら、残っていない")
            try broken.write(to: folder.appendingPathComponent("a.enc"))
            try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: folder.path)
            defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
            XCTAssertThrowsError(try EncryptedStore.removeUnreadable(in: dir))
            XCTAssertNotNil(EncryptedStore.unreadableSize(in: dir))
        }
    }

    /// 復号できないファイルは unreadable/ に移し、新しく書ける
    func testLoadSetsAsideUndecryptableFile() throws {
        try withStore { store, dir in
            let file = dir.appendingPathComponent("a.enc")
            try broken.write(to: file)
            let now = Date(timeIntervalSince1970: 100)
            guard case .setAside = store.load([Int].self, name: "a", now: now) else { return XCTFail() }
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
            XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("unreadable/100/a.enc")), broken)
            // 同じ秒に残しても、前のものを失わない
            try broken.write(to: file)
            guard case .setAside = store.load([Int].self, name: "a", now: now) else { return XCTFail() }
            XCTAssertEqual(try asideFiles(dir), ["100/a-2.enc", "100/a.enc"])
            XCTAssertNoThrow(try store.write([3], name: "a"))
        }
    }

    /// 最後の保存が壊れていたら、1 つ前の保存に戻す
    func testLoadRestoresPreviousVersion() throws {
        try withStore { store, dir in
            let main = dir.appendingPathComponent("a.enc"), previous = dir.appendingPathComponent("a.bak.enc")
            try store.write([1], name: "a")
            XCTAssertFalse(FileManager.default.fileExists(atPath: previous.path))
            try store.write([2], name: "a")
            try broken.write(to: main)
            guard case .restoredPrevious(let v) = store.load([Int].self, name: "a", now: Date(timeIntervalSince1970: 7)) else { return XCTFail() }
            XCTAssertEqual(v, [1])
            XCTAssertEqual(try asideFiles(dir), ["7/a.enc"])
            // 改名の間に落ちて、控えだけが残っているときも読める
            guard case .restoredPrevious = store.load([Int].self, name: "a") else { return XCTFail() }
            // 戻した内容を書いても、控えを壊れたもので上書きしない
            try store.write([1], name: "a")
            guard case .loaded = store.load([Int].self, name: "a") else { return XCTFail() }
            // どちらも壊れていたら、両方を残して新しく始める
            try broken.write(to: main)
            try broken.write(to: previous)
            guard case .setAside = store.load([Int].self, name: "a", now: Date(timeIntervalSince1970: 8)) else { return XCTFail() }
            XCTAssertEqual(try asideFiles(dir), ["7/a.enc", "8/a.bak.enc", "8/a.enc"])
        }
    }

    /// 利用者が消した内容は、1 つ前の保存にも残さない
    func testWriteWithoutPrevious() throws {
        try withStore { store, dir in
            try store.write([1], name: "a")
            try store.write([2], name: "a")
            try store.write([3], name: "a", keepsPrevious: false)
            XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("a.bak.enc").path))
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix("a.") }, ["a.enc"])
        }
    }

    // MARK: 保存先を開く

    func testOpenChecksKeyAndVersion() throws {
        try withDirectory { dir in
            let key = SymmetricKey(size: .bits256), format = dir.appendingPathComponent("format.json")
            guard case .ready(let store) = try EncryptedStore.open(directory: dir, key: key) else { return XCTFail() }
            let item = ClipItem(kind: .text, text: "a", contentHash: "a")
            try store.saveItems([item])
            try store.write([1], name: "a")
            try Data("鍵".utf8).write(to: dir.appendingPathComponent("dev-key"))
            // 同じ鍵ならそのまま。format.json だけが壊れたり消えたりしても、データは移さない
            for damage in [{}, { try self.broken.write(to: format) }, { try FileManager.default.removeItem(at: format) }] as [() throws -> Void] {
                try damage()
                guard case .ready(let again) = try EncryptedStore.open(directory: dir, key: key) else { return XCTFail() }
                XCTAssertEqual(again.loadItems().items.map(\.id), [item.id])
            }
            // 別の鍵: 丸ごと移して空で始める。鍵のファイルは動かさない
            guard case .startedOver(let fresh) = try EncryptedStore.open(directory: dir, key: SymmetricKey(size: .bits256), now: Date(timeIntervalSince1970: 9)) else { return XCTFail() }
            XCTAssertEqual(fresh.loadItems().items, [])
            guard case .missing = fresh.load([Int].self, name: "a") else { return XCTFail() }
            XCTAssertEqual(try asideFiles(dir), ["9/a.enc", "9/items/\(item.id.uuidString).enc"])
            XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("dev-key").path))
            // 新しい版のデータには触らない
            let newer = Data(#"{"version":99,"keyID":"x"}"#.utf8)
            try newer.write(to: format)
            guard case .newerFormat(99) = try EncryptedStore.open(directory: dir, key: key) else { return XCTFail() }
            XCTAssertEqual(try Data(contentsOf: format), newer)
        }
    }

    /// 書きかけは、次に開いたときに消す
    func testOpenRemovesUnfinishedFiles() throws {
        try withDirectory { dir in
            let key = SymmetricKey(size: .bits256)
            _ = try EncryptedStore.open(directory: dir, key: key)
            let names = ["snippets.enc.tmp", "items/\(UUID().uuidString).enc.tmp", "blobs/\(UUID().uuidString).enc.tmp"]
            for n in names { try broken.write(to: dir.appendingPathComponent(n)) }
            guard case .ready = try EncryptedStore.open(directory: dir, key: key) else { return XCTFail() }
            for n in names { XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent(n).path), n) }
        }
    }

    /// 丸ごと移している途中で落ちても、次に開いたときに残りを移す
    func testInterruptedSetAsideIsFinishedNextTime() throws {
        try withDirectory { dir in
            guard case .ready(let old) = try EncryptedStore.open(directory: dir, key: SymmetricKey(size: .bits256)) else { return XCTFail() }
            try old.write([1], name: "a")
            try old.write([1], name: "b")
            // a だけを移したところで落ちたことにする（format.json は最後に移すので、まだ古い鍵の印のまま）
            let aside = dir.appendingPathComponent("unreadable/1")
            try FileManager.default.createDirectory(at: aside, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: dir.appendingPathComponent("a.enc"), to: aside.appendingPathComponent("a.enc"))
            guard case .startedOver(let fresh) = try EncryptedStore.open(directory: dir, key: SymmetricKey(size: .bits256), now: Date(timeIntervalSince1970: 2)) else { return XCTFail() }
            XCTAssertEqual(try asideFiles(dir), ["1/a.enc", "2/b.enc"])
            guard case .missing = fresh.load([Int].self, name: "b") else { return XCTFail() }
        }
    }

    /// 版を書く前の形式（history.enc）は、混ぜずに移す
    func testOpenSetsAsideOldLayout() throws {
        try withDirectory { dir in
            try FileManager.default.createDirectory(at: dir.appendingPathComponent("blobs"), withIntermediateDirectories: true)
            try broken.write(to: dir.appendingPathComponent("history.enc"))
            guard case .startedOver = try EncryptedStore.open(directory: dir, key: SymmetricKey(size: .bits256), now: Date(timeIntervalSince1970: 3)) else { return XCTFail() }
            XCTAssertEqual(try asideFiles(dir), ["3/history.enc"])
        }
    }

    // MARK: 履歴の項目

    private func textItem(_ s: String, at t: TimeInterval) -> ClipItem {
        ClipItem(kind: .text, createdAt: Date(timeIntervalSince1970: t), text: s, contentHash: s)
    }

    private func itemFile(_ dir: URL, _ item: ClipItem) -> URL { dir.appendingPathComponent("items/\(item.id.uuidString).enc") }

    func testSaveItemsWritesOnlyChanges() throws {
        try withDirectory { dir in
            let key = SymmetricKey(size: .bits256)
            let store = try EncryptedStore(directory: dir, key: key)
            var a = textItem("a", at: 1)
            let b = textItem("b", at: 2), c = textItem("c", at: 3)
            try store.saveItems([a, b, c])
            let before = try [a, b].map { try Data(contentsOf: itemFile(dir, $0)) }
            a.pinned = true
            try store.saveItems([a, b])
            XCTAssertNotEqual(try Data(contentsOf: itemFile(dir, a)), before[0])
            XCTAssertEqual(try Data(contentsOf: itemFile(dir, b)), before[1])
            XCTAssertFalse(FileManager.default.fileExists(atPath: itemFile(dir, c).path))
            // 読み直すと同じ項目が新しい順に並び、読んだだけのものは書き直さない
            let again = try EncryptedStore(directory: dir, key: key)
            XCTAssertEqual(again.loadItems().items, [b, a])
            try again.saveItems([a, b])
            XCTAssertEqual(try Data(contentsOf: itemFile(dir, b)), before[1])
        }
    }

    /// 1 件が壊れても、ほかの項目は読める
    func testDamagedItemDoesNotAffectOthers() throws {
        try withStore { store, dir in
            let a = textItem("a", at: 1), b = textItem("b", at: 2), c = textItem("c", at: 3)
            try store.saveItems([a, b, c])
            try broken.write(to: itemFile(dir, a))
            // 開けないだけのもの（フォルダで代用）は、移さずに数える
            try FileManager.default.removeItem(at: itemFile(dir, b))
            try FileManager.default.createDirectory(at: itemFile(dir, b), withIntermediateDirectories: false)
            let r = store.loadItems(now: Date(timeIntervalSince1970: 4))
            XCTAssertEqual(r.items, [c])
            XCTAssertEqual(r.setAside, 1)
            XCTAssertEqual(r.unopened, 1)
            XCTAssertNil(r.blocked)
            XCTAssertEqual(try asideFiles(dir), ["4/\(a.id.uuidString).enc"])
            XCTAssertTrue(FileManager.default.fileExists(atPath: itemFile(dir, b).path))
        }
    }

    /// 壊れて退避した項目の画像は、消さずに一緒に退避する。何も壊れていない起動では、使われていない画像を消す
    func testImagesOfDamagedItemsAreSetAside() throws {
        try withStore { store, dir in
            let blobA = UUID(), blobB = UUID(), leftover = UUID()
            var a = ClipItem(kind: .image, contentHash: "a"), b = ClipItem(kind: .image, contentHash: "b")
            a.imageBlobID = blobA
            b.imageBlobID = blobB
            for id in [blobA, blobB] { try store.writeBlob(Data([1]), id: id) }
            try store.saveItems([a, b])
            try broken.write(to: itemFile(dir, a))
            let now = Date(timeIntervalSince1970: 6)
            let r = store.loadItems(now: now)
            store.removeOrphanBlobs(keeping: Set(r.items.flatMap(\.blobIDs)), setAside: r.setAside > 0, now: now)
            XCTAssertNotNil(store.readBlob(id: blobB))
            XCTAssertNil(store.readBlob(id: blobA))
            XCTAssertEqual(try asideFiles(dir), ["6/\(a.id.uuidString).enc", "6/blobs/\(blobA.uuidString).enc"].sorted())
            // 次の起動: もう壊れたものはない。退避したものには触らず、使われていないものは消す
            try store.writeBlob(Data([1]), id: leftover)
            let again = store.loadItems()
            store.removeOrphanBlobs(keeping: Set(again.items.flatMap(\.blobIDs)), setAside: again.setAside > 0)
            XCTAssertNil(store.readBlob(id: leftover))
            XCTAssertEqual(try asideFiles(dir).count, 2)
        }
    }

    /// 書けなかった項目は、次の保存でまた書く
    func testSaveItemsRetriesFailures() throws {
        try withStore { store, dir in
            let a = textItem("a", at: 1), b = textItem("b", at: 2)
            // 書きかけの名前にフォルダを置いて、b だけを書けなくする
            let obstacle = itemFile(dir, b).appendingPathExtension("tmp")
            try FileManager.default.createDirectory(at: obstacle, withIntermediateDirectories: false)
            XCTAssertThrowsError(try store.saveItems([a, b]))
            XCTAssertTrue(FileManager.default.fileExists(atPath: itemFile(dir, a).path))
            try FileManager.default.removeItem(at: obstacle)
            try store.saveItems([a, b])
            XCTAssertTrue(FileManager.default.fileExists(atPath: itemFile(dir, b).path))
        }
    }

    func testUnreadableItemFolderBlocksSaving() throws {
        try withStore { store, dir in
            let folder = dir.appendingPathComponent("items")
            try FileManager.default.removeItem(at: folder)
            try Data().write(to: folder)
            XCTAssertNotNil(store.loadItems().blocked)
            XCTAssertTrue(store.itemsBlocked)
            XCTAssertThrowsError(try store.saveItems([textItem("a", at: 1)])) { XCTAssertTrue($0 is EncryptedStore.WriteBlocked) }
        }
    }

    /// 手元の内容と同期の基準は、1 つのファイルで一緒に戻る
    func testSnippetsFileRestoresLibraryAndBaseTogether() throws {
        try withStore { store, dir in
            let old = SnippetLibrary.sample()
            var new = old
            new.folders[0].snippets.append(Snippet(title: "ほかの Mac が足したもの", body: "x"))
            func file(_ lib: SnippetLibrary) -> SnippetsFile { SnippetsFile(library: lib, syncBase: SnippetSyncBase(folder: "/f", library: lib, deleted: [])) }
            try store.write(file(old), name: "snippets")
            try store.write(file(new), name: "snippets")
            try broken.write(to: dir.appendingPathComponent("snippets.enc"))
            guard case .restoredPrevious(let v) = store.load(SnippetsFile.self, name: "snippets") else { return XCTFail() }
            XCTAssertEqual(v, file(old))
            // 戻した組で同期しても、相手が足したものを消さない
            let r = SnippetSync.merge(base: v.syncBase?.library, local: v.library, remote: new, remoteDeleted: [])
            XCTAssertEqual(r.merged, new)
            XCTAssertEqual(r.deleted, [])
        }
    }

    /// 開けないだけのファイルには触れず、上書きもしない
    func testLoadBlocksFileThatCannotBeOpened() throws {
        try withStore { store, dir in
            // フォルダは「あるのに読めないもの」として使える（権限では、管理者で動かしたときに読めてしまう）
            let file = dir.appendingPathComponent("a.enc")
            try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
            guard case .blocked = store.load([Int].self, name: "a") else { return XCTFail() }
            XCTAssertTrue(store.isBlocked("a"))
            XCTAssertThrowsError(try store.write([1], name: "a")) { XCTAssertTrue($0 is EncryptedStore.WriteBlocked) }
            XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
            XCTAssertEqual(try asideFiles(dir), [])
            // ほかの名前には書ける
            XCTAssertNoThrow(try store.write([1], name: "b"))
        }
    }

    func testLossyArraySkipsUnreadableElements() throws {
        let json = #"[1, "x", null, [2], {"a": 1}, 3]"#
        let a = try JSONDecoder().decode(LossyArray<Int>.self, from: Data(json.utf8))
        XCTAssertEqual(a.elements, [1, 3])
        XCTAssertEqual(a.skipped, 4)
        XCTAssertThrowsError(try JSONDecoder().decode(LossyArray<Int>.self, from: Data("{}".utf8)))
    }

    /// 写しや移動ができないとき（フォルダに書けないなど）は、元のファイルに触れず、書かない
    func testLoadBlocksWhenItCannotKeepACopy() throws {
        try withStore { store, dir in
            try store.write([1, 2], name: "a")
            try store.write([1, 2], name: "b")
            let original = try Data(contentsOf: dir.appendingPathComponent("a.enc"))
            let fm = FileManager.default
            try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
            defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path) }
            try XCTSkipIf(fm.isWritableFile(atPath: dir.path), "管理者で動かすと、書けないフォルダを作れない")
            guard case .blocked = store.load([String].self, name: "a", salvage: { _ in ([], 2) }) else { return XCTFail() }
            guard case .blocked = store.load([String].self, name: "b") else { return XCTFail() }
            XCTAssertTrue(store.isBlocked("a") && store.isBlocked("b"))
            XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("a.enc")), original)
        }
    }

    func testLoadSalvagesDrafts() throws {
        struct Broken: Encodable { let current = "今"; let pasted = 3 }
        try withStore { store, dir in
            try store.write(Broken(), name: "drafts")
            guard case .partial(let book, let skipped) = store.load(DraftBook.self, name: "drafts", salvage: DraftBook.salvage) else { return XCTFail() }
            XCTAssertEqual(book.current, "今")
            XCTAssertEqual(skipped, 1)
            XCTAssertEqual(try asideFiles(dir).count, 1)
        }
    }

    func testSalvageDrafts() throws {
        let json = #"{"current":"今","unfinished":[{"id":"\#(UUID().uuidString)","text":"書きかけ","savedAt":10},{"text":1}],"pasted":3}"#
        let r = try DraftBook.salvage(Data(json.utf8))
        XCTAssertEqual(r.value.current, "今")
        XCTAssertEqual(r.value.unfinished.map(\.text), ["書きかけ"])
        XCTAssertEqual(r.value.pasted, [])
        XCTAssertEqual(r.skipped, 2)
        XCTAssertThrowsError(try DraftBook.salvage(Data("[]".utf8)))
    }
}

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
}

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

final class SanitizeTests: XCTestCase {
    func testRemovesExternalReferences() {
        let html = #"<p style="background:url(https://t.example/x.png)">a<img src="https://t.example/p.gif"><link rel="stylesheet" href="https://t.example/s.css"><script>x()</script><b>b</b></p>"#
        let s = RichText.sanitizeHTML(html)
        XCTAssertFalse(s.contains("t.example"), s)
        XCTAssertTrue(s.contains("<b>b</b>"))
    }
}

final class FolderTests: XCTestCase {
    func testShowsFileTypes() {
        var f = RegisteredFolder(name: "素材", path: "/tmp")
        XCTAssertTrue(f.shows(fileNamed: "a.PNG"))
        XCTAssertTrue(f.shows(fileNamed: "b.pdf"))
        XCTAssertFalse(f.shows(fileNamed: ".hidden.png"))
        XCTAssertFalse(f.shows(fileNamed: "memo.md"))
        f.showDocuments = true
        XCTAssertTrue(f.shows(fileNamed: "memo.md"))
        XCTAssertFalse(f.shows(fileNamed: "app.zip"))
    }

    func testSettingsKeepFolders() throws {
        var s = AppSettings()
        s.folders = [RegisteredFolder(name: "DL", path: "/tmp", showDocuments: true, sort: .name)]
        let back = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back.folders, s.folders)
        XCTAssertTrue(back.confirmTrash)
    }

    func testRegisteredFolderMatchesDifferentSpellings() {
        let home = NSHomeDirectory()
        let f = RegisteredFolder(name: "書類", path: home + "/Documents")
        XCTAssertTrue(f.isAt(home + "/Documents/"))
        XCTAssertTrue(f.isAt("~/Documents"))
        XCTAssertTrue(f.isAt(home + "/Documents/sub/.."))
        XCTAssertFalse(f.isAt(home + "/Documents2"))
        XCTAssertFalse(f.isAt(home + "/Documents/sub"))
    }

    func testFolderExtensions() throws {
        var f = RegisteredFolder(name: "x", path: "/tmp")
        XCTAssertTrue(f.shows(fileNamed: "a.png"))
        XCTAssertFalse(f.shows(fileNamed: "a.md"))
        f.extensions = ["md", "png"]
        XCTAssertTrue(f.shows(fileNamed: "a.MD"))
        XCTAssertFalse(f.shows(fileNamed: "a.jpg"))
        let back = try JSONDecoder().decode(RegisteredFolder.self, from: JSONEncoder().encode(f))
        XCTAssertEqual(back.extensions, ["md", "png"])
    }

    func testRegisteredFolderDecodesWithoutSubfolderFlag() throws {
        let json = #"{"id":"\#(UUID().uuidString)","name":"素材","path":"/tmp"}"#
        let f = try JSONDecoder().decode(RegisteredFolder.self, from: Data(json.utf8))
        XCTAssertFalse(f.includeSubfolders)
        XCTAssertEqual(RegisteredFolder.subfolderDepth, 2)
        XCTAssertEqual(RegisteredFolder.subfolderLimit, 500)
    }

    func testRegisterFolder() {
        var s = AppSettings()
        s.folders = []
        let first = s.registerFolder(path: "/tmp/素材", name: "素材")
        XCTAssertTrue(first.added)
        XCTAssertEqual(s.folders, [first.folder])
        XCTAssertEqual(first.folder.path, "/tmp/素材")
        // 書き方が違うだけの同じ場所は足さず、登録済みの項目を返す（名前も変えない）
        for path in ["/tmp/素材", "/tmp/素材/", "/tmp/sub/../素材"] {
            let again = s.registerFolder(path: path, name: "別の名前")
            XCTAssertFalse(again.added)
            XCTAssertEqual(again.folder, first.folder)
        }
        XCTAssertEqual(s.folders.count, 1)
        XCTAssertTrue(s.registerFolder(path: "/tmp/素材2", name: "素材2").added)
        XCTAssertEqual(s.folders.map(\.name), ["素材", "素材2"])
    }
}

final class ScreenshotTests: XCTestCase {
    func testBaseName() {
        let tz = TimeZone(identifier: "Asia/Tokyo")!
        var c = DateComponents()
        c.year = 2026; c.month = 12; c.day = 17; c.hour = 9; c.minute = 5; c.second = 7
        c.timeZone = tz
        let date = Calendar(identifier: .gregorian).date(from: c)!
        XCTAssertEqual(ScreenshotNaming.baseName(format: "Screenshot {{date}} {{time}}", date: date, sequence: 1, appName: nil, timeZone: tz),
                       "Screenshot 2026-12-17 09.05.07")
        XCTAssertEqual(ScreenshotNaming.baseName(format: "{{app}}-{{seq}}", date: date, sequence: 7, appName: "Safari", timeZone: tz),
                       "Safari-007")
        // 空の書式は既定、使えない文字は置き換える
        XCTAssertEqual(ScreenshotNaming.baseName(format: "", date: date, sequence: 1, appName: nil, timeZone: tz),
                       "Screenshot 2026-12-17 09.05.07")
        XCTAssertEqual(ScreenshotNaming.baseName(format: "a/b:{{app}}", date: date, sequence: 1, appName: "X/Y", timeZone: tz), "a-b.X-Y")
        XCTAssertEqual(ScreenshotNaming.sanitize("  ..hidden "), "hidden")
        XCTAssertEqual(ScreenshotNaming.sanitize(" "), "Screenshot")
    }

    func testUniqueFileName() {
        let taken: Set<String> = ["a.png", "a 2.png"]
        XCTAssertEqual(ScreenshotNaming.uniqueFileName(base: "a", ext: "png") { taken.contains($0) }, "a 3.png")
        XCTAssertEqual(ScreenshotNaming.uniqueFileName(base: "b", ext: "png") { taken.contains($0) }, "b.png")
    }

    func testSelectionGeometry() {
        let bounds = CGRect(x: 0, y: 0, width: 100, height: 50)
        // 逆向きのドラッグと、画面の外へのはみ出し
        XCTAssertEqual(SelectionGeometry.rect(from: CGPoint(x: 80, y: 40), to: CGPoint(x: 120, y: -10), bounds: bounds),
                       CGRect(x: 80, y: 0, width: 20, height: 40))
        // 左下原点のポイントを、左上原点の px に直す（Retina は 2 倍）
        let px = SelectionGeometry.pixelRect(for: CGRect(x: 10, y: 5, width: 20, height: 10), viewHeight: 50, scale: 2,
                                             imageSize: CGSize(width: 200, height: 100))
        XCTAssertEqual(px, CGRect(x: 20, y: 70, width: 40, height: 20))
        let label = SelectionGeometry.sizeLabel(pixelSize: px.size, scale: 2)
        XCTAssertEqual(label.pixels, "40 × 20")
        XCTAssertEqual(label.points, "20 × 10")
        XCTAssertNil(SelectionGeometry.sizeLabel(pixelSize: CGSize(width: 20, height: 10), scale: 1).points)
        // 端数の座標でも、表示する px と切り抜く px が一致する
        let odd = SelectionGeometry.pixelRect(for: CGRect(x: 10.3, y: 5.3, width: 20.4, height: 10.4), viewHeight: 50, scale: 2,
                                              imageSize: CGSize(width: 200, height: 100))
        XCTAssertEqual(SelectionGeometry.sizeLabel(pixelSize: odd.size, scale: 2).pixels, "\(Int(odd.width)) × \(Int(odd.height))")
        XCTAssertFalse(SelectionGeometry.isUsable(CGRect(x: 0, y: 0, width: 2, height: 50)))
        XCTAssertTrue(SelectionGeometry.isCroppable(CGRect(x: 0, y: 0, width: 1, height: 1)))
        XCTAssertFalse(SelectionGeometry.isCroppable(CGRect(x: 0, y: 0, width: 1, height: 0)))
        XCTAssertFalse(SelectionGeometry.isCroppable(CGRect(x: 0, y: 0, width: 0, height: 1)))
    }

    func testSettingsDefaultsAndOldData() throws {
        // スクリーンショットの項目がない古い設定も読める
        let old = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"autoPaste": false}"#.utf8))
        XCTAssertFalse(old.autoPaste)
        XCTAssertEqual(old.screenshot, ScreenshotSettings())
        XCTAssertEqual(old.screenshot.folderPath, NSHomeDirectory() + "/Pictures/ClipPeek")
        var s = AppSettings()
        s.screenshot.format = .jpeg
        s.screenshot.afterCapture = .nothing
        let back = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back.screenshot, s.screenshot)
        let partial = try JSONDecoder().decode(ScreenshotSettings.self, from: Data(#"{"format": "JPEG"}"#.utf8))
        XCTAssertEqual(partial.format, .jpeg)
        XCTAssertTrue(partial.copyToClipboard)
    }

    let bounds = CGRect(x: 0, y: 0, width: 100, height: 100)

    func testAdjustMovesAndGrowsKeepingTopLeft() {
        let r = CGRect(x: 10, y: 10, width: 20, height: 20)
        XCTAssertEqual(SelectionGeometry.adjusted(r, move: CGVector(dx: 0.5, dy: 0), grow: .zero, bounds: bounds, step: 0.5),
                       CGRect(x: 10.5, y: 10, width: 20, height: 20))
        // 高さを増やすと下に伸びる（左上は動かない）
        let grown = SelectionGeometry.adjusted(r, move: .zero, grow: CGSize(width: 1, height: 1), bounds: bounds, step: 0.5)
        XCTAssertEqual(grown.maxY, r.maxY)
        XCTAssertEqual(grown.height, 21)
        XCTAssertEqual(grown.width, 21)
    }

    func testAdjustStaysInsideAndKeepsMinimum() {
        let r = CGRect(x: 90, y: 0, width: 10, height: 10)
        let moved = SelectionGeometry.adjusted(r, move: CGVector(dx: 5, dy: -5), grow: .zero, bounds: bounds, step: 1)
        XCTAssertEqual(moved, r)
        let tiny = SelectionGeometry.adjusted(r, move: .zero, grow: CGSize(width: -50, height: -50), bounds: bounds, step: 1)
        XCTAssertEqual(tiny.size, CGSize(width: 1, height: 1))
    }

    func testMagnifierSourceClampsAtEdges() {
        let size = CGSize(width: 200, height: 100)
        XCTAssertEqual(SelectionGeometry.magnifierSource(center: CGPoint(x: 50.7, y: 50.2), radius: 5, imageSize: size),
                       CGRect(x: 45, y: 45, width: 11, height: 11))
        XCTAssertEqual(SelectionGeometry.magnifierSource(center: CGPoint(x: 1, y: 99), radius: 5, imageSize: size),
                       CGRect(x: 0, y: 89, width: 11, height: 11))
    }

    func testCocoaRectAndLastRegion() {
        XCTAssertEqual(SelectionGeometry.cocoaRect(fromGlobal: CGRect(x: 10, y: 20, width: 30, height: 40), primaryHeight: 1080),
                       CGRect(x: 10, y: 1020, width: 30, height: 40))
        let last = LastRegion(displayID: 1, screenFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080), rect: CGRect(x: 1, y: 2, width: 3, height: 4))
        XCTAssertTrue(last.matches(displayID: 1, screenFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080)))
        XCTAssertFalse(last.matches(displayID: 1, screenFrame: CGRect(x: 0, y: 0, width: 1440, height: 900)))
        XCTAssertFalse(last.matches(displayID: 2, screenFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080)))
    }

    func testImageScale() {
        XCTAssertEqual(ImageScale.scale(dpi: 144), 2)
        XCTAssertEqual(ImageScale.scale(dpi: 72), 1)
        XCTAssertEqual(ImageScale.scale(dpi: nil), 1)
        XCTAssertEqual(ImageScale.scale(dpi: 216), 3)
    }

    func testOldScreenshotSettingsDecode() throws {
        let json = #"{"folder":"~/x","delaySeconds":7}"#.data(using: .utf8)!
        let s = try JSONDecoder().decode(ScreenshotSettings.self, from: json)
        XCTAssertEqual(s.folder, "~/x")
        XCTAssertEqual(s.delaySeconds, 3)
        XCTAssertFalse(s.windowShadow)
    }

    func testOCRSettingsDecodeWithDefaults() throws {
        let s = try JSONDecoder().decode(ScreenshotSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(s.ocrLanguage, .auto)
        XCTAssertEqual(s.ocrLineBreaks, .keep)
        XCTAssertEqual(s.colorPickFormat, .hex)
        XCTAssertEqual(OCRLanguage.english.recognitionLanguages.first, "en-US")
    }
}

final class PanelLogicTests: XCTestCase {
    func testTabLayout() {
        let avail = ["text", "image", "file", "snippets", "folder:A", "folder:B"]
        // 決めた順が先、残り（新しいフォルダなど）は後ろ。もうないキーは無視する
        XCTAssertEqual(TabLayout.ordered(available: avail, order: ["folder:B", "text", "folder:GONE"]),
                       ["folder:B", "text", "image", "file", "snippets", "folder:A"])
        XCTAssertEqual(TabLayout.visible(available: avail, order: [], hidden: ["image", "file"]),
                       ["text", "snippets", "folder:A", "folder:B"])
        // すべて隠したときは先頭だけ出す
        XCTAssertEqual(TabLayout.visible(available: ["text", "image"], order: ["image"], hidden: ["text", "image"]), ["image"])
        XCTAssertEqual(TabLayout.move(["a", "b", "c"], index: 2, by: -1), ["a", "c", "b"])
        XCTAssertEqual(TabLayout.move(["a", "b"], index: 0, by: -1), ["a", "b"])
        // 既定の並びは、テキストの次にスニペット
        XCTAssertEqual(TabLayout.ordered(available: TabLayout.builtinKeys, order: []), ["text", "snippets", "image", "file"])
    }

    func testUndoJournal() {
        var j = UndoJournal()
        j.record(.historyDelete)
        j.record(.fileTrash)
        j.record(.historyDelete)
        // 新しいものから。取り消せないもの（期限切れ）は読み飛ばす
        XCTAssertEqual(j.popNext { $0 == .fileTrash }, .fileTrash)
        XCTAssertEqual(j.entries, [.historyDelete])
        XCTAssertEqual(j.popNext { _ in true }, .historyDelete)
        XCTAssertNil(j.popNext { _ in true })
        for _ in 0..<(UndoJournal.limit + 5) { j.record(.fileTrash) }
        XCTAssertEqual(j.entries.count, UndoJournal.limit)
    }

    func testPlainTextSwap() {
        XCTAssertTrue(PlainTextSwap.applies(alwaysPlain: true, kinds: [.text]))
        XCTAssertFalse(PlainTextSwap.applies(alwaysPlain: false, kinds: [.text]))
        // まとめて貼るときと、テキスト以外では入れ替えない
        XCTAssertFalse(PlainTextSwap.applies(alwaysPlain: true, kinds: [.text, .text]))
        XCTAssertFalse(PlainTextSwap.applies(alwaysPlain: true, kinds: [.image]))
        XCTAssertFalse(PlainTextSwap.applies(alwaysPlain: true, kinds: []))
    }

    func testFolderTabKey() {
        let id = UUID()
        // 設定に保存している形
        XCTAssertEqual(TabLayout.folderKey(id), "folder:" + id.uuidString)
        XCTAssertEqual(TabLayout.folderID(TabLayout.folderKey(id)), id)
        XCTAssertNil(TabLayout.folderID("text"))
        XCTAssertNil(TabLayout.folderID("folder:x"))
    }

    func testClickInMultipleSelectionNarrows() {
        func narrowed(_ pressed: Int?, _ released: Int?, _ selection: Set<Int>, modifiers: Bool = false) -> Int? {
            GridClick.narrowed(pressed: pressed, released: released, selectionAtPress: selection, hasModifiers: modifiers)
        }
        XCTAssertEqual(narrowed(1, 1, [0, 1, 2]), 1)
        // 1 つだけの選択と、選んでいない項目のクリックは、macOS の一覧に任せる
        XCTAssertNil(narrowed(1, 1, [1]))
        XCTAssertNil(narrowed(3, 3, [0, 1]))
        // 空いた所や、選んでいない項目から範囲をドラッグして、選ばれた項目の上で離した
        XCTAssertNil(narrowed(nil, 2, []))
        XCTAssertNil(narrowed(nil, 2, [1, 2]))
        XCTAssertNil(narrowed(0, 2, [0, 1, 2]))
        // ⌘・⇧クリック
        XCTAssertNil(narrowed(1, 1, [0, 1], modifiers: true))
    }

    func testUndoJournalRemovesNewestOfKind() {
        var j = UndoJournal()
        j.record(.fileTrash)
        j.record(.fileTrash)
        j.record(.historyDelete)
        j.removeNewest(.fileTrash)
        XCTAssertEqual(j.entries, [.fileTrash, .historyDelete])
        XCTAssertEqual(j.newestSerial, 3)
        XCTAssertEqual(j.popNext { _ in true }, .historyDelete)
        XCTAssertEqual(j.newestSerial, 1)
        j.removeNewest(.historyDelete)
        XCTAssertEqual(j.entries, [.fileTrash])
    }

    func testHistoryUndoWindow() {
        let store = HistoryStore()
        let now = Date()
        _ = store.add(ClipItem(kind: .text, text: "a", contentHash: "a"), now: now)
        store.delete(store.items.map(\.id), now: now)
        XCTAssertTrue(store.hasUndoableDelete(now: now.addingTimeInterval(60)))
        XCTAssertFalse(store.hasUndoableDelete(now: now.addingTimeInterval(HistoryStore.undoWindow + 1)))
    }

    func testSettingsKeepTabs() throws {
        var s = AppSettings()
        s.tabOrder = ["snippets", "text"]
        s.hiddenTabs = ["file"]
        let back = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back.tabOrder, s.tabOrder)
        XCTAssertEqual(back.hiddenTabs, s.hiddenTabs)
    }

    func testRowNumbers() {
        XCTAssertEqual(RowNumbering.numbers(pinned: [true, false, true, false]), [nil, 1, nil, 2])
        // 11 行目からは振らない（1〜9 と 0 の 10 個）
        let many = RowNumbering.numbers(pinned: Array(repeating: false, count: 12))
        XCTAssertEqual(many, (1...10).map { Optional($0) } + [nil, nil])
        XCTAssertEqual(RowNumbering.numbers(pinned: []), [])
    }

    func testUndoJournalSerials() {
        var j = UndoJournal()
        XCTAssertNil(j.newestSerial)
        j.record(.historyDelete)
        j.record(.fileTrash)
        XCTAssertEqual(j.newestSerial, 2)
        _ = j.popNext { _ in true }
        XCTAssertEqual(j.newestSerial, 1)
        for _ in 0..<(UndoJournal.limit + 5) { j.record(.historyDelete) }
        XCTAssertEqual(j.newestSerial, j.recorded)
    }

    func testQuickLookPlacement() {
        let screen = CGRect(x: 0, y: 0, width: 1600, height: 1000)
        // パネルが左寄り: 右の広いほうに、縮めずに置く。縦はパネルの中央にそろえる
        let left = CGRect(x: 100, y: 300, width: 400, height: 400)
        let r = QuickLookPlacement.frame(for: CGSize(width: 800, height: 600), beside: left, in: screen)
        XCTAssertEqual(r, CGRect(x: 512, y: 200, width: 800, height: 600))
        // パネルが右寄り: 左に置く
        let right = CGRect(x: 1100, y: 300, width: 400, height: 400)
        XCTAssertEqual(QuickLookPlacement.frame(for: CGSize(width: 800, height: 600), beside: right, in: screen)?.maxX, 1088)
        // 横に入りきらないときは、比を保って縮める
        let center = CGRect(x: 500, y: 0, width: 600, height: 1000)
        let small = QuickLookPlacement.frame(for: CGSize(width: 1000, height: 500), beside: center, in: screen)!
        XCTAssertEqual(small.width, 488)
        XCTAssertEqual(small.height, 244)
        XCTAssertFalse(small.intersects(center))
        // 横が狭いときは上下に置く
        let wide = CGRect(x: 100, y: 500, width: 1400, height: 300)
        let below = QuickLookPlacement.frame(for: CGSize(width: 600, height: 400), beside: wide, in: screen)!
        XCTAssertFalse(below.intersects(wide))
        XCTAssertEqual(below.maxY, 488)
        // どこにも置けないときは nil
        XCTAssertNil(QuickLookPlacement.frame(for: CGSize(width: 600, height: 400), beside: screen.insetBy(dx: 10, dy: 10), in: screen))
    }

    func testTabBarRows() {
        // 1 つのタブを 10 とし、まとまりの間は 5
        func rows(_ isFolder: [Bool], _ width: CGFloat) -> [[[Int]]] {
            TabBarLayout.rows(isFolder: isFolder, width: width, groupSpacing: 5) { CGFloat($0.count) * 10 }
        }
        let tabs = [false, false, true, true]
        XCTAssertEqual(rows([], 100), [])
        XCTAssertEqual(rows([], 0), [])
        // 幅が決まる前は 1 行。種類の切り替わるところで分ける
        XCTAssertEqual(rows(tabs, 0), [[[0, 1], [2, 3]]])
        XCTAssertEqual(rows([false, true, false], 0), [[[0], [1], [2]]])
        // ちょうど入る幅なら折り返さない。まとまりの間も幅に数える
        XCTAssertEqual(rows(tabs, 45), [[[0, 1], [2, 3]]])
        XCTAssertEqual(rows(tabs, 44), [[[0, 1], [2]], [[3]]])
        XCTAssertEqual(rows(tabs, 20), [[[0, 1]], [[2, 3]]])
        // 1 つで幅を超えるタブも、その行に 1 つは入れる
        XCTAssertEqual(rows(tabs, 5), [[[0]], [[1]], [[2]], [[3]]])
    }
}

final class SettingsMaintenanceTests: XCTestCase {
    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        c.firstWeekday = 2
        return c
    }

    private func date(_ s: String) -> Date {
        let f = ISO8601DateFormatter()
        return f.date(from: s)!
    }

    func testPeriodicClear() {
        let last = date("2026-12-16T14:00:00Z") // 12/16 23:00 JST
        XCTAssertFalse(PeriodicClear.daily.isDue(last: nil, now: last, calendar: cal))
        XCTAssertFalse(PeriodicClear.daily.isDue(last: last, now: date("2026-12-16T14:30:00Z"), calendar: cal))
        XCTAssertTrue(PeriodicClear.daily.isDue(last: last, now: date("2026-12-16T15:05:00Z"), calendar: cal)) // 12/17 0:05 JST
        XCTAssertFalse(PeriodicClear.off.isDue(last: last, now: date("2027-01-16T15:05:00Z"), calendar: cal))
        // 12/17 は木曜。週は月曜から
        XCTAssertFalse(PeriodicClear.weekly.isDue(last: last, now: date("2026-12-19T15:00:00Z"), calendar: cal)) // 12/20 日
        XCTAssertTrue(PeriodicClear.weekly.isDue(last: last, now: date("2026-12-20T15:00:00Z"), calendar: cal)) // 12/21 月
    }

    func testSettingsTransfer() throws {
        var s = AppSettings()
        s.periodicClear = .weekly
        s.limits.maxTextCount = 321
        s.limits.maxFileCount = nil
        s.lastPanelFrame = "frame-on-old-mac"
        s.didOnboard = true
        s.lastTab = "snippets"
        let data = try SettingsTransfer.export(s)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("frame-on-old-mac"))

        var here = AppSettings()
        here.lastPanelFrame = "frame-here"
        here.didOnboard = true
        here.lastTab = "image"
        let back = try SettingsTransfer.importing(data, keepingStateOf: here)
        XCTAssertEqual(back.periodicClear, .weekly)
        XCTAssertEqual(back.limits.maxTextCount, 321)
        XCTAssertNil(back.limits.maxFileCount)
        XCTAssertEqual(back.lastPanelFrame, "frame-here")
        XCTAssertEqual(back.lastTab, "image")
        // 読み込んだ直後に消さない（起点は読み込んだ時点）
        XCTAssertEqual(back.lastPeriodicClear?.timeIntervalSinceNow ?? -999, 0, accuracy: 5)

        XCTAssertThrowsError(try SettingsTransfer.importing(Data("{}".utf8), keepingStateOf: here)) {
            XCTAssertEqual($0 as? SettingsTransfer.ImportError, .notSettingsFile)
        }
        let newer = text.replacingOccurrences(of: "\"version\" : 1", with: "\"version\" : 99")
        XCTAssertThrowsError(try SettingsTransfer.importing(Data(newer.utf8), keepingStateOf: here)) {
            XCTAssertEqual($0 as? SettingsTransfer.ImportError, .newerVersion(99))
        }
    }
}

final class UpdateConfigurationTests: XCTestCase {
    private let key = Data(count: 32).base64EncodedString()
    private let feed = "https://github.com/2zk/ClipPeek/releases/latest/download/appcast.xml"

    func testUsable() {
        XCTAssertTrue(UpdateConfiguration.isUsable(feedURL: feed, publicKey: key))
        XCTAssertTrue(UpdateConfiguration.isUsable(feedURL: "http://127.0.0.1:8000/appcast.xml", publicKey: key))
    }

    /// 更新が本物かを確かめられないときは、確認そのものをしない
    func testNotUsable() {
        XCTAssertFalse(UpdateConfiguration.isUsable(feedURL: feed, publicKey: nil))
        XCTAssertFalse(UpdateConfiguration.isUsable(feedURL: feed, publicKey: ""))
        XCTAssertFalse(UpdateConfiguration.isUsable(feedURL: feed, publicKey: Data(count: 31).base64EncodedString()))
        XCTAssertFalse(UpdateConfiguration.isUsable(feedURL: nil, publicKey: key))
        XCTAssertFalse(UpdateConfiguration.isUsable(feedURL: "", publicKey: key))
        XCTAssertFalse(UpdateConfiguration.isUsable(feedURL: "http://example.com/appcast.xml", publicKey: key))
        XCTAssertFalse(UpdateConfiguration.isUsable(feedURL: "http://127.0.0.1.example.com/appcast.xml", publicKey: key))
        XCTAssertFalse(UpdateConfiguration.isUsable(feedURL: "file:///tmp/appcast.xml", publicKey: key))
    }

    func testFrequencyIsSavedAndDefaultsToWeekly() throws {
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8)).updateFrequency, .weekly)
        var s = AppSettings()
        s.updateFrequency = .monthly
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(s)).updateFrequency, .monthly)
    }
}

final class SnippetShortcutTests: XCTestCase {
    func testShortcuts() throws {
        let k1 = KeyShortcut(keyCode: 18, modifiers: KeyShortcut.control | KeyShortcut.option, keyLabel: "1")
        XCTAssertEqual(k1.display, "⌃⌥1")
        XCTAssertTrue(k1.isUsable)
        XCTAssertFalse(KeyShortcut(keyCode: 0, modifiers: KeyShortcut.shift, keyLabel: "a").isUsable)
        // ⌘V のような ⌘ だけの組み合わせは、ほかのアプリの操作を奪うので使えない
        XCTAssertFalse(KeyShortcut(keyCode: 9, modifiers: KeyShortcut.cmd, keyLabel: "v").isUsable)
        XCTAssertFalse(KeyShortcut(keyCode: 9, modifiers: KeyShortcut.cmd | KeyShortcut.shift, keyLabel: "v").isUsable)
        XCTAssertTrue(KeyShortcut(keyCode: 9, modifiers: KeyShortcut.cmd | KeyShortcut.option, keyLabel: "v").isUsable)
        // 表示名が違っても、キーと修飾が同じなら同じショートカット
        XCTAssertEqual(k1, KeyShortcut(keyCode: 18, modifiers: k1.modifiers, keyLabel: "!"))

        let s = Snippet(title: "署名", body: "x", shortcut: k1)
        var lib = SnippetLibrary(folders: [SnippetFolder(title: "あいさつ", snippets: [s, Snippet(title: "無効", body: "y", enabled: false, shortcut: k1)])])
        XCTAssertEqual(lib.owner(of: k1, except: UUID()), .snippet(title: "署名"))
        // 自分は除く。無効なスニペットの割り当ても重なりとして知らせる
        XCTAssertEqual(lib.owner(of: k1, except: s.id), .snippet(title: "無効"))
        let folderOnly = SnippetLibrary(folders: [SnippetFolder(title: "あいさつ", shortcut: k1)])
        XCTAssertEqual(folderOnly.owner(of: k1, except: UUID()), .folder(title: "あいさつ"))
        XCTAssertNil(folderOnly.owner(of: k1, except: folderOnly.folders[0].id))
        XCTAssertEqual(lib.assignedShortcuts().count, 1) // 無効なスニペットは登録しない
        lib.folders[0].enabled = false
        XCTAssertTrue(lib.assignedShortcuts().isEmpty)

        // ショートカットを持たない古いデータも読める
        let old = #"{"folders":[{"id":"6BE8FD77-8FED-4E21-82A6-F6BAD6B0AD2F","title":"a","enabled":true,"snippets":[{"id":"7BE8FD77-8FED-4E21-82A6-F6BAD6B0AD2F","title":"t","body":"b","enabled":true}]}]}"#
        let decoded = try JSONDecoder().decode(SnippetLibrary.self, from: Data(old.utf8))
        XCTAssertNil(decoded.folders[0].snippets[0].shortcut)
    }
}

final class FolderViewTests: XCTestCase {
    func testOldFolderDataAndGrid() throws {
        let old = #"{"id":"6BE8FD77-8FED-4E21-82A6-F6BAD6B0AD2F","name":"SS","path":"/tmp/x","showDocuments":true,"sort":"ファイル名"}"#
        let f = try JSONDecoder().decode(RegisteredFolder.self, from: Data(old.utf8))
        XCTAssertEqual(f.viewMode, .grid)
        XCTAssertEqual(f.sort, .name)
        XCTAssertTrue(f.showDocuments)
        XCTAssertEqual(GridGeometry.columns(width: 600, itemWidth: 110, spacing: 8, inset: 8), 5)
        XCTAssertEqual(GridGeometry.columns(width: 50, itemWidth: 110, spacing: 8, inset: 8), 1)
    }
}

/// パネル（SPEC 5.3、5.6、11.1）
final class PanelFeatureTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func text(_ s: String, app: String? = nil, ago: TimeInterval = 0) -> ClipItem {
        ClipItem(kind: .text, createdAt: now.addingTimeInterval(-ago), sourceBundleID: app, text: s, contentHash: ClipItem.textHash(s))
    }

    func testFilterByKindAndLength() {
        var f = HistoryFilter()
        XCTAssertFalse(f.isActive)
        f.kind = .url
        XCTAssertTrue(f.matches(text("https://example.com"), now: now))
        XCTAssertFalse(f.matches(text("hello"), now: now))
        f.kind = .color
        XCTAssertTrue(f.matches(text("#FF9500"), now: now))
        f = HistoryFilter()
        f.length = .long
        XCTAssertFalse(f.matches(text("short"), now: now))
        XCTAssertTrue(f.matches(text(String(repeating: "あ", count: 1200)), now: now))
        // 種類や文字数を絞ると、画像は外れる
        XCTAssertFalse(f.matches(ClipItem(kind: .image, contentHash: "i:x"), now: now))
    }

    func testFilterByAppAndPeriod() {
        var f = HistoryFilter()
        f.app = "com.apple.Safari"
        XCTAssertTrue(f.matches(text("a", app: "com.apple.Safari"), now: now))
        XCTAssertFalse(f.matches(text("a", app: "com.apple.Terminal"), now: now))
        f = HistoryFilter()
        f.period = .week
        XCTAssertTrue(f.matches(text("a", ago: 6 * 86400), now: now))
        XCTAssertFalse(f.matches(text("a", ago: 8 * 86400), now: now))
        f.period = .today
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let start = cal.startOfDay(for: now)
        XCTAssertTrue(f.matches(text("a", ago: now.timeIntervalSince(start) - 1), now: now, calendar: cal))
        XCTAssertFalse(f.matches(text("a", ago: now.timeIntervalSince(start) + 1), now: now, calendar: cal))
    }

    func testFilterByFolder() {
        let item = ClipItem(kind: .file, files: [FileRef(originalPath: "/Users/a/Downloads/案件A/見積書.pdf")], contentHash: "f:1")
        var f = HistoryFilter()
        f.folder = "/Users/a/Downloads"
        XCTAssertTrue(f.matches(item, now: now))
        f.folder = "/Users/a/Down"
        XCTAssertFalse(f.matches(item, now: now)) // フォルダ名の途中では当たらない
        let choices = HistoryFilter.folderChoices([item], home: "/Users/a")
        XCTAssertEqual(choices.first, "/Users/a/Downloads")
    }

    func testSensitiveLinks() {
        func s(_ u: String) -> Bool { LinkPolicy.isSensitive(URL(string: u)!) }
        XCTAssertFalse(s("https://example.com/articles/1"))
        XCTAssertTrue(s("https://example.com/reset-password?x=1"))
        XCTAssertTrue(s("https://example.com/a?token=abc"))
        XCTAssertTrue(s("https://example.com/cb#access_token=abc"))
        XCTAssertTrue(s("http://localhost:3000/"))
        XCTAssertTrue(s("http://192.168.0.10/"))
        XCTAssertTrue(s("http://10.1.2.3/"))
        XCTAssertTrue(s("http://printer.local/"))
        XCTAssertTrue(s("http://intranet/"))
        XCTAssertFalse(s("http://172.32.0.1/"))
        // 略した形・8 進・16 進・10 進 1 つ・IPv6 で書いた IP アドレス
        XCTAssertTrue(s("http://127.1/"))
        XCTAssertTrue(s("http://2130706433/"))
        XCTAssertTrue(s("http://0x7f.0.0.1/"))
        XCTAssertTrue(s("http://0177.0.0.1/"))
        XCTAssertTrue(s("http://[::ffff:127.0.0.1]/"))
        XCTAssertFalse(s("https://v1.example.com/"))
        // 鍵らしい名前の引数
        XCTAssertTrue(s("https://example.com/a?api_key=abc"))
        XCTAssertTrue(s("https://example.com/a?apikey=abc"))
        XCTAssertTrue(s("https://example.com/a?access_key=abc"))
        XCTAssertTrue(s("https://example.com/a?client_secret=abc"))
        XCTAssertFalse(s("https://example.com/a?page=2&q=key"))
        XCTAssertFalse(LinkPolicy.mayFetchAutomatically(URL(string: "https://example.com")!, mode: .onDemand))
        XCTAssertTrue(LinkPolicy.mayFetchAutomatically(URL(string: "https://example.com")!, mode: .automatic))
    }

    /// 文字参照は 1 回だけ戻す（&amp;lt; は &lt; のまま）
    func testDecodeEntitiesOnce() {
        XCTAssertEqual(PageInfo.decodeEntities("&amp;lt;b&amp;gt;"), "&lt;b&gt;")
        XCTAssertEqual(PageInfo.decodeEntities("A &amp; B &lt;C&gt; &quot;D&quot; &#39;E&#39; &#12354;&#x3042;"), "A & B <C> \"D\" 'E' ああ")
        XCTAssertEqual(PageInfo.decodeEntities("&amp;#12354;"), "&#12354;")
        XCTAssertEqual(PageInfo.decodeEntities("&unknown; &#xZZ; &"), "&unknown; &#xZZ; &")
    }

    func testPageInfoParse() {
        let html = """
        <html><head><meta charset="utf-8"><title>  ふつうの
          題 &amp; 名前 </title>
        <meta name="description" content="説明&#12354;です">
        <link rel="icon" href="/img/fav.png">
        </head><body><title>本文の題</title></body></html>
        """
        let info = PageInfo.parse(html: html, baseURL: URL(string: "https://example.com/a/b")!)
        XCTAssertEqual(info.title, "ふつうの 題 & 名前")
        XCTAssertEqual(info.summary, "説明あです")
        XCTAssertEqual(info.iconURL?.absoluteString, "https://example.com/img/fav.png")
    }

    func testPageInfoPrefersOpenGraph() {
        let html = #"<head><title>t</title><meta content="OG 題" property="og:title"><meta property="og:description" content="OG 説明"></head>"#
        let info = PageInfo.parse(html: html, baseURL: URL(string: "https://example.com")!)
        XCTAssertEqual(info.title, "OG 題")
        XCTAssertEqual(info.summary, "OG 説明")
        XCTAssertEqual(info.iconURL?.absoluteString, "https://example.com/favicon.ico")
    }

    /// フォルダタブの検索。サブフォルダ付きの名前にも、履歴と同じ決まりで当たる
    func testMatchesFileNames() {
        let name = "案件A/ガイド 見積書_v3.PDF"
        for query in ["見積 案件a", "がいど", "ｶﾞｲﾄﾞ", "pdf　V3", "案件A/ガイド"] {
            XCTAssertTrue(HistoryStore.matches(name, query: query), query)
            // Finder で付けた名前には、濁点が分かれた形のものがある
            XCTAssertTrue(HistoryStore.matches(name.decomposedStringWithCanonicalMapping, query: query), "\(query)（分かれた形）")
        }
        XCTAssertFalse(HistoryStore.matches(name, query: "見積 請求"))
    }

    func testPageTitleIsSearchableAndDecodes() throws {
        var item = text("https://example.com")
        item.pageTitle = "例のページ"
        XCTAssertTrue(HistoryStore.matches(item.searchableText, query: "例の"))
        let back = try JSONDecoder().decode(ClipItem.self, from: JSONEncoder().encode(item))
        XCTAssertEqual(back.pageTitle, "例のページ")
    }

    func testTextSizes() {
        XCTAssertLessThan(PanelTextSize.small.titleSize, PanelTextSize.medium.titleSize)
        XCTAssertLessThan(PanelTextSize.medium.rowHeight, PanelTextSize.large.rowHeight)
        XCTAssertGreaterThanOrEqual(PanelTextSize.small.detailSize, 10)
    }

    func testAppChoices() {
        func item(_ id: String?, _ name: String?) -> ClipItem { .text(UUID().uuidString, sourceBundleID: id, sourceAppName: name) }
        let items = [item("b", "Bear"), item("a", "Apple"), item("b", "Bear"), item(nil, nil), item("c", nil), item("a", "Apple"), item("z", "Zebra")]
        let choices = HistoryFilter.appChoices(items)
        // 多い順、同じ数なら名前の順（文字コードの順なので、大文字が小文字より先）。
        // 名前がなければ ID を名前に使う。出所の分からないものは出さない
        XCTAssertEqual(choices.map(\.id), ["a", "b", "z", "c"])
        XCTAssertEqual(choices.map(\.name), ["Apple", "Bear", "Zebra", "c"])
        XCTAssertEqual(HistoryFilter.appChoices(items, limit: 1).map(\.id), ["a"])
    }

    func testDecodeHTMLUsesResponseEncodingFirst() {
        let text = "<title>日本語</title>"
        XCTAssertEqual(PageInfo.decodeHTML(text.data(using: .utf8)!, encodingName: "utf-8"), text)
        XCTAssertEqual(PageInfo.decodeHTML(text.data(using: .shiftJIS)!, encodingName: "Shift_JIS"), text)
        XCTAssertEqual(PageInfo.decodeHTML(text.data(using: .japaneseEUC)!, encodingName: "euc-jp"), text)
        // 知らない名前と、指定と違う中身は、ほかの手がかりで読む
        XCTAssertEqual(PageInfo.decodeHTML(text.data(using: .utf8)!, encodingName: "no-such-charset"), text)
        XCTAssertEqual(PageInfo.decodeHTML(text.data(using: .utf8)!, encodingName: "us-ascii"), text)
    }

    func testDecodeHTMLWithoutResponseEncoding() {
        let sjis = "<meta charset=\"Shift_JIS\"><title>日本語</title>"
        XCTAssertEqual(PageInfo.decodeHTML(sjis.data(using: .shiftJIS)!, encodingName: nil), sjis)
        let euc = "<meta charset=\"EUC-JP\"><title>日本語</title>"
        XCTAssertEqual(PageInfo.decodeHTML(euc.data(using: .japaneseEUC)!, encodingName: nil), euc)
        // 印がなく UTF-8 で読めないものは Shift_JIS とみなす
        let bare = "<title>日本語</title>"
        XCTAssertEqual(PageInfo.decodeHTML(bare.data(using: .shiftJIS)!, encodingName: nil), bare)
        XCTAssertEqual(PageInfo.decodeHTML(Data(), encodingName: nil), "")
    }

    func testDecodeHTMLDropsCutOffCharacter() {
        // 読み込みの上限で、最後の文字の途中で切れたもの
        let full = "<title>日本語".data(using: .utf8)!
        XCTAssertEqual(PageInfo.decodeHTML(full.dropLast(1), encodingName: nil), "<title>日本")
        XCTAssertEqual(PageInfo.decodeHTML(full.dropLast(2), encodingName: nil), "<title>日本")
    }
}

/// 貼り付け（SPEC 5.7、5.8）
final class PasteFeatureTests: XCTestCase {
    /// 貼った後に消すのは、実際に貼ったものだけ
    func testPastedIDsLeaveOutImagesThatWereNotPasted() {
        let text = ClipItem(kind: .text, text: "a", contentHash: "a"), image = ClipItem(kind: .image, contentHash: "i")
        let file = ClipItem.files(paths: ["/a"], sourceBundleID: nil, sourceAppName: nil)
        XCTAssertEqual(PasteAndDelete.pastedIDs([image]), [image.id])
        XCTAssertEqual(PasteAndDelete.pastedIDs([image], intoEditor: true), [])
        XCTAssertEqual(PasteAndDelete.pastedIDs([text, image, file]), [text.id, file.id])
        XCTAssertEqual(PasteAndDelete.pastedIDs([text], intoEditor: true), [text.id])
        XCTAssertEqual(PasteAndDelete.pastedIDs([text, file], unconfirmed: [file.id]), [text.id])
    }

    func testVolumesThatMayBlock() {
        let mounts = ["/", "/System/Volumes/Data", "/System/Volumes/Preboot", "/Volumes/外付け", "/Users/me/nas"]
        func f(_ p: String) -> Bool { VolumePaths.mayBlock(p, mounts: mounts) }
        XCTAssertTrue(f("/Volumes/外付け/写真.png"))
        XCTAssertTrue(f("/Volumes/外付け"))
        XCTAssertTrue(f("/Users/me/nas/a.txt"))
        XCTAssertFalse(f("/Users/me/nas2/a.txt"))
        XCTAssertFalse(f("/Users/me/Desktop/a.txt"))
        XCTAssertFalse(f("/System/Volumes/Data/Users/me/a.txt"))
        // すでに外したディスク
        XCTAssertFalse(f("/Volumes/外した/a.txt"))
        XCTAssertFalse(VolumePaths.mayBlock("/a", mounts: []))
    }

    func testSequenceAdvancesBacksAndSkips() {
        var s = PasteSequence(count: 3)
        XCTAssertEqual(s.advance(), 0)
        XCTAssertEqual(s.progress, "1 / 3")
        XCTAssertEqual(s.advance(), 1)
        // 1 つ戻る: 直前（1）の前（0）をもう一度貼る
        XCTAssertEqual(s.back(), 0)
        XCTAssertEqual(s.advance(), 1)
        s.skip()
        XCTAssertTrue(s.isFinished)
        XCTAssertNil(s.advance())
    }

    func testSequenceBackAtStartRepastesFirst() {
        var s = PasteSequence(count: 2)
        XCTAssertEqual(s.advance(), 0)
        XCTAssertEqual(s.back(), 0)
    }

    func testSequenceIdle() {
        let t0 = Date(timeIntervalSince1970: 0)
        var s = PasteSequence(count: 2, now: t0)
        XCTAssertFalse(s.isIdle(now: t0.addingTimeInterval(599)))
        XCTAssertTrue(s.isIdle(now: t0.addingTimeInterval(600)))
        _ = s.advance(now: t0.addingTimeInterval(500))
        XCTAssertFalse(s.isIdle(now: t0.addingTimeInterval(900)))
    }

    func testColorFormats() {
        let c = RGBA(r: 1, g: 149.0 / 255, b: 0)
        XCTAssertEqual(ColorFormat.hex.string(c), "#FF9500")
        XCTAssertEqual(ColorFormat.rgb.string(c), "rgb(255, 149, 0)")
        XCTAssertEqual(ColorFormat.hsl.string(c), "hsl(35, 100%, 50%)")
        let half = RGBA(r: 0, g: 0, b: 1, a: 0.5)
        XCTAssertEqual(ColorFormat.rgb.string(half), "rgba(0, 0, 255, 0.5)")
        XCTAssertEqual(ColorFormat.hex.string(half), "#0000FF80")
        XCTAssertEqual(ColorFormat.hsl.string(RGBA(r: 0.5, g: 0.5, b: 0.5)), "hsl(0, 0%, 50%)")
    }

    func testLineEndingTransforms() {
        XCTAssertEqual(TextTransform.toCRLF.apply("a\nb\r\nc"), "a\r\nb\r\nc")
        XCTAssertEqual(TextTransform.toLF.apply("a\r\nb\rc"), "a\nb\nc")
        XCTAssertFalse(TextTransform.toCRLF.availableInEditor)
        XCTAssertTrue(TextTransform.trim.availableInEditor)
    }

    func testPathFormats() {
        let home = "/Users/taro"
        XCTAssertEqual(PathFormat.full.apply("/Users/taro/a b.txt", home: home), "/Users/taro/a b.txt")
        XCTAssertEqual(PathFormat.tilde.apply("/Users/taro/Documents/x.pdf", home: home), "~/Documents/x.pdf")
        XCTAssertEqual(PathFormat.tilde.apply("/Users/taro", home: home), "~")
        // ホームフォルダの名前で始まるだけの別のフォルダは省略しない
        XCTAssertEqual(PathFormat.tilde.apply("/Users/taro2/x", home: home), "/Users/taro2/x")
        XCTAssertEqual(PathFormat.quoted.apply("/tmp/a b.txt", home: home), "\"/tmp/a b.txt\"")
        XCTAssertEqual(PathFormat.quoted.apply("/tmp/ab.txt", home: home), "/tmp/ab.txt")
        XCTAssertEqual(PathFormat.quoted.apply("/tmp/a \"b\".txt", home: home), "\"/tmp/a \\\"b\\\".txt\"")
    }
}

/// 注釈エディタ（SPEC 9 章）
final class AnnotationTests: XCTestCase {
    func testRotateMovesAnnotationsAndCrop() {
        var doc = AnnotationDocument(baseSize: CGSize(width: 100, height: 50))
        doc.annotations = [Annotation(tool: .rectangle, points: [CGPoint(x: 10, y: 5), CGPoint(x: 30, y: 15)], color: AnnotationPalette.colors[0], width: 2)]
        doc.crop = CGRect(x: 0, y: 0, width: 50, height: 50)
        doc.rotate(clockwise: true)
        XCTAssertEqual(doc.size, CGSize(width: 50, height: 100))
        XCTAssertEqual(doc.annotations[0].rect, CGRect(x: 35, y: 10, width: 10, height: 20))
        XCTAssertEqual(doc.crop, CGRect(x: 0, y: 0, width: 50, height: 50))
        doc.rotate(clockwise: false)
        XCTAssertEqual(doc.quarterTurns, 0)
        XCTAssertEqual(doc.annotations[0].rect, CGRect(x: 10, y: 5, width: 20, height: 10))
        // 4 回右に回すと元に戻る
        for _ in 0..<4 { doc.rotate(clockwise: true) }
        XCTAssertEqual(doc.annotations[0].rect, CGRect(x: 10, y: 5, width: 20, height: 10))
    }

    func testOutputRectClampsCrop() {
        var doc = AnnotationDocument(baseSize: CGSize(width: 100, height: 50))
        XCTAssertEqual(doc.outputRect, CGRect(x: 0, y: 0, width: 100, height: 50))
        doc.crop = CGRect(x: 80, y: 40, width: 50, height: 50)
        XCTAssertEqual(doc.outputRect, CGRect(x: 80, y: 40, width: 20, height: 10))
        doc.crop = CGRect(x: 200, y: 200, width: 10, height: 10)
        XCTAssertEqual(doc.outputRect, CGRect(x: 0, y: 0, width: 100, height: 50))
    }

    func testHitTesting() {
        let c = AnnotationPalette.colors[0]
        let rect = Annotation(tool: .rectangle, points: [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 100)], color: c, width: 2)
        XCTAssertTrue(AnnotationGeometry.hits(rect, at: CGPoint(x: 0, y: 50), tolerance: 3))
        XCTAssertFalse(AnnotationGeometry.hits(rect, at: CGPoint(x: 50, y: 50), tolerance: 3))
        let fill = Annotation(tool: .fill, points: [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 100)], color: c, width: 2)
        XCTAssertTrue(AnnotationGeometry.hits(fill, at: CGPoint(x: 50, y: 50), tolerance: 3))
        let line = Annotation(tool: .arrow, points: [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0)], color: c, width: 4)
        XCTAssertTrue(AnnotationGeometry.hits(line, at: CGPoint(x: 50, y: 4), tolerance: 3))
        XCTAssertFalse(AnnotationGeometry.hits(line, at: CGPoint(x: 50, y: 10), tolerance: 3))
        let ellipse = Annotation(tool: .ellipse, points: [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 50)], color: c, width: 2)
        XCTAssertTrue(AnnotationGeometry.hits(ellipse, at: CGPoint(x: 50, y: 0), tolerance: 3))
        XCTAssertFalse(AnnotationGeometry.hits(ellipse, at: CGPoint(x: 50, y: 25), tolerance: 3))
        let text = Annotation(tool: .text, points: [CGPoint(x: 10, y: 10)], color: c, width: 2, text: "a")
        XCTAssertTrue(AnnotationGeometry.hits(text, at: CGPoint(x: 15, y: 15), tolerance: 2, bounds: CGRect(x: 10, y: 10, width: 20, height: 20)))
    }

    func testMosaicIsCoarse() {
        XCTAssertEqual(AnnotationGeometry.mosaicBlock(for: CGRect(x: 0, y: 0, width: 40, height: 20), scale: 2), 24)
        XCTAssertEqual(AnnotationGeometry.mosaicBlock(for: CGRect(x: 0, y: 0, width: 400, height: 300), scale: 1), 60)
    }

    func testNumbersAndHistory() {
        var doc = AnnotationDocument(baseSize: CGSize(width: 10, height: 10))
        XCTAssertEqual(doc.nextNumber, 1)
        doc.annotations.append(Annotation(tool: .number, points: [.zero], color: AnnotationPalette.colors[0], width: 2, number: 1))
        XCTAssertEqual(doc.nextNumber, 2)
        var h = AnnotationHistory()
        let before = AnnotationDocument(baseSize: CGSize(width: 10, height: 10))
        h.record(before)
        XCTAssertEqual(h.undo(current: doc), before)
        XCTAssertEqual(h.redo(current: before), doc)
        XCTAssertNil(h.redo(current: doc))
    }

    func testDocumentRoundTripAndEditedName() throws {
        var doc = AnnotationDocument(baseSize: CGSize(width: 10, height: 20), scale: 2)
        doc.annotations.append(Annotation(tool: .text, points: [CGPoint(x: 1, y: 2)], color: AnnotationPalette.colors[2], width: 4, text: "注釈", fontSize: 36))
        let back = try JSONDecoder().decode(AnnotationDocument.self, from: JSONEncoder().encode(doc))
        XCTAssertEqual(back, doc)
        XCTAssertEqual(AnnotationOrigin.editedFileName(for: URL(fileURLWithPath: "/a/b/画面.jpg")), "画面-edited.png")
        let fp = AnnotationOrigin.fingerprint(size: 10, modified: Date(timeIntervalSince1970: 1))
        XCTAssertEqual(AnnotationOrigin.file(URL(fileURLWithPath: "/a/b.png"), fingerprint: fp).editedFromKey, "file:/a/b.png@10-1000")
        // 中身が変わった（大きさ・更新日時が違う）ファイルは、別の画像として扱う
        XCTAssertNotEqual(AnnotationOrigin.file(URL(fileURLWithPath: "/a/b.png"), fingerprint: AnnotationOrigin.fingerprint(size: 11, modified: nil)).editedFromKey,
                          AnnotationOrigin.file(URL(fileURLWithPath: "/a/b.png"), fingerprint: fp).editedFromKey)
        XCTAssertTrue(ProtectedLocations.mayAskPermission("/Users/a/Desktop/x.png", home: "/Users/a"))
        XCTAssertTrue(ProtectedLocations.mayAskPermission("/Volumes/USB/x.png", home: "/Users/a"))
        XCTAssertFalse(ProtectedLocations.mayAskPermission("/Users/a/Pictures/x.png", home: "/Users/a"))
        XCTAssertFalse(ProtectedLocations.mayAskPermission("/Users/a/DesktopX/x.png", home: "/Users/a"))
    }

    func testClipItemKeepsAnnotationBlobs() {
        var item = ClipItem(kind: .image, contentHash: "i:x")
        item.imageBlobID = UUID()
        item.originalImageBlobID = UUID()
        item.annotationBlobID = UUID()
        XCTAssertEqual(item.blobIDs.count, 3)
        XCTAssertTrue(item.hasEditableAnnotations)
    }

    func testConstrainedSegmentSnapsTo45Degrees() {
        let s = CGPoint(x: 0, y: 0)
        // ほぼ水平なら水平に
        let h = AnnotationGeometry.constrained(from: s, to: CGPoint(x: 100, y: 10), tool: .line)
        XCTAssertEqual(h.y, 0, accuracy: 1e-9)
        XCTAssertEqual(h.x, hypot(100, 10), accuracy: 1e-9)
        // 斜めに近ければ 45 度に
        let d = AnnotationGeometry.constrained(from: s, to: CGPoint(x: 100, y: 90), tool: .arrow)
        XCTAssertEqual(d.x, d.y, accuracy: 1e-9)
    }

    func testConstrainedBoxBecomesSquare() {
        let p = AnnotationGeometry.constrained(from: CGPoint(x: 10, y: 10), to: CGPoint(x: -20, y: 30), tool: .rectangle)
        // 長いほうの辺に合わせ、向きは保つ
        XCTAssertEqual(p, CGPoint(x: -20, y: 40))
    }

    func testLargeEnough() {
        let red = RGBA(r: 1, g: 0, b: 0)
        func a(_ tool: AnnotationTool, _ pts: [CGPoint]) -> Annotation { Annotation(tool: tool, points: pts, color: red, width: 2) }
        XCTAssertTrue(AnnotationGeometry.isLargeEnough(a(.pen, [.zero]), minSize: 3))
        XCTAssertFalse(AnnotationGeometry.isLargeEnough(a(.pen, []), minSize: 3))
        XCTAssertTrue(AnnotationGeometry.isLargeEnough(a(.line, [.zero, CGPoint(x: 3, y: 0)]), minSize: 3))
        XCTAssertFalse(AnnotationGeometry.isLargeEnough(a(.arrow, [.zero, CGPoint(x: 1, y: 1)]), minSize: 3))
        XCTAssertFalse(AnnotationGeometry.isLargeEnough(a(.callout, [.zero]), minSize: 3))
        // 範囲は幅と高さの両方が要る
        XCTAssertFalse(AnnotationGeometry.isLargeEnough(a(.rectangle, [.zero, CGPoint(x: 50, y: 2)]), minSize: 3))
        XCTAssertTrue(AnnotationGeometry.isLargeEnough(a(.rectangle, [.zero, CGPoint(x: 5, y: 5)]), minSize: 3))
    }

    func testEffectiveScale() {
        var doc = AnnotationDocument(baseSize: CGSize(width: 10, height: 10), scale: 2)
        XCTAssertEqual(doc.effectiveScale, 2)
        doc.scale = 0.5
        XCTAssertEqual(doc.effectiveScale, 1)
    }
}

/// スニペットの書き出し・読み込み（SPEC 7 章）
final class SnippetTransferTests: XCTestCase {
    func testRoundTripDropsShortcuts() throws {
        let k = KeyShortcut(keyCode: 1, modifiers: 256, keyLabel: "S")
        let lib = SnippetLibrary(folders: [SnippetFolder(title: "定型文", snippets: [Snippet(title: "挨拶", body: "こんにちは\n", shortcut: k)], shortcut: k)])
        let back = try SnippetTransfer.importing(SnippetTransfer.export(lib))
        XCTAssertEqual(back.count, 1)
        XCTAssertEqual(back[0].title, "定型文")
        XCTAssertEqual(back[0].snippets[0].body, "こんにちは\n")
        XCTAssertNil(back[0].shortcut)
        XCTAssertNil(back[0].snippets[0].shortcut)
        XCTAssertNotEqual(back[0].id, lib.folders[0].id)
    }

    func testClipyXML() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <folders><folder><title>メール</title><snippets>
        <snippet><title>署名</title><content>山田
        よろしく &amp; お願いします</content></snippet>
        </snippets></folder></folders>
        """
        let f = try SnippetTransfer.importing(Data(xml.utf8))
        XCTAssertEqual(f[0].title, "メール")
        XCTAssertEqual(f[0].snippets[0].title, "署名")
        XCTAssertEqual(f[0].snippets[0].body, "山田\nよろしく & お願いします")
    }

    func testRejectsOtherFiles() {
        XCTAssertThrowsError(try SnippetTransfer.importing(Data("{\"a\":1}".utf8))) { XCTAssertEqual($0 as? SnippetTransfer.ImportError, .unreadable) }
        let newer = #"{"format":"io.github.2zk.ClipPeek.snippets","version":99,"exportedAt":"2026-01-01T00:00:00Z","folders":[]}"#
        XCTAssertThrowsError(try SnippetTransfer.importing(Data(newer.utf8))) { XCTAssertEqual($0 as? SnippetTransfer.ImportError, .newerVersion(99)) }
        let empty = #"{"format":"io.github.2zk.ClipPeek.snippets","version":1,"exportedAt":"2026-01-01T00:00:00Z","folders":[]}"#
        XCTAssertThrowsError(try SnippetTransfer.importing(Data(empty.utf8))) { XCTAssertEqual($0 as? SnippetTransfer.ImportError, .empty) }
    }

    func testMergeSkipsDuplicates() {
        var lib = SnippetLibrary(folders: [SnippetFolder(title: "A", snippets: [Snippet(title: "x", body: "1")])])
        let added = SnippetTransfer.merge([SnippetFolder(title: "A", snippets: [Snippet(title: "x", body: "1"), Snippet(title: "y", body: "2")]),
                                           SnippetFolder(title: "B", snippets: [Snippet(title: "z", body: "3")])], into: &lib)
        XCTAssertEqual(added, 2)
        XCTAssertEqual(lib.folders.map(\.title), ["A", "B"])
        XCTAssertEqual(lib.folders[0].snippets.map(\.title), ["x", "y"])
    }
}

/// 履歴とピン留めの書き出し（SPEC 10 章）
final class HistoryArchiveTests: XCTestCase {
    private func sampleItems() -> (items: [ClipItem], blobs: [UUID: Data]) {
        var text = ClipItem(kind: .text, text: "こんにちは", contentHash: ClipItem.textHash("こんにちは"))
        text.pinned = true
        text.pinOrder = 3
        text.name = "あいさつ"
        var image = ClipItem(kind: .image, contentHash: "i:abc")
        let img = UUID(), orig = UUID(), doc = UUID()
        image.imageBlobID = img
        image.originalImageBlobID = orig
        image.annotationBlobID = doc
        return ([text, image], [img: Data([1, 2, 3]), orig: Data([9]), doc: Data([8])])
    }

    /// 書き出して、そのファイルを渡す
    private func withArchive(_ items: [ClipItem], _ blobs: [UUID: Data], _ body: (URL, Int) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("a.\(HistoryArchive.fileExtension)")
        let n = try HistoryArchive.write(items: items, to: url, password: "correct horse", iterations: 1_000) { blobs[$0] }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), [url.lastPathComponent], "書きかけのファイルを残さない")
        try body(url, n)
    }

    private func read(_ url: URL, _ password: String = "correct horse", existing: Set<String> = []) throws -> (HistoryArchive.Imported, [UUID: Data]) {
        var blobs: [UUID: Data] = [:]
        let r = try HistoryArchive.read(from: url, password: password, existingHashes: existing) { blobs[$1] = $0; return true }
        return (r, blobs)
    }

    private func assertRejects(_ url: URL, _ data: Data, _ error: HistoryArchive.ArchiveError, _ message: String, line: UInt = #line) throws {
        try data.write(to: url)
        XCTAssertThrowsError(try read(url), message, line: line) { XCTAssertEqual($0 as? HistoryArchive.ArchiveError, error, message, line: line) }
    }

    func testArchiveRoundTripExcludesOriginalImages() throws {
        let (items, blobs) = sampleItems()
        try withArchive(items, blobs) { url, n in
            XCTAssertEqual(n, 2)
            XCTAssertNil(try Data(contentsOf: url).range(of: Data("こんにちは".utf8)), "中身が平文で入っていない")
            let (r, saved) = try read(url)
            XCTAssertEqual(r.skipped, 0)
            XCTAssertEqual(r.items.map(\.text), items.map(\.text))
            XCTAssertEqual(r.items[0].name, "あいさつ")
            // 編集前の画像と注釈は含めない
            XCTAssertNil(r.items[1].originalImageBlobID)
            XCTAssertNil(r.items[1].annotationBlobID)
            // id は振り直す
            XCTAssertNotEqual(r.items[1].id, items[1].id)
            XCTAssertNotEqual(r.items[1].imageBlobID, items[1].imageBlobID)
            XCTAssertEqual(saved, [try XCTUnwrap(r.items[1].imageBlobID): Data([1, 2, 3])])
        }
    }

    func testArchiveRejectsWrongPasswordAndOtherFiles() throws {
        try withArchive([], [:]) { url, _ in
            XCTAssertThrowsError(try read(url, "password2")) { XCTAssertEqual($0 as? HistoryArchive.ArchiveError, .wrongPassword) }
            let good = try Data(contentsOf: url)
            try assertRejects(url, Data("hello world, not an archive, just some text".utf8), .notArchive, "ほかのファイル")
            try assertRejects(url, Data(), .notArchive, "空のファイル")
            var other = good
            other[7] = UInt8(ascii: "1")
            try assertRejects(url, other, .unsupportedVersion(1), "前の形式")
        }
    }

    /// 途中で切れた・並べ替えた・書き換えたファイルを、一部だけ読めたことにしない
    func testArchiveRejectsDamagedFiles() throws {
        let images = (0..<3).map { n -> (ClipItem, UUID, Data) in
            var i = ClipItem(kind: .image, contentHash: "i:\(n)")
            let id = UUID()
            i.imageBlobID = id
            return (i, id, Data(repeating: UInt8(n), count: 100))
        }
        try withArchive(images.map(\.0), Dictionary(uniqueKeysWithValues: images.map { ($0.1, $0.2) })) { url, _ in
            let good = try Data(contentsOf: url)
            // 記録に分ける
            var records: [Range<Int>] = []
            var at = 28
            while at < good.count {
                let length = good[at..<(at + 4)].reduce(0) { $0 << 8 | Int($1) }
                records.append(at..<(at + 5 + length))
                at += 5 + length
            }
            XCTAssertEqual(records.count, 5)
            func file(_ order: [Int]) -> Data { order.reduce(good.prefix(28)) { $0 + good[records[$1]] } }
            XCTAssertEqual(file([0, 1, 2, 3, 4]), good)
            try assertRejects(url, file([0, 1, 2, 3]), .damaged, "終わりの記録がない")
            try assertRejects(url, file([0, 2, 1, 3, 4]), .damaged, "並べ替え")
            try assertRejects(url, file([0, 1, 3, 4]), .damaged, "抜け")
            try assertRejects(url, good.dropLast(10), .damaged, "途中で切れた")
            var flipped = good
            flipped[records[2].upperBound - 1] ^= 0xFF
            try assertRejects(url, flipped, .damaged, "書き換え")
            var huge = good
            huge.replaceSubrange(records[1].lowerBound..<(records[1].lowerBound + 4), with: [0xFF, 0xFF, 0xFF, 0xFF])
            try assertRejects(url, huge, .damaged, "長さが大きすぎる")
        }
    }

    /// 中身を読めなかった画像の項目は、数にも入れず、読み込んでも足さない。保存できなかった画像の項目も足さない
    func testArchiveDropsImagesWithoutContent() throws {
        let (items, blobs) = sampleItems()
        try withArchive(items, [:]) { url, n in
            XCTAssertEqual(n, 1)
            let (r, _) = try read(url)
            XCTAssertEqual(r.items.map(\.kind), [.text])
            XCTAssertEqual(r.skipped, 1)
        }
        try withArchive(items, blobs) { url, _ in
            let r = try HistoryArchive.read(from: url, password: "correct horse", existingHashes: []) { _, _ in false }
            XCTAssertEqual(r.items.map(\.kind), [.text])
        }
    }

    func testArchiveSkipsDuplicatesWithoutSavingTheirImages() throws {
        let (items, blobs) = sampleItems()
        try withArchive([items[0], items[1], items[0]], blobs) { url, _ in
            let (r, saved) = try read(url, existing: ["i:abc"])
            XCTAssertEqual(r.items.map(\.text), ["こんにちは"])
            XCTAssertEqual(r.skipped, 2)
            XCTAssertTrue(saved.isEmpty)
        }
    }

    /// 前からあるファイルに書き出すと置き換える
    func testArchiveReplacesExistingFile() throws {
        let (items, blobs) = sampleItems()
        try withArchive(items, blobs) { url, _ in
            try HistoryArchive.write(items: [items[0]], to: url, password: "another one", iterations: 1_000) { _ in nil }
            XCTAssertEqual(try read(url, "another one").0.items.count, 1)
        }
    }
}

/// 画像のリサイズ（SPEC 5.8）
final class ImageConversionTests: XCTestCase {
    func testResizeTargets() {
        let o = CGSize(width: 1000, height: 500)
        XCTAssertEqual(ResizeSpec.scale(0.5).target(for: o), CGSize(width: 500, height: 250))
        XCTAssertEqual(ResizeSpec.width(300).target(for: o), CGSize(width: 300, height: 150))
        XCTAssertEqual(ResizeSpec.height(100).target(for: o), CGSize(width: 200, height: 100))
        XCTAssertEqual(ResizeSpec.size(width: 10, height: 10).target(for: o), CGSize(width: 10, height: 10))
        // 1 px 未満にはしない
        XCTAssertEqual(ResizeSpec.scale(0.0001).target(for: o), CGSize(width: 1, height: 1))
        XCTAssertFalse(ResizeSpec.scale(20).isAcceptable(for: o))
        XCTAssertTrue(ResizeSpec.scale(2).isAcceptable(for: o))
        XCTAssertEqual(ImageOutputFormat.jpeg.fileExtension, "jpg")
        XCTAssertFalse(ImageOutputFormat.png.hasQuality)
    }
}
