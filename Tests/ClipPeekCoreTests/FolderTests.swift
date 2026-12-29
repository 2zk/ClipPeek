import XCTest
@testable import ClipPeekCore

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

    /// サブフォルダの中身もまとめて出すタブは、その深さまでの場所を含む
    func testCoversDirectory() {
        var f = RegisteredFolder(name: "素材", path: "/tmp/素材")
        XCTAssertTrue(f.covers(directory: "/tmp/素材/"))
        XCTAssertFalse(f.covers(directory: "/tmp/素材/a"))
        f.includeSubfolders = true
        XCTAssertTrue(f.covers(directory: "/tmp/素材/a/b"))
        XCTAssertFalse(f.covers(directory: "/tmp/素材/a/b/c"), "2 階層まで")
        XCTAssertFalse(f.covers(directory: "/tmp/素材2/a"))
        XCTAssertFalse(f.covers(directory: "/tmp"))
    }
}
