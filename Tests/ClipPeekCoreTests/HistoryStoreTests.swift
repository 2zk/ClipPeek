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

    /// 終了時・定期的な消去は、ピン留めだけを残し、前に消したものも ⌘Z で戻せなくする
    func testClearForMaintenance() {
        let store = HistoryStore()
        func add(_ s: String) -> UUID? {
            guard case .added(let id) = store.add(ClipItem(kind: .text, text: s, contentHash: "t:\(s)")) else { return nil }
            return id
        }
        guard let pinned = add("pinned"), let deleted = add("deleted"), let normal = add("normal") else { return XCTFail() }
        store.togglePin([pinned])
        store.delete([deleted])
        XCTAssertEqual(Set(store.clearForMaintenance().map(\.id)), [deleted, normal])
        XCTAssertEqual(store.items.map(\.id), [pinned])
        XCTAssertNil(store.undoDelete())
    }

    /// 控えの上限を超えて戻せなくなった項目は、画像を消せるよう一度だけ渡す
    func testDeletesBeyondUndoLimitAreHandedBack() {
        let store = HistoryStore()
        var ids: [UUID] = []
        for i in 0..<(HistoryStore.undoLimit + 2) {
            guard case .added(let id) = store.add(ClipItem(kind: .text, text: "\(i)", contentHash: "t:\(i)")) else { return XCTFail() }
            ids.append(id)
        }
        ids.forEach { store.delete([$0]) }
        XCTAssertEqual(store.expiredUndoItems().map(\.id), Array(ids.prefix(2)))
        XCTAssertEqual(store.expiredUndoItems(), [])
        XCTAssertEqual(store.itemsHeldForUndo.count, HistoryStore.undoLimit)
        XCTAssertEqual(store.undoDelete()?.map(\.id), [ids.last!])
    }

    /// 消した後に内容を入れ替えた（塗りつぶした）項目は、⌘Z で入れ替えた後の内容が戻る
    func testUpdateReachesItemsHeldForUndo() {
        let store = HistoryStore()
        guard case .added(let id) = store.add(ClipItem(kind: .image, contentHash: "i:before")) else { return XCTFail() }
        store.delete([id])
        XCTAssertNil(store.item(id: id))
        guard var item = store.itemOrHeld(id: id) else { return XCTFail() }
        item.contentHash = "i:after"
        store.update(item)
        XCTAssertEqual(store.items, [])
        XCTAssertEqual(store.undoDelete()?.map(\.contentHash), ["i:after"])
        XCTAssertEqual(store.itemOrHeld(id: id)?.contentHash, "i:after")
    }

    /// まとめて消した直後に内容を入れ替えた（塗りつぶした）項目は、「取り消す」で入れ替えた後の内容が戻る
    func testClearForUndo() {
        let store = HistoryStore()
        guard case .added(let id) = store.add(ClipItem(kind: .image, contentHash: "i:before")) else { return XCTFail() }
        let (batch, removed, _) = store.clearForUndo(since: .distantPast)
        XCTAssertEqual(removed.map(\.id), [id])
        XCTAssertNil(store.undoDelete(), "⌘Z では戻さない")
        guard var item = store.itemOrHeld(id: id) else { return XCTFail() }
        item.contentHash = "i:after"
        store.update(item)
        XCTAssertEqual(store.restoreCleared(batch), [])
        XCTAssertEqual(store.items.map(\.contentHash), ["i:after"])
        XCTAssertNil(store.restoreCleared(batch), "2 回は戻さない")
        XCTAssertEqual(store.discardCleared(batch), [])

        let second = store.clearForUndo(since: .distantPast)
        XCTAssertEqual(store.discardCleared(second.batch).map(\.id), [id])
        XCTAssertNil(store.restoreCleared(second.batch), "時間が過ぎたら戻さない")

        store.add(ClipItem(kind: .text, text: "a", contentHash: "t:a"))
        let third = store.clearForUndo(since: .distantPast)
        XCTAssertEqual(store.clearForMaintenance().count, 1, "終了時・定期的な消去では、控えも捨てる")
        XCTAssertNil(store.restoreCleared(third.batch))
    }

    /// 先に個別に消していた項目も、消す範囲に入っていれば ⌘Z で戻せなくする。範囲より前のものと、ピン留めしていたものは残す
    func testClearForUndoForgetsDeletedItemsInRange() {
        let store = HistoryStore(), now = Date()
        func add(_ s: String, ago: TimeInterval) -> UUID? {
            guard case .added(let id) = store.add(text(s), now: now.addingTimeInterval(-ago)) else { return nil }
            return id
        }
        guard let old = add("old", ago: 3600), let pinned = add("pinned", ago: 50), let secret = add("secret", ago: 40),
              let alone = add("alone", ago: 30), let kept = add("kept", ago: 20) else { return XCTFail() }
        store.togglePin([pinned])
        store.delete([pinned], now: now)
        store.delete([old, secret], now: now)
        store.delete([alone], now: now)
        let (batch, removed, forgotten) = store.clearForUndo(since: now.addingTimeInterval(-300))
        XCTAssertEqual(removed.map(\.id), [kept])
        XCTAssertEqual(Set(forgotten.map(\.id)), [secret, alone])
        // 「取り消す」で戻るのは、まとめて消した分だけ
        XCTAssertEqual(store.restoreCleared(batch), [])
        XCTAssertEqual(store.items.map(\.id), [kept])
        XCTAssertEqual(store.undoDelete(now: now)?.map(\.id), [old], "空になった控えは飛ばす")
        XCTAssertEqual(store.undoDelete(now: now)?.map(\.id), [pinned])
        XCTAssertNil(store.undoDelete(now: now))
    }

    /// 貼った項目が先頭に移るのは「最後に使った順」だけ。⌘C はどちらの並び順でも先頭に移る
    func testMarkUsedMovesToTopOnlyWhenSortedByLastUsed() {
        for (order, pasted) in [(HistorySortOrder.lastUsed, ["1", "3", "2"]), (.copied, ["3", "2", "1"])] {
            let store = HistoryStore(sortOrder: order), now = Date()
            for (n, s) in ["1", "2", "3"].enumerated() { store.add(text(s), now: now.addingTimeInterval(Double(n))) }
            guard let first = store.items.first(where: { $0.text == "1" })?.id else { return XCTFail() }
            store.markUsed(first, now: now.addingTimeInterval(10))
            XCTAssertEqual(store.list(tab: .text).compactMap(\.text), pasted)
            store.touch(first, now: now.addingTimeInterval(11))
            XCTAssertEqual(store.list(tab: .text).compactMap(\.text), ["1", "3", "2"])
        }
    }

    /// 画像ファイルは画像とファイルの両方のタブに出るので、消したタブに戻す
    func testTabToShowAfterUndo() {
        let photo = ClipItem.files(paths: ["/a/写真.png"], sourceBundleID: nil, sourceAppName: nil)
        func shown(_ from: HistoryTab?, hidden: Set<HistoryTab> = []) -> HistoryTab? {
            HistoryTab.toShow(photo, deletedFrom: from) { !hidden.contains($0) }
        }
        XCTAssertEqual(shown(.file), .file)
        XCTAssertEqual(shown(.image), .image)
        XCTAssertEqual(shown(nil), .image)
        XCTAssertEqual(shown(nil, hidden: [.image]), .file)
        XCTAssertEqual(shown(.file, hidden: [.file]), .image)
        XCTAssertEqual(shown(.file, hidden: [.image, .file]), .image)
    }

    /// 前の版で保存した、縮める前の画像の印がない項目も読める
    func testDecodesItemWithoutShrunkFrom() throws {
        var item = ClipItem(kind: .image, contentHash: "i:a")
        let old = try JSONEncoder().encode(item)
        XCTAssertFalse(String(decoding: old, as: UTF8.self).contains("shrunkFrom"))
        XCTAssertNil(try JSONDecoder().decode(ClipItem.self, from: old).shrunkFrom)
        item.shrunkFrom = "i:b"
        XCTAssertEqual(try JSONDecoder().decode(ClipItem.self, from: JSONEncoder().encode(item)).shrunkFrom, "i:b")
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

    func testHistoryUndoWindow() {
        let store = HistoryStore()
        let now = Date()
        _ = store.add(ClipItem(kind: .text, text: "a", contentHash: "a"), now: now)
        store.delete(store.items.map(\.id), now: now)
        XCTAssertTrue(store.hasUndoableDelete(now: now.addingTimeInterval(60)))
        XCTAssertFalse(store.hasUndoableDelete(now: now.addingTimeInterval(HistoryStore.undoWindow + 1)))
    }
}
