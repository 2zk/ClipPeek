import XCTest
@testable import ClipPeekCore

/// ⌘Y・Space で、Quick Look とパネルの中のプレビューのどちらを、何を見せて開くか（SPEC 5.3、6.4）
final class QuickLookSelectionTests: XCTestCase {
    private let blob = UUID()

    private func image(name: String? = nil) -> ClipItem {
        var i = ClipItem(kind: .image, imageBlobID: blob, contentHash: "i")
        i.name = name
        // 注釈を付けた後は、撮ったファイルと履歴の画像の中身が違う
        i.screenshotPath = "/shots/raw.png"
        return i
    }

    private func files(_ paths: [String], blob: UUID? = nil) -> ClipItem {
        ClipItem(kind: .file, imageBlobID: blob, files: paths.map { FileRef(originalPath: $0) }, contentHash: "f")
    }

    private func select(_ rows: [QuickLookSelection.Row], exists: @escaping (String) -> Bool? = { _ in true }) -> QuickLookSelection {
        QuickLookSelection(rows: rows, exists: exists)
    }

    func testTextAndMixedSelectionsStayInPanel() {
        let text = ClipItem(kind: .text, text: "a", contentHash: "t")
        XCTAssertEqual(select([]), .panel)
        XCTAssertEqual(select([.item(text)]), .panel)
        XCTAssertEqual(select([.other]), .panel)
        XCTAssertEqual(select([.item(image()), .item(text)]), .panel)
        XCTAssertEqual(select([.folderFile(path: "/a.png"), .other]), .panel)
    }

    func testImagesShowTheHistoryCopy() {
        XCTAssertEqual(select([.item(image(name: "図"))]), .ready([.copy(blob: blob, name: "図")]))
        XCTAssertEqual(select([.item(ClipItem(kind: .image, contentHash: "x"))]), .unavailable)
    }

    func testFilesShowTheOriginalInSelectionOrder() {
        XCTAssertEqual(select([.item(files(["/b.pdf", "/a.png"])), .folderFile(path: "/c.txt"), .item(image())]),
                       .ready([.file(path: "/b.pdf"), .file(path: "/a.png"), .file(path: "/c.txt"), .copy(blob: blob, name: nil)]))
        // 移動したファイルは、今の場所を見せる
        var moved = files(["/old.pdf"])
        moved.files![0].currentPath = "/new.pdf"
        XCTAssertEqual(select([.item(moved)]), .ready([.file(path: "/new.pdf")]))
        // 元のファイルがあれば、中身を残していても元のファイルを見せる
        XCTAssertEqual(select([.item(files(["/a.png"], blob: blob))]), .ready([.file(path: "/a.png")]))
    }

    func testMissingFiles() {
        XCTAssertEqual(select([.item(files(["/dir/写真.v2.png"], blob: blob))], exists: { _ in false }), .ready([.copy(blob: blob, name: "写真.v2")]))
        XCTAssertEqual(select([.item(files(["/a.pdf"]))], exists: { _ in false }), .unavailable)
        XCTAssertEqual(select([.item(files(["/a.pdf", "/b.pdf"]))], exists: { $0 == "/b.pdf" }), .ready([.file(path: "/b.pdf")]))
    }

    /// 外したディスクの上のファイルなど、あるかがすぐに分からないとき
    func testUnknownFiles() {
        XCTAssertEqual(select([.item(files(["/Volumes/x/a.pdf"]))], exists: { _ in nil }), .checking)
        XCTAssertEqual(select([.item(files(["/Volumes/x/a.pdf"])), .item(files(["/b.pdf"]))], exists: { $0 == "/b.pdf" ? true : nil }),
                       .ready([.file(path: "/b.pdf")]))
    }

    func testShortenedNameFitsInAFileName() {
        XCTAssertEqual(ScreenshotNaming.shortened("短い名前"), "短い名前")
        let long = ScreenshotNaming.shortened(String(repeating: "あ", count: 300))
        XCTAssertEqual(long, String(repeating: "あ", count: 66))
    }
}
