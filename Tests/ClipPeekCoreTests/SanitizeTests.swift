import XCTest
@testable import ClipPeekCore

final class SanitizeTests: XCTestCase {
    func testRemovesExternalReferences() {
        let html = #"<p style="background:url(https://t.example/x.png)">a<img src="https://t.example/p.gif"><link rel="stylesheet" href="https://t.example/s.css"><script>x()</script><b>b</b></p>"#
        let s = RichText.sanitizeHTML(html)
        XCTAssertFalse(s.contains("t.example"), s)
        XCTAssertTrue(s.contains("<b>b</b>"))
    }
}
