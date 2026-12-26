import XCTest
@testable import ClipPeekCore

/// スニペットの書き出し・読み込み（SPEC 7 章）
final class SnippetTransferTests: XCTestCase {
    func testRoundTripDropsShortcuts() throws {
        let k = KeyShortcut(keyCode: 1, modifiers: 256, keyLabel: "S")
        let lib = SnippetLibrary(folders: [SnippetFolder(title: "定型文", snippets: [Snippet(title: "挨拶", body: "こんにちは\n", shortcut: k)], shortcut: k)])
        let back = try SnippetTransfer.importing(SnippetTransfer.export(lib))
        XCTAssertEqual(back.count, 1)
        XCTAssertEqual(back[0].title, "定型文")
        XCTAssertEqual(back[0].snippets[0].body, "こんにちは\n")
        XCTAssertNil(back[0].shortcut)
        XCTAssertNil(back[0].snippets[0].shortcut)
        XCTAssertNotEqual(back[0].id, lib.folders[0].id)
    }

    func testClipyXML() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <folders><folder><title>メール</title><snippets>
        <snippet><title>署名</title><content>山田
        よろしく &amp; お願いします</content></snippet>
        </snippets></folder></folders>
        """
        let f = try SnippetTransfer.importing(Data(xml.utf8))
        XCTAssertEqual(f[0].title, "メール")
        XCTAssertEqual(f[0].snippets[0].title, "署名")
        XCTAssertEqual(f[0].snippets[0].body, "山田\nよろしく & お願いします")
    }

    func testRejectsOtherFiles() {
        XCTAssertThrowsError(try SnippetTransfer.importing(Data("{\"a\":1}".utf8))) { XCTAssertEqual($0 as? SnippetTransfer.ImportError, .unreadable) }
        let newer = #"{"format":"io.github.2zk.ClipPeek.snippets","version":99,"exportedAt":"2026-01-01T00:00:00Z","folders":[]}"#
        XCTAssertThrowsError(try SnippetTransfer.importing(Data(newer.utf8))) { XCTAssertEqual($0 as? SnippetTransfer.ImportError, .newerVersion(99)) }
        let empty = #"{"format":"io.github.2zk.ClipPeek.snippets","version":1,"exportedAt":"2026-01-01T00:00:00Z","folders":[]}"#
        XCTAssertThrowsError(try SnippetTransfer.importing(Data(empty.utf8))) { XCTAssertEqual($0 as? SnippetTransfer.ImportError, .empty) }
    }

    func testMergeSkipsDuplicates() {
        var lib = SnippetLibrary(folders: [SnippetFolder(title: "A", snippets: [Snippet(title: "x", body: "1")])])
        let added = SnippetTransfer.merge([SnippetFolder(title: "A", snippets: [Snippet(title: "x", body: "1"), Snippet(title: "y", body: "2")]),
                                           SnippetFolder(title: "B", snippets: [Snippet(title: "z", body: "3")])], into: &lib)
        XCTAssertEqual(added, 2)
        XCTAssertEqual(lib.folders.map(\.title), ["A", "B"])
        XCTAssertEqual(lib.folders[0].snippets.map(\.title), ["x", "y"])
    }
}
