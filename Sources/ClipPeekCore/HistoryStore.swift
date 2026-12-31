import Foundation

/// 履歴の記録ルール（SPEC 5.4）、ピン留め（5.5）、検索（5.6）、削除と取り消し（5.9）を持つ。
/// 保存やクリップボードには触れない純粋なロジック。
public final class HistoryStore {
    public private(set) var items: [ClipItem] {
        didSet {
            if items.count < indexedCount { searchIndex.keepOnly(items) }
            indexedCount = items.count
        }
    }
    /// 検索用にそろえた文字
    private var searchIndex = SearchIndex()
    /// 前に items が変わったときの件数（減ったときだけ、消えた項目のものを片付ける）
    private var indexedCount = 0
    public var limits: HistoryLimits
    public var sortOrder: HistorySortOrder
    /// 「重複も別項目として残す」
    public var keepDuplicates: Bool

    /// 削除の取り消し（直近 10 回、10 分以内）
    private var undoStack: [(date: Date, items: [ClipItem])] = []
    /// 控えの上限を超えて押し出され、もう戻せない項目。中身の画像を消すために、expiredUndoItems で渡すまで持つ
    private var pushedOut: [ClipItem] = []
    /// まとめて消し、「取り消す」を出している間だけ戻せる項目（SPEC 5.4）。⌘Z では戻さない
    private var cleared: [UUID: [ClipItem]] = [:]
    public static let undoLimit = 10
    public static let undoWindow: TimeInterval = 10 * 60

    public init(items: [ClipItem] = [], limits: HistoryLimits = HistoryLimits(), sortOrder: HistorySortOrder = .lastUsed, keepDuplicates: Bool = false) {
        self.items = items
        indexedCount = items.count
        self.limits = limits
        self.sortOrder = sortOrder
        self.keepDuplicates = keepDuplicates
    }

    public enum AddResult: Equatable {
        /// 新しい項目として加えた
        case added(UUID)
        /// 同じ内容の項目を先頭に移した（新しい項目は捨てる）
        case movedExisting(UUID)
        /// 同じ内容がピン留めにあったので、何も変えなかった
        case matchedPinned(UUID)
    }

    /// 項目を加える。重複のときは、呼び出し側が新しい項目のための画像などを捨てる。
    @discardableResult
    public func add(_ item: ClipItem, now: Date = Date()) -> AddResult {
        if let idx = items.firstIndex(where: { $0.contentHash == item.contentHash }) {
            let existing = items[idx]
            if existing.pinned {
                return .matchedPinned(existing.id)
            }
            if !keepDuplicates {
                var moved = existing
                moved.createdAt = now
                moved.lastUsedAt = now
                moved.sourceBundleID = item.sourceBundleID
                moved.sourceAppName = item.sourceAppName
                items.moveToFront(from: idx, as: moved)
                return .movedExisting(moved.id)
            }
        }
        var newItem = item
        newItem.lastUsedAt = now
        newItem.createdAt = now
        items.insert(newItem, at: 0)
        return .added(newItem.id)
    }

    public func item(id: UUID) -> ClipItem? {
        items.first { $0.id == id }
    }

    /// 消した後、まだ戻せる項目（⌘Z と、まとめて消した直後の「取り消す」）
    public var restorableItems: [ClipItem] { itemsHeldForUndo + cleared.values.flatMap { $0 } }

    /// 消した後、まだ戻せる項目も含めて探す
    public func itemOrHeld(id: UUID) -> ClipItem? {
        item(id: id) ?? restorableItems.first { $0.id == id }
    }

    /// 項目の内容を入れ替える。消した後の項目は、取り消しの控えの中で入れ替える
    /// （塗りつぶす前の画像が、⌘Z や「取り消す」で戻ってこないように）
    public func update(_ item: ClipItem) {
        if let idx = items.firstIndex(where: { $0.id == item.id }) {
            items[idx] = item
            forgetOldSearchText(item)
            return
        }
        for n in undoStack.indices {
            if let idx = undoStack[n].items.firstIndex(where: { $0.id == item.id }) { undoStack[n].items[idx] = item }
        }
        for key in cleared.keys {
            if let idx = cleared[key]?.firstIndex(where: { $0.id == item.id }) { cleared[key]?[idx] = item }
        }
    }

    /// 塗りつぶす前の画像から読み取った文字や、外した名前などを、検索用の写しに残さない
    private func forgetOldSearchText(_ item: ClipItem) {
        if !searchIndex.has(item) { searchIndex.remove(item.id) }
    }

    /// 貼り付けたときに呼ぶ。「最後に使った順」では先頭に移る。
    public func markUsed(_ id: UUID, now: Date = Date()) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].lastUsedAt = now
    }

    /// 貼り付けた項目を、コピーし直したときと同じく先頭に移す（「コピーした順」でも先頭に来る）
    public func touch(_ id: UUID, now: Date = Date()) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        var item = items[idx]
        item.createdAt = now
        item.lastUsedAt = now
        items.moveToFront(from: idx, as: item)
    }

    // MARK: - 一覧

    /// タブと検索語で絞り込んだ一覧。ピン留めした項目を先に並べる。
    public func list(tab: HistoryTab?, query: String = "") -> [ClipItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let search = q.isEmpty ? nil : SearchQuery(q)
        let filtered = items.filter { item in
            if let tab, !tab.contains(item) { return false }
            return search?.matches(folded: searchIndex.folded(item)) ?? true
        }
        let pinned = filtered.filter(\.pinned).sorted { $0.pinOrder < $1.pinOrder }
        let rest = filtered.filter { !$0.pinned }.sorted { a, b in
            switch sortOrder {
            case .lastUsed: return a.lastUsedAt > b.lastUsedAt
            case .copied: return a.createdAt > b.createdAt
            }
        }
        return pinned + rest
    }

    /// 空白で区切った語をすべて含むか。大文字・小文字、全角・半角、かな・カナを区別しない。
    /// 続けて多くの文字列と比べるときは、SearchQuery を 1 つ作って使い回す
    public static func matches(_ text: String, query: String) -> Bool { SearchQuery(query).matches(text) }

    // MARK: - 検索の用意

    /// まだ検索の用意をしていない項目。裏で PreparedSearch にして、addPrepared に渡す。
    /// 用意が間に合わなかった項目は、検索したときにその場で用意する
    public var itemsToPrepare: [ClipItem] { items.filter { !searchIndex.has($0) } }

    /// 裏で用意したものを覚える。その間に消えた項目と、内容の変わった項目のものは捨てる
    public func addPrepared(_ prepared: PreparedSearch) {
        let entries = Dictionary(prepared.entries.map { ($0.item.id, $0) }, uniquingKeysWith: { a, _ in a })
        for item in items {
            if let e = entries[item.id], e.isCurrent(for: item) { searchIndex.insert(e) }
        }
    }

    /// 検索の用意が済んでいる件数（試験用）
    var preparedCount: Int { searchIndex.count }

    // MARK: - ピン留め

    public func togglePin(_ ids: [UUID]) {
        let shouldPin = ids.contains { id in !(item(id: id)?.pinned ?? true) }
        var nextOrder = (items.filter(\.pinned).map(\.pinOrder).max() ?? -1) + 1
        for id in ids {
            guard let idx = items.firstIndex(where: { $0.id == id }) else { continue }
            if shouldPin, !items[idx].pinned {
                items[idx].pinned = true
                items[idx].pinOrder = nextOrder
                nextOrder += 1
            } else if !shouldPin {
                items[idx].pinned = false
                items[idx].name = nil
                forgetOldSearchText(items[idx])
            }
        }
    }

    /// ピン留めした項目を、ドラッグで並べ替える（SPEC 5.5）。
    /// moving を、before の前（nil なら最後）に、選んだ順を保って移す。ピン留めしていないものは動かさない
    public func movePinned(_ moving: [UUID], before: UUID?) {
        var order = items.filter(\.pinned).sorted { $0.pinOrder < $1.pinOrder }.map(\.id)
        let set = Set(moving)
        let moved = order.filter { set.contains($0) }
        guard !moved.isEmpty else { return }
        if let before, set.contains(before) { return }
        order.removeAll { set.contains($0) }
        let at = before.flatMap { order.firstIndex(of: $0) } ?? order.count
        order.insert(contentsOf: moved, at: at)
        for (n, id) in order.enumerated() {
            if let idx = items.firstIndex(where: { $0.id == id }) { items[idx].pinOrder = n }
        }
    }

    public func rename(_ id: UUID, to name: String?) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        items[idx].name = (trimmed?.isEmpty ?? true) ? nil : trimmed
        forgetOldSearchText(items[idx])
    }

    // MARK: - 削除と取り消し

    /// 項目を消す。⌘Z で戻せるよう控えておく。
    @discardableResult
    public func delete(_ ids: [UUID], now: Date = Date()) -> [ClipItem] {
        let idSet = Set(ids)
        let removed = items.filter { idSet.contains($0.id) }
        guard !removed.isEmpty else { return [] }
        items.removeAll { idSet.contains($0.id) }
        undoStack.append((now, removed))
        if undoStack.count > HistoryStore.undoLimit {
            let extra = undoStack.count - HistoryStore.undoLimit
            pushedOut += undoStack.prefix(extra).flatMap(\.items)
            undoStack.removeFirst(extra)
        }
        return removed
    }

    /// 取り消しの控えを残さずに外す（保存に失敗した項目など、利用者が消したのではないもの）
    public func remove(_ ids: [UUID]) {
        let idSet = Set(ids)
        items.removeAll { idSet.contains($0.id) }
    }

    /// 直前の削除を戻す。戻した項目を返す。10 分を過ぎたものは戻せない。
    public func undoDelete(now: Date = Date()) -> [ClipItem]? {
        undoDeleteMerging(now: now)?.restored
    }

    /// 直前の削除を戻す。戻した項目と、重複のために外した項目（呼び出し側で中身の画像を消す）を返す
    public func undoDeleteMerging(now: Date = Date()) -> (restored: [ClipItem], dropped: [ClipItem])? {
        undoStack.removeAll { now.timeIntervalSince($0.date) > HistoryStore.undoWindow }
        guard let last = undoStack.popLast() else { return nil }
        let merged = mergeRestored(last.items)
        items.append(contentsOf: merged.restore)
        return (merged.restore, merged.dropped)
    }

    /// 戻す項目のうち、同じ内容が（消した後にまたコピーされて）履歴にあるものの扱いを決める（重複を残さない設定のとき）。
    /// ピン留めか名前を付けた項目は戻して、今ある同じ内容の項目を外す。それ以外は戻さず、今ある項目を残す。
    /// 戻す項目と、外した項目（戻さなかったものと、外した今の項目）を返す
    private func mergeRestored(_ candidates: [ClipItem]) -> (restore: [ClipItem], dropped: [ClipItem]) {
        let existingIDs = Set(items.map(\.id))
        var restore: [ClipItem] = []
        var dropped: [ClipItem] = []
        for c in candidates where !existingIDs.contains(c.id) {
            guard !keepDuplicates, let i = items.firstIndex(where: { $0.contentHash == c.contentHash }) else {
                restore.append(c)
                continue
            }
            if c.pinned || c.name != nil, !items[i].pinned {
                dropped.append(items.remove(at: i))
                restore.append(c)
            } else {
                dropped.append(c)
            }
        }
        return (restore, dropped)
    }

    /// 期限（10 分）内に取り消せる削除があるか
    public func hasUndoableDelete(now: Date = Date()) -> Bool {
        undoStack.contains { now.timeIntervalSince($0.date) <= HistoryStore.undoWindow }
    }

    /// 取り消しの控えから、期限切れのものを外して返す（中身の画像を消すため）。
    /// 控えの上限（10 回分）を超えて押し出されたものも、一度だけ返す
    public func expiredUndoItems(now: Date = Date()) -> [ClipItem] {
        let pushedOut = pushedOut
        self.pushedOut = []
        let expired = undoStack.filter { now.timeIntervalSince($0.date) > HistoryStore.undoWindow }
        undoStack.removeAll { now.timeIntervalSince($0.date) > HistoryStore.undoWindow }
        return pushedOut + expired.flatMap(\.items)
    }

    /// 取り消しの控えにある項目（画像の中身を消さないために使う）
    public var itemsHeldForUndo: [ClipItem] { undoStack.flatMap(\.items) }

    /// 一覧か取り消しの控えにある項目の id。これらの項目の画像は、まだ消してはいけない
    public var idsInUse: Set<UUID> { Set(items.map(\.id)).union(itemsHeldForUndo.map(\.id)) }

    /// 取り消しの控えを捨てて、その項目を返す（「すべて消す」の後に ⌘Z で戻らないように。画像も消すため）
    @discardableResult
    public func discardUndo() -> [ClipItem] {
        let held = pushedOut + restorableItems
        pushedOut = []
        undoStack.removeAll()
        cleared.removeAll()
        return held
    }

    /// 直近の履歴を消す（SPEC 5.4）。ピン留めは消さない。⌘Z の対象にはしない。
    /// since が nil のときはすべて消す。
    @discardableResult
    public func clear(since: Date?) -> [ClipItem] {
        let removed = items.filter { !$0.pinned && (since == nil || $0.createdAt >= since!) }
        let ids = Set(removed.map(\.id))
        items.removeAll { ids.contains($0.id) }
        return removed
    }

    /// 直近の履歴を消し、「取り消す」で戻せるように控えておく。戻すか、discardCleared で捨てるまで持つ。
    /// 先に個別に消していた項目も、範囲に入っていれば ⌘Z で戻らないように捨て、forgotten で返す（呼び出し側で中身の画像を消す）
    public func clearForUndo(since: Date) -> (batch: UUID, removed: [ClipItem], forgotten: [ClipItem]) {
        let batch = UUID(), removed = clear(since: since)
        cleared[batch] = removed
        return (batch, removed, forgetDeleted(since: since))
    }

    /// ⌘Z の控えのうち、since 以降にコピーした項目を捨てて返す。ピン留めしていた項目は残す
    private func forgetDeleted(since: Date) -> [ClipItem] {
        var forgotten: [ClipItem] = []
        for n in undoStack.indices {
            forgotten += undoStack[n].items.filter { !$0.pinned && $0.createdAt >= since }
            undoStack[n].items.removeAll { !$0.pinned && $0.createdAt >= since }
        }
        undoStack.removeAll(where: \.items.isEmpty)
        return forgotten
    }

    /// 「取り消す」で戻す。重複のために外した項目（呼び出し側で中身の画像を消す）を返す。もう戻せなければ nil
    public func restoreCleared(_ batch: UUID) -> [ClipItem]? { cleared.removeValue(forKey: batch).map(restore) }

    /// 「取り消す」の時間が過ぎた。もう使わない項目（呼び出し側で中身の画像を消す）を返す
    public func discardCleared(_ batch: UUID) -> [ClipItem] {
        let inUse = idsInUse
        return (cleared.removeValue(forKey: batch) ?? []).filter { !inUse.contains($0.id) }
    }

    /// 終了時・定期的な消去（SPEC 5.4）。ピン留めだけを残し、⌘Z で戻せないよう取り消しの控えも捨てる。
    /// 消した項目を、控えにあったものも含めて返す（呼び出し側で中身の画像を消す）
    public func clearForMaintenance() -> [ClipItem] { clear(since: nil) + discardUndo() }

    /// 消した直後の「取り消す」で戻す（10 秒間だけ）。重複のために外した項目を返す（呼び出し側で中身の画像を消す）
    @discardableResult
    public func restore(_ restored: [ClipItem]) -> [ClipItem] {
        let merged = mergeRestored(restored)
        items.append(contentsOf: merged.restore)
        return merged.dropped
    }

    // MARK: - 上限

    /// 上限を超えた古い項目を消す。消した項目を返す
    @discardableResult
    public func prune(now: Date = Date()) -> [ClipItem] {
        let ids = Self.overLimit(items, limits: limits, now: now)
        guard !ids.isEmpty else { return [] }
        let removed = items.filter { ids.contains($0.id) }
        items.removeAll { ids.contains($0.id) }
        return removed
    }

    /// 上限を超えていて消す項目。ピン留めは消さず、数にも入れない。
    /// 期間も件数も種類ごとに数えるので、ある種類が増えても、ほかの種類は消えない。
    /// どちらも、コピーか貼り付けで最後に使ったときから数える（貼って使い続けている項目が消えないように）
    public static func overLimit(_ items: [ClipItem], limits: HistoryLimits, now: Date = Date()) -> Set<UUID> {
        func lastUse(_ item: ClipItem) -> Date { max(item.createdAt, item.lastUsedAt) }
        var out = Set<UUID>()
        var counts: [ClipKind: Int] = [:]
        for item in items.sorted(by: { lastUse($0) > lastUse($1) }) where !item.pinned {
            if let days = limits.maxAgeDays(for: item.kind), now.timeIntervalSince(lastUse(item)) > Double(days) * 86400 {
                out.insert(item.id)
                continue
            }
            counts[item.kind, default: 0] += 1
            if let max = limits.maxCount(for: item.kind), counts[item.kind, default: 0] > max { out.insert(item.id) }
        }
        return out
    }

    /// 書き出したファイルから読み込んだ項目を足す（SPEC 10 章）。用意している間に同じ内容がコピーされていたら、足さない。
    /// ピン留めは、今のピン留めの後ろに、元の順で並べる。足した項目を返す
    public func addImported(_ imported: [ClipItem]) -> [ClipItem] {
        let existing = Set(items.map(\.contentHash))
        var added = imported.filter { !existing.contains($0.contentHash) }
        var nextPin = (items.filter(\.pinned).map(\.pinOrder).max() ?? -1) + 1
        for i in added.indices.sorted(by: { added[$0].pinOrder < added[$1].pinOrder }) where added[i].pinned {
            added[i].pinOrder = nextPin
            nextPin += 1
        }
        items += added
        return added
    }

    /// 保存から読み込み直すときに使う
    public func replaceAll(_ newItems: [ClipItem]) {
        searchIndex = SearchIndex()
        items = newItems
    }
}

private extension Array {
    /// 先頭に移して中身を入れ替える。1 回の変更で済ませ、件数が減ったと見なされないようにする（検索用の写しを作り直さないため）
    mutating func moveToFront(from index: Int, as element: Element) {
        remove(at: index)
        insert(element, at: 0)
    }
}

/// 「直近の履歴を消す」の範囲（SPEC 5.4）
public enum ClearRange: Equatable, Sendable {
    case last(TimeInterval)
    case today
    case all

    /// これより後に記録したものを消す。nil はすべて
    public func since(now: Date = Date(), calendar: Calendar = .current) -> Date? {
        switch self {
        case .last(let seconds): return now.addingTimeInterval(-seconds)
        case .today: return calendar.startOfDay(for: now)
        case .all: return nil
        }
    }
}
