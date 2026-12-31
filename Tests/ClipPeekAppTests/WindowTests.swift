import AppKit
import Carbon.HIToolbox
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
