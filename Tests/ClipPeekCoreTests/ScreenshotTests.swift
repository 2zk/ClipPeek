import XCTest
@testable import ClipPeekCore

final class ScreenshotTests: XCTestCase {
    func testBaseName() {
        let tz = TimeZone(identifier: "Asia/Tokyo")!
        var c = DateComponents()
        c.year = 2026; c.month = 12; c.day = 17; c.hour = 9; c.minute = 5; c.second = 7
        c.timeZone = tz
        let date = Calendar(identifier: .gregorian).date(from: c)!
        XCTAssertEqual(ScreenshotNaming.baseName(format: "Screenshot {{date}} {{time}}", date: date, sequence: 1, appName: nil, timeZone: tz),
                       "Screenshot 2026-12-17 09.05.07")
        XCTAssertEqual(ScreenshotNaming.baseName(format: "{{app}}-{{seq}}", date: date, sequence: 7, appName: "Safari", timeZone: tz),
                       "Safari-007")
        // 空の書式は既定、使えない文字は置き換える
        XCTAssertEqual(ScreenshotNaming.baseName(format: "", date: date, sequence: 1, appName: nil, timeZone: tz),
                       "Screenshot 2026-12-17 09.05.07")
        XCTAssertEqual(ScreenshotNaming.baseName(format: "a/b:{{app}}", date: date, sequence: 1, appName: "X/Y", timeZone: tz), "a-b.X-Y")
        XCTAssertEqual(ScreenshotNaming.sanitize("  ..hidden "), "hidden")
        XCTAssertEqual(ScreenshotNaming.sanitize(" "), "Screenshot")
    }

    func testUniqueFileName() {
        let taken: Set<String> = ["a.png", "a 2.png"]
        XCTAssertEqual(ScreenshotNaming.uniqueFileName(base: "a", ext: "png") { taken.contains($0) }, "a 3.png")
        XCTAssertEqual(ScreenshotNaming.uniqueFileName(base: "b", ext: "png") { taken.contains($0) }, "b.png")
    }

    func testSelectionGeometry() {
        let bounds = CGRect(x: 0, y: 0, width: 100, height: 50)
        // 逆向きのドラッグと、画面の外へのはみ出し
        XCTAssertEqual(SelectionGeometry.rect(from: CGPoint(x: 80, y: 40), to: CGPoint(x: 120, y: -10), bounds: bounds),
                       CGRect(x: 80, y: 0, width: 20, height: 40))
        // 左下原点のポイントを、左上原点の px に直す（Retina は 2 倍）
        let px = SelectionGeometry.pixelRect(for: CGRect(x: 10, y: 5, width: 20, height: 10), viewHeight: 50, scale: 2,
                                             imageSize: CGSize(width: 200, height: 100))
        XCTAssertEqual(px, CGRect(x: 20, y: 70, width: 40, height: 20))
        let label = SelectionGeometry.sizeLabel(pixelSize: px.size, scale: 2)
        XCTAssertEqual(label.pixels, "40 × 20")
        XCTAssertEqual(label.points, "20 × 10")
        XCTAssertNil(SelectionGeometry.sizeLabel(pixelSize: CGSize(width: 20, height: 10), scale: 1).points)
        // 端数の座標でも、表示する px と切り抜く px が一致する
        let odd = SelectionGeometry.pixelRect(for: CGRect(x: 10.3, y: 5.3, width: 20.4, height: 10.4), viewHeight: 50, scale: 2,
                                              imageSize: CGSize(width: 200, height: 100))
        XCTAssertEqual(SelectionGeometry.sizeLabel(pixelSize: odd.size, scale: 2).pixels, "\(Int(odd.width)) × \(Int(odd.height))")
        XCTAssertFalse(SelectionGeometry.isUsable(CGRect(x: 0, y: 0, width: 2, height: 50)))
        XCTAssertTrue(SelectionGeometry.isCroppable(CGRect(x: 0, y: 0, width: 1, height: 1)))
        XCTAssertFalse(SelectionGeometry.isCroppable(CGRect(x: 0, y: 0, width: 1, height: 0)))
        XCTAssertFalse(SelectionGeometry.isCroppable(CGRect(x: 0, y: 0, width: 0, height: 1)))
    }

    func testSettingsDefaultsAndOldData() throws {
        // スクリーンショットの項目がない古い設定も読める
        let old = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"autoPaste": false}"#.utf8))
        XCTAssertFalse(old.autoPaste)
        XCTAssertEqual(old.screenshot, ScreenshotSettings())
        XCTAssertEqual(old.screenshot.folderPath, NSHomeDirectory() + "/Pictures/ClipPeek")
        var s = AppSettings()
        s.screenshot.format = .jpeg
        s.screenshot.afterCapture = .nothing
        let back = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back.screenshot, s.screenshot)
        let partial = try JSONDecoder().decode(ScreenshotSettings.self, from: Data(#"{"format": "JPEG"}"#.utf8))
        XCTAssertEqual(partial.format, .jpeg)
        XCTAssertTrue(partial.copyToClipboard)
    }

    let bounds = CGRect(x: 0, y: 0, width: 100, height: 100)

    func testAdjustMovesAndGrowsKeepingTopLeft() {
        let r = CGRect(x: 10, y: 10, width: 20, height: 20)
        XCTAssertEqual(SelectionGeometry.adjusted(r, move: CGVector(dx: 0.5, dy: 0), grow: .zero, bounds: bounds, step: 0.5),
                       CGRect(x: 10.5, y: 10, width: 20, height: 20))
        // 高さを増やすと下に伸びる（左上は動かない）
        let grown = SelectionGeometry.adjusted(r, move: .zero, grow: CGSize(width: 1, height: 1), bounds: bounds, step: 0.5)
        XCTAssertEqual(grown.maxY, r.maxY)
        XCTAssertEqual(grown.height, 21)
        XCTAssertEqual(grown.width, 21)
    }

    func testAdjustStaysInsideAndKeepsMinimum() {
        let r = CGRect(x: 90, y: 0, width: 10, height: 10)
        let moved = SelectionGeometry.adjusted(r, move: CGVector(dx: 5, dy: -5), grow: .zero, bounds: bounds, step: 1)
        XCTAssertEqual(moved, r)
        let tiny = SelectionGeometry.adjusted(r, move: .zero, grow: CGSize(width: -50, height: -50), bounds: bounds, step: 1)
        XCTAssertEqual(tiny.size, CGSize(width: 1, height: 1))
    }

    func testMagnifierSourceClampsAtEdges() {
        let size = CGSize(width: 200, height: 100)
        XCTAssertEqual(SelectionGeometry.magnifierSource(center: CGPoint(x: 50.7, y: 50.2), radius: 5, imageSize: size),
                       CGRect(x: 45, y: 45, width: 11, height: 11))
        XCTAssertEqual(SelectionGeometry.magnifierSource(center: CGPoint(x: 1, y: 99), radius: 5, imageSize: size),
                       CGRect(x: 0, y: 89, width: 11, height: 11))
    }

    func testCocoaRectAndLastRegion() {
        XCTAssertEqual(SelectionGeometry.cocoaRect(fromGlobal: CGRect(x: 10, y: 20, width: 30, height: 40), primaryHeight: 1080),
                       CGRect(x: 10, y: 1020, width: 30, height: 40))
        let last = LastRegion(displayID: 1, screenFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080), rect: CGRect(x: 1, y: 2, width: 3, height: 4))
        XCTAssertTrue(last.matches(displayID: 1, screenFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080)))
        XCTAssertFalse(last.matches(displayID: 1, screenFrame: CGRect(x: 0, y: 0, width: 1440, height: 900)))
        XCTAssertFalse(last.matches(displayID: 2, screenFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080)))
    }

    func testImageScale() {
        XCTAssertEqual(ImageScale.scale(dpi: 144), 2)
        XCTAssertEqual(ImageScale.scale(dpi: 72), 1)
        XCTAssertEqual(ImageScale.scale(dpi: nil), 1)
        XCTAssertEqual(ImageScale.scale(dpi: 216), 3)
    }

    func testOldScreenshotSettingsDecode() throws {
        let json = #"{"folder":"~/x","delaySeconds":7}"#.data(using: .utf8)!
        let s = try JSONDecoder().decode(ScreenshotSettings.self, from: json)
        XCTAssertEqual(s.folder, "~/x")
        XCTAssertEqual(s.delaySeconds, 3)
        XCTAssertFalse(s.windowShadow)
    }

    func testOCRSettingsDecodeWithDefaults() throws {
        let s = try JSONDecoder().decode(ScreenshotSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(s.ocrLanguage, .auto)
        XCTAssertEqual(s.ocrLineBreaks, .keep)
        XCTAssertEqual(s.colorPickFormat, .hex)
        XCTAssertEqual(OCRLanguage.english.recognitionLanguages.first, "en-US")
    }
}
