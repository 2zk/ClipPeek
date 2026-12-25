import XCTest
@testable import ClipPeekCore

final class SearchTests: XCTestCase {
    private func text(_ s: String) -> ClipItem { .text(s, sourceBundleID: nil, sourceAppName: nil) }
    private func found(_ store: HistoryStore, _ query: String) -> [String] { store.list(tab: nil, query: query).compactMap(\.text) }

    // MARK: - 文字のそろえ方

    func testIgnoresCaseWidthKanaAndAccents() {
        for (text, query) in [("Git PUSH", "git push"), ("ＡＢＣ１２３", "abc123"), ("abc", "ＡＢＣ"), ("カタカナ", "かたかな"), ("ひらがな", "ヒラガナ"),
                              ("ひらカナ混在", "ヒラかな"), ("ｶﾞｲﾄﾞﾌﾞｯｸ", "ガイドブック"), ("パーティー", "ﾊﾟｰﾃｨｰ"), ("ヴァイオリン", "ゔぁいおりん"),
                              ("Café", "cafe"), ("cafe", "CAFÉ"), ("straße", "STRASSE"), ("☺", "☺\u{FE0F}"), ("☺\u{FE0F}", "☺"), ("한국어", "한국어".decomposedStringWithCanonicalMapping)] {
            XCTAssertTrue(HistoryStore.matches(text, query: query), "\(text) を \(query) で探す")
        }
    }

    /// 濁点が 1 文字になった形でも分かれた形でも、「が」と「か」は区別する
    func testDistinguishesVoicedKana() {
        for t in ["が", "ガ", "か\u{3099}", "ｶﾞ"] {
            XCTAssertTrue(HistoryStore.matches(t, query: "が"), t)
            XCTAssertFalse(HistoryStore.matches(t, query: "か"), t)
        }
        XCTAssertFalse(HistoryStore.matches("は", query: "ぱ"))
    }

    func testWordsAndEmptyQueries() {
        XCTAssertTrue(HistoryStore.matches("a b", query: "　B  a\n"))
        XCTAssertFalse(HistoryStore.matches("a b", query: "a c"))
        XCTAssertFalse(HistoryStore.matches("", query: "a"))
        XCTAssertTrue(HistoryStore.matches("", query: " "))
        // そろえると何も残らない語は、どれにも当てない
        XCTAssertFalse(HistoryStore.matches("abc", query: "\u{301}"))
    }

    // MARK: - 覚えたものが古くならないこと

    /// 一度検索して覚えた後に内容が変わったら、新しい内容で探す
    func testSearchFollowsChanges() {
        var image = ClipItem(kind: .image, contentHash: "i:1")
        image.ocrText = "秘密の番号"
        let store = HistoryStore(items: [text("abc"), image])
        let id = store.items[0].id
        func ids(_ q: String) -> [UUID] { store.list(tab: nil, query: q).map(\.id) }
        XCTAssertEqual(ids("abc"), [id])
        XCTAssertEqual(ids("秘密"), [image.id])

        store.togglePin([id])
        store.rename(id, to: "見積")
        XCTAssertEqual(ids("みつもり"), [])
        XCTAssertEqual(ids("見積"), [id])
        XCTAssertEqual(store.preparedCount, 2)
        store.togglePin([id]) // ピン留めを外すと名前も消える
        XCTAssertEqual(store.preparedCount, 1)
        XCTAssertEqual(ids("見積"), [])

        var item = store.items[0]
        item.pageTitle = "例のページ"
        store.update(item)
        XCTAssertEqual(ids("例の"), [id])

        image.ocrText = nil // 画像を塗りつぶして差し替えた
        store.update(image)
        XCTAssertEqual(ids("秘密"), [])

        store.replaceAll([text("xyz")])
        XCTAssertEqual(ids("abc"), [])
        XCTAssertEqual(found(store, "xyz"), ["xyz"])
    }

    /// 消した項目のものは、メモリに残さない
    func testForgetsRemovedItems() {
        let store = HistoryStore(items: ["a1", "a2", "a3", "a4"].map(text))
        XCTAssertEqual(found(store, "a").count, 4)
        XCTAssertEqual(store.preparedCount, 4)
        store.delete([store.items[0].id])
        XCTAssertEqual(store.preparedCount, 3)
        store.remove([store.items[0].id])
        XCTAssertEqual(store.preparedCount, 2)
        XCTAssertEqual(store.undoDelete()?.count, 1)
        XCTAssertEqual(found(store, "a").count, 3)
        store.clear(since: nil)
        XCTAssertEqual(store.preparedCount, 0)
    }

    /// 先頭に移すだけのときは、用意をやり直さない
    func testKeepsPreparedWhenMoved() {
        let store = HistoryStore(items: ["a1", "a2", "a3"].map(text))
        store.addPrepared(PreparedSearch(store.itemsToPrepare))
        store.touch(store.items[2].id)
        XCTAssertEqual(store.items.map(\.text), ["a3", "a1", "a2"])
        store.add(text("a2"))
        XCTAssertEqual(store.items.map(\.text), ["a2", "a3", "a1"])
        XCTAssertEqual(store.preparedCount, 3)
    }

    /// 取り消して戻した項目は、もう一度用意する対象になる
    func testRestoredItemsNeedPreparing() {
        let store = HistoryStore(items: ["a1", "a2"].map(text))
        store.addPrepared(PreparedSearch(store.itemsToPrepare))
        let removed = store.clear(since: nil)
        store.restore(removed)
        XCTAssertEqual(store.itemsToPrepare.count, 2)
    }

    func testForgetsChangedItemsAtOnce() {
        var item = ClipItem(kind: .image, contentHash: "i:1")
        item.ocrText = "秘密"
        let store = HistoryStore(items: [item])
        _ = store.list(tab: nil, query: "x")
        item.ocrText = nil
        store.update(item)
        XCTAssertEqual(store.preparedCount, 0)
        // 検索に関わらない変更では、やり直さない
        _ = store.list(tab: nil, query: "x")
        item.imageWidth = 10
        store.update(item)
        XCTAssertEqual(store.preparedCount, 1)
    }

    // MARK: - 裏での用意

    func testPreparedInBackground() {
        let store = HistoryStore(items: ["abc", "xyz", "old"].map(text))
        let prepared = PreparedSearch(store.itemsToPrepare)
        // 用意している間に、1 つ消え、1 つ変わった
        store.remove([store.items[0].id])
        var changed = store.items[1]
        changed.text = "new"
        store.update(changed)
        store.addPrepared(prepared)
        XCTAssertEqual(store.preparedCount, 1)
        XCTAssertEqual(store.itemsToPrepare.map(\.text), ["new"])
        XCTAssertEqual(found(store, "old"), [])
        XCTAssertEqual(found(store, "new"), ["new"])
        XCTAssertEqual(found(store, "xyz"), ["xyz"])
        XCTAssertTrue(store.itemsToPrepare.isEmpty)
    }
}
