import AppKit
import ClipPeekCore

// MARK: - スニペットの同期（SPEC 7.4）

/// 利用者が選んだフォルダ（iCloud Drive や Dropbox など）に、スニペットを 1 つのファイルとして置いて同期する。
/// ClipPeek 自身は通信しない。同期するのはスニペットだけで、ショートカットは Mac ごとに残す。
/// 前回の同期の結果を基準にして、手元とファイルの変更を三方向でまとめる
final class SnippetSyncService {
    static let shared = SnippetSyncService()
    private let queue = DispatchQueue(label: "ClipPeek.snippetSync", qos: .utility)
    private var timer: Timer?
    private var watcher: DispatchSourceFileSystemObject?
    private var watchedFolder: String?
    private var work: DispatchWorkItem?
    private var syncing = false
    private var pending = false
    /// 同期の結果を手元に入れている間（その変更でまた同期を始めないように）
    private var applying = false
    private(set) var lastSync: Date?
    private(set) var lastError: String?

    func start() {
        NotificationCenter.default.observeOnMain(.settingsChanged) { [weak self] _ in self?.update() }
        update()
    }

    private var folder: String? { AppModel.shared.settings.snippetSyncFolder }

    /// 同期のフォルダが変わったら、見張りを張り直す
    private func update() {
        guard folder != watchedFolder else { return }
        watcher?.cancel()
        watcher = nil
        timer?.invalidate()
        timer = nil
        watchedFolder = folder
        lastError = nil
        guard let folder else { return }
        let fd = open(folder, O_EVTONLY)
        if fd >= 0 {
            let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
            src.setEventHandler { [weak self] in self?.schedule(after: 1) }
            src.setCancelHandler { close(fd) }
            src.resume()
            watcher = src
        }
        // ファイルの見張りが届かない場合（ネットワーク上のフォルダなど）に備え、定期的にも確かめる
        timer = .onMain(every: 60, tolerance: 10) { [weak self] in self?.schedule(after: 0) }
        schedule(after: 0.5)
    }

    /// 手元のスニペットが変わった
    func localChanged() {
        guard !applying, folder != nil else { return }
        schedule(after: 2)
    }

    func syncNow() { schedule(after: 0) }

    private func schedule(after delay: TimeInterval) {
        work?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.run() }
        work = w
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: w)
    }

    private func run() {
        guard let folder else { return }
        guard !syncing else { pending = true; return }
        syncing = true
        let model = AppModel.shared
        let local = model.snippets
        // 別のフォルダの基準は使わない。スニペットを読めずに始めたときは基準もない（和集合でまとめる）
        let base = model.snippetSyncBase.flatMap { $0.folder == folder ? $0 : nil }
        let url = URL(fileURLWithPath: folder).appendingPathComponent(SnippetSync.fileName)
        queue.async { [weak self] in
            let outcome = Self.exchange(url: url, base: base?.library, baseDeleted: base?.deleted ?? [], local: local)
            DispatchQueue.main.async { [weak self] in self?.finish(outcome, folder: folder, local: local) }
        }
    }

    nonisolated private enum Outcome {
        case merged(SnippetSync.Result)
        case failed(String)
    }

    /// ファイルを読み、まとめ、変わっていれば書き戻す（裏で行う。iCloud のファイルは読むときに取り寄せが起きる）
    nonisolated private static func exchange(url: URL, base: SnippetLibrary?, baseDeleted: [UUID], local: SnippetLibrary) -> Outcome {
        let coordinator = NSFileCoordinator()
        var remote = SnippetLibrary(folders: [])
        var remoteDeleted: [UUID] = []
        var readError: String?
        let exists = FileManager.default.fileExists(atPath: url.path)
        if exists {
            var coordError: NSError?
            coordinator.coordinate(readingItemAt: url, options: [], error: &coordError) { u in
                do {
                    let file = try SnippetSync.readFile(Data(contentsOf: u))
                    remote = file.library
                    remoteDeleted = file.deleted
                } catch {
                    let why = (error as? SnippetTransfer.ImportError)?.message.text ?? error.localizedDescription
                    readError = L("同期のファイルを読めませんでした（\(why)）。ファイルはそのままにしています", "Couldn't read the sync file (\(why)). The file was left unchanged.")
                }
            }
            if let coordError { readError = coordError.localizedDescription }
        }
        // 読めないファイルを、手元の内容で上書きしない
        if let readError { return .failed(readError) }
        // ファイルが無いとき（消された・名前が変わった・同期の途中など）は、ほかの Mac で全部消したのではない。
        // 前回の結果をファイル側の内容として扱い、手元の内容でファイルを作り直す（全部の Mac から消さないように）
        if !exists, let base {
            remote = base
            remoteDeleted = baseDeleted
        }
        let result = SnippetSync.merge(base: base, local: local, remote: remote, remoteDeleted: remoteDeleted, baseDeleted: baseDeleted,
                                       english: Lang.isEnglish)
        if result.changedRemote || !exists {
            var writeError: String?
            var coordError: NSError?
            coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &coordError) { u in
                do { try SnippetSync.write(result.merged, deleted: result.deleted).write(to: u, options: .atomic) } catch {
                    writeError = L("同期のファイルに書けませんでした（\(error.localizedDescription)）", "Couldn't write the sync file (\(error.localizedDescription))")
                }
            }
            if let e = writeError ?? coordError?.localizedDescription { return .failed(e) }
        }
        return .merged(result)
    }

    private func finish(_ outcome: Outcome, folder: String, local: SnippetLibrary) {
        syncing = false
        defer {
            if pending {
                pending = false
                schedule(after: 0.5)
            }
        }
        // 同期している間に、フォルダを変えたら捨てる
        guard self.folder == folder else { return }
        let model = AppModel.shared
        switch outcome {
        case .failed(let message):
            lastError = message
            NSLog("ClipPeek: スニペットの同期 \(message)")
        case .merged(let r):
            lastError = nil
            var merged = r.merged
            var changedLocal = r.changedLocal
            // 同期している間に手元が変わったら、その変更を結果の上に重ねる
            // （ファイルにはもう r.merged を書いたので、それを基準に、同期を始めたときの手元からの変更だけを足す）
            if model.snippets != local {
                let again = SnippetSync.merge(base: local, local: model.snippets, remote: r.merged, remoteDeleted: r.deleted, english: Lang.isEnglish)
                merged = again.merged
                changedLocal = merged != model.snippets
                // 手元の新しい変更をファイルにも書くため、もう一度同期する
                pending = true
            }
            // 基準はファイルに書いた内容（r.merged と消したものの一覧）。手元の内容と一緒に入れて、1 つのファイルに保存する
            applying = true
            model.applySync(library: changedLocal ? merged : nil, base: SnippetSyncBase(folder: folder, library: r.merged, deleted: r.deleted))
            applying = false
            lastSync = Date()
            if r.conflicts > 0 {
                HUD.shared.show(L("スニペットの同期で、両方の Mac で直したものが \(r.conflicts) 件ありました。ほかの Mac の版を「…\(SnippetSync.conflictSuffix.ja)」として残しています", "Snippet sync: \(r.conflicts) \(r.conflicts == 1 ? "snippet was" : "snippets were") edited on both Macs. The other Mac's version was kept as “…\(SnippetSync.conflictSuffix.en)”."), duration: 6)
            }
        }
        NotificationCenter.default.post(name: .snippetSyncStatusChanged, object: nil)
    }
}
