import ClipPeekCore
import XCTest
@testable import ClipPeek

/// 同期のファイルの読み書き（SPEC 7.4）。間違えると、全部の Mac からスニペットが消える
final class SnippetSyncFileTests: XCTestCase {
    private let folder = SnippetFolder(title: "F", snippets: [Snippet(title: "a", body: "1"), Snippet(title: "b", body: "2")])
    private var library: SnippetLibrary { SnippetLibrary(folders: [folder]) }

    private func merged(_ outcome: SnippetSyncService.Outcome) throws -> SnippetSync.Result {
        guard case .merged(let r) = outcome else { XCTFail("まとめられなかった: \(outcome)"); throw CocoaError(.fileReadUnknown) }
        return r
    }

    /// ファイルが消えていても「全部消した」とはみなさず、手元の内容で作り直す
    func testMissingFileIsRecreatedWithoutDeleting() throws {
        let url = try makeTemporaryDirectory(self).appendingPathComponent("sync.json")
        let r = try merged(SnippetSyncService.exchange(url: url, base: library, baseDeleted: [], local: library))
        XCTAssertEqual(r.merged, library)
        XCTAssertFalse(r.changedLocal)
        XCTAssertEqual(try SnippetSync.readFile(Data(contentsOf: url)).library, library)
    }

    func testFirstSyncWritesLocalSnippets() throws {
        let url = try makeTemporaryDirectory(self).appendingPathComponent("sync.json")
        let r = try merged(SnippetSyncService.exchange(url: url, base: nil, baseDeleted: [], local: library))
        XCTAssertEqual(r.merged, library)
        XCTAssertEqual(try SnippetSync.readFile(Data(contentsOf: url)).library, library)
    }

    /// 読めないファイル（書きかけ、新しい形式）を、手元の内容で上書きしない
    func testUnreadableFileIsLeftUnchanged() throws {
        let url = try makeTemporaryDirectory(self).appendingPathComponent("sync.json")
        let broken = Data("{\"folders\": [".utf8)
        try broken.write(to: url)
        guard case .failed = SnippetSyncService.exchange(url: url, base: library, baseDeleted: [], local: library) else {
            return XCTFail("読めないファイルは失敗になる")
        }
        XCTAssertEqual(try Data(contentsOf: url), broken)
    }

    /// 変わっていなければ書かない（書くと、ほかの Mac がまた読みに来る）
    func testUnchangedFileIsNotRewritten() throws {
        let url = try makeTemporaryDirectory(self).appendingPathComponent("sync.json")
        try SnippetSync.write(library, deleted: []).write(to: url)
        let old = Date(timeIntervalSince1970: 1_000_000)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
        let r = try merged(SnippetSyncService.exchange(url: url, base: library, baseDeleted: [], local: library))
        XCTAssertFalse(r.changedRemote)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date, old)
    }

    /// ほかの Mac で消したものは消え、足したものは入る
    func testTakesRemoteChanges() throws {
        let url = try makeTemporaryDirectory(self).appendingPathComponent("sync.json")
        var remote = library
        let removed = remote.folders[0].snippets.removeFirst(), added = Snippet(title: "c", body: "3")
        remote.folders[0].snippets.append(added)
        try SnippetSync.write(remote, deleted: [removed.id]).write(to: url)
        let r = try merged(SnippetSyncService.exchange(url: url, base: library, baseDeleted: [], local: library))
        XCTAssertEqual(r.merged.folders[0].snippets.map(\.title), ["b", "c"])
        XCTAssertTrue(r.changedLocal)
    }
}
