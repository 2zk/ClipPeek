import XCTest
@testable import ClipPeekCore

/// フォルダの小窓の判定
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
