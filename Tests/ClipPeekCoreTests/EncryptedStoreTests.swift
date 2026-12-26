import CryptoKit
import XCTest
@testable import ClipPeekCore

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
