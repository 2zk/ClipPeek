import CryptoKit
import Foundation

/// 保存したファイルを読めなかった理由。扱いを変えるために分ける
public enum StoreReadError: Error {
    /// ファイルそのものを読めない（権限、ディスクの不調など）。中身は無事かもしれない
    case io(Error)
    /// 復号できない（鍵が違う、壊れている）
    case decrypt(Error)
    /// 復号できたが、中身の形が違う
    case decode(Error)
}

/// 保存したファイルを読んだ結果
public enum StoreLoadResult<Value> {
    /// まだ保存していない
    case missing
    case loaded(Value)
    /// 一部だけ読めた。元のファイルは unreadable/ に写してある
    case partial(Value, skipped: Int)
    /// 最後に保存したものは読めず、その 1 つ前の保存に戻した
    case restoredPrevious(Value)
    /// 読めないので unreadable/ に移した。新しく始めてよい
    case setAside(Error)
    /// 読めないまま元の場所にある。この store からは、上書きしないよう書けなくしてある
    case blocked(Error)
}

/// 履歴などを AES-GCM で暗号化してファイルに保存する（SPEC 10 章）。鍵はアプリ側が渡す。
///
///     format.json        形式の版と、どの鍵で書いたか（平文）
///     items/<id>.enc     履歴の項目。1 件が壊れても、ほかに及ばない
///     blobs/<id>.enc     画像・書式など、項目が指す大きな中身
///     <名前>.enc         スニペットや下書き。<名前>.bak.enc に 1 つ前の保存を残す
///     unreadable/<時刻>/ 読めなかったもの（利用者が消すまで残す）
///
/// どのスレッドから使ってもよい。ただし saveItems は、同時に呼ばないこと（保存の列 1 つから呼ぶ）
public final class EncryptedStore: @unchecked Sendable {
    /// 形式を変えたら上げる。違う版のデータは読まずに unreadable/ へ移す
    public static let formatVersion = 2

    public let directory: URL
    private let key: SymmetricKey
    /// 読めないまま残しているファイルの名前。書くと元の中身を失うので、書かない
    private var blockedNames = Set<String>()
    private let lock = NSLock()
    /// ファイルにある項目の中身（最後に読んだか書いたもの）。変わった分だけを書くために使う。
    /// 起動時の loadItems の後は、saveItems を呼ぶ 1 つの列だけが触る
    private var savedItems: [UUID: ClipItem] = [:]

    private static let itemsName = "items"

    /// 読めないまま残したファイルに書こうとした
    public struct WriteBlocked: Error { public let name: String }

    // MARK: - 開く

    private struct Format: Codable, Equatable {
        var version: Int
        var keyID: String
    }

    public enum OpenResult {
        case ready(EncryptedStore)
        /// 別の鍵か古い形式のデータがあったので、丸ごと unreadable/ に移して空で始めた
        case startedOver(EncryptedStore)
        /// これより新しい ClipPeek のデータ。何も触っていない
        case newerFormat(Int)
    }

    /// 保存先を開く。どの鍵で書いたかを確かめ、読めないデータと混ざらないようにする
    public static func open(directory: URL, key: SymmetricKey, now: Date = Date()) throws -> OpenResult {
        let fm = FileManager.default
        let formatURL = directory.appendingPathComponent("format.json")
        let current = Format(version: formatVersion, keyID: keyID(key))
        var found: Format?
        if fm.fileExists(atPath: formatURL.path) {
            // 開けないときは投げる（何も書かない）。壊れているだけなら書き直す（中身が読めるかは、ファイルごとに確かめる）
            found = try? JSONDecoder().decode(Format.self, from: Data(contentsOf: formatURL, options: []))
            if found == nil { _ = try Data(contentsOf: formatURL) }
        }
        if let found, found.version > formatVersion { return .newerFormat(found.version) }
        // format.json がなく items/ もないのに保存ファイルがある: 版を書く前の形式
        let old = found == nil && !fm.fileExists(atPath: directory.appendingPathComponent(itemsName).path) && !savedNames(in: directory).isEmpty
        let startOver = old || (found != nil && found != current)
        if startOver { try setAsideEverything(in: directory, now: now) }
        let store = try EncryptedStore(directory: directory, key: key)
        if startOver || found != current { try writeDurably(JSONEncoder().encode(current), to: formatURL) }
        store.removeUnfinishedFiles()
        return startOver ? .startedOver(store) : .ready(store)
    }

    /// どの鍵かを見分ける印。鍵そのものは分からない
    static func keyID(_ key: SymmetricKey) -> String {
        HMAC<SHA256>.authenticationCode(for: Data("ClipPeek keyID".utf8), using: key).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    init(directory: URL, key: SymmetricKey) throws {
        self.directory = directory
        self.key = key
        for d in [directory, blobDirectory, itemDirectory] {
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        }
    }

    /// 書いている途中で落ちて残ったものを消す
    private func removeUnfinishedFiles() {
        for d in [directory, blobDirectory, itemDirectory] {
            let files = (try? FileManager.default.contentsOfDirectory(at: d, includingPropertiesForKeys: nil)) ?? []
            for f in files where f.lastPathComponent.hasSuffix(".enc.tmp") { try? FileManager.default.removeItem(at: f) }
        }
    }

    private var blobDirectory: URL { directory.appendingPathComponent("blobs", isDirectory: true) }
    private var itemDirectory: URL { directory.appendingPathComponent(Self.itemsName, isDirectory: true) }

    /// 保存したデータ（鍵やロックのファイルは含めない）
    private static func savedNames(in directory: URL) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasSuffix(".enc") || $0 == itemsName || $0 == "blobs" }
    }

    /// 保存したデータを丸ごと unreadable/<時刻>/ へ移す。
    /// 途中で落ちても次の起動で続きを移せるよう、format.json は最後に移す
    private static func setAsideEverything(in directory: URL, now: Date) throws {
        let fm = FileManager.default
        let to = unused(directory.appendingPathComponent("unreadable").appendingPathComponent(stamp(now)))
        try fm.createDirectory(at: to, withIntermediateDirectories: true)
        for name in savedNames(in: directory) + ["format.json"] {
            let from = directory.appendingPathComponent(name)
            if fm.fileExists(atPath: from.path) { try fm.moveItem(at: from, to: to.appendingPathComponent(name)) }
        }
    }

    private static func stamp(_ now: Date) -> String { String(Int(now.timeIntervalSince1970)) }

    /// まだ使っていない名前。使っていれば番号を足す
    private static func unused(_ url: URL) -> URL {
        let folder = url.deletingLastPathComponent(), ext = url.pathExtension
        let base = url.deletingPathExtension().lastPathComponent
        var candidate = url
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent("\(base)-\(n)")
            if !ext.isEmpty { candidate.appendPathExtension(ext) }
            n += 1
        }
        return candidate
    }

    /// 読めないファイルを残しておく場所（unreadable/<時刻>/元の名前）
    private func asideURL(_ url: URL, now: Date, in subfolder: String = "") throws -> URL {
        let folder = directory.appendingPathComponent("unreadable").appendingPathComponent(Self.stamp(now)).appendingPathComponent(subfolder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return Self.unused(folder.appendingPathComponent(url.lastPathComponent))
    }

    // MARK: - 読めなかったデータを消す（SPEC 10 章）
    // 保存先を開けなかった起動でも消せるよう、store がなくても使える

    /// unreadable/ に残っている量（バイト）。何もなければ nil
    public static func unreadableSize(in directory: URL) -> Int? {
        let root = directory.appendingPathComponent("unreadable", isDirectory: true)
        var found = false, total = 0
        guard FileManager.default.fileExists(atPath: root.path) else { return nil }
        // 中を見られないフォルダも、残っているものとして数える（消せないのに「ない」と見せないように）
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey]) { _, _ in
            found = true
            return true
        }
        while let file = files?.nextObject() as? URL {
            let values = try? file.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            guard values?.isDirectory != true else { continue }
            found = true
            total += values?.fileSize ?? 0
        }
        return found ? total : nil
    }

    /// unreadable/ を丸ごと消す。使っているデータには触れない
    public static func removeUnreadable(in directory: URL) throws {
        do { try FileManager.default.removeItem(at: directory.appendingPathComponent("unreadable", isDirectory: true)) }
        catch CocoaError.fileNoSuchFile {}
    }

    // MARK: - 暗号化とファイル

    public func seal(_ data: Data) throws -> Data {
        guard let combined = try AES.GCM.seal(data, using: key).combined else {
            throw CocoaError(.coderInvalidValue)
        }
        return combined
    }

    public func open(_ data: Data) throws -> Data {
        try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key)
    }

    /// 別の名前で書き切ってから改名する。途中で落ちても、元のファイルか新しいファイルのどちらかが丸ごと残る。
    /// previous を渡すと、置き換える前のファイルをその名前で残す
    static func writeDurably(_ data: Data, to url: URL, previous: URL? = nil) throws {
        func check(_ ok: Bool) throws {
            guard !ok else { return }
            switch errno {
            case ENOSPC, EDQUOT: throw CocoaError(.fileWriteOutOfSpace, userInfo: [NSFilePathErrorKey: url.path])
            case EACCES, EPERM, EROFS: throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: url.path])
            default: throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path, NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(errno))])
            }
        }
        // 名前は決まったものにする（書きかけが残っても、次に書くときに使い回される）
        let temporary = url.appendingPathExtension("tmp")
        let fd = Darwin.open(temporary.path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0o600)
        try check(fd >= 0)
        do {
            defer { close(fd) }
            try data.withUnsafeBytes { buffer in
                var offset = 0
                while offset < buffer.count {
                    let n = Darwin.write(fd, buffer.baseAddress! + offset, buffer.count - offset)
                    if n < 0, errno == EINTR { continue }
                    try check(n > 0)
                    offset += n
                }
            }
            try check(fsync(fd) == 0)
        } catch {
            unlink(temporary.path)
            throw error
        }
        if let previous, FileManager.default.fileExists(atPath: url.path) {
            // 同じ中身を別の名前でも指すようにしてから置き換える（url が無い瞬間を作らない）
            unlink(previous.path)
            if link(url.path, previous.path) != 0 { try check(rename(url.path, previous.path) == 0) }
        }
        try check(rename(temporary.path, url.path) == 0)
    }

    private func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return try seal(encoder.encode(value))
    }

    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        do { return try decoder.decode(T.self, from: data) } catch { throw StoreReadError.decode(error) }
    }

    /// 復号した中身。ファイルがなければ nil。読めなければ StoreReadError
    private func readData(_ url: URL) throws -> Data? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let sealed: Data
        do { sealed = try Data(contentsOf: url) } catch { throw StoreReadError.io(error) }
        do { return try open(sealed) } catch { throw StoreReadError.decrypt(error) }
    }

    // MARK: - 名前の付いたファイル（スニペット、下書き）

    private func url(_ name: String) -> URL { directory.appendingPathComponent(name + ".enc") }
    private func previousURL(_ name: String) -> URL { directory.appendingPathComponent(name + ".bak.enc") }

    /// 読めないまま残していて、書けないファイルか
    public func isBlocked(_ name: String) -> Bool { lock.withLock { blockedNames.contains(name) } }

    /// 書く。1 つ前の保存を控えに残す。
    /// keepsPrevious が false なら控えも消す（利用者が消した内容を、控えに残さないため）
    public func write<T: Encodable>(_ value: T, name: String, keepsPrevious: Bool = true) throws {
        guard !isBlocked(name) else { throw WriteBlocked(name: name) }
        try Self.writeDurably(encode(value), to: url(name), previous: keepsPrevious ? previousURL(name) : nil)
        if !keepsPrevious { try? FileManager.default.removeItem(at: previousURL(name)) }
    }

    /// 起動時の読み込み。読めないファイルを、上書きや移動で失わないようにする。
    /// - 開けない（権限など）: そのまま残し、この store からは書かない
    /// - 形が違い、salvage があるとき: 元のファイルを写してから、読める分だけを読む
    /// - 復号できない・形が違う: unreadable/ に移し、1 つ前の保存を読む。移せなければ、書かない
    public func load<T: Decodable>(_ type: T.Type, name: String, now: Date = Date(),
                                   salvage: ((Data) throws -> (value: T, skipped: Int))? = nil) -> StoreLoadResult<T> {
        let main = url(name), previous = previousURL(name)
        var failure: Error?
        do {
            if let data = try readData(main) {
                do { return .loaded(try Self.decode(T.self, from: data)) } catch {
                    guard let salvage, let saved = try? salvage(data) else { throw error }
                    do { try FileManager.default.copyItem(at: main, to: asideURL(main, now: now)) } catch { return block(name, error) }
                    return .partial(saved.value, skipped: saved.skipped)
                }
            }
        } catch StoreReadError.io(let error) {
            return block(name, error)
        } catch {
            do { try FileManager.default.moveItem(at: main, to: asideURL(main, now: now)) } catch { return block(name, error) }
            failure = error
        }
        // 最後の保存がないか、読めない: 1 つ前の保存に戻す
        do {
            guard let data = try readData(previous) else { return failure.map { .setAside($0) } ?? .missing }
            return .restoredPrevious(try Self.decode(T.self, from: data))
        } catch StoreReadError.io(let error) {
            return block(name, error)
        } catch {
            do { try FileManager.default.moveItem(at: previous, to: asideURL(previous, now: now)) } catch { return block(name, error) }
            return .setAside(failure ?? error)
        }
    }

    private func block<T>(_ name: String, _ error: Error) -> StoreLoadResult<T> {
        lock.withLock { _ = blockedNames.insert(name) }
        return .blocked(error)
    }

    // MARK: - 履歴の項目（1 件 1 ファイル）

    public struct ItemsLoad {
        /// 読めた項目（新しい順）
        public var items: [ClipItem] = []
        /// 壊れていて unreadable/ に移した数
        public var setAside = 0
        /// 開けず、そのまま残した数。どの画像を使っているか分からないので、画像の片付けはしない
        public var unopened = 0
        /// フォルダを読めなかった。この起動中は書かない
        public var blocked: Error?
    }

    /// 履歴の項目をすべて読む。起動時に 1 回呼ぶ
    public func loadItems(now: Date = Date()) -> ItemsLoad {
        var result = ItemsLoad()
        let files: [URL]
        do { files = try FileManager.default.contentsOfDirectory(at: itemDirectory, includingPropertiesForKeys: nil) } catch {
            lock.withLock { _ = blockedNames.insert(Self.itemsName) }
            result.blocked = error
            return result
        }
        for file in files where file.pathExtension == "enc" {
            do {
                guard let data = try readData(file) else { continue }
                let item = try Self.decode(ClipItem.self, from: data)
                guard itemURL(item.id).lastPathComponent == file.lastPathComponent else { throw StoreReadError.decode(CocoaError(.coderInvalidValue)) }
                savedItems[item.id] = item
                result.items.append(item)
            } catch StoreReadError.io {
                result.unopened += 1
            } catch {
                do {
                    try FileManager.default.moveItem(at: file, to: asideURL(file, now: now))
                    result.setAside += 1
                } catch { result.unopened += 1 }
            }
        }
        result.items.sort { $0.createdAt > $1.createdAt }
        return result
    }

    /// 前に読んだか書いたものと比べて、変わった項目だけを書き、なくなった項目のファイルを消す。
    /// 書けなかった項目は覚えないので、次に呼んだときにまた書く。同時に呼ばないこと
    public func saveItems(_ items: [ClipItem]) throws {
        guard !isBlocked(Self.itemsName) else { throw WriteBlocked(name: Self.itemsName) }
        var failure: Error?
        // 消すほうを先にする（ディスクがいっぱいでも、消した内容を残さない）
        let ids = Set(items.map(\.id))
        for id in savedItems.keys.filter({ !ids.contains($0) }) {
            do {
                try FileManager.default.removeItem(at: itemURL(id))
                savedItems[id] = nil
            } catch CocoaError.fileNoSuchFile {
                savedItems[id] = nil
            } catch { failure = error }
        }
        for item in items where savedItems[item.id] != item {
            do {
                try Self.writeDurably(encode(item), to: itemURL(item.id))
                savedItems[item.id] = item
            } catch { failure = error }
        }
        if let failure { throw failure }
    }

    /// 履歴の項目を書けない状態か
    public var itemsBlocked: Bool { isBlocked(Self.itemsName) }

    private func itemURL(_ id: UUID) -> URL { itemDirectory.appendingPathComponent(id.uuidString + ".enc") }

    // MARK: - 画像など

    public func writeBlob(_ data: Data, id: UUID) throws {
        try Self.writeDurably(seal(data), to: blobURL(id))
    }

    public func readBlob(id: UUID) -> Data? {
        guard let d = try? Data(contentsOf: blobURL(id)) else { return nil }
        return try? open(d)
    }

    public func deleteBlob(id: UUID) {
        try? FileManager.default.removeItem(at: blobURL(id))
    }

    /// どの項目からも参照されていない画像を片付ける。
    /// setAside: 壊れた項目を退避した起動では true にする。その項目の画像かもしれないので、消さずに unreadable/ へ移す
    public func removeOrphanBlobs(keeping ids: Set<UUID>, setAside: Bool = false, now: Date = Date()) {
        guard let files = try? FileManager.default.contentsOfDirectory(at: blobDirectory, includingPropertiesForKeys: nil) else { return }
        for f in files {
            guard let id = UUID(uuidString: f.deletingPathExtension().lastPathComponent), !ids.contains(id) else { continue }
            if setAside {
                // 移せなければ残す（次の起動で片付く）
                if let to = try? asideURL(f, now: now, in: "blobs") { try? FileManager.default.moveItem(at: f, to: to) }
            } else {
                try? FileManager.default.removeItem(at: f)
            }
        }
    }

    private func blobURL(_ id: UUID) -> URL { blobDirectory.appendingPathComponent(id.uuidString + ".enc") }
}
