import XCTest
@testable import ClipPeekCore

/// 注釈エディタ（SPEC 9 章）
final class AnnotationTests: XCTestCase {
    func testRotateMovesAnnotationsAndCrop() {
        var doc = AnnotationDocument(baseSize: CGSize(width: 100, height: 50))
        doc.annotations = [Annotation(tool: .rectangle, points: [CGPoint(x: 10, y: 5), CGPoint(x: 30, y: 15)], color: AnnotationPalette.colors[0], width: 2)]
        doc.crop = CGRect(x: 0, y: 0, width: 50, height: 50)
        doc.rotate(clockwise: true)
        XCTAssertEqual(doc.size, CGSize(width: 50, height: 100))
        XCTAssertEqual(doc.annotations[0].rect, CGRect(x: 35, y: 10, width: 10, height: 20))
        XCTAssertEqual(doc.crop, CGRect(x: 0, y: 0, width: 50, height: 50))
        doc.rotate(clockwise: false)
        XCTAssertEqual(doc.quarterTurns, 0)
        XCTAssertEqual(doc.annotations[0].rect, CGRect(x: 10, y: 5, width: 20, height: 10))
        // 4 回右に回すと元に戻る
        for _ in 0..<4 { doc.rotate(clockwise: true) }
        XCTAssertEqual(doc.annotations[0].rect, CGRect(x: 10, y: 5, width: 20, height: 10))
    }

    func testOutputRectClampsCrop() {
        var doc = AnnotationDocument(baseSize: CGSize(width: 100, height: 50))
        XCTAssertEqual(doc.outputRect, CGRect(x: 0, y: 0, width: 100, height: 50))
        doc.crop = CGRect(x: 80, y: 40, width: 50, height: 50)
        XCTAssertEqual(doc.outputRect, CGRect(x: 80, y: 40, width: 20, height: 10))
        doc.crop = CGRect(x: 200, y: 200, width: 10, height: 10)
        XCTAssertEqual(doc.outputRect, CGRect(x: 0, y: 0, width: 100, height: 50))
    }

    func testHitTesting() {
        let c = AnnotationPalette.colors[0]
        let rect = Annotation(tool: .rectangle, points: [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 100)], color: c, width: 2)
        XCTAssertTrue(AnnotationGeometry.hits(rect, at: CGPoint(x: 0, y: 50), tolerance: 3))
        XCTAssertFalse(AnnotationGeometry.hits(rect, at: CGPoint(x: 50, y: 50), tolerance: 3))
        let fill = Annotation(tool: .fill, points: [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 100)], color: c, width: 2)
        XCTAssertTrue(AnnotationGeometry.hits(fill, at: CGPoint(x: 50, y: 50), tolerance: 3))
        let line = Annotation(tool: .arrow, points: [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0)], color: c, width: 4)
        XCTAssertTrue(AnnotationGeometry.hits(line, at: CGPoint(x: 50, y: 4), tolerance: 3))
        XCTAssertFalse(AnnotationGeometry.hits(line, at: CGPoint(x: 50, y: 10), tolerance: 3))
        let ellipse = Annotation(tool: .ellipse, points: [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 50)], color: c, width: 2)
        XCTAssertTrue(AnnotationGeometry.hits(ellipse, at: CGPoint(x: 50, y: 0), tolerance: 3))
        XCTAssertFalse(AnnotationGeometry.hits(ellipse, at: CGPoint(x: 50, y: 25), tolerance: 3))
        let text = Annotation(tool: .text, points: [CGPoint(x: 10, y: 10)], color: c, width: 2, text: "a")
        XCTAssertTrue(AnnotationGeometry.hits(text, at: CGPoint(x: 15, y: 15), tolerance: 2, bounds: CGRect(x: 10, y: 10, width: 20, height: 20)))
    }

    func testMosaicIsCoarse() {
        XCTAssertEqual(AnnotationGeometry.mosaicBlock(for: CGRect(x: 0, y: 0, width: 40, height: 20), scale: 2), 24)
        XCTAssertEqual(AnnotationGeometry.mosaicBlock(for: CGRect(x: 0, y: 0, width: 400, height: 300), scale: 1), 60)
    }

    func testNumbersAndHistory() {
        var doc = AnnotationDocument(baseSize: CGSize(width: 10, height: 10))
        XCTAssertEqual(doc.nextNumber, 1)
        doc.annotations.append(Annotation(tool: .number, points: [.zero], color: AnnotationPalette.colors[0], width: 2, number: 1))
        XCTAssertEqual(doc.nextNumber, 2)
        var h = AnnotationHistory()
        let before = AnnotationDocument(baseSize: CGSize(width: 10, height: 10))
        h.record(before)
        XCTAssertEqual(h.undo(current: doc), before)
        XCTAssertEqual(h.redo(current: before), doc)
        XCTAssertNil(h.redo(current: doc))
    }

    func testDocumentRoundTripAndEditedName() throws {
        var doc = AnnotationDocument(baseSize: CGSize(width: 10, height: 20), scale: 2)
        doc.annotations.append(Annotation(tool: .text, points: [CGPoint(x: 1, y: 2)], color: AnnotationPalette.colors[2], width: 4, text: "注釈", fontSize: 36))
        let back = try JSONDecoder().decode(AnnotationDocument.self, from: JSONEncoder().encode(doc))
        XCTAssertEqual(back, doc)
        XCTAssertEqual(AnnotationOrigin.editedFileName(for: URL(fileURLWithPath: "/a/b/画面.jpg")), "画面-edited.png")
        let fp = AnnotationOrigin.fingerprint(size: 10, modified: Date(timeIntervalSince1970: 1))
        XCTAssertEqual(AnnotationOrigin.file(URL(fileURLWithPath: "/a/b.png"), fingerprint: fp).editedFromKey, "file:/a/b.png@10-1000")
        // 中身が変わった（大きさ・更新日時が違う）ファイルは、別の画像として扱う
        XCTAssertNotEqual(AnnotationOrigin.file(URL(fileURLWithPath: "/a/b.png"), fingerprint: AnnotationOrigin.fingerprint(size: 11, modified: nil)).editedFromKey,
                          AnnotationOrigin.file(URL(fileURLWithPath: "/a/b.png"), fingerprint: fp).editedFromKey)
        XCTAssertTrue(ProtectedLocations.mayAskPermission("/Users/a/Desktop/x.png", home: "/Users/a"))
        XCTAssertTrue(ProtectedLocations.mayAskPermission("/Volumes/USB/x.png", home: "/Users/a"))
        XCTAssertFalse(ProtectedLocations.mayAskPermission("/Users/a/Pictures/x.png", home: "/Users/a"))
        XCTAssertFalse(ProtectedLocations.mayAskPermission("/Users/a/DesktopX/x.png", home: "/Users/a"))
    }

    func testClipItemKeepsAnnotationBlobs() {
        var item = ClipItem(kind: .image, contentHash: "i:x")
        item.imageBlobID = UUID()
        item.originalImageBlobID = UUID()
        item.annotationBlobID = UUID()
        XCTAssertEqual(item.blobIDs.count, 3)
        XCTAssertTrue(item.hasEditableAnnotations)
    }

    func testConstrainedSegmentSnapsTo45Degrees() {
        let s = CGPoint(x: 0, y: 0)
        // ほぼ水平なら水平に
        let h = AnnotationGeometry.constrained(from: s, to: CGPoint(x: 100, y: 10), tool: .line)
        XCTAssertEqual(h.y, 0, accuracy: 1e-9)
        XCTAssertEqual(h.x, hypot(100, 10), accuracy: 1e-9)
        // 斜めに近ければ 45 度に
        let d = AnnotationGeometry.constrained(from: s, to: CGPoint(x: 100, y: 90), tool: .arrow)
        XCTAssertEqual(d.x, d.y, accuracy: 1e-9)
    }

    func testConstrainedBoxBecomesSquare() {
        let p = AnnotationGeometry.constrained(from: CGPoint(x: 10, y: 10), to: CGPoint(x: -20, y: 30), tool: .rectangle)
        // 長いほうの辺に合わせ、向きは保つ
        XCTAssertEqual(p, CGPoint(x: -20, y: 40))
    }

    func testLargeEnough() {
        let red = RGBA(r: 1, g: 0, b: 0)
        func a(_ tool: AnnotationTool, _ pts: [CGPoint]) -> Annotation { Annotation(tool: tool, points: pts, color: red, width: 2) }
        XCTAssertTrue(AnnotationGeometry.isLargeEnough(a(.pen, [.zero]), minSize: 3))
        XCTAssertFalse(AnnotationGeometry.isLargeEnough(a(.pen, []), minSize: 3))
        XCTAssertTrue(AnnotationGeometry.isLargeEnough(a(.line, [.zero, CGPoint(x: 3, y: 0)]), minSize: 3))
        XCTAssertFalse(AnnotationGeometry.isLargeEnough(a(.arrow, [.zero, CGPoint(x: 1, y: 1)]), minSize: 3))
        XCTAssertFalse(AnnotationGeometry.isLargeEnough(a(.callout, [.zero]), minSize: 3))
        // 範囲は幅と高さの両方が要る
        XCTAssertFalse(AnnotationGeometry.isLargeEnough(a(.rectangle, [.zero, CGPoint(x: 50, y: 2)]), minSize: 3))
        XCTAssertTrue(AnnotationGeometry.isLargeEnough(a(.rectangle, [.zero, CGPoint(x: 5, y: 5)]), minSize: 3))
    }

    func testEffectiveScale() {
        var doc = AnnotationDocument(baseSize: CGSize(width: 10, height: 10), scale: 2)
        XCTAssertEqual(doc.effectiveScale, 2)
        doc.scale = 0.5
        XCTAssertEqual(doc.effectiveScale, 1)
    }
}
