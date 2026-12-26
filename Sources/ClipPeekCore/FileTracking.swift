import Foundation

/// コピーしたファイルの移動や名前の変更を追って、「今のパス」を更新する（SPEC 5.10）。
/// ディスクを調べるのは呼び出し側で、ここは結果を項目にどう入れるかだけを決める
public enum FileTracking {
    /// 1 項目で追うファイルの数。移動を追うための情報は 1 件 1 KB ほどあるので、大量のコピーで履歴を重くしない
    public static let maxFiles = 100

    /// 見つからなかったものを調べ直すまでの間隔と、元の場所にあるものの情報を作り直す間隔（秒）
    public static let retryInterval: TimeInterval = 3
    public static let refreshInterval: TimeInterval = 60

    /// 移動先を探すファイル。path は今のパス
    public struct Missing: Equatable, Sendable {
        public var path: String
        public var bookmark: Data
    }

    /// 見つかった移動先と、そこから先を追うための情報
    public struct Found: Equatable, Sendable {
        /// 探すのに使った情報
        public var from: Data
        public var path: String
        public var bookmark: Data

        public init(from: Data, path: String, bookmark: Data) {
            self.from = from
            self.path = path
            self.bookmark = bookmark
        }
    }

    /// 前に調べた結果
    public enum Last: Equatable, Sendable {
        case succeeded(Date)
        case failed(Date)
    }

    public enum Step: Equatable, Sendable {
        case none
        /// 移動先を探す
        case locate([Missing])
        /// 今の場所を覚える（覚え直す）
        case remember([String])
    }

    /// 項目を表示するときに、することを決める。
    /// exists: ファイルがあるか（まだ分からなければ nil）。
    /// 元の場所にあるものも、ときどき覚え直す（多くのアプリは保存するときに別のファイルに置き換えるので、前の情報では追えなくなる）
    public static func next(_ item: ClipItem, last: Last?, now: Date, exists: (String) -> Bool?) -> Step {
        guard tracks(item) else { return .none }
        if case .failed(let at)? = last, now.timeIntervalSince(at) < retryInterval { return .none }
        var missing: [Missing] = [], unknown: [String] = [], known: [String] = []
        for f in item.files ?? [] {
            switch (exists(f.effectivePath), f.bookmark) {
            case (false, let b?): missing.append(Missing(path: f.effectivePath, bookmark: b))
            case (true, nil): unknown.append(f.effectivePath)
            case (true, _?): known.append(f.effectivePath)
            default: break
            }
        }
        if !missing.isEmpty { return .locate(missing) }
        if !unknown.isEmpty { return .remember(unknown + known) }
        if case .succeeded(let at)? = last, now.timeIntervalSince(at) < refreshInterval { return .none }
        return known.isEmpty ? .none : .remember(known)
    }

    public static func tracks(_ item: ClipItem) -> Bool {
        item.kind == .file && (1...maxFiles).contains(item.files?.count ?? 0)
    }

    /// 移動先として受け入れるか。ゴミ箱に入れたものは、消したものとして扱う
    public static func accepts(_ path: String, movedFrom old: String) -> Bool {
        path != old && !(path as NSString).pathComponents.contains { $0 == ".Trash" || $0 == ".Trashes" }
    }

    /// 追うための情報を入れる。bookmarks の鍵は今のパス。変わらなければ nil
    public static func remembering(_ item: ClipItem, bookmarks: [String: Data]) -> ClipItem? {
        changed(item) { f in
            if let b = bookmarks[f.effectivePath] { f.bookmark = b }
        }
    }

    /// 移動先を入れる。found の鍵は、移動する前の今のパス。変わらなければ nil。
    /// 調べている間に覚え直したもの（同じ場所の別のファイルをコピーしたときなど）には、古い結果を入れない。
    /// 重複の判定も今のパスに合わせる（元の場所にできた別のファイルをコピーしたとき、移動したファイルと取り違えないように）
    public static func relocating(_ item: ClipItem, found: [String: Found]) -> ClipItem? {
        guard var moved = changed(item, { f in
            guard let to = found[f.effectivePath], to.from == f.bookmark else { return }
            f.currentPath = to.path == f.originalPath ? nil : to.path
            f.bookmark = to.bookmark
        }) else { return nil }
        moved.contentHash = ClipItem.filesHash((moved.files ?? []).map(\.effectivePath))
        return moved
    }

    private static func changed(_ item: ClipItem, _ change: (inout FileRef) -> Void) -> ClipItem? {
        guard item.kind == .file, var files = item.files else { return nil }
        for i in files.indices { change(&files[i]) }
        guard files != item.files else { return nil }
        var item = item
        item.files = files
        return item
    }
}
