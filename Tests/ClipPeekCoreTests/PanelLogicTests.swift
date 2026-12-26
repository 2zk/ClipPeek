import XCTest
@testable import ClipPeekCore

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
