import ClipPeekCore
import XCTest
@testable import ClipPeek

/// フォルダの一覧の読み取り（SPEC 6.2、11.3）
final class FolderListTests: XCTestCase {
    private func write(_ path: String, in dir: URL) throws {
        let url = dir.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: url)
    }

    private func names(_ folder: RegisteredFolder) -> (names: [String], cut: Bool)? {
        var cut = false
        guard case .ok(let entries) = FolderService.readEntries(folder, cut: &cut) else { return nil }
        return (entries.map(\.url.lastPathComponent), cut)
    }

    func testListsTwoLevelsOfSubfolders() throws {
        let dir = try makeTemporaryDirectory(self)
        for path in ["a.png", "one/b.png", "one/two/c.png", "one/two/three/d.png", ".hidden.png", "memo.txt", "one/x.zip"] { try write(path, in: dir) }
        var folder = RegisteredFolder(name: "F", path: dir.path, sort: .name)
        XCTAssertEqual(names(folder)?.names, ["a.png"])
        folder.includeSubfolders = true
        XCTAssertEqual(names(folder).map { Set($0.names) }, ["a.png", "b.png", "c.png"])
        folder.showDocuments = true
        XCTAssertEqual(names(folder).map { Set($0.names) }, ["a.png", "b.png", "c.png", "memo.txt"])
    }

    func testCutsLongListOnlyWhenIncludingSubfolders() throws {
        let dir = try makeTemporaryDirectory(self)
        for i in 0..<(RegisteredFolder.subfolderLimit + 1) { try write("sub/\(i).png", in: dir) }
        var folder = RegisteredFolder(name: "F", path: dir.path, includeSubfolders: true)
        XCTAssertEqual(names(folder)?.names.count, RegisteredFolder.subfolderLimit)
        XCTAssertEqual(names(folder)?.cut, true)
        folder = RegisteredFolder(name: "F", path: dir.appendingPathComponent("sub").path)
        XCTAssertEqual(names(folder)?.names.count, RegisteredFolder.subfolderLimit + 1)
        XCTAssertEqual(names(folder)?.cut, false)
    }

    func testMissingFolder() throws {
        let dir = try makeTemporaryDirectory(self)
        var cut = false
        guard case .missing = FolderService.readEntries(RegisteredFolder(name: "F", path: dir.path + "/none"), cut: &cut) else {
            return XCTFail("ないフォルダは missing になる")
        }
    }
}
