import AppKit
import ClipPeekCore
import XCTest
@testable import ClipPeek

/// 塗りつぶした内容が、書き出した画像に漏れないこと（SPEC 9.1）。
/// 中身の違う 2 枚に同じ注釈を描き、隠した範囲が同じ絵になるかを、4 つの向きで比べる
@MainActor
final class AnnotationRendererTests: XCTestCase {
    private let width = 800, height = 500
    private let area = CGRect(x: 400, y: 30, width: 380, height: 80)
    private let inner = CGRect(x: 440, y: 45, width: 300, height: 50)

    private func box(_ tool: AnnotationTool, _ r: CGRect) -> Annotation {
        Annotation(tool: tool, points: [r.origin, CGPoint(x: r.maxX, y: r.maxY)], color: AnnotationPalette.colors[4], width: 4)
    }

    /// 縞模様の画像。モザイクを掛けると、場所ごとに違う色が残る
    private func striped() throws -> CGImage {
        let ctx = try XCTUnwrap(ImageCodec.bitmapContext(width: width, height: height))
        for x in stride(from: 0, to: width, by: 20) {
            ctx.setFillColor(NSColor(calibratedHue: CGFloat(x) / CGFloat(width), saturation: 0.8, brightness: 0.9, alpha: 1).cgColor)
            ctx.fill(CGRect(x: x, y: 0, width: 20, height: height))
        }
        return try XCTUnwrap(ctx.makeImage())
    }

    private func rendered(_ image: CGImage, _ annotations: [Annotation], turns: Int) throws -> [UInt8] {
        var doc = AnnotationDocument(baseSize: CGSize(width: width, height: height), scale: 1)
        doc.annotations = annotations
        doc.crop = inner
        for _ in 0..<turns { doc.rotate(clockwise: true) }
        let base = AnnotationRenderer.rotated(image, turns: turns)
        return try pixels(XCTUnwrap(AnnotationRenderer.render(doc, rotatedBase: base)))
    }

    private func check(_ annotations: [Annotation], same: Bool, line: UInt = #line) throws {
        let a = try striped(), b = try solidImage(.green, width, height)
        for turns in 0..<4 {
            let equal = try rendered(a, annotations, turns: turns) == rendered(b, annotations, turns: turns)
            XCTAssertEqual(equal, same, "\(turns * 90) 度", line: line)
        }
    }

    func testMosaicOverFillDoesNotLeak() throws {
        try check([box(.fill, area), box(.mosaic, inner)], same: true)
    }

    func testTwoMosaicsOverFillDoNotLeak() throws {
        try check([box(.fill, area), box(.mosaic, inner), box(.mosaic, inner.insetBy(dx: 20, dy: 5))], same: true)
    }

    func testFillOverMosaicDoesNotLeak() throws {
        try check([box(.mosaic, inner), box(.fill, area)], same: true)
    }

    /// 比べ方が効いていることの確認: 塗りつぶしがなければ違う絵になる
    func testComparisonNoticesDifferentContents() throws {
        try check([box(.mosaic, inner)], same: false)
    }
}
