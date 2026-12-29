import AppKit
import ClipPeekCore

/// macOS 標準のスクリーンショット（ファイルに保存したもの）を画像タブに記録する（SPEC 10 章、11.2）。
/// Spotlight の「スクリーンショット」の印（kMDItemIsScreenCapture）で、保存先に新しくできたものを見つける
final class SystemScreenshotWatcher {
    static let shared = SystemScreenshotWatcher()

    private var query: NSMetadataQuery?
    private var started = Date()
    private var seen: Set<String> = []
    /// 見張っている保存先（シンボリックリンクと末尾の / をそろえたもの）
    private var watchedFolder: String?
    /// macOS の保存先が変わっていないかを確かめる（変えても ClipPeek には知らせが来ないため）
    private var folderCheck: Timer?

    /// 設定に合わせて見張りを始める・やめる。保存先が変わっていれば、新しい保存先で見張り直す
    func update() {
        let on = AppModel.shared.settings.recordSystemScreenshots
        if on, query == nil {
            start(since: Date())
        } else if !on, query != nil {
            stop()
            seen.removeAll()
        } else if on, Self.currentFolder() != watchedFolder {
            // 見張り直す間にできたものも拾えるよう、始めた時刻はそのまま
            let since = started
            stop()
            start(since: since)
        }
    }

    /// macOS のスクリーンショットの保存先（未設定ならデスクトップ）
    static var systemFolder: String {
        let path = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location")
            .map { ($0 as NSString).expandingTildeInPath } ?? (NSHomeDirectory() + "/Desktop")
        return (path as NSString).abbreviatingWithTildeInPath
    }

    /// いまの macOS の保存先（読み直してから、シンボリックリンクと末尾の / をそろえる）
    private static func currentFolder() -> String {
        CFPreferencesAppSynchronize("com.apple.screencapture" as CFString)
        let path = (systemFolder as NSString).expandingTildeInPath
        return URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL.path
    }

    private func start(since: Date) {
        let q = NSMetadataQuery()
        // オンにした後にできたものだけを記録する（それまでのスクリーンショットを一度に取り込まない）
        started = since
        q.predicate = NSPredicate(format: "kMDItemIsScreenCapture == 1 AND kMDItemContentCreationDate >= %@", started as NSDate)
        let folder = Self.currentFolder()
        watchedFolder = folder
        q.searchScopes = [folder]
        q.notificationBatchingInterval = 0.5
        NotificationCenter.default.addObserver(self, selector: #selector(gathered), name: .NSMetadataQueryDidFinishGathering, object: q)
        NotificationCenter.default.addObserver(self, selector: #selector(gathered), name: .NSMetadataQueryDidUpdate, object: q)
        q.start()
        query = q
        if folderCheck == nil {
            folderCheck = .onMain(every: 60, tolerance: 10) { [weak self] in self?.update() }
        }
    }

    private func stop() {
        query?.stop()
        if let query { NotificationCenter.default.removeObserver(self, name: nil, object: query) }
        query = nil
        watchedFolder = nil
        folderCheck?.invalidate()
        folderCheck = nil
    }

    @objc private func gathered(_ note: Notification) {
        guard let q = query else { return }
        q.disableUpdates()
        defer { q.enableUpdates() }
        guard let folder = watchedFolder else { return }
        // ClipPeek 自身が保存したスクリーンショットには、スクリーンショットの印が付かないので、ここには来ない
        for i in 0..<q.resultCount {
            guard let item = q.result(at: i) as? NSMetadataItem,
                  let path = item.value(forAttribute: NSMetadataItemPathKey) as? String,
                  !seen.contains(path) else { continue }
            seen.insert(path)
            // 文字のままではなく、シンボリックリンクと末尾の / をそろえて比べる
            let dir = URL(fileURLWithPath: path).deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
            guard dir == folder else { continue }
            record(path)
        }
    }

    private func record(_ path: String) {
        let model = AppModel.shared
        guard model.settings.recordImages, !model.pause.isActive else { return }
        let limit = model.settings.maxImageBytes
        DispatchQueue.global(qos: .utility).async {
            let tooLarge = { DispatchQueue.main.async { AppModel.shared.noteSkipped(.tooLarge) } }
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: path), let size = attrs[.size] as? Int else { return }
            guard size <= limit else { return tooLarge() }
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
                  let (png, width, height) = ImageCodec.png(data) else { return }
            DispatchQueue.main.async {
                guard png.count <= limit else { return model.noteSkipped(.tooLarge) }
                var item = ClipItem.image(png: png, width: width, height: height,
                                          sourceBundleID: "com.apple.screencaptureui", sourceAppName: ClipItem.screenshotSourceName)
                item.name = (path as NSString).lastPathComponent
                model.add(item, imageData: png, changeCount: nil)
            }
        }
    }
}
