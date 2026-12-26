import XCTest
@testable import ClipPeekCore

/// コピーしたファイルの移動を追う（SPEC 5.10）
final class FileTrackingTests: XCTestCase {
    /// どのファイルも、パスをそのまま追跡の情報にした項目
    private func item(_ paths: String...) -> ClipItem {
        let i = ClipItem.files(paths: paths, sourceBundleID: nil, sourceAppName: nil)
        return FileTracking.remembering(i, bookmarks: Dictionary(uniqueKeysWithValues: paths.map { ($0, Data($0.utf8)) }))!
    }

    private func untracked(_ paths: String...) -> ClipItem { .files(paths: paths, sourceBundleID: nil, sourceAppName: nil) }

    private func found(_ path: String, from: String) -> FileTracking.Found {
        .init(from: Data(from.utf8), path: path, bookmark: Data(path.utf8))
    }

    func testRelocatingUpdatesOnlyMovedFiles() throws {
        let moved = try XCTUnwrap(FileTracking.relocating(item("/a.pdf", "/b.pdf"), found: ["/a.pdf": found("/sub/c.pdf", from: "/a.pdf")]))
        XCTAssertEqual(moved.files?.map(\.effectivePath), ["/sub/c.pdf", "/b.pdf"])
        XCTAssertEqual(moved.files?.map(\.originalPath), ["/a.pdf", "/b.pdf"])
        XCTAssertEqual(moved.files?[0].bookmark, Data("/sub/c.pdf".utf8))
        XCTAssertNil(moved.files?[1].currentPath)
        // 前のパスでも今のパスでも探せる
        XCTAssertTrue(moved.searchableText.contains("/a.pdf") && moved.searchableText.contains("/sub/c.pdf"))
    }

    func testRelocatingAgainAndBackToOriginal() throws {
        let once = try XCTUnwrap(FileTracking.relocating(item("/a"), found: ["/a": found("/b", from: "/a")]))
        // 鍵は、コピーしたときではなく今のパス
        XCTAssertNil(FileTracking.relocating(once, found: ["/a": found("/x", from: "/a")]))
        let twice = try XCTUnwrap(FileTracking.relocating(once, found: ["/b": found("/c", from: "/b")]))
        XCTAssertEqual(twice.files?[0].currentPath, "/c")
        let back = try XCTUnwrap(FileTracking.relocating(twice, found: ["/c": found("/a", from: "/c")]))
        XCTAssertNil(back.files?[0].currentPath)
        XCTAssertEqual(back.contentHash, item("/a").contentHash)
    }

    /// 移動した後に、元の場所の別のファイルをコピーしても、移動したファイルの項目にまとめない
    func testNewFileAtOldPathIsSeparateItem() throws {
        let h = HistoryStore()
        guard case .added(let id) = h.add(item("/a")) else { return XCTFail() }
        h.update(try XCTUnwrap(FileTracking.relocating(try XCTUnwrap(h.item(id: id)), found: ["/a": found("/b", from: "/a")])))
        XCTAssertEqual(h.add(item("/b")), .movedExisting(id))
        guard case .added = h.add(item("/a")) else { return XCTFail("別の項目になる") }
        XCTAssertEqual(h.items.count, 2)
    }

    func testRememberingKeepsPathsAndHash() throws {
        let a = untracked("/a", "/b")
        let r = try XCTUnwrap(FileTracking.remembering(a, bookmarks: ["/a": Data([1])]))
        XCTAssertEqual(r.files?.map(\.bookmark), [Data([1]), nil])
        XCTAssertEqual(r.contentHash, a.contentHash)
        XCTAssertNil(FileTracking.remembering(r, bookmarks: ["/a": Data([1])]))
        XCTAssertNil(FileTracking.remembering(a, bookmarks: [:]))
    }

    /// 探している間に、同じ場所の別のファイルをコピーして覚え直したら、古い結果を入れない
    func testLateResultDoesNotReplaceNewerCopy() throws {
        let again = try XCTUnwrap(FileTracking.remembering(item("/a"), bookmarks: ["/a": Data("新しいファイル".utf8)]))
        XCTAssertNil(FileTracking.relocating(again, found: ["/a": found("/c", from: "/a")]))
    }

    func testNextStep() {
        let now = Date()
        func next(_ i: ClipItem, _ last: FileTracking.Last?, _ there: [String: Bool]) -> FileTracking.Step {
            FileTracking.next(i, last: last, now: now) { there[$0] }
        }
        // なくなったものがあれば、まず探す
        XCTAssertEqual(next(item("/a", "/b"), nil, ["/a": false, "/b": true]), .locate([.init(path: "/a", bookmark: Data("/a".utf8))]))
        // 前からある項目も覚える。なくて情報もないものは、どうしようもない
        XCTAssertEqual(next(untracked("/a", "/b"), nil, ["/a": true, "/b": false]), .remember(["/a"]))
        XCTAssertEqual(next(untracked("/a"), nil, ["/a": false]), .none)
        // まだ分からないものには触れない
        XCTAssertEqual(next(item("/a"), nil, [:]), .none)
        // 失敗の後は少し待つ
        XCTAssertEqual(next(item("/a"), .failed(now.addingTimeInterval(-1)), ["/a": false]), .none)
        XCTAssertNotEqual(next(item("/a"), .failed(now.addingTimeInterval(-4)), ["/a": false]), .none)
        // うまくいった直後の移動は、待たずに探す
        XCTAssertNotEqual(next(item("/a"), .succeeded(now), ["/a": false]), .none)
        // 置き換えて保存されても追えるように、ときどき覚え直す
        XCTAssertEqual(next(item("/a"), .succeeded(now.addingTimeInterval(-10)), ["/a": true]), .none)
        XCTAssertEqual(next(item("/a"), .succeeded(now.addingTimeInterval(-61)), ["/a": true]), .remember(["/a"]))
        XCTAssertEqual(next(.text("a", sourceBundleID: nil, sourceAppName: nil), nil, [:]), .none)
    }

    func testTrashIsNotDestination() {
        XCTAssertFalse(FileTracking.accepts("/Users/a/.Trash/x", movedFrom: "/x"))
        XCTAssertFalse(FileTracking.accepts("/Volumes/USB/.Trashes/501/x", movedFrom: "/x"))
        XCTAssertFalse(FileTracking.accepts("/x", movedFrom: "/x"))
        XCTAssertTrue(FileTracking.accepts("/Users/a/Trash/x", movedFrom: "/x"))
    }

    func testTracksOnlyFilesUpToLimit() {
        let paths = (0...FileTracking.maxFiles).map { "/\($0)" }
        XCTAssertTrue(FileTracking.tracks(.files(paths: Array(paths.dropLast()), sourceBundleID: nil, sourceAppName: nil)))
        XCTAssertFalse(FileTracking.tracks(.files(paths: paths, sourceBundleID: nil, sourceAppName: nil)))
        XCTAssertFalse(FileTracking.tracks(.text("a", sourceBundleID: nil, sourceAppName: nil)))
    }

    /// 0.9.0 から保存形式に入れてあるので、追跡の情報があってもなくても読める
    func testFormatStaysReadable() throws {
        let old = try JSONDecoder().decode(FileRef.self, from: Data(#"{"originalPath":"/a"}"#.utf8))
        XCTAssertEqual(old, FileRef(originalPath: "/a"))
        let new = FileRef(originalPath: "/a", currentPath: "/b", bookmark: Data([1, 2]))
        XCTAssertEqual(try JSONDecoder().decode(FileRef.self, from: JSONEncoder().encode(new)), new)
    }
}
