import XCTest
@testable import ClipPeekCore

/// 注釈エディタで、どこまで書き出したか（SPEC 9.2）
final class AnnotationSaveStateTests: XCTestCase {
    private let raw = AnnotationDocument(baseSize: CGSize(width: 100, height: 50))
    private let url = URL(fileURLWithPath: "/tmp/画面-edited.png")

    /// 注釈には固有の id が付くので、比べられるよう 1 度だけ作る
    private lazy var edited: AnnotationDocument = {
        var d = raw
        d.annotations = [Annotation(tool: .fill, points: [.zero, CGPoint(x: 10, y: 10)], color: AnnotationPalette.colors[4], width: 2)]
        return d
    }()

    func testPristine() {
        XCTAssertTrue(raw.isPristine)
        XCTAssertFalse(edited.isPristine)
        var turned = raw
        turned.rotate(clockwise: true)
        XCTAssertFalse(turned.isPristine)
        for _ in 0..<3 { turned.rotate(clockwise: true) }
        XCTAssertTrue(turned.isPristine)
        var cropped = raw
        cropped.crop = CGRect(x: 0, y: 0, width: 10, height: 10)
        XCTAssertFalse(cropped.isPristine)
    }

    /// 撮影直後: ファイルに残っていれば、何も描かずに閉じても知らせない。残っていなければ知らせる
    func testFreshCaptureWarnsOnlyWhenNothingIsKept() {
        XCTAssertFalse(AnnotationSaveState(opened: raw, isKept: true).isDirty(raw))
        var s = AnnotationSaveState(opened: raw, isKept: false)
        XCTAssertTrue(s.isDirty(raw))
        s.didDeliverUntouched(raw)
        XCTAssertFalse(s.isDirty(raw))
        // 元の画像のまま渡した後も、まだ編集していないものとして扱う
        XCTAssertTrue(s.isUntouched(raw))
        XCTAssertTrue(s.isDirty(edited))
    }

    /// コピーしただけでは、ファイルに保存したことにはしない
    func testExportIsNotSave() {
        var s = AnnotationSaveState(opened: raw, isKept: true)
        s.didExport(edited)
        XCTAssertFalse(s.isDirty(edited))
        XCTAssertFalse(s.isSaved(edited))
        XCTAssertNil(s.savedURL)
        s.didSave(edited, to: url)
        XCTAssertTrue(s.isSaved(edited))
        XCTAssertEqual(s.savedURL, url)
        XCTAssertFalse(s.isSaved(raw))
    }

    /// 書き出してから編集を取り消したときと、注釈付きで開き直したときは、「編集していない」と扱わない
    /// （履歴の項目が編集後のまま残ったり、編集後の画像を保存できなくなったりしないように）
    func testUntouchedOnlyWhileShowingTheOriginal() {
        var s = AnnotationSaveState(opened: raw, isKept: true)
        XCTAssertTrue(s.isUntouched(raw))
        XCTAssertFalse(s.isUntouched(edited))
        s.didExport(edited)
        XCTAssertFalse(s.isUntouched(raw))
        let reopened = AnnotationSaveState(opened: edited, isKept: true)
        XCTAssertFalse(reopened.isUntouched(edited))
        XCTAssertFalse(reopened.isUntouched(raw))
    }

    /// 保存に失敗し、履歴にもないときは、閉じる前に知らせる
    func testFailedSaveKeepsWarningUnlessInHistory() {
        var s = AnnotationSaveState(opened: raw, isKept: true)
        s.didExport(edited)
        s.saveFailed(isInHistory: true)
        XCTAssertFalse(s.isDirty(edited))
        s.saveFailed(isInHistory: false)
        XCTAssertTrue(s.isDirty(edited))
    }
}
