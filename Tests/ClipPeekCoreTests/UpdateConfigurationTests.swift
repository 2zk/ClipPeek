import XCTest
@testable import ClipPeekCore

final class UpdateConfigurationTests: XCTestCase {
    private let key = Data(count: 32).base64EncodedString()
    private let feed = "https://github.com/2zk/ClipPeek/releases/latest/download/appcast.xml"

    func testUsable() {
        XCTAssertTrue(UpdateConfiguration.isUsable(feedURL: feed, publicKey: key))
        XCTAssertTrue(UpdateConfiguration.isUsable(feedURL: "http://127.0.0.1:8000/appcast.xml", publicKey: key))
    }

    /// 更新が本物かを確かめられないときは、確認そのものをしない
    func testNotUsable() {
        XCTAssertFalse(UpdateConfiguration.isUsable(feedURL: feed, publicKey: nil))
        XCTAssertFalse(UpdateConfiguration.isUsable(feedURL: feed, publicKey: ""))
        XCTAssertFalse(UpdateConfiguration.isUsable(feedURL: feed, publicKey: Data(count: 31).base64EncodedString()))
        XCTAssertFalse(UpdateConfiguration.isUsable(feedURL: nil, publicKey: key))
        XCTAssertFalse(UpdateConfiguration.isUsable(feedURL: "", publicKey: key))
        XCTAssertFalse(UpdateConfiguration.isUsable(feedURL: "http://example.com/appcast.xml", publicKey: key))
        XCTAssertFalse(UpdateConfiguration.isUsable(feedURL: "http://127.0.0.1.example.com/appcast.xml", publicKey: key))
        XCTAssertFalse(UpdateConfiguration.isUsable(feedURL: "file:///tmp/appcast.xml", publicKey: key))
    }

    func testFrequencyIsSavedAndDefaultsToWeekly() throws {
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8)).updateFrequency, .weekly)
        var s = AppSettings()
        s.updateFrequency = .monthly
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(s)).updateFrequency, .monthly)
    }
}
