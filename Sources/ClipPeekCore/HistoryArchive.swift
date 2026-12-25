import CommonCrypto
import CryptoKit
import Foundation

/// 履歴とピン留めの書き出し・読み込み（SPEC 10 章）。パスワードがないと開けないファイルにする。
/// 画像が何 GB あってもメモリに載せるのは 1 枚ずつにするため、小さな記録を並べた形にする。
///
///     印（8 バイト）、鍵を作る繰り返しの回数（4）、ソルト（16）
///     記録の列: 長さ（4）、種類（1）、AES-GCM で暗号化した中身
///         items  項目の一覧（圧縮した plist）。初めに 1 つ
///         blob   画像か書式 1 つ（id 16 バイト＋中身）
///         end    blob の数（8）。最後に 1 つ
///
/// 鍵はパスワードから PBKDF2-SHA256 で作る。通し番号と種類も一緒に認証するので、
/// 記録の並べ替え・抜け・途中で切れたことを見つけられる
public enum HistoryArchive {
    public static let fileExtension = "clippeekhistory"
    /// 最後の 1 文字が形式の版
    private static let magicPrefix = Data("CLPKHIS".utf8)
    static let version = 2
    /// OWASP の勧める PBKDF2-HMAC-SHA256 の回数（60 万回）
    public static let defaultIterations: UInt32 = 600_000
    public static let minimumPasswordLength = 8

    private enum Kind: UInt8 { case items = 1, blob = 2, end = 3 }

    private struct Manifest: Codable {
        var exportedAt: Date
        var items: [ClipItem]
    }

    public enum ArchiveError: Error, Equatable {
        case notArchive
        case wrongPassword
        case unsupportedVersion(Int)
        case damaged
        case failed

        public var message: Bilingual {
            switch self {
            case .notArchive: return Bilingual("ClipPeek の履歴を書き出したファイルではありません", "This isn’t a ClipPeek history file")
            case .wrongPassword: return Bilingual("パスワードが違うか、ファイルが壊れています", "The password is wrong or the file is damaged")
            case .unsupportedVersion(let v): return Bilingual("この版の ClipPeek では読めない形式（\(v)）のファイルです", "This version of ClipPeek can’t read this file format (\(v))")
            case .damaged: return Bilingual("ファイルが途中で切れているか、壊れています", "The file is incomplete or damaged")
            case .failed: return Bilingual("ファイルを作れませんでした", "The file couldn’t be created")
            }
        }
    }

    // MARK: - 書き出し

    /// 項目と、項目が使う画像・書式を書き出し、書いた項目の数を返す。途中で失敗したら、url には何も残さない。
    /// 注釈を直すための編集前の画像と注釈は含めない（書き出すのは編集後の画像だけ。SPEC 9.2）
    @discardableResult
    public static func write(items: [ClipItem], to url: URL, password: String, iterations: UInt32 = defaultIterations,
                             now: Date = Date(), blob: (UUID) -> Data?) throws -> Int {
        let fm = FileManager.default
        // 同じディスクの一時的な場所で書き切ってから移す
        let folder = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
        defer { try? fm.removeItem(at: folder) }
        let temporary = folder.appendingPathComponent("archive")
        guard fm.createFile(atPath: temporary.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw ArchiveError.failed }
        let file = try FileHandle(forWritingTo: temporary)
        defer { try? file.close() }

        var salt = Data(count: 16)
        guard salt.withUnsafeMutableBytes({ SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }) == errSecSuccess else { throw ArchiveError.failed }
        let key = try deriveKey(password: password, salt: salt, iterations: iterations)
        try file.write(contentsOf: magicPrefix + Data(String(version).utf8) + bytes(iterations) + salt)
        var index: UInt64 = 0
        func add(_ kind: Kind, _ data: Data) throws {
            guard let sealed = try AES.GCM.seal(data, using: key, authenticating: context(index, kind)).combined,
                  let length = UInt32(exactly: sealed.count) else { throw ArchiveError.failed }
            try file.write(contentsOf: bytes(length) + [kind.rawValue])
            try file.write(contentsOf: sealed)
            index += 1
        }

        let cleaned = items.map { item -> ClipItem in
            var i = item
            i.originalImageBlobID = nil
            i.annotationBlobID = nil
            return i
        }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let plist = try encoder.encode(Manifest(exportedAt: now, items: cleaned))
        try add(.items, (plist as NSData).compressed(using: .lzfse) as Data)
        var written = Set<UUID>()
        for id in cleaned.flatMap(\.blobIDs) where !written.contains(id) {
            // 読めなかったものは飛ばす（読み込むときに、中身のない画像の項目を足さない）
            try autoreleasepool {
                guard let data = blob(id) else { return }
                try add(.blob, withUnsafeBytes(of: id.uuid) { Data($0) } + data)
                written.insert(id)
            }
        }
        try add(.end, bytes(UInt64(written.count)))
        try file.synchronize()
        if fm.fileExists(atPath: url.path) {
            _ = try fm.replaceItemAt(url, withItemAt: temporary)
        } else {
            try fm.moveItem(at: temporary, to: url)
        }
        return cleaned.filter { $0.kind != .image || $0.imageBlobID.map(written.contains) == true }.count
    }

    // MARK: - 読み込み

    public struct Imported {
        /// 足す項目。項目と画像には新しい id を振ってある（今の履歴の id とぶつからないように）
        public var items: [ClipItem]
        /// 同じ内容がすでにある、または画像の中身がないので足さない数
        public var skipped: Int
    }

    /// 読み込む。existingHashes にある内容と同じものは足さない。
    /// 使う画像・書式だけを、1 つずつ save に渡す（保存できなければ false を返す）。
    /// 投げたときは、それまでに save へ渡したものを呼び出し側で消すこと
    public static func read(from url: URL, password: String, existingHashes: Set<String>,
                            save: (Data, UUID) -> Bool) throws -> Imported {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var remaining = try file.seekToEnd()
        try file.seek(toOffset: 0)
        func take(_ count: Int) throws -> Data {
            // 壊れた長さで、ファイルより大きなメモリを取らない
            guard UInt64(count) <= remaining else { throw ArchiveError.damaged }
            guard count > 0 else { return Data() }
            guard let d = try file.read(upToCount: count), d.count == count else { throw ArchiveError.damaged }
            remaining -= UInt64(count)
            return d
        }

        guard remaining > 28, try take(magicPrefix.count) == magicPrefix,
              let found = Int(String(decoding: try take(1), as: UTF8.self)) else { throw ArchiveError.notArchive }
        guard found == version else { throw ArchiveError.unsupportedVersion(found) }
        let iterations = UInt32(number(try take(4)))
        // 壊れたファイルで、極端な回数の計算をしない
        guard (1_000...10_000_000).contains(iterations) else { throw ArchiveError.notArchive }
        let key = try deriveKey(password: password, salt: try take(16), iterations: iterations)
        var index: UInt64 = 0
        func next() throws -> (kind: Kind, data: Data) {
            let length = Int(number(try take(4)))
            guard let kind = Kind(rawValue: try take(1)[0]) else { throw ArchiveError.damaged }
            guard let box = try? AES.GCM.SealedBox(combined: try take(length)),
                  let data = try? AES.GCM.open(box, using: key, authenticating: context(index, kind)) else {
                // 初めの記録が開けないのは、たいていパスワードの違い
                throw index == 0 ? ArchiveError.wrongPassword : ArchiveError.damaged
            }
            index += 1
            return (kind, data)
        }

        let first = try next()
        guard first.kind == .items, let plist = try? (first.data as NSData).decompressed(using: .lzfse) as Data,
              let manifest = try? PropertyListDecoder().decode(Manifest.self, from: plist) else { throw ArchiveError.damaged }

        // 足す項目と、そのために要る画像・書式（元の id → 新しい id）
        var seen = existingHashes
        var wanted: [UUID: UUID] = [:]
        var items: [ClipItem] = []
        var skipped = 0
        for var item in manifest.items {
            guard seen.insert(item.contentHash).inserted else { skipped += 1; continue }
            item.id = UUID()
            item.originalImageBlobID = nil
            item.annotationBlobID = nil
            for id in item.blobIDs { wanted[id] = UUID() }
            items.append(item)
        }

        var saved = Set<UUID>()
        var count: UInt64 = 0
        var finished = false
        while !finished {
            try autoreleasepool {
                let (kind, data) = try next()
                switch kind {
                case .items:
                    throw ArchiveError.damaged
                case .blob:
                    count += 1
                    guard data.count >= 16 else { throw ArchiveError.damaged }
                    let id = data.prefix(16).withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
                    if let new = wanted[id], save(data.dropFirst(16), new) { saved.insert(id) }
                case .end:
                    guard number(data) == count else { throw ArchiveError.damaged }
                    finished = true
                }
            }
        }

        let ready = items.compactMap { item -> ClipItem? in
            var i = item
            i.imageBlobID = item.imageBlobID.flatMap { saved.contains($0) ? wanted[$0] : nil }
            i.richBlobID = item.richBlobID.flatMap { saved.contains($0) ? wanted[$0] : nil }
            // 中身のない画像の項目は足さない
            return i.kind == .image && i.imageBlobID == nil ? nil : i
        }
        return Imported(items: ready, skipped: skipped + items.count - ready.count)
    }

    // MARK: - 部品

    private static func bytes<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }

    private static func number(_ data: Data) -> UInt64 { data.reduce(0) { $0 << 8 | UInt64($1) } }

    /// 暗号化した中身と一緒に認証する、記録の位置と種類
    private static func context(_ index: UInt64, _ kind: Kind) -> Data { bytes(index) + [kind.rawValue] }

    static func deriveKey(password: String, salt: Data, iterations: UInt32) throws -> SymmetricKey {
        var derived = Data(count: 32)
        let pw = Array(password.utf8)
        let status = derived.withUnsafeMutableBytes { out in
            salt.withUnsafeBytes { s in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pw.map { Int8(bitPattern: $0) }, pw.count,
                                     s.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                     CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), iterations,
                                     out.bindMemory(to: UInt8.self).baseAddress, 32)
            }
        }
        guard status == kCCSuccess else { throw ArchiveError.failed }
        return SymmetricKey(data: derived)
    }
}
