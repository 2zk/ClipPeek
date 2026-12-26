import XCTest
@testable import ClipPeekCore

final class SnippetShortcutTests: XCTestCase {
    func testShortcuts() throws {
        let k1 = KeyShortcut(keyCode: 18, modifiers: KeyShortcut.control | KeyShortcut.option, keyLabel: "1")
        XCTAssertEqual(k1.display, "⌃⌥1")
        XCTAssertTrue(k1.isUsable)
        XCTAssertFalse(KeyShortcut(keyCode: 0, modifiers: KeyShortcut.shift, keyLabel: "a").isUsable)
        // ⌘V のような ⌘ だけの組み合わせは、ほかのアプリの操作を奪うので使えない
        XCTAssertFalse(KeyShortcut(keyCode: 9, modifiers: KeyShortcut.cmd, keyLabel: "v").isUsable)
        XCTAssertFalse(KeyShortcut(keyCode: 9, modifiers: KeyShortcut.cmd | KeyShortcut.shift, keyLabel: "v").isUsable)
        XCTAssertTrue(KeyShortcut(keyCode: 9, modifiers: KeyShortcut.cmd | KeyShortcut.option, keyLabel: "v").isUsable)
        // 表示名が違っても、キーと修飾が同じなら同じショートカット
        XCTAssertEqual(k1, KeyShortcut(keyCode: 18, modifiers: k1.modifiers, keyLabel: "!"))

        let s = Snippet(title: "署名", body: "x", shortcut: k1)
        var lib = SnippetLibrary(folders: [SnippetFolder(title: "あいさつ", snippets: [s, Snippet(title: "無効", body: "y", enabled: false, shortcut: k1)])])
        XCTAssertEqual(lib.owner(of: k1, except: UUID()), .snippet(title: "署名"))
        // 自分は除く。無効なスニペットの割り当ても重なりとして知らせる
        XCTAssertEqual(lib.owner(of: k1, except: s.id), .snippet(title: "無効"))
        let folderOnly = SnippetLibrary(folders: [SnippetFolder(title: "あいさつ", shortcut: k1)])
        XCTAssertEqual(folderOnly.owner(of: k1, except: UUID()), .folder(title: "あいさつ"))
        XCTAssertNil(folderOnly.owner(of: k1, except: folderOnly.folders[0].id))
        XCTAssertEqual(lib.assignedShortcuts().count, 1) // 無効なスニペットは登録しない
        lib.folders[0].enabled = false
        XCTAssertTrue(lib.assignedShortcuts().isEmpty)

        // ショートカットを持たない古いデータも読める
        let old = #"{"folders":[{"id":"6BE8FD77-8FED-4E21-82A6-F6BAD6B0AD2F","title":"a","enabled":true,"snippets":[{"id":"7BE8FD77-8FED-4E21-82A6-F6BAD6B0AD2F","title":"t","body":"b","enabled":true}]}]}"#
        let decoded = try JSONDecoder().decode(SnippetLibrary.self, from: Data(old.utf8))
        XCTAssertNil(decoded.folders[0].snippets[0].shortcut)
    }
}
