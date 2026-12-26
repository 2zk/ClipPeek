import XCTest
@testable import ClipPeekCore

/// 履歴とピン留めの書き出し（SPEC 10 章）
final class HistoryArchiveTests: XCTestCase {
    private func sampleItems() -> (items: [ClipItem], blobs: [UUID: Data]) {
        var text = ClipItem(kind: .text, text: "こんにちは", contentHash: ClipItem.textHash("こんにちは"))
        text.pinned = true
        text.pinOrder = 3
        text.name = "あいさつ"
        var image = ClipItem(kind: .image, contentHash: "i:abc")
        let img = UUID(), orig = UUID(), doc = UUID()
        image.imageBlobID = img
        image.originalImageBlobID = orig
        image.annotationBlobID = doc
        return ([text, image], [img: Data([1, 2, 3]), orig: Data([9]), doc: Data([8])])
    }

    /// 書き出して、そのファイルを渡す
    private func withArchive(_ items: [ClipItem], _ blobs: [UUID: Data], _ body: (URL, Int) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("a.\(HistoryArchive.fileExtension)")
        let n = try HistoryArchive.write(items: items, to: url, password: "correct horse", iterations: 1_000) { blobs[$0] }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), [url.lastPathComponent], "書きかけのファイルを残さない")
        try body(url, n)
    }

    private func read(_ url: URL, _ password: String = "correct horse", existing: Set<String> = []) throws -> (HistoryArchive.Imported, [UUID: Data]) {
        var blobs: [UUID: Data] = [:]
        let r = try HistoryArchive.read(from: url, password: password, existingHashes: existing) { blobs[$1] = $0; return true }
        return (r, blobs)
    }

    private func assertRejects(_ url: URL, _ data: Data, _ error: HistoryArchive.ArchiveError, _ message: String, line: UInt = #line) throws {
        try data.write(to: url)
        XCTAssertThrowsError(try read(url), message, line: line) { XCTAssertEqual($0 as? HistoryArchive.ArchiveError, error, message, line: line) }
    }

    func testArchiveRoundTripExcludesOriginalImages() throws {
        let (items, blobs) = sampleItems()
        try withArchive(items, blobs) { url, n in
            XCTAssertEqual(n, 2)
            XCTAssertNil(try Data(contentsOf: url).range(of: Data("こんにちは".utf8)), "中身が平文で入っていない")
            let (r, saved) = try read(url)
            XCTAssertEqual(r.skipped, 0)
            XCTAssertEqual(r.items.map(\.text), items.map(\.text))
            XCTAssertEqual(r.items[0].name, "あいさつ")
            // 編集前の画像と注釈は含めない
            XCTAssertNil(r.items[1].originalImageBlobID)
            XCTAssertNil(r.items[1].annotationBlobID)
            // id は振り直す
            XCTAssertNotEqual(r.items[1].id, items[1].id)
            XCTAssertNotEqual(r.items[1].imageBlobID, items[1].imageBlobID)
            XCTAssertEqual(saved, [try XCTUnwrap(r.items[1].imageBlobID): Data([1, 2, 3])])
        }
    }

    func testArchiveRejectsWrongPasswordAndOtherFiles() throws {
        try withArchive([], [:]) { url, _ in
            XCTAssertThrowsError(try read(url, "password2")) { XCTAssertEqual($0 as? HistoryArchive.ArchiveError, .wrongPassword) }
            let good = try Data(contentsOf: url)
            try assertRejects(url, Data("hello world, not an archive, just some text".utf8), .notArchive, "ほかのファイル")
            try assertRejects(url, Data(), .notArchive, "空のファイル")
            var other = good
            other[7] = UInt8(ascii: "1")
            try assertRejects(url, other, .unsupportedVersion(1), "前の形式")
        }
    }

    /// 途中で切れた・並べ替えた・書き換えたファイルを、一部だけ読めたことにしない
    func testArchiveRejectsDamagedFiles() throws {
        let images = (0..<3).map { n -> (ClipItem, UUID, Data) in
            var i = ClipItem(kind: .image, contentHash: "i:\(n)")
            let id = UUID()
            i.imageBlobID = id
            return (i, id, Data(repeating: UInt8(n), count: 100))
        }
        try withArchive(images.map(\.0), Dictionary(uniqueKeysWithValues: images.map { ($0.1, $0.2) })) { url, _ in
            let good = try Data(contentsOf: url)
            // 記録に分ける
            var records: [Range<Int>] = []
            var at = 28
            while at < good.count {
                let length = good[at..<(at + 4)].reduce(0) { $0 << 8 | Int($1) }
                records.append(at..<(at + 5 + length))
                at += 5 + length
            }
            XCTAssertEqual(records.count, 5)
            func file(_ order: [Int]) -> Data { order.reduce(good.prefix(28)) { $0 + good[records[$1]] } }
            XCTAssertEqual(file([0, 1, 2, 3, 4]), good)
            try assertRejects(url, file([0, 1, 2, 3]), .damaged, "終わりの記録がない")
            try assertRejects(url, file([0, 2, 1, 3, 4]), .damaged, "並べ替え")
            try assertRejects(url, file([0, 1, 3, 4]), .damaged, "抜け")
            try assertRejects(url, good.dropLast(10), .damaged, "途中で切れた")
            var flipped = good
            flipped[records[2].upperBound - 1] ^= 0xFF
            try assertRejects(url, flipped, .damaged, "書き換え")
            var huge = good
            huge.replaceSubrange(records[1].lowerBound..<(records[1].lowerBound + 4), with: [0xFF, 0xFF, 0xFF, 0xFF])
            try assertRejects(url, huge, .damaged, "長さが大きすぎる")
        }
    }

    /// 中身を読めなかった画像の項目は、数にも入れず、読み込んでも足さない。保存できなかった画像の項目も足さない
    func testArchiveDropsImagesWithoutContent() throws {
        let (items, blobs) = sampleItems()
        try withArchive(items, [:]) { url, n in
            XCTAssertEqual(n, 1)
            let (r, _) = try read(url)
            XCTAssertEqual(r.items.map(\.kind), [.text])
            XCTAssertEqual(r.skipped, 1)
        }
        try withArchive(items, blobs) { url, _ in
            let r = try HistoryArchive.read(from: url, password: "correct horse", existingHashes: []) { _, _ in false }
            XCTAssertEqual(r.items.map(\.kind), [.text])
        }
    }

    func testArchiveSkipsDuplicatesWithoutSavingTheirImages() throws {
        let (items, blobs) = sampleItems()
        try withArchive([items[0], items[1], items[0]], blobs) { url, _ in
            let (r, saved) = try read(url, existing: ["i:abc"])
            XCTAssertEqual(r.items.map(\.text), ["こんにちは"])
            XCTAssertEqual(r.skipped, 2)
            XCTAssertTrue(saved.isEmpty)
        }
    }

    /// 前からあるファイルに書き出すと置き換える
    func testArchiveReplacesExistingFile() throws {
        let (items, blobs) = sampleItems()
        try withArchive(items, blobs) { url, _ in
            try HistoryArchive.write(items: [items[0]], to: url, password: "another one", iterations: 1_000) { _ in nil }
            XCTAssertEqual(try read(url, "another one").0.items.count, 1)
        }
    }
}
