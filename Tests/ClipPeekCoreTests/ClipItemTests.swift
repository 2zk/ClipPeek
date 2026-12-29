import XCTest
@testable import ClipPeekCore

/// 何を記録するかの条件
final class PendingCapturesTests: XCTestCase {
    func testFinishReportsOnceWithCopiedTime() {
        var p = PendingCaptures()
        let t = Date(timeIntervalSince1970: 100)
        let id = p.begin(changeCount: 7, at: t)
        XCTAssertTrue(p.isCurrent(changeCount: 7))
        XCTAssertFalse(p.isCurrent(changeCount: 8))
        let done = p.finish(id)
        XCTAssertEqual(done?.capture.changeCount, 7)
        XCTAssertEqual(done?.capture.copiedAt, t)
        XCTAssertEqual(done?.onClipboard, true)
        XCTAssertNil(p.finish(id))
        // 終わった後に空にされても、何も残さない
        XCTAssertFalse(p.isCurrent(changeCount: 7))
        p.clipboardCleared(removes: true)
        XCTAssertNil(p.finish(id))
    }

    /// 次のコピーが来ても前の画像は記録するが、「直前の内容」ではなくなる
    func testNextCopyKeepsEarlierImage() {
        var p = PendingCaptures()
        let a = p.begin(changeCount: 1)
        p.clipboardMovedOn()
        let b = p.begin(changeCount: 2)
        // 空にされたとき取り消すのは、クリップボードにあった画像だけ
        p.clipboardCleared(removes: true)
        XCTAssertEqual(p.finish(a)?.onClipboard, false)
        XCTAssertNil(p.finish(b))
    }

    func testClearedWithoutRemovingStillRecords() {
        var p = PendingCaptures()
        let a = p.begin(changeCount: 1)
        p.clipboardCleared(removes: false)
        XCTAssertFalse(p.isCurrent(changeCount: 1))
        XCTAssertEqual(p.finish(a)?.onClipboard, false)
    }

    /// 履歴を消した後に、変換中だった画像が現れない。その後のコピーは記録する
    func testCancelAll() {
        var p = PendingCaptures()
        let a = p.begin(changeCount: 1), b = p.begin(changeCount: 2)
        p.cancelAll()
        let c = p.begin(changeCount: 3)
        XCTAssertNil(p.finish(a))
        XCTAssertNil(p.finish(b))
        XCTAssertNotNil(p.finish(c))
    }
}

final class CaptureRulesTests: XCTestCase {
    private let png = CaptureRules.pngType, tiff = CaptureRules.tiffType, url = CaptureRules.urlType, pdf = CaptureRules.pdfType
    private let text = "public.utf8-plain-text"

    func testTypesMatchAppKit() {
        XCTAssertEqual(CaptureRules.pngType, NSPasteboard.PasteboardType.png.rawValue)
        XCTAssertEqual(CaptureRules.tiffType, NSPasteboard.PasteboardType.tiff.rawValue)
        XCTAssertEqual(CaptureRules.urlType, NSPasteboard.PasteboardType.URL.rawValue)
        XCTAssertEqual(CaptureRules.pdfType, NSPasteboard.PasteboardType.pdf.rawValue)
        XCTAssertEqual(CaptureRules.fileURLType, NSPasteboard.PasteboardType.fileURL.rawValue)
    }

    func testImageTypePrefersPNG() {
        XCTAssertEqual(CaptureRules.imageType([tiff, png]), png)
        XCTAssertEqual(CaptureRules.imageType([tiff]), tiff)
        XCTAssertNil(CaptureRules.imageType([text]))
    }

    func testPrefersImage() {
        // ブラウザで画像をコピー: 画像と URL
        XCTAssertTrue(CaptureRules.prefersImage(types: [png, text], string: "https://example.com/a.png"))
        XCTAssertTrue(CaptureRules.prefersImage(types: [tiff], string: nil))
        XCTAssertTrue(CaptureRules.prefersImage(types: [png, text], string: "  \n"))
        // 文章に画像が付いているとき（ワープロなど）は文字を記録する
        XCTAssertFalse(CaptureRules.prefersImage(types: [png, text], string: "見出しと本文"))
        XCTAssertFalse(CaptureRules.prefersImage(types: [text], string: ""))
    }

    func testSkippedURL() {
        func skip(_ types: Set<String>, _ s: String?, recordURL: Bool = false, recordImages: Bool = true) -> Bool {
            CaptureRules.isSkippedURL(types: types, string: s, recordURL: recordURL, recordImages: recordImages)
        }
        XCTAssertTrue(skip([text], "https://example.com"))
        XCTAssertTrue(skip([url], nil))
        XCTAssertFalse(skip([text], "https://example.com", recordURL: true))
        XCTAssertFalse(skip([text], "例: https://example.com を見てください"))
        // 画像も入っていれば、画像のほうを記録するので止めない。画像を記録しない設定なら止める
        XCTAssertFalse(skip([png, text], "https://example.com/a.png"))
        XCTAssertTrue(skip([png, text], "https://example.com/a.png", recordImages: false))
    }

    /// 「プレーンテキスト」がオフでも、「URL」がオンなら URL だけのコピーは記録する
    func testRecordedText() {
        func text(_ s: String?, url: String? = nil, plain: Bool, recordURL: Bool) -> String? {
            CaptureRules.recordedText(string: s, url: url, recordPlainText: plain, recordURL: recordURL)
        }
        XCTAssertEqual(text("https://example.com", plain: false, recordURL: true), "https://example.com")
        XCTAssertNil(text("ふつうの文", plain: false, recordURL: true))
        XCTAssertNil(text("https://example.com", plain: false, recordURL: false))
        XCTAssertEqual(text("ふつうの文", plain: true, recordURL: false), "ふつうの文")
        // 文字がなく、URL の型だけのコピー
        XCTAssertEqual(text(nil, url: "https://example.com", plain: true, recordURL: true), "https://example.com")
        XCTAssertNil(text(nil, url: "https://example.com", plain: true, recordURL: false))
        XCTAssertEqual(text("題", url: "https://example.com", plain: true, recordURL: true), "題")
    }

    func testHasFormatting() {
        XCTAssertTrue(CaptureRules.hasFormatting(types: ["public.html", text]))
        XCTAssertFalse(CaptureRules.hasFormatting(types: [text]))
    }

    /// 上限を超えた書式は残さず、残せるものがなければ nil（前にコピーした書式を外す目印になる）
    func testRecordableRichContent() {
        let ok = Data(count: RichContent.maxBytes), big = Data(count: RichContent.maxBytes + 1)
        let bigHTML = String(repeating: "x", count: RichContent.maxBytes + 1)
        XCTAssertNil(RichContent.recordable(rtf: nil, html: nil))
        XCTAssertNil(RichContent.recordable(rtf: big, html: bigHTML))
        XCTAssertEqual(RichContent.recordable(rtf: ok, html: bigHTML), RichContent(rtf: ok, html: nil))
        XCTAssertEqual(RichContent.recordable(rtf: big, html: "<b>a</b>"), RichContent(rtf: nil, html: "<b>a</b>"))
    }

    /// ファイルを記録しない設定では、ファイル名の文字も記録しない
    func testSkippedFile() {
        let file = CaptureRules.fileURLType
        func skip(_ types: Set<String>, _ s: String?, recordFiles: Bool = false, recordImages: Bool = true) -> Bool {
            CaptureRules.isSkippedFile(types: types, string: s, recordFiles: recordFiles, recordImages: recordImages)
        }
        XCTAssertTrue(skip([file, text], "見積書.pdf"))
        XCTAssertTrue(skip([file], nil))
        XCTAssertFalse(skip([file, text], "見積書.pdf", recordFiles: true))
        XCTAssertFalse(skip([text], "見積書.pdf"))
        // 画像の中身も入っていて文字がなければ、画像として記録する。画像も記録しない設定なら止める
        XCTAssertFalse(skip([file, png], nil))
        XCTAssertTrue(skip([file, png], nil, recordImages: false))
        XCTAssertTrue(skip([file, png, text], "図.png"))
    }

    func testPDFOnly() {
        XCTAssertTrue(CaptureRules.isPDFOnly(types: [pdf], string: nil))
        XCTAssertFalse(CaptureRules.isPDFOnly(types: [pdf, text], string: "文字"))
        XCTAssertFalse(CaptureRules.isPDFOnly(types: [pdf, png], string: nil))
    }

    /// ClipPeek 自身が出した文字も、一時停止・大きさの上限・秘密に見える形に従う
    func testOwnTextSkipReason() {
        func reason(_ text: String, _ pause: PauseState = .none, sensitive: Bool = true) -> PrivacyFilter.Reason? {
            CaptureRules.ownTextSkipReason(text, pause: pause, now: Date(timeIntervalSince1970: 1000), maxLength: 10,
                                           excludeSensitive: sensitive, extraPatterns: ["社外秘.*"])
        }
        XCTAssertNil(reason("こんにちは"))
        XCTAssertEqual(reason("こんにちは", .indefinite), .paused)
        XCTAssertEqual(reason("こんにちは", .once), .paused)
        XCTAssertEqual(reason("こんにちは", .until(Date(timeIntervalSince1970: 2000))), .paused)
        XCTAssertNil(reason("こんにちは", .until(Date(timeIntervalSince1970: 500))))
        XCTAssertEqual(reason("12345678901"), .tooLarge)
        XCTAssertEqual(reason("社外秘です"), .pattern)
        XCTAssertNil(reason("社外秘です", sensitive: false))
        // ほかのアプリでのコピーも、一時停止のほかは同じ条件
        XCTAssertEqual(CaptureRules.textSkipReason("12345678901", maxLength: 10, excludeSensitive: true, extraPatterns: []), .tooLarge)
        XCTAssertEqual(CaptureRules.textSkipReason("社外秘です", maxLength: 10, excludeSensitive: true, extraPatterns: ["社外秘.*"]), .pattern)
        XCTAssertNil(CaptureRules.textSkipReason("社外秘です", maxLength: 10, excludeSensitive: false, extraPatterns: ["社外秘.*"]))
    }
}

final class ClipItemTests: XCTestCase {
    func testTextItemFactory() {
        let item = ClipItem.text("こんにちは", sourceBundleID: "io.example", sourceAppName: "Example")
        XCTAssertEqual(item.kind, .text)
        XCTAssertEqual(item.text, "こんにちは")
        XCTAssertEqual(item.sourceBundleID, "io.example")
        XCTAssertEqual(item.sourceAppName, "Example")
        XCTAssertEqual(item.contentHash, ClipItem.textHash("こんにちは"))
        XCTAssertFalse(item.pinned)
        XCTAssertNil(item.imageBlobID)
    }

    func testImageItemFactory() {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])
        let item = ClipItem.image(png: png, width: 640, height: 480, sourceBundleID: nil, sourceAppName: "ClipPeek")
        XCTAssertEqual(item.kind, .image)
        XCTAssertEqual(item.imageWidth, 640)
        XCTAssertEqual(item.imageHeight, 480)
        XCTAssertEqual(item.imageBytes, png.count)
        XCTAssertEqual(item.contentHash, ClipItem.imageHash(png))
        XCTAssertNil(item.text)
        // 画像の保存先は、履歴に加えるときに決める
        XCTAssertNil(item.imageBlobID)
    }

    func testScreenshotMarker() {
        let png = Data([1, 2, 3])
        // 保存済みの履歴と照らすので、値は変えない
        XCTAssertEqual(ClipItem.screenshotSourceName, "スクリーンショット")
        XCTAssertTrue(ClipItem.image(png: png, width: 1, height: 1, sourceBundleID: nil, sourceAppName: ClipItem.screenshotSourceName).isScreenshot)
        XCTAssertFalse(ClipItem.image(png: png, width: 1, height: 1, sourceBundleID: nil, sourceAppName: "ClipPeek").isScreenshot)
        // 画像でなければスクリーンショットとは見なさない
        XCTAssertFalse(ClipItem.text("x", sourceBundleID: nil, sourceAppName: ClipItem.screenshotSourceName).isScreenshot)
    }

    func testOwnSourceNamesAreStableAndDistinct() {
        let names = [ClipItem.screenshotSourceName, ClipItem.ownSourceName, ClipItem.editorSourceName, ClipItem.editedSourceName,
                     ClipItem.convertedSourceName, ClipItem.textRecognitionSourceName, ClipItem.colorPickerSourceName]
        XCTAssertEqual(Set(names).count, names.count)
        // 保存済みの履歴と照らすので、値を変えない
        XCTAssertEqual(ClipItem.screenshotSourceName, "スクリーンショット")
        XCTAssertEqual(ClipItem.editorSourceName, "ClipPeek エディタ")
    }

    func testHashesKeepTheirPrefixes() {
        XCTAssertTrue(ClipItem.textHash("a").hasPrefix("t:"))
        XCTAssertTrue(ClipItem.filesHash(["/a"]).hasPrefix("f:"))
        XCTAssertTrue(ClipItem.imageHash(Data([1])).hasPrefix("i:"))
        XCTAssertEqual(ClipItem.textHash("a"), "t:" + ClipItem.sha256Hex(Data("a".utf8)))
    }

    func testRichBlobCountsAsRichTextAndBlob() {
        var item = ClipItem(kind: .text, text: "x", contentHash: ClipItem.textHash("x"))
        XCTAssertFalse(item.hasRichText)
        item.richBlobID = UUID()
        item.imageBlobID = UUID()
        XCTAssertTrue(item.hasRichText)
        XCTAssertEqual(item.blobIDs.count, 2)
    }

    func testOCRTextIsSearchable() throws {
        var item = ClipItem(kind: .image, contentHash: "i:x")
        XCTAssertFalse(item.searchableText.contains("請求書"))
        item.ocrText = "請求書 No.123"
        XCTAssertTrue(item.searchableText.contains("請求書"))
        let data = try JSONEncoder().encode(item)
        XCTAssertEqual(try JSONDecoder().decode(ClipItem.self, from: data).ocrText, "請求書 No.123")
    }

    func testFilesItemFactory() {
        let paths = ["/tmp/b.png", "/tmp/a b.txt"]
        let item = ClipItem.files(paths: paths, sourceBundleID: "io.example", sourceAppName: "Example")
        XCTAssertEqual(item.kind, .file)
        XCTAssertEqual(item.files?.map(\.originalPath), paths)
        XCTAssertEqual(item.sourceBundleID, "io.example")
        XCTAssertEqual(item.sourceAppName, "Example")
        // 保存済みの履歴と照らすので、並びも含めて同じハッシュにする
        XCTAssertEqual(item.contentHash, ClipItem.filesHash(paths))
        XCTAssertNotEqual(item.contentHash, ClipItem.filesHash(paths.reversed()))
        XCTAssertNil(item.imageBlobID)
    }
}

final class PauseStateTests: XCTestCase {
    func testPauseActive() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertFalse(PauseState.none.isActive(at: now))
        XCTAssertTrue(PauseState.once.isActive(at: now))
        XCTAssertTrue(PauseState.indefinite.isActive(at: now))
        XCTAssertTrue(PauseState.until(now.addingTimeInterval(1)).isActive(at: now))
        XCTAssertFalse(PauseState.until(now).isActive(at: now))
    }

    func testPauseStopsCaptureAndUsesOnce() {
        let now = Date(timeIntervalSince1970: 1_000_000)

        // 止めていなければ取り込む
        var p = PauseState.none
        XCTAssertFalse(p.stopsCapture(now: now))
        XCTAssertFalse(p.useOnce())
        XCTAssertEqual(p, .none)

        // 「次の 1 回だけ」は取り込みを始めただけでは使い切らず、記録するところで 1 回だけ使い切る
        p = .once
        XCTAssertFalse(p.stopsCapture(now: now))
        XCTAssertEqual(p, .once)
        XCTAssertTrue(p.useOnce())
        XCTAssertEqual(p, .none)
        XCTAssertFalse(p.useOnce())

        // 時間内は取り込まず、状態も変えない
        let end = now.addingTimeInterval(60)
        p = .until(end)
        XCTAssertTrue(p.stopsCapture(now: now))
        XCTAssertFalse(p.useOnce())
        XCTAssertEqual(p, .until(end))

        // 時間が過ぎていれば取り込み、一時停止を解く
        XCTAssertFalse(p.stopsCapture(now: end.addingTimeInterval(1)))
        XCTAssertEqual(p, .none)

        // 「再開するまで」は何度でも取り込まない
        p = .indefinite
        XCTAssertTrue(p.stopsCapture(now: now))
        XCTAssertTrue(p.stopsCapture(now: now))
        XCTAssertFalse(p.useOnce())
        XCTAssertEqual(p, .indefinite)
    }

    /// 起動し直しても続ける一時停止の保存と復元
    func testPauseStoredValue() {
        let now = Date(timeIntervalSince1970: 1000)
        XCTAssertEqual(PauseState(storedValue: PauseState.indefinite.storedValue, now: now), .indefinite)
        let until = PauseState.until(Date(timeIntervalSince1970: 2000))
        XCTAssertEqual(PauseState(storedValue: until.storedValue, now: now), until)
        // 時間が過ぎたもの、「次の 1 回だけ」、止めていないもの、読めないものは戻さない
        XCTAssertNil(PauseState(storedValue: until.storedValue, now: Date(timeIntervalSince1970: 3000)))
        XCTAssertNil(PauseState.once.storedValue)
        XCTAssertNil(PauseState.none.storedValue)
        XCTAssertNil(PauseState(storedValue: "until:abc", now: now))
        XCTAssertNil(PauseState(storedValue: nil, now: now))
    }
}
