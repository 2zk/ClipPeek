import Foundation

/// フォルダタブとして登録したフォルダ（SPEC 6.1）
public struct RegisteredFolder: Codable, Equatable, Identifiable, Sendable {
    public enum Sort: String, Codable, CaseIterable, Sendable {
        case added = "追加日"
        case modified = "更新日"
        case name = "ファイル名"
    }

    /// 一覧の見え方（SPEC 6.3）
    public enum ViewMode: String, Codable, CaseIterable, Sendable {
        case grid = "サムネイル"
        case list = "リスト"
    }

    public var id: UUID
    public var name: String
    public var path: String
    /// 文書（txt、md、pdf 以外の書類など）も表示する
    public var showDocuments: Bool
    public var sort: Sort
    public var viewMode: ViewMode
    /// サブフォルダの中身もまとめて表示する（SPEC 6.2。既定はオフ）
    public var includeSubfolders: Bool
    /// 表示する拡張子を個別に選んだとき、その集まり（SPEC 6.2。nil は分類ごとの既定）
    public var extensions: Set<String>?

    /// サブフォルダをたどる深さと、表示する件数の上限（SPEC 6.2、11.3）
    public static let subfolderDepth = 2
    public static let subfolderLimit = 500

    /// パスを比べるための形。~ を広げ、末尾の / や「.」「..」をそろえる（同じフォルダを二重に登録しないため）
    public static func normalizedPath(_ path: String) -> String {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.path
    }

    /// このフォルダの場所か（書き方の違いは同じとみなす）
    public func isAt(_ path: String) -> Bool { Self.normalizedPath(self.path) == Self.normalizedPath(path) }

    /// この場所にあるファイルが、このフォルダのタブに出るか（サブフォルダの中身もまとめて出すときは、その中も含む）
    public func covers(directory: String) -> Bool {
        if isAt(directory) { return true }
        guard includeSubfolders else { return false }
        let root = Self.normalizedPath(path), dir = Self.normalizedPath(directory)
        let prefix = root.hasSuffix("/") ? root : root + "/"
        guard dir.hasPrefix(prefix) else { return false }
        let parts = dir.dropFirst(prefix.count).split(separator: "/")
        return parts.count <= Self.subfolderDepth && !parts.contains { $0.hasPrefix(".") }
    }

    /// 名前を変えたファイルが、フォルダタブの一覧から外れるか。
    /// その場所を出しているフォルダのどれにも出ない種類になったとき（どのフォルダの場所でもなければ false）
    public static func hidesFile(named name: String, directory: String, in folders: [RegisteredFolder]) -> Bool {
        let covering = folders.filter { $0.covers(directory: directory) }
        return !covering.isEmpty && !covering.contains { $0.shows(fileNamed: name) }
    }

    public init(id: UUID = UUID(), name: String, path: String, showDocuments: Bool = false, sort: Sort = .added, viewMode: ViewMode = .grid,
                includeSubfolders: Bool = false) {
        self.id = id
        self.name = name
        self.path = path
        self.showDocuments = showDocuments
        self.sort = sort
        self.viewMode = viewMode
        self.includeSubfolders = includeSubfolders
    }

    // 項目を足しても、古い保存データ（見え方を持たない）を読めるようにする
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        path = try c.decode(String.self, forKey: .path)
        showDocuments = c.value(.showDocuments, or: false)
        sort = c.value(.sort, or: .added)
        viewMode = c.value(.viewMode, or: .grid)
        includeSubfolders = c.value(.includeSubfolders, or: false)
        extensions = (try? c.decodeIfPresent(Set<String>.self, forKey: .extensions)) ?? nil
    }

    /// 今表示している拡張子
    public var shownExtensions: Set<String> {
        extensions ?? RegisteredFolder.imageExtensions.union(showDocuments ? RegisteredFolder.documentExtensions : [])
    }

    public static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "gif", "heic", "webp", "tif", "tiff", "bmp", "svg", "pdf"]
    public static let documentExtensions: Set<String> = ["txt", "md", "csv", "rtf", "doc", "docx", "xls", "xlsx", "ppt", "pptx"]

    public func shows(fileNamed name: String) -> Bool {
        guard !name.hasPrefix(".") else { return false }
        let ext = (name as NSString).pathExtension.lowercased()
        return shownExtensions.contains(ext)
    }
}

extension AppSettings {
    /// フォルダを登録する。同じ場所をもう登録していれば足さずに、その項目を返す
    @discardableResult
    public mutating func registerFolder(path: String, name: String) -> (folder: RegisteredFolder, added: Bool) {
        if let existing = folders.first(where: { $0.isAt(path) }) { return (existing, false) }
        let folder = RegisteredFolder(name: name, path: path)
        folders.append(folder)
        return (folder, true)
    }
}
