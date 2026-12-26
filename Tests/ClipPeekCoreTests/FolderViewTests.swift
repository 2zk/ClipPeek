import XCTest
@testable import ClipPeekCore

final class FolderViewTests: XCTestCase {
    func testOldFolderDataAndGrid() throws {
        let old = #"{"id":"6BE8FD77-8FED-4E21-82A6-F6BAD6B0AD2F","name":"SS","path":"/tmp/x","showDocuments":true,"sort":"ファイル名"}"#
        let f = try JSONDecoder().decode(RegisteredFolder.self, from: Data(old.utf8))
        XCTAssertEqual(f.viewMode, .grid)
        XCTAssertEqual(f.sort, .name)
        XCTAssertTrue(f.showDocuments)
        XCTAssertEqual(GridGeometry.columns(width: 600, itemWidth: 110, spacing: 8, inset: 8), 5)
        XCTAssertEqual(GridGeometry.columns(width: 50, itemWidth: 110, spacing: 8, inset: 8), 1)
    }
}
