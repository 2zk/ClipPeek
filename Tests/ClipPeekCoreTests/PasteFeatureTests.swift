import XCTest
@testable import ClipPeekCore

/// 貼り付け（SPEC 5.7、5.8）
final class PasteFeatureTests: XCTestCase {
    /// 貼った後に消すのは、実際に貼ったものだけ
    func testPastedIDsLeaveOutImagesThatWereNotPasted() {
        let text = ClipItem(kind: .text, text: "a", contentHash: "a"), image = ClipItem(kind: .image, contentHash: "i")
        let file = ClipItem.files(paths: ["/a"], sourceBundleID: nil, sourceAppName: nil)
        XCTAssertEqual(PasteAndDelete.pastedIDs([image]), [image.id])
        XCTAssertEqual(PasteAndDelete.pastedIDs([image], intoEditor: true), [])
        XCTAssertEqual(PasteAndDelete.pastedIDs([text, image, file]), [text.id, file.id])
        XCTAssertEqual(PasteAndDelete.pastedIDs([text], intoEditor: true), [text.id])
        XCTAssertEqual(PasteAndDelete.pastedIDs([text, file], unconfirmed: [file.id]), [text.id])
    }

    /// まとめて貼る・コピーするとき、画像は除く。画像だけなら、つなぐものがない
    func testJoinedItemsLeaveOutImages() {
        XCTAssertEqual(JoinedItems.count([.text, .file]), 2)
        XCTAssertEqual(JoinedItems.count([.text, .image, .image]), 1)
        XCTAssertEqual(JoinedItems.count([.image, .image]), 0)
    }

    func testVolumesThatMayBlock() {
        let mounts = ["/", "/System/Volumes/Data", "/System/Volumes/Preboot", "/Volumes/外付け", "/Users/me/nas"]
        func f(_ p: String) -> Bool { VolumePaths.mayBlock(p, mounts: mounts) }
        XCTAssertTrue(f("/Volumes/外付け/写真.png"))
        XCTAssertTrue(f("/Volumes/外付け"))
        XCTAssertTrue(f("/Users/me/nas/a.txt"))
        XCTAssertFalse(f("/Users/me/nas2/a.txt"))
        XCTAssertFalse(f("/Users/me/Desktop/a.txt"))
        XCTAssertFalse(f("/System/Volumes/Data/Users/me/a.txt"))
        // すでに外したディスク
        XCTAssertFalse(f("/Volumes/外した/a.txt"))
        XCTAssertFalse(VolumePaths.mayBlock("/a", mounts: []))
    }

    func testSequenceAdvancesBacksAndSkips() {
        var s = PasteSequence(count: 3)
        XCTAssertEqual(s.advance(), 0)
        XCTAssertEqual(s.progress, "1 / 3")
        XCTAssertEqual(s.advance(), 1)
        // 1 つ戻る: 直前（1）の前（0）をもう一度貼る
        XCTAssertEqual(s.back(), 0)
        XCTAssertEqual(s.advance(), 1)
        s.skip()
        XCTAssertTrue(s.isFinished)
        XCTAssertNil(s.advance())
    }

    func testSequenceBackAtStartRepastesFirst() {
        var s = PasteSequence(count: 2)
        XCTAssertEqual(s.advance(), 0)
        XCTAssertEqual(s.back(), 0)
    }

    func testSequenceIdle() {
        let t0 = Date(timeIntervalSince1970: 0)
        var s = PasteSequence(count: 2, now: t0)
        XCTAssertFalse(s.isIdle(now: t0.addingTimeInterval(599)))
        XCTAssertTrue(s.isIdle(now: t0.addingTimeInterval(600)))
        _ = s.advance(now: t0.addingTimeInterval(500))
        XCTAssertFalse(s.isIdle(now: t0.addingTimeInterval(900)))
    }

    func testColorFormats() {
        let c = RGBA(r: 1, g: 149.0 / 255, b: 0)
        XCTAssertEqual(ColorFormat.hex.string(c), "#FF9500")
        XCTAssertEqual(ColorFormat.rgb.string(c), "rgb(255, 149, 0)")
        XCTAssertEqual(ColorFormat.hsl.string(c), "hsl(35, 100%, 50%)")
        let half = RGBA(r: 0, g: 0, b: 1, a: 0.5)
        XCTAssertEqual(ColorFormat.rgb.string(half), "rgba(0, 0, 255, 0.5)")
        XCTAssertEqual(ColorFormat.hex.string(half), "#0000FF80")
        XCTAssertEqual(ColorFormat.hsl.string(RGBA(r: 0.5, g: 0.5, b: 0.5)), "hsl(0, 0%, 50%)")
    }

    func testLineEndingTransforms() {
        XCTAssertEqual(TextTransform.toCRLF.apply("a\nb\r\nc"), "a\r\nb\r\nc")
        XCTAssertEqual(TextTransform.toLF.apply("a\r\nb\rc"), "a\nb\nc")
        XCTAssertFalse(TextTransform.toCRLF.availableInEditor)
        XCTAssertTrue(TextTransform.trim.availableInEditor)
    }

    func testPathFormats() {
        let home = "/Users/taro"
        XCTAssertEqual(PathFormat.full.apply("/Users/taro/a b.txt", home: home), "/Users/taro/a b.txt")
        XCTAssertEqual(PathFormat.tilde.apply("/Users/taro/Documents/x.pdf", home: home), "~/Documents/x.pdf")
        XCTAssertEqual(PathFormat.tilde.apply("/Users/taro", home: home), "~")
        // ホームフォルダの名前で始まるだけの別のフォルダは省略しない
        XCTAssertEqual(PathFormat.tilde.apply("/Users/taro2/x", home: home), "/Users/taro2/x")
        XCTAssertEqual(PathFormat.quoted.apply("/tmp/a b.txt", home: home), "\"/tmp/a b.txt\"")
        XCTAssertEqual(PathFormat.quoted.apply("/tmp/ab.txt", home: home), "/tmp/ab.txt")
        XCTAssertEqual(PathFormat.quoted.apply("/tmp/a \"b\".txt", home: home), "\"/tmp/a \\\"b\\\".txt\"")
    }
}
