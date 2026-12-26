import Foundation
import ClipPeekCore

/// コピーしたファイルの移動先を、裏で追う（SPEC 5.10）。
/// macOS のブックマークは、作るのにも解決するのにもファイルの中身を読まないので、許可の画面は出ない。
/// 応答しないディスクで待たされることがあるので、パネルは止めない
final class FileTracker {
    static let shared = FileTracker()

    private let queue = FileTracker.makeQueue()
    /// 外付けやネットワーク上のディスク用。応答しないものがあっても、ほかのファイルを待たせない
    private let slowQueue = FileTracker.makeQueue()
    private var running = Set<UUID>()
    private var last: [UUID: FileTracking.Last] = [:]
    private static let maxLast = 1000

    private static func makeQueue() -> OperationQueue {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 4
        q.qualityOfService = .userInitiated
        return q
    }

    /// コピーしたばかりの項目の、今の場所を覚える。同じファイルをコピーし直したときは、覚え直す
    func remember(_ id: UUID) {
        guard let item = AppModel.shared.history.item(id: id), FileTracking.tracks(item) else { return }
        remember(id, paths: (item.files ?? []).map(\.effectivePath))
    }

    /// 一覧やプレビューに出すときに呼ぶ。元の場所になければ移動先を調べ、あれば今の場所を覚える
    func follow(_ item: ClipItem) {
        guard item.kind == .file, !running.contains(item.id) else { return }
        switch FileTracking.next(item, last: last[item.id], now: Date(), exists: FileProbe.shared.exists) {
        case .none: break
        case .locate(let missing): locate(item.id, missing)
        case .remember(let paths): remember(item.id, paths: paths)
        }
    }

    private func remember(_ id: UUID, paths: [String]) {
        run(id, paths, { Self.bookmark($0) }) { bookmarks in
            let model = AppModel.shared
            guard let item = model.history.item(id: id), let new = FileTracking.remembering(item, bookmarks: bookmarks) else { return }
            model.updateTrackedFiles(new, redraw: false)
        }
    }

    private func locate(_ id: UUID, _ missing: [FileTracking.Missing]) {
        let bookmarks = Dictionary(missing.map { ($0.path, $0.bookmark) }, uniquingKeysWith: { a, _ in a })
        run(id, missing.map(\.path), { path in bookmarks[path].flatMap { Self.find($0, movedFrom: path) } }) { found in
            let model = AppModel.shared
            guard let item = model.history.item(id: id), let new = FileTracking.relocating(item, found: found) else { return }
            model.updateTrackedFiles(new, redraw: true)
        }
    }

    /// パスごとに裏で調べ、分かったものだけをメインスレッドで受け取る。1 つでも分からなければ、失敗として間隔を空ける
    private func run<T: Sendable>(_ id: UUID, _ paths: [String], _ work: @escaping @Sendable (String) -> T?, then: @escaping @MainActor ([String: T]) -> Void) {
        running.insert(id)
        let paths = Set(paths)
        (paths.contains(where: FileProbe.shared.mayBlock) ? slowQueue : queue).addOperation { [weak self] in
            var result: [String: T] = [:]
            for p in paths { result[p] = work(p) }
            let done = result
            DispatchQueue.main.async {
                self?.finished(id, all: done.count == paths.count)
                then(done)
            }
        }
    }

    private func finished(_ id: UUID, all: Bool) {
        running.remove(id)
        if last.count >= Self.maxLast { last.removeAll() }
        last[id] = all ? .succeeded(Date()) : .failed(Date())
    }

    nonisolated private static func bookmark(_ path: String) -> Data? {
        try? URL(fileURLWithPath: path).bookmarkData(options: .minimalBookmark)
    }

    /// 移動先。そこから先も追えるよう、情報も作り直す（作り直さないと、元の場所にできた別のファイルを指すことがある）
    nonisolated private static func find(_ bookmark: Data, movedFrom old: String) -> FileTracking.Found? {
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &stale),
              FileTracking.accepts(url.path, movedFrom: old), FileManager.default.fileExists(atPath: url.path),
              let new = self.bookmark(url.path) else { return nil }
        return .init(from: bookmark, path: url.path, bookmark: new)
    }
}
