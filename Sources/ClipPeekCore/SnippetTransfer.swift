import Foundation

/// スニペットの書き出し・読み込み（SPEC 7 章）。
/// 書き出すのは ClipPeek の JSON。読み込みは ClipPeek の JSON と、Clipy の XML（folders > folder > snippets > snippet）に対応する
public enum SnippetTransfer {
    public static let formatID = "io.github.2zk.ClipPeek.snippets"
    public static let formatVersion = 1

    private struct Envelope: Codable {
        var format: String
        var version: Int
        var exportedAt: Date
        var folders: [SnippetFolder]
        /// 同期のファイルだけが持つ、消したスニペットとフォルダの id（SnippetSync）。書き出しのファイルには入れない
        var deleted: [UUID]?
    }

    public enum ImportError: Error, Equatable {
        /// スニペットのファイルとして読めない
        case unreadable
        /// これより新しい ClipPeek で書き出したもの
        case newerVersion(Int)
        /// 中身が空
        case empty

        /// 画面に出す理由
        public var message: Bilingual {
            switch self {
            case .unreadable: return Bilingual("スニペットのファイルとして読めない形です", "it isn't a valid snippet file")
            case .newerVersion: return Bilingual("新しい ClipPeek で書いたファイルです", "it was written by a newer version of ClipPeek")
            case .empty: return Bilingual("スニペットが入っていません", "it contains no snippets")
            }
        }
    }

    /// ショートカットは Mac ごとに割り当てが違い、ほかの割り当てとぶつかることがあるので書き出さない
    public static func export(_ library: SnippetLibrary, now: Date = Date()) throws -> Data {
        try export(library, deleted: nil, now: now)
    }

    static func export(_ library: SnippetLibrary, deleted: [UUID]?, now: Date) throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        return try enc.encode(Envelope(format: formatID, version: formatVersion, exportedAt: now, folders: withoutShortcuts(library.folders), deleted: deleted))
    }

    /// 読み込んだフォルダ（id は新しく振り直し、ショートカットは外す）
    public static func importing(_ data: Data) throws -> [SnippetFolder] {
        let folders: [SnippetFolder]
        if let own = try clipPeekFolders(data) {
            folders = own
        } else if let xml = ClipyXMLReader.read(data) {
            folders = xml
        } else {
            throw ImportError.unreadable
        }
        let fresh = folders.map { f -> SnippetFolder in
            SnippetFolder(title: f.title, enabled: f.enabled,
                          snippets: f.snippets.map {
                              var s = $0
                              s.id = UUID()
                              s.shortcut = nil
                              return s
                          })
        }.filter { !$0.snippets.isEmpty || !$0.title.isEmpty }
        if fresh.allSatisfy({ $0.snippets.isEmpty }) { throw ImportError.empty }
        return fresh
    }

    /// ClipPeek の JSON なら、id もそのままのフォルダを返す（ショートカットは外す）。ほかの形式なら nil
    static func clipPeekFolders(_ data: Data) throws -> [SnippetFolder]? {
        try clipPeekFile(data)?.folders
    }

    /// ClipPeek の JSON なら、フォルダと消したものの id（同期のファイルでなければ nil）を返す。ほかの形式なら nil
    static func clipPeekFile(_ data: Data) throws -> (folders: [SnippetFolder], deleted: [UUID]?)? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], json["format"] as? String == formatID else {
            return nil
        }
        let version = json["version"] as? Int ?? 0
        if version > formatVersion { throw ImportError.newerVersion(version) }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        guard let env = try? dec.decode(Envelope.self, from: data) else { throw ImportError.unreadable }
        return (withoutShortcuts(env.folders), env.deleted)
    }

    /// ショートカットを外したもの（Mac ごとに割り当てが違うため）
    static func withoutShortcuts(_ folders: [SnippetFolder]) -> [SnippetFolder] {
        folders.map { f in
            var f = f
            f.shortcut = nil
            f.snippets = f.snippets.map { s in var s = s; s.shortcut = nil; return s }
            return f
        }
    }

    /// いまのスニペットに足す。同じ名前のフォルダがあればその中に入れ、題と本文が同じスニペットは重ねない。
    /// 足したスニペットの数を返す
    @discardableResult
    public static func merge(_ incoming: [SnippetFolder], into library: inout SnippetLibrary) -> Int {
        var added = 0
        for f in incoming {
            if let i = library.folders.firstIndex(where: { $0.title == f.title }) {
                for s in f.snippets where !library.folders[i].snippets.contains(where: { $0.title == s.title && $0.body == s.body }) {
                    library.folders[i].snippets.append(s)
                    added += 1
                }
            } else {
                library.folders.append(f)
                added += f.snippets.count
            }
        }
        return added
    }
}

/// Clipy の書き出した XML を読む
final class ClipyXMLReader: NSObject, XMLParserDelegate {
    private var folders: [SnippetFolder] = []
    private var folder: SnippetFolder?
    private var snippet: Snippet?
    private var text = ""
    private var sawRoot = false

    static func read(_ data: Data) -> [SnippetFolder]? {
        let r = ClipyXMLReader()
        let p = XMLParser(data: data)
        p.delegate = r
        p.shouldResolveExternalEntities = false
        guard p.parse(), r.sawRoot else { return nil }
        return r.folders
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        text = ""
        switch name {
        case "folders": sawRoot = true
        case "folder": folder = SnippetFolder(title: "")
        case "snippet": snippet = Snippet(title: "", body: "")
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        text += String(decoding: CDATABlock, as: UTF8.self)
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        switch name {
        case "title":
            if snippet != nil { snippet?.title = text.trimmingCharacters(in: .whitespacesAndNewlines) }
            else { folder?.title = text.trimmingCharacters(in: .whitespacesAndNewlines) }
        case "content":
            snippet?.body = text
        case "snippet":
            if let s = snippet { folder?.snippets.append(s) }
            snippet = nil
        case "folder":
            if let f = folder { folders.append(f) }
            folder = nil
        default:
            break
        }
        text = ""
    }
}
