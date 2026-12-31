import AppKit
import Carbon.HIToolbox
import ClipPeekCore
import XCTest
@testable import ClipPeek

/// 窓のキーの受け方と、中央への置き方。窓は画面に出さない
@MainActor
final class WindowTests: XCTestCase {
    // MARK: 編集メニューより先に受けるキー

    private func keyDown(_ code: Int, _ characters: String, _ modifiers: NSEvent.ModifierFlags) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil,
                                       characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: UInt16(code)))
    }

    private func makePanel() -> KeyPanel {
        let panel = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.nonactivatingPanel, .titled],
                             backing: .buffered, defer: true)
        panel.isReleasedWhenClosed = false
        return panel
    }

    /// ⌘Z が先に「編集」メニューの「取り消す」へ渡ると、後からゴミ箱に入れていても、検索欄の文字が先に消える（SPEC 5.9）
    func testPanelTakesUndoBeforeEditMenu() throws {
        let panel = makePanel()
        var received: [Int] = []
        panel.keyHandler = { received.append(Int($0.keyCode)); return true }
        XCTAssertTrue(panel.takesBeforeMenu(try keyDown(kVK_ANSI_Z, "z", .command)))
        XCTAssertEqual(received, [kVK_ANSI_Z])
        // やり直しと、コピーなどほかの編集のキーは、今までどおりメニューに任せる
        XCTAssertFalse(panel.takesBeforeMenu(try keyDown(kVK_ANSI_Z, "Z", [.command, .shift])))
        XCTAssertFalse(panel.takesBeforeMenu(try keyDown(kVK_ANSI_C, "c", .command)))
        XCTAssertEqual(received, [kVK_ANSI_Z])
    }

    /// 窓が使わないと答えた ⌘Z は、メニューに渡る（検索欄の文字を戻す）
    func testUndoGoesToMenuWhenPanelDeclines() throws {
        let panel = makePanel()
        panel.keyHandler = { _ in false }
        XCTAssertFalse(panel.takesBeforeMenu(try keyDown(kVK_ANSI_Z, "z", .command)))
    }

    /// ほかの窓で使われなかった ⌘Z が回ってきても、キーを受けていない固定ウィンドウは、消した項目を戻さない
    func testWindowWithoutKeyIgnoresUndo() throws {
        let panel = makePanel()
        var called = false
        panel.keyHandler = { _ in called = true; return true }
        XCTAssertFalse(panel.isKeyWindow)
        XCTAssertFalse(panel.performKeyEquivalent(with: try keyDown(kVK_ANSI_Z, "z", .command)))
        XCTAssertFalse(called)
    }

    // MARK: 色の枠（SPEC 4.7）

    private func rings(in window: NSWindow) -> [FrameRingView] {
        (window.contentView?.superview?.subviews ?? []).compactMap { $0 as? FrameRingView }
    }

    /// 何度付けても 1 枚で、タイトルバーよりも手前にある。中身の置き場所は変えない
    func testFrameRingIsSingleAndOnTop() throws {
        let window = makePanel()
        let content = NSView()
        window.contentView = content
        let before = content.frame
        let look = try XCTUnwrap(WindowFrameColor.look(colored: true, color: WindowFrameColor.defaultColor, fullScreen: false, osMajorVersion: 26))
        WindowFrameBorder.apply(look, to: window)
        WindowFrameBorder.apply(look, to: window)
        let ring = try XCTUnwrap(rings(in: window).first)
        XCTAssertEqual(rings(in: window).count, 1)
        XCTAssertTrue(content.superview?.subviews.last === ring)
        XCTAssertEqual(ring.frame, content.superview?.bounds)
        XCTAssertEqual(content.frame, before)
        // 窓の大きさを変えると付いてくる
        window.setContentSize(NSSize(width: 500, height: 400))
        XCTAssertEqual(ring.frame, content.superview?.bounds)
    }

    /// 枠の上でも、下の中身やタイトルバーをクリックできる
    func testFrameRingPassesClicksThrough() throws {
        let window = makePanel()
        let look = try XCTUnwrap(WindowFrameColor.look(colored: true, color: WindowFrameColor.defaultColor, fullScreen: false, osMajorVersion: 26))
        WindowFrameBorder.apply(look, to: window)
        let ring = try XCTUnwrap(rings(in: window).first)
        XCTAssertNil(ring.hitTest(NSPoint(x: 1, y: 1)))
        XCTAssertNil(ring.hitTest(NSPoint(x: 100, y: 100)))
        let host = try XCTUnwrap(ring.superview)
        XCTAssertFalse(host.hitTest(NSPoint(x: 100, y: 2)) is FrameRingView)
    }

    /// 縁だけを、選んだ色と太さで塗る。中は塗らない
    func testFrameRingDrawsOnlyTheEdge() throws {
        let window = makePanel()
        let blue = RGBA(r: 0, g: 0.5, b: 1)
        WindowFrameBorder.apply(WindowFrameColor.look(colored: true, color: blue, fullScreen: false, osMajorVersion: 26), to: window)
        let view = try XCTUnwrap(rings(in: window).first)
        view.layoutSubtreeIfNeeded()
        let path = try XCTUnwrap(view.ring.path)
        let b = view.bounds
        func filled(_ x: CGFloat, _ y: CGFloat) -> Bool { path.contains(CGPoint(x: x, y: y), using: .evenOdd) }
        for (x, y) in [(3, b.midY), (b.maxX - 3, b.midY), (b.midX, 3), (b.midX, b.maxY - 3)] { XCTAssertTrue(filled(x, y), "\(x), \(y)") }
        for (x, y) in [(5, b.midY), (b.maxX - 5, b.midY), (b.midX, 5), (b.midX, b.maxY - 5), (b.midX, b.midY)] { XCTAssertFalse(filled(x, y), "\(x), \(y)") }
        XCTAssertEqual(view.ring.fillRule, .evenOdd)
        XCTAssertEqual(view.ring.fillColor, NSColor(rgba: blue).cgColor)
    }

    /// 後から土台にビューが足されても、付け直すと手前に戻る
    func testFrameRingReturnsToTop() throws {
        let window = makePanel()
        let look = WindowFrameColor.look(colored: true, color: WindowFrameColor.defaultColor, fullScreen: false, osMajorVersion: 26)
        WindowFrameBorder.apply(look, to: window)
        let ring = try XCTUnwrap(rings(in: window).first)
        let host = try XCTUnwrap(ring.superview)
        host.addSubview(NSView(), positioned: .above, relativeTo: nil)
        XCTAssertFalse(host.subviews.last === ring)
        WindowFrameBorder.apply(look, to: window)
        XCTAssertTrue(host.subviews.last === ring)
        XCTAssertEqual(rings(in: window).count, 1)
    }

    /// 設定を変えると、付けてある窓すべてに反映する。フルスクリーンに入る前には外す
    func testInstalledWindowsFollowSettings() {
        var s = AppSettings()
        s.windowFrameColored = true
        let original = WindowFrameBorder.settings
        WindowFrameBorder.settings = { s }
        defer { WindowFrameBorder.settings = original }
        let windows = [makePanel(), makePanel()]
        windows.forEach(WindowFrameBorder.install)
        XCTAssertEqual(windows.map { rings(in: $0).first?.look?.color }, [WindowFrameColor.defaultColor, WindowFrameColor.defaultColor])

        func change(_ body: (inout AppSettings) -> Void) {
            body(&s)
            NotificationCenter.default.post(name: .settingsChanged, object: nil)
        }
        let blue = RGBA(r: 0, g: 0.5, b: 1)
        change { $0.windowFrameColor = blue }
        XCTAssertEqual(windows.map { rings(in: $0).first?.look?.color }, [blue, blue])
        change { $0.windowFrameColored = false }
        XCTAssertEqual(windows.map { rings(in: $0).count }, [0, 0])
        change { $0.windowFrameColored = true }
        XCTAssertEqual(windows.map { rings(in: $0).count }, [1, 1])

        NotificationCenter.default.post(name: NSWindow.willEnterFullScreenNotification, object: windows[0])
        XCTAssertEqual(windows.map { rings(in: $0).count }, [0, 1])
        NotificationCenter.default.post(name: NSWindow.didExitFullScreenNotification, object: windows[0])
        XCTAssertEqual(windows.map { rings(in: $0).count }, [1, 1])
    }

    /// オフにすると消え、戻すとまた出る。色も変わる
    func testFrameRingFollowsLook() throws {
        let window = makePanel()
        let blue = RGBA(r: 0, g: 0.5, b: 1)
        WindowFrameBorder.apply(nil, to: window)
        XCTAssertEqual(rings(in: window).count, 0)
        WindowFrameBorder.apply(WindowFrameColor.look(colored: true, color: blue, fullScreen: false, osMajorVersion: 26), to: window)
        XCTAssertEqual(rings(in: window).first?.look?.color, blue)
        WindowFrameBorder.apply(nil, to: window)
        XCTAssertEqual(rings(in: window).count, 0)
    }

    // MARK: 中央への置き方

    /// 中身に要る幅が頼んだ幅より広いと、窓は右にだけ広がる。広がった後の大きさで中央に置く
    func testCenterUsesSizeAfterLayout() {
        let area = CGRect(x: -1600, y: 100, width: 1600, height: 900)
        let window = makePanel()
        let wide = NSView()
        wide.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        window.contentView = content
        content.addSubview(wide)
        NSLayoutConstraint.activate([
            wide.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            wide.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            wide.topAnchor.constraint(equalTo: content.topAnchor),
            wide.widthAnchor.constraint(greaterThanOrEqualToConstant: 950),
        ])
        window.center(size: CGSize(width: 720, height: 420), in: area)
        XCTAssertEqual(window.frame, CGRect(x: -1275, y: 340, width: 950, height: 420))
        // 足りていれば、頼んだ大きさのまま
        window.center(size: CGSize(width: 1200, height: 600), in: area)
        XCTAssertEqual(window.frame, CGRect(x: -1400, y: 250, width: 1200, height: 600))
    }
}
