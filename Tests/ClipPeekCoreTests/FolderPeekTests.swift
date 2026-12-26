import XCTest
@testable import ClipPeekCore

/// フォルダ常時表示の判定
final class FolderPeekTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
    private let second = CGRect(x: 1440, y: 0, width: 1920, height: 1080)

    func testHiddenOnlyWhenTemporaryModeHidesFolders() {
        XCTAssertTrue(FolderPeekLogic.shouldShow(wanted: true, temporaryMode: false, hidesFolders: true))
        XCTAssertTrue(FolderPeekLogic.shouldShow(wanted: true, temporaryMode: true, hidesFolders: false))
        XCTAssertFalse(FolderPeekLogic.shouldShow(wanted: true, temporaryMode: true, hidesFolders: true))
        XCTAssertFalse(FolderPeekLogic.shouldShow(wanted: false, temporaryMode: false, hidesFolders: false))
    }

    func testFolderFallsBackToScreenshotFolderThenFirst() {
        let a = RegisteredFolder(name: "素材", path: "/a")
        let shots = RegisteredFolder(name: "撮影", path: "/shots/")
        XCTAssertEqual(FolderPeekLogic.folder(saved: a.id, screenshotPath: "/shots", in: [a, shots]), a)
        XCTAssertEqual(FolderPeekLogic.folder(saved: nil, screenshotPath: "/shots", in: [a, shots]), shots)
        // 前に選んだフォルダの登録を外した
        XCTAssertEqual(FolderPeekLogic.folder(saved: UUID(), screenshotPath: "/none", in: [a, shots]), a)
        XCTAssertNil(FolderPeekLogic.folder(saved: nil, screenshotPath: "/shots", in: []))
    }

    func testThumbnailFollowsWidthWithoutUpperLimit() {
        XCTAssertEqual(FolderPeekLogic.side(width: 180), 168)
        XCTAssertEqual(FolderPeekLogic.side(width: 812), 800)
        XCTAssertEqual(FolderPeekLogic.itemSize(side: 800).height, 642)
        XCTAssertEqual(FolderPeekLogic.thumbnailSide(168), 192)
        XCTAssertEqual(FolderPeekLogic.thumbnailSide(192), 192)
    }

    func testFoldersFollowTabOrderAndWrapAround() {
        let a = RegisteredFolder(name: "a", path: "/a"), b = RegisteredFolder(name: "b", path: "/b"), c = RegisteredFolder(name: "c", path: "/c")
        let sorted = FolderPeekLogic.ordered([a, b, c], tabOrder: ["folder:" + c.id.uuidString, "text", "folder:" + a.id.uuidString])
        XCTAssertEqual(sorted, [c, a, b])
        XCTAssertEqual(FolderPeekLogic.next(after: c.id, by: 1, in: sorted), a.id)
        XCTAssertEqual(FolderPeekLogic.next(after: b.id, by: 1, in: sorted), c.id)
        XCTAssertEqual(FolderPeekLogic.next(after: c.id, by: -1, in: sorted), b.id)
        XCTAssertEqual(FolderPeekLogic.next(after: nil, by: 1, in: sorted), c.id)
        XCTAssertNil(FolderPeekLogic.next(after: a.id, by: 1, in: [a]))
    }

    func testShiftArrowExtendsAndShrinksSelection() {
        var r = FolderPeekLogic.extended([1], from: 1, by: 1, count: 4)
        XCTAssertEqual(r?.selection, [1, 2])
        XCTAssertEqual(r?.cursor, 2)
        r = FolderPeekLogic.extended([1, 2], from: 2, by: -1, count: 4)
        XCTAssertEqual(r?.selection, [1])
        XCTAssertEqual(r?.cursor, 1)
        // 端では変わらない
        XCTAssertEqual(FolderPeekLogic.extended([3], from: 3, by: 1, count: 4)?.selection, [3])
        // 起点がないときは、選んだ範囲の端から
        XCTAssertEqual(FolderPeekLogic.extended([0, 1, 2], from: nil, by: 1, count: 4)?.selection, [0, 1, 2, 3])
        XCTAssertEqual(FolderPeekLogic.extended([], from: nil, by: 1, count: 4)?.selection, [0])
        XCTAssertNil(FolderPeekLogic.extended([], from: nil, by: 1, count: 0))
    }

    func testArrowKeysStopAtEnds() {
        XCTAssertEqual(FolderPeekLogic.moved(from: nil, by: 1, count: 3), 0)
        XCTAssertEqual(FolderPeekLogic.moved(from: 0, by: 1, count: 3), 1)
        XCTAssertEqual(FolderPeekLogic.moved(from: 2, by: 1, count: 3), 2)
        XCTAssertEqual(FolderPeekLogic.moved(from: 0, by: -1, count: 3), 0)
        XCTAssertNil(FolderPeekLogic.moved(from: nil, by: 1, count: 0))
    }

    func testFrameIsRestoredOrBroughtBackOnScreen() {
        let saved = CGRect(x: 1500, y: 100, width: 200, height: 400)
        XCTAssertEqual(FolderPeekLogic.frame(saved: saved, visibleFrames: [screen, second], fallback: screen), saved)
        // 外したディスプレイにあったときは、大きさを保って今の画面に戻す
        let back = FolderPeekLogic.frame(saved: saved, visibleFrames: [screen], fallback: screen)
        XCTAssertEqual(back.size, saved.size)
        XCTAssertTrue(screen.contains(back))
        // はみ出した分は内側へずらす
        let partly = FolderPeekLogic.frame(saved: CGRect(x: 1300, y: -50, width: 200, height: 400), visibleFrames: [screen], fallback: screen)
        XCTAssertEqual(partly.origin, CGPoint(x: 1240, y: 0))
        // 初めて出すときは左上
        let first = FolderPeekLogic.frame(saved: nil, visibleFrames: [screen], fallback: screen)
        XCTAssertEqual(first, CGRect(x: 16, y: 404, width: 180, height: 480))
    }
}
