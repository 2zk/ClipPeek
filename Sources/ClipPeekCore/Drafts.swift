import Foundation

/// エディタの下書きと控え（SPEC 4.6「下書き」）。
public struct Draft: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var text: String
    public var savedAt: Date

    public init(id: UUID = UUID(), text: String, savedAt: Date = Date()) {
        self.id = id
        self.text = text
        self.savedAt = savedAt
    }
}

public struct DraftBook: Codable, Equatable, Sendable {
    /// 今の下書き
    public var current: String = ""
    /// 書きかけの控え（最大 10 件、期限なし）
    public var unfinished: [Draft] = []
    /// 貼った後の控え（最大 5 件、7 日）
    public var pasted: [Draft] = []

    public static let unfinishedLimit = 10
    public static let pastedLimit = 5
    public static let pastedLifetime: TimeInterval = 7 * 86400

    public init() {}

    private enum CodingKeys: String, CodingKey { case current, unfinished, pasted }

    /// ない項目は既定値にする（あとから項目を足しても、古い保存データを読めるように）
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        current = try c.decodeIfPresent(String.self, forKey: .current) ?? ""
        unfinished = try c.decodeIfPresent([Draft].self, forKey: .unfinished) ?? []
        pasted = try c.decodeIfPresent([Draft].self, forKey: .pasted) ?? []
    }

    /// 壊れた保存データから、読める分だけを取り出す。何も読めなければ失敗にする
    public static func salvage(_ data: Data) throws -> (value: DraftBook, skipped: Int) {
        struct Partial: Decodable {
            var current: String?
            var unfinished: LossyArray<Draft>?
            var pasted: LossyArray<Draft>?
            var unreadable = 0

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                func part<T: Decodable>(_ key: CodingKeys) -> T? {
                    do { return try c.decodeIfPresent(T.self, forKey: key) } catch { unreadable += 1; return nil }
                }
                current = part(.current)
                unfinished = part(.unfinished)
                pasted = part(.pasted)
            }
        }
        let p = try EncryptedStore.decode(Partial.self, from: data)
        var book = DraftBook()
        book.current = p.current ?? ""
        book.unfinished = p.unfinished?.elements ?? []
        book.pasted = p.pasted?.elements ?? []
        return (book, p.unreadable + (p.unfinished?.skipped ?? 0) + (p.pasted?.skipped ?? 0))
    }

    /// 書きかけの控えがいっぱいか（⌘N / ⌘E の前に知らせるため）
    public func unfinishedIsFull(limit: Int) -> Bool { unfinished.count >= limit }

    /// 今の下書きを「書きかけ」の控えに移す。空なら何もしない。
    /// 書きかけは利用者が消すまで残す（上限を超えても自動では消さない。呼び出し側が知らせる）。
    public mutating func archiveCurrentAsUnfinished(now: Date = Date()) {
        let text = current
        current = ""
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        unfinished.insert(Draft(text: text, savedAt: now), at: 0)
    }

    /// 貼り付けた・コピーした文章を「貼った後」の控えに入れ、今の下書きを空にする。
    public mutating func recordPasted(_ text: String, now: Date = Date(), limit: Int = DraftBook.pastedLimit, lifetime: TimeInterval = DraftBook.pastedLifetime) {
        current = ""
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        pasted.removeAll { $0.text == text }
        pasted.insert(Draft(text: text, savedAt: now), at: 0)
        expire(now: now, limit: limit, lifetime: lifetime)
    }

    /// 貼った後の控えを、件数と期限で片付ける（上限と期限は設定で変えられる。SPEC 11.1）
    public mutating func expire(now: Date = Date(), limit: Int = DraftBook.pastedLimit, lifetime: TimeInterval = DraftBook.pastedLifetime) {
        pasted.removeAll { now.timeIntervalSince($0.savedAt) > lifetime }
        let limit = max(0, limit)
        if pasted.count > limit { pasted = Array(pasted.prefix(limit)) }
    }

    /// 控えを今の下書きに戻す。今の下書きは書きかけの控えに移す。
    public mutating func restore(_ id: UUID, now: Date = Date()) {
        guard let d = (unfinished + pasted).first(where: { $0.id == id }) else { return }
        unfinished.removeAll { $0.id == id }
        pasted.removeAll { $0.id == id }
        archiveCurrentAsUnfinished(now: now)
        current = d.text
    }

    public mutating func remove(_ id: UUID) {
        unfinished.removeAll { $0.id == id }
        pasted.removeAll { $0.id == id }
    }
}
