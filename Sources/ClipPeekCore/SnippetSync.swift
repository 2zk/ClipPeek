import CryptoKit
import Foundation

/// 前回の同期でそろえた内容。次の同期で、どちらが変えたかを見分ける基準にする
public struct SnippetSyncBase: Codable, Equatable, Sendable {
    /// 同期に使ったフォルダ。ほかのフォルダの基準は使わない
    public var folder: String
    public var library: SnippetLibrary
    /// ファイルに書いた、消したものの一覧
    public var deleted: [UUID]

    public init(folder: String, library: SnippetLibrary, deleted: [UUID]) {
        self.folder = folder
        self.library = library
        self.deleted = deleted
    }
}

/// スニペットの保存ファイルの中身。手元の内容と同期の基準は、必ず一緒に書く。
/// 別々に書くと、基準だけが新しくなったときに、ほかの Mac が足したものを「手元で消した」と取り違えて全部の Mac から消してしまう
public struct SnippetsFile: Codable, Equatable, Sendable {
    public var library: SnippetLibrary
    public var syncBase: SnippetSyncBase?

    public init(library: SnippetLibrary, syncBase: SnippetSyncBase?) {
        self.library = library
        self.syncBase = syncBase
    }
}

/// スニペットの同期（SPEC 7.4）。
/// 利用者が選んだフォルダ（iCloud Drive、Dropbox など）に JSON を 1 つ置き、Mac ごとに読んで三方向でまとめる。
/// ファイルの形は書き出しと同じ（ショートカットは Mac ごとなので入れない）。
///
/// 使い方: ファイルを読み（remote）、前回まとめた結果（base）といまの手元（local）で merge する。
/// merged を手元に入れ、changedRemote ならファイルに書き、merged を次の base として残す
///
/// 消したもの: ファイルには、消したスニペットとフォルダの id（deleted）も書く。
/// 「ファイルにない」だけでは消さず、deleted にあるものだけを消す。
/// ほかの Mac が古い内容でファイルを上書きしたとき（同期の行き違い）や、書き出しのファイルを置いたときに、
/// こちらで足したものを「ファイル側で消した」と取り違えて消さないため
public enum SnippetSync {
    public static let fileName = "ClipPeek Snippets.json"
    /// 両方で変えたスニペットのうち、別の Mac の版の題に付ける言葉
    public static let conflictSuffix = Bilingual("（別の Mac）", " (other Mac)")
    /// 覚えておく消したものの数（古いものから忘れる）
    public static let deletedLimit = 5000

    /// 同期のファイルの中身
    public struct File: Equatable {
        public var library: SnippetLibrary
        /// 消したスニペットとフォルダの id（古い順）
        public var deleted: [UUID]

        public init(library: SnippetLibrary, deleted: [UUID]) {
            self.library = library
            self.deleted = deleted
        }
    }

    public struct Result: Equatable {
        public var merged: SnippetLibrary
        /// 両方で違う変え方をしたスニペットの数（別の Mac の版を「（別の Mac）」として足した数）
        public var conflicts: Int
        /// merged が手元と違う（ショートカットは比べない）
        public var changedLocal: Bool
        /// merged か消したものの一覧が、ファイルの中身と違う
        public var changedRemote: Bool
        /// ファイルに書く、消したものの id（古い順）
        public var deleted: [UUID] = []
    }

    /// 同期のファイルを書く（id はそのまま、ショートカットは入れない）
    public static func write(_ library: SnippetLibrary, deleted: [UUID] = [], now: Date = Date()) throws -> Data {
        try SnippetTransfer.export(library, deleted: deleted, now: now)
    }

    /// 同期のファイルを読む（id はそのまま、ショートカットは外す）
    public static func read(_ data: Data) throws -> SnippetLibrary {
        try readFile(data).library
    }

    /// 同期のファイルを、消したものの一覧ごと読む
    public static func readFile(_ data: Data) throws -> File {
        guard let file = try SnippetTransfer.clipPeekFile(data) else { throw SnippetTransfer.ImportError.unreadable }
        return File(library: SnippetLibrary(folders: file.folders), deleted: file.deleted ?? [])
    }

    // MARK: - まとめる

    private struct FolderRecord: Equatable {
        var title: String
        var enabled: Bool
    }

    /// 比べるときの中身（ショートカットは Mac ごとなので入れない）。
    /// Snippet に項目を足したら、ここと下の 2 つの変換にも足す（足さないと、同期のたびにその項目が消える）。
    /// すでにある項目の形は変えない。copyID が中身から id を作るので、版の違う Mac の間で同じ写しが二重にできてしまう
    struct SnippetRecord: Equatable, Codable {
        var folderID: UUID
        var title: String
        var body: String
        var enabled: Bool
        var raw: Bool
        var rtf: Data?
        var imagePNG: Data?

        init(_ s: Snippet, folderID: UUID) {
            self.folderID = folderID
            title = s.title
            body = s.body
            enabled = s.enabled
            raw = s.raw
            rtf = s.rtf
            imagePNG = s.imagePNG
        }

        func snippet(id: UUID, shortcut: KeyShortcut?) -> Snippet {
            Snippet(id: id, title: title, body: body, enabled: enabled, shortcut: shortcut, raw: raw, rtf: rtf, imagePNG: imagePNG)
        }
    }

    private struct Indexed {
        var folderOrder: [UUID] = []
        var folders: [UUID: FolderRecord] = [:]
        var snippetOrder: [UUID: [UUID]] = [:]
        var snippets: [UUID: SnippetRecord] = [:]
        var snippetShortcuts: [UUID: KeyShortcut] = [:]
        var folderShortcuts: [UUID: KeyShortcut] = [:]

        /// フォルダの並び順に、すべてのスニペットの id
        var allSnippetIDs: [UUID] { folderOrder.flatMap { snippetOrder[$0] ?? [] } }

        init(_ lib: SnippetLibrary?) {
            guard let lib else { return }
            for f in lib.folders where folders[f.id] == nil {
                folderOrder.append(f.id)
                folders[f.id] = FolderRecord(title: f.title, enabled: f.enabled)
                if let k = f.shortcut { folderShortcuts[f.id] = k }
                var order: [UUID] = []
                for s in f.snippets where snippets[s.id] == nil {
                    order.append(s.id)
                    snippets[s.id] = SnippetRecord(s, folderID: f.id)
                    if let k = s.shortcut { snippetShortcuts[s.id] = k }
                }
                snippetOrder[f.id] = order
            }
        }
    }

    /// base: 前回まとめた結果（初めての同期なら nil）、local: 手元、remote: 同期のファイルの中身。
    /// remoteDeleted: ファイルにある消したものの一覧、baseDeleted: 前回ファイルに書いた一覧、english: 足す版の題に付ける「（別の Mac）」を英語にするか
    public static func merge(base: SnippetLibrary?, local: SnippetLibrary, remote: SnippetLibrary,
                             remoteDeleted: [UUID], baseDeleted: [UUID] = [], english: Bool = false) -> Result {
        let b = Indexed(base), l = Indexed(local), r = Indexed(remote)
        // 消したと分かっているもの（ファイルの一覧と、前回こちらが書いた一覧）
        let knownDeleted = Set(remoteDeleted).union(baseDeleted)

        // スニペット
        var snippets: [UUID: SnippetRecord] = [:]
        var copies: [(original: UUID, id: UUID, record: SnippetRecord)] = []
        var conflicts = 0
        for id in unionOrder(l.allSnippetIDs, r.allSnippetIDs, b.allSnippetIDs) {
            let bs = b.snippets[id], ls = l.snippets[id], rs = r.snippets[id]
            switch (ls, rs) {
            case let (ls?, rs?):
                if ls == rs { snippets[id] = ls }
                else if let bs, ls == bs { snippets[id] = rs }
                else if let bs, rs == bs { snippets[id] = ls }
                else if r.snippets[copyID(of: id, ls)] != nil {
                    // 別の Mac がすでにこの食い違いをまとめ、こちらの版を「（別の Mac）」として残している。その結果に合わせる
                    snippets[id] = rs
                } else {
                    // 両方で違う変え方をした: 手元の版を残し、別の Mac の版を足す
                    snippets[id] = ls
                    conflicts += 1
                    let cid = copyID(of: id, rs)
                    if b.snippets[cid] == nil, l.snippets[cid] == nil, r.snippets[cid] == nil {
                        var copy = rs
                        copy.title += english ? conflictSuffix.en : conflictSuffix.ja
                        copy.folderID = ls.folderID
                        copies.append((id, cid, copy))
                    }
                }
            case let (ls?, nil):
                // ファイル側で消した（一覧にある）: 手元で変えていなければ消す
                if let bs, bs == ls, knownDeleted.contains(id) { break }
                snippets[id] = ls
            case let (nil, rs?):
                // 手元で消した（前回から変わっていない）か、前に消したものがファイルに戻ってきた
                if let bs, bs == rs { break }
                if knownDeleted.contains(id) { break }
                snippets[id] = rs
            case (nil, nil):
                break
            }
        }
        for c in copies { snippets[c.id] = c.record }

        // フォルダ（題と有効・無効は別々にまとめる）
        var folders: [UUID: FolderRecord] = [:]
        for id in unionOrder(l.folderOrder, r.folderOrder, b.folderOrder) {
            let bf = b.folders[id], lf = l.folders[id], rf = r.folders[id]
            switch (lf, rf) {
            case let (lf?, rf?):
                folders[id] = FolderRecord(title: merge3(bf?.title, lf.title, rf.title),
                                           enabled: merge3(bf?.enabled, lf.enabled, rf.enabled))
            case let (lf?, nil):
                if let bf, bf == lf, knownDeleted.contains(id) { break }
                folders[id] = lf
            case let (nil, rf?):
                if let bf, bf == rf { break }
                if knownDeleted.contains(id) { break }
                folders[id] = rf
            case (nil, nil):
                break
            }
        }
        // 消したフォルダでも、残るスニペットが入っていれば残す
        for (_, s) in snippets where folders[s.folderID] == nil {
            folders[s.folderID] = l.folders[s.folderID] ?? r.folders[s.folderID] ?? b.folders[s.folderID] ?? FolderRecord(title: "", enabled: true)
        }

        // 並び
        let folderIDs = Set(folders.keys)
        var folderOrder = order(Set(folderIDs), base: b.folderOrder, local: l.folderOrder, remote: r.folderOrder)
        folderOrder += folderIDs.subtracting(folderOrder).sorted { $0.uuidString < $1.uuidString }

        let copyIDs = Set(copies.map(\.id))
        var byFolder: [UUID: Set<UUID>] = [:]
        for (id, s) in snippets where !copyIDs.contains(id) { byFolder[s.folderID, default: []].insert(id) }

        var merged = SnippetLibrary()
        for fid in folderOrder {
            let ids = byFolder[fid] ?? []
            var list = order(ids, base: b.snippetOrder[fid] ?? [], local: l.snippetOrder[fid] ?? [], remote: r.snippetOrder[fid] ?? [])
            list += ids.subtracting(list).sorted { $0.uuidString < $1.uuidString }
            for c in copies where snippets[c.original]?.folderID == fid {
                if let i = list.firstIndex(of: c.original) { list.insert(c.id, at: i + 1) } else { list.append(c.id) }
            }
            let f = folders[fid]!
            merged.folders.append(SnippetFolder(
                id: fid, title: f.title, enabled: f.enabled,
                snippets: list.map { snippets[$0]!.snippet(id: $0, shortcut: l.snippetShortcuts[$0]) },
                shortcut: l.folderShortcuts[fid]))
        }

        // 消したもの: これまでの一覧に、今回どこにも残らなかったものを足す（残ったもの＝変えて残したものは外す）
        let survivors = Set(snippets.keys).union(folders.keys)
        var deleted = unionOrder(remoteDeleted, baseDeleted,
                                 b.allSnippetIDs, l.allSnippetIDs, r.allSnippetIDs,
                                 b.folderOrder, l.folderOrder, r.folderOrder)
            .filter { !survivors.contains($0) }
        if deleted.count > deletedLimit { deleted.removeFirst(deleted.count - deletedLimit) }

        return Result(merged: merged, conflicts: conflicts,
                      changedLocal: stripped(merged) != stripped(local),
                      changedRemote: stripped(merged) != stripped(remote) || Set(deleted) != Set(remoteDeleted),
                      deleted: deleted)
    }

    /// 片方だけが変えていればその値、両方が違う値に変えていれば手元の値
    private static func merge3<T: Equatable>(_ base: T?, _ local: T, _ remote: T) -> T {
        if let base, local == base { return remote }
        return local
    }

    /// 重なりを除いて、出てきた順に並べる
    private static func unionOrder(_ lists: [UUID]...) -> [UUID] {
        var seen = Set<UUID>()
        var out: [UUID] = []
        for list in lists { for id in list where seen.insert(id).inserted { out.append(id) } }
        return out
    }

    /// 並びを決める。手元で並べ替えていれば手元の並び、そうでなければファイルの並びを使う。
    /// その並びにないもの（片方で足したもの、ほかのフォルダから移したもの）は、
    /// 自分の側で直前にあったものの後ろ（なければ直後にあったものの前、どちらもなければ最後）に入れる
    private static func order(_ ids: Set<UUID>, base: [UUID], local: [UUID], remote: [UUID]) -> [UUID] {
        let baseSet = Set(base), localSet = Set(local)
        let localReordered = local.filter(baseSet.contains) != base.filter(localSet.contains)
        var result: [UUID] = []
        var placed = Set<UUID>()
        for id in (localReordered ? local : remote) where ids.contains(id) && placed.insert(id).inserted { result.append(id) }
        for side in [local, remote] {
            for (k, id) in side.enumerated() where ids.contains(id) && !placed.contains(id) {
                var pos: Int?
                for p in stride(from: k - 1, through: 0, by: -1) {
                    if let i = result.firstIndex(of: side[p]) { pos = i + 1; break }
                }
                if pos == nil {
                    for q in (k + 1)..<max(k + 1, side.count) {
                        if let i = result.firstIndex(of: side[q]) { pos = i; break }
                    }
                }
                result.insert(id, at: pos ?? result.count)
                placed.insert(id)
            }
        }
        return result
    }

    /// 食い違いで足す版の id を決めるときの、中身の書き方（SPEC 7.4）。1 バイトでも変わると、版の違う Mac や
    /// ほかの OS の版との間で、同じ写しが二重にできる
    static func copyIDData(_ record: SnippetRecord) -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        return (try? enc.encode(record)) ?? Data()
    }

    /// 食い違いで足す版の id。元の id と中身から決めるので、どちらの Mac で作っても同じになる
    static func copyID(of id: UUID, _ record: SnippetRecord) -> UUID {
        var data = Data(id.uuidString.utf8)
        data.append(copyIDData(record))
        var bytes = Array(SHA256.hash(data: data).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x80 // 版 8（独自の決め方）
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    /// ショートカットを外したもの（比べる用）
    private static func stripped(_ lib: SnippetLibrary) -> SnippetLibrary {
        SnippetLibrary(folders: SnippetTransfer.withoutShortcuts(lib.folders))
    }
}
