import XCTest
@testable import ClipPeekCore

/// パネルから開く窓の位置（SPEC 4.2、4.6）
final class WindowPlacementTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
    private let second = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
    private let defaultSize = CGSize(width: 620, height: 460)
    private let saved = CGRect(x: 100, y: 100, width: 620, height: 460)

    private func editor(saved: CGRect?, anchor: CGRect?, fixed: Bool = false, pointer: CGPoint = CGPoint(x: 700, y: 450),
                        pointerScreen: CGRect? = CGRect(x: 0, y: 0, width: 1440, height: 900), screens: [CGRect]? = nil) -> CGRect? {
        WindowPlacement.editorFrame(saved: saved, defaultSize: defaultSize, minimumSize: CGSize(width: 460, height: 300),
                                    anchor: anchor, anchorStays: fixed, pointer: pointer, pointerScreen: pointerScreen,
                                    visibleFrames: screens ?? [screen, second])
    }

    // MARK: 画面と枠

    func testScreenContainingPicksLargestOverlap() {
        XCTAssertEqual(WindowPlacement.screen(containing: CGRect(x: 1300, y: 100, width: 600, height: 400), in: [screen, second]), second)
        XCTAssertEqual(WindowPlacement.screen(containing: CGRect(x: 900, y: 100, width: 600, height: 400), in: [screen, second]), screen)
        XCTAssertNil(WindowPlacement.screen(containing: CGRect(x: -900, y: 100, width: 600, height: 400), in: [screen, second]))
    }

    func testFittedShrinksAndMovesInside() {
        XCTAssertEqual(WindowPlacement.fitted(CGRect(x: -50, y: 700, width: 2000, height: 400), in: screen, margin: 4),
                       CGRect(x: 4, y: 496, width: 1432, height: 400))
        XCTAssertEqual(WindowPlacement.fitted(CGRect(x: 10, y: 10, width: 100, height: 100), in: screen, minimumSize: CGSize(width: 460, height: 300)).size,
                       CGSize(width: 460, height: 300))
    }

    func testCenteredWindowFollowsAnchorScreen() {
        let anchor = CGRect(x: 2000, y: 300, width: 560, height: 600)
        XCTAssertEqual(WindowPlacement.screen(anchor: anchor, visibleFrames: [screen, second], fallback: screen), second)
        XCTAssertEqual(WindowPlacement.screen(anchor: nil, visibleFrames: [screen, second], fallback: screen), screen)
        // 外したディスプレイにあったとき
        XCTAssertEqual(WindowPlacement.screen(anchor: anchor, visibleFrames: [screen], fallback: screen), screen)
        XCTAssertEqual(WindowPlacement.centered(CGSize(width: 400, height: 200), in: second, lift: 80), CGRect(x: 2200, y: 520, width: 400, height: 200))
        // 画面より大きいときは、画面いっぱいまで
        XCTAssertEqual(WindowPlacement.centered(CGSize(width: 3000, height: 2000), in: second, lift: 80), second)
    }

    // MARK: パネルから開いたエディタ

    /// 前回は別の画面で閉じていても、パネルの左上にそろえる
    func testEditorOpensAtPanelTopLeft() {
        XCTAssertEqual(editor(saved: saved, anchor: CGRect(x: 2000, y: 300, width: 560, height: 600)), CGRect(x: 2000, y: 440, width: 620, height: 460))
        // 同じ画面の離れた所で閉じていたときも同じ
        XCTAssertEqual(editor(saved: saved, anchor: CGRect(x: 700, y: 200, width: 560, height: 600)), CGRect(x: 700, y: 340, width: 620, height: 460))
        // 覚えた枠がないときは、初めの大きさ
        XCTAssertEqual(editor(saved: nil, anchor: CGRect(x: 2000, y: 300, width: 560, height: 600)), CGRect(x: 2000, y: 440, width: 620, height: 460))
    }

    func testEditorIsPushedInsideAtScreenEdge() {
        XCTAssertEqual(editor(saved: saved, anchor: CGRect(x: 2796, y: 4, width: 560, height: 400)), CGRect(x: 2736, y: 4, width: 620, height: 460))
    }

    func testEditorShrinksOnSmallerScreen() {
        let large = CGRect(x: 1500, y: 20, width: 1600, height: 1000)
        XCTAssertEqual(editor(saved: large, anchor: CGRect(x: 100, y: 200, width: 560, height: 600)), CGRect(x: 4, y: 4, width: 1432, height: 892))
    }

    /// 主画面の左や下に並べた画面（座標が負）でも、パネルの左上にそろえる
    func testEditorOnScreensWithNegativeCoordinates() {
        let left = CGRect(x: -1920, y: 0, width: 1920, height: 1080), below = CGRect(x: 0, y: -1080, width: 1920, height: 1080)
        XCTAssertEqual(editor(saved: saved, anchor: CGRect(x: -1800, y: 300, width: 560, height: 600), screens: [screen, left, below]),
                       CGRect(x: -1800, y: 440, width: 620, height: 460))
        XCTAssertEqual(editor(saved: saved, anchor: CGRect(x: 200, y: -1076, width: 560, height: 300), screens: [screen, left, below]),
                       CGRect(x: 200, y: -1076, width: 620, height: 460))
        // 固定ウィンドウが左の画面の右端にあるときは、その左
        XCTAssertEqual(editor(saved: saved, anchor: CGRect(x: -600, y: 300, width: 560, height: 600), fixed: true, screens: [screen, left, below]),
                       CGRect(x: -1232, y: 440, width: 620, height: 460))
    }

    // MARK: 固定ウィンドウから開いたエディタ

    func testFixedKeepsSavedFrameOnSameScreen() {
        let beside = CGRect(x: 1500, y: 100, width: 620, height: 460)
        XCTAssertEqual(editor(saved: beside, anchor: CGRect(x: 2000, y: 300, width: 560, height: 600), fixed: true), beside)
    }

    func testFixedPlacesBesidePanelWhenSavedIsOnAnotherScreen() {
        XCTAssertEqual(editor(saved: saved, anchor: CGRect(x: 2000, y: 300, width: 560, height: 600), fixed: true),
                       CGRect(x: 2572, y: 440, width: 620, height: 460))
        // 右に入らなければ左
        XCTAssertEqual(editor(saved: saved, anchor: CGRect(x: 2700, y: 300, width: 560, height: 600), fixed: true),
                       CGRect(x: 2068, y: 440, width: 620, height: 460))
    }

    func testFixedOverlapsWithinScreenWhenNeitherSideHasRoom() {
        let r = editor(saved: nil, anchor: CGRect(x: 500, y: 200, width: 560, height: 600), fixed: true, screens: [screen])
        XCTAssertEqual(r, CGRect(x: 4, y: 340, width: 620, height: 460))
    }

    // MARK: ショートカットやメニューから開いたエディタ

    func testWithoutPanelRestoresSavedFrame() {
        XCTAssertEqual(editor(saved: saved, anchor: nil), saved)
        // 一部がはみ出していても、そのまま
        let partly = CGRect(x: -200, y: 100, width: 620, height: 460)
        XCTAssertEqual(editor(saved: partly, anchor: nil), partly)
    }

    func testWithoutPanelFallsBackToPointer() {
        let near = CGRect(x: 390, y: 220, width: 620, height: 460)
        XCTAssertEqual(editor(saved: nil, anchor: nil), near)
        XCTAssertEqual(editor(saved: CGRect(x: 100, y: 100, width: 150, height: 100), anchor: nil), near)
        XCTAssertEqual(editor(saved: CGRect(x: 5000, y: 100, width: 620, height: 460), anchor: nil), near)
        XCTAssertNil(editor(saved: nil, anchor: nil, pointerScreen: nil))
    }

    func testPanelOffAllScreensIsIgnored() {
        XCTAssertEqual(editor(saved: saved, anchor: CGRect(x: 9000, y: 300, width: 560, height: 600)), saved)
    }
}
