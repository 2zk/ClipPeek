import XCTest
@testable import ClipPeek

/// 本体の試験が、普段の履歴・設定・クリップボードに触れないこと（docs/DEVELOPMENT.md の「本体の試験の決まり」）
final class TestSafetyTests: XCTestCase {
    @MainActor func testDataDirectoryIsNotTheRealOne() {
        XCTAssertTrue(TestRun.isActive)
        XCTAssertEqual(AppPaths.dataDirectory, TestRun.dataDirectory)
        XCTAssertFalse(AppPaths.dataDirectory.path.contains("Application Support"))
    }

    /// 単一の実体や本物の置き場所を使う試験を、書いた時点で見つける
    func testSourcesDoNotUseSharedState() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let forbidden = [".shared", "NSPasteboard.general", "UserDefaults.standard", "NSHomeDirectory", "homeDirectoryForCurrentUser"]
        for file in try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        where file.pathExtension == "swift" && file.lastPathComponent != "TestSafetyTests.swift" {
            let source = try String(contentsOf: file, encoding: .utf8)
            for word in forbidden {
                XCTAssertFalse(source.contains(word), "\(file.lastPathComponent) に \(word) があります")
            }
        }
    }
}
