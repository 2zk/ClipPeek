import Foundation

/// スニペット（SPEC 7 章）。
public struct Snippet: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var body: String
    public var enabled: Bool
    /// パネルを開かずに貼るショートカット（SPEC 7.2）
    public var shortcut: KeyShortcut?
    /// 入力欄を使わない（本文をそのまま貼る）（SPEC 7.3）
    public var raw: Bool
    /// 書式付きの本文（RTF）。あるときは body をその文字だけの版と同じにしておく
    public var rtf: Data?
    /// 画像のスニペット（ロゴなど）
    public var imagePNG: Data?
    /// 画像のスニペットの大きさの上限（PNG で）。スニペットは 1 つのファイルにまとめて保存するので、大きな画像は入れない
    public static let maxImageBytes = 5 * 1024 * 1024

    public init(id: UUID = UUID(), title: String, body: String, enabled: Bool = true, shortcut: KeyShortcut? = nil,
                raw: Bool = false, rtf: Data? = nil, imagePNG: Data? = nil) {
        self.id = id
        self.title = title
        self.body = body
        self.enabled = enabled
        self.shortcut = shortcut
        self.raw = raw
        self.rtf = rtf
        self.imagePNG = imagePNG
    }

    private enum CodingKeys: String, CodingKey { case id, title, body, enabled, shortcut, raw, rtf, imagePNG }

    /// ない項目は既定値にする（あとから項目を足しても、古い保存データを読めるように）
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        body = try c.decodeIfPresent(String.self, forKey: .body) ?? ""
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        shortcut = try? c.decodeIfPresent(KeyShortcut.self, forKey: .shortcut)
        raw = (try? c.decodeIfPresent(Bool.self, forKey: .raw)) ?? false
        rtf = (try? c.decodeIfPresent(Data.self, forKey: .rtf)) ?? nil
        imagePNG = (try? c.decodeIfPresent(Data.self, forKey: .imagePNG)) ?? nil
    }
}

public struct SnippetFolder: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var enabled: Bool
    public var snippets: [Snippet]
    /// このフォルダだけをパネルで開くショートカット（SPEC 7.2）
    public var shortcut: KeyShortcut?

    public init(id: UUID = UUID(), title: String, enabled: Bool = true, snippets: [Snippet] = [], shortcut: KeyShortcut? = nil) {
        self.id = id
        self.title = title
        self.enabled = enabled
        self.snippets = snippets
        self.shortcut = shortcut
    }

    /// パネルに出す、有効なスニペット
    public var enabledSnippets: [Snippet] { snippets.filter(\.enabled) }

    private enum CodingKeys: String, CodingKey { case id, title, enabled, snippets, shortcut }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        snippets = try c.decodeIfPresent([Snippet].self, forKey: .snippets) ?? []
        shortcut = try? c.decodeIfPresent(KeyShortcut.self, forKey: .shortcut)
    }
}

public struct SnippetLibrary: Codable, Equatable, Sendable {
    public var folders: [SnippetFolder]

    public init(folders: [SnippetFolder] = []) {
        self.folders = folders
    }

    /// スニペットをほかのフォルダ（または同じフォルダの別の位置）へ移す（SPEC 7.1）。index が nil なら最後に
    public mutating func moveSnippet(_ id: UUID, toFolder folderID: UUID, at index: Int? = nil) {
        guard let from = folders.firstIndex(where: { f in f.snippets.contains { $0.id == id } }),
              let to = folders.firstIndex(where: { $0.id == folderID }),
              let si = folders[from].snippets.firstIndex(where: { $0.id == id }) else { return }
        let s = folders[from].snippets.remove(at: si)
        var at = index ?? folders[to].snippets.count
        if from == to, let index, index > si { at = index - 1 }
        folders[to].snippets.insert(s, at: min(max(0, at), folders[to].snippets.count))
    }

    /// フォルダかスニペットを、上下に delta だけ動かす（スニペットの編集の「上へ」「下へ」）。
    /// スニペットがフォルダの端を越えたら、隣のフォルダの端へ移す
    public mutating func move(_ id: UUID, by delta: Int) {
        if let i = folders.firstIndex(where: { $0.id == id }) {
            let j = i + delta
            guard folders.indices.contains(j) else { return }
            folders.swapAt(i, j)
            return
        }
        for fi in folders.indices {
            guard let i = folders[fi].snippets.firstIndex(where: { $0.id == id }) else { continue }
            let j = i + delta
            if folders[fi].snippets.indices.contains(j) {
                folders[fi].snippets.swapAt(i, j)
            } else if folders.indices.contains(fi + delta) {
                let target = folders[fi + delta]
                moveSnippet(id, toFolder: target.id, at: delta < 0 ? target.snippets.count : 0)
            }
            return
        }
    }

    /// 初めて起動したときに入れておく見本。穴埋めと、自動で入る日付の使い方が分かるものにする
    public static func sample(english: Bool = false) -> SnippetLibrary {
        func text(_ t: Bilingual) -> String { english ? t.en : t.ja }
        func snippet(_ title: Bilingual, _ body: Bilingual) -> Snippet { Snippet(title: text(title), body: text(body)) }
        return SnippetLibrary(folders: [
            SnippetFolder(title: text(Bilingual("サンプル", "Samples")), snippets: [
                snippet(Bilingual("お礼の返信", "Thank-you reply"), Bilingual("""
                    {{宛名}} 様

                    ご連絡ありがとうございます。
                    内容を確認し、{{date:+3d|M月d日}}までにお返事いたします。

                    どうぞよろしくお願いいたします。
                    """, """
                    Hi {{name}},

                    Thank you for your message.
                    I’ll get back to you by {{date:+3d|MMMM d}}.

                    Best regards,
                    """)),
                snippet(Bilingual("今日の日付", "Today’s date"), Bilingual("{{date}}", "{{date}}")),
                snippet(Bilingual("議事録", "Meeting notes"), Bilingual("""
                    # {{会議名}}（{{date}}）

                    - 参加者: {{参加者}}
                    - 決まったこと:
                    - 次にやること:
                    """, """
                    # {{meeting}} ({{date}})

                    - Attendees: {{attendees}}
                    - Decisions:
                    - Next steps:
                    """)),
            ]),
        ])
    }

    /// パネルに出す、有効なスニペットの一覧（フォルダ名付き）
    public func enabledEntries(query: String = "") -> [(folder: SnippetFolder, snippet: Snippet)] {
        let search = SearchQuery(query)
        var out: [(SnippetFolder, Snippet)] = []
        for f in folders where f.enabled {
            for s in f.snippets where s.enabled {
                if query.isEmpty || search.matches(f.title + "\n" + s.title + "\n" + s.body) {
                    out.append((f, s))
                }
            }
        }
        return out
    }

    /// パネルのスニペットタブに並べるもの
    public enum PanelEntry: Equatable, Sendable {
        case folder(SnippetFolder)
        case snippet(SnippetFolder, Snippet)
    }

    /// パネルのスニペットタブの一覧（SPEC 7.2）。
    /// folder が nil ならフォルダを並べ、フォルダの id ならその中のスニペットを並べる。
    /// 検索しているときは、フォルダではなく見つかったスニペットを並べる（folder が nil ならすべてのフォルダから探す）
    public func panelEntries(in folder: UUID?, query: String = "") -> [PanelEntry] {
        if folder == nil, query.isEmpty {
            // 開いても何もないフォルダは出さない
            return folders.filter { $0.enabled && !$0.enabledSnippets.isEmpty }.map(PanelEntry.folder)
        }
        return enabledEntries(query: query)
            .filter { folder == nil || $0.folder.id == folder }
            .map { PanelEntry.snippet($0.folder, $0.snippet) }
    }

    /// 割り当てたショートカット（有効なものだけ）
    public enum ShortcutTarget: Equatable, Sendable {
        case folder(UUID)
        case snippet(UUID)
    }

    public func assignedShortcuts() -> [(KeyShortcut, ShortcutTarget)] {
        var out: [(KeyShortcut, ShortcutTarget)] = []
        for f in folders where f.enabled {
            if let k = f.shortcut { out.append((k, .folder(f.id))) }
            for s in f.snippets where s.enabled {
                if let k = s.shortcut { out.append((k, .snippet(s.id))) }
            }
        }
        return out
    }

    /// ショートカットを使っている相手の種類と題。表示する文は、表示言語に合わせてアプリ側で作る
    public enum ShortcutOwner: Equatable, Sendable {
        case folder(title: String)
        case snippet(title: String)
    }

    /// shortcut を id 以外がすでに使っていれば、その相手を返す
    public func owner(of shortcut: KeyShortcut, except id: UUID) -> ShortcutOwner? {
        for f in folders {
            if f.id != id, f.shortcut == shortcut { return .folder(title: f.title) }
            for s in f.snippets where s.id != id && s.shortcut == shortcut { return .snippet(title: s.title) }
        }
        return nil
    }

    /// id のスニペットが入っているフォルダ
    public func folderID(containing id: UUID) -> UUID? {
        folders.first { f in f.snippets.contains { $0.id == id } }?.id
    }

    public func snippet(id: UUID) -> Snippet? {
        for f in folders { if let s = f.snippets.first(where: { $0.id == id }) { return s } }
        return nil
    }

    /// id のスニペットを書き換える。見つからなければ何もせず false を返す。
    /// 編集の途中で同期やパネルからの登録が入ると位置がずれるので、画面からは添字ではなく id で指す
    @discardableResult
    public mutating func updateSnippet(_ id: UUID, _ change: (inout Snippet) -> Void) -> Bool {
        for fi in folders.indices {
            guard let si = folders[fi].snippets.firstIndex(where: { $0.id == id }) else { continue }
            change(&folders[fi].snippets[si])
            return true
        }
        return false
    }

    /// id のフォルダを書き換える。見つからなければ何もせず false を返す
    @discardableResult
    public mutating func updateFolder(_ id: UUID, _ change: (inout SnippetFolder) -> Void) -> Bool {
        guard let fi = folders.firstIndex(where: { $0.id == id }) else { return false }
        change(&folders[fi])
        return true
    }

    /// 題が title と同じスニペット（{{snippet:題}} 用）。
    /// 有効なフォルダの有効なスニペットを先に探し、なければ無効なものからも探す
    public func snippet(titled title: String) -> Snippet? {
        for f in folders where f.enabled {
            if let s = f.snippets.first(where: { $0.enabled && $0.title == title }) { return s }
        }
        for f in folders {
            if let s = f.snippets.first(where: { $0.title == title }) { return s }
        }
        return nil
    }
}

/// スニペットの編集画面のツリーの、開いているフォルダ（SPEC 7.1）
public struct SnippetOutline: Equatable, Sendable {
    public private(set) var expanded: Set<UUID> = []

    public init() {}

    /// 選んだスニペットが見えるように、入っているフォルダを開く。フォルダを選んだときは、開閉を変えない
    public mutating func reveal(_ selection: UUID?, in library: SnippetLibrary) {
        guard let selection, let folder = library.folderID(containing: selection) else { return }
        expanded.insert(folder)
    }

    /// フォルダを開閉し、その後に選ぶものを返す。
    /// 中のスニペットを選んだままたたむと、選んでいるものが見えなくなるので、フォルダを選ぶ
    public mutating func setExpanded(_ on: Bool, folder: UUID, selection: UUID?, in library: SnippetLibrary) -> UUID? {
        if on {
            expanded.insert(folder)
            return selection
        }
        expanded.remove(folder)
        guard let selection, library.folderID(containing: selection) == folder else { return selection }
        return folder
    }
}

/// キーの組み合わせ。修飾キーは Carbon の値（cmdKey など）で持つ
public struct KeyShortcut: Codable, Hashable, Sendable {
    public static let cmd: UInt32 = 1 << 8
    public static let shift: UInt32 = 1 << 9
    public static let option: UInt32 = 1 << 11
    public static let control: UInt32 = 1 << 12

    public var keyCode: UInt32
    public var modifiers: UInt32
    /// 画面に出すキーの名前（"1"、"S"、"F5" など）
    public var keyLabel: String

    public init(keyCode: UInt32, modifiers: UInt32, keyLabel: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.keyLabel = keyLabel
    }

    /// ⌃ か ⌥ を含む。修飾なし・⇧ だけはふだんの入力と、⌘ だけ（⌘V、⌘C など）はアプリの操作とぶつかるので使えない
    public var isUsable: Bool {
        modifiers & (Self.control | Self.option) != 0
    }

    /// ⌃⌥⇧⌘ の順に並べた表示
    public var display: String {
        var s = ""
        if modifiers & Self.control != 0 { s += "⌃" }
        if modifiers & Self.option != 0 { s += "⌥" }
        if modifiers & Self.shift != 0 { s += "⇧" }
        if modifiers & Self.cmd != 0 { s += "⌘" }
        return s + keyLabel.uppercased()
    }

    public static func == (a: KeyShortcut, b: KeyShortcut) -> Bool {
        a.keyCode == b.keyCode && a.modifiers == b.modifiers
    }

    public func hash(into h: inout Hasher) {
        h.combine(keyCode)
        h.combine(modifiers)
    }
}
