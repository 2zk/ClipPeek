import AppKit
import ClipPeekCore
import QuickLookThumbnailing

/// フォルダタブの 1 つのファイル（SPEC 6 章）
nonisolated struct FolderEntry: Equatable {
    let url: URL
    let added: Date
    let modified: Date
    let size: Int
    /// サブフォルダの中のファイルなら、登録フォルダからの相対的なフォルダ（例: 「案件A/画像」。SPEC 6.2）
    var subfolder: String? = nil

    var name: String { url.lastPathComponent }
    /// 検索に使う名前（サブフォルダ名でも見つかるように）
    var searchName: String { subfolder.map { "\($0)/\(name)" } ?? name }
    var isImage: Bool { FileRef.isImage(path: url.path) }
    /// サムネイルを出せる種類（画像に加えて PDF・SVG）
    var hasThumbnail: Bool { isImage || ["pdf", "svg"].contains(url.pathExtension.lowercased()) }
    /// 大きさ（「12 KB」など）
    var sizeText: String { ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file) }
    /// VoiceOver の読み上げ（一覧とグリッドで同じ）
    var accessibilityText: String {
        L("ファイル、\(name)\(subfolder.map { "、フォルダ \($0)" } ?? "")、\(sizeText)", "File, \(name)\(subfolder.map { ", folder \($0)" } ?? ""), \(sizeText)")
    }
}

/// 登録フォルダの中身を読み、変化を見張る
final class FolderService {
    static let shared = FolderService()
    /// フォルダの変化を知らせる相手。パネルと小窓が同じフォルダを見ていても、片方が閉じたときにもう片方の見張りを止めないため
    enum WatchOwner { case panel, folderPeek }

    /// 見張り（止めるための処理と、サブフォルダまで見張っているか、見張っている場所）
    private var watchers: [UUID: (cancel: () -> Void, recursive: Bool, path: String)] = [:]
    /// 件数の上限で切ったフォルダ（一覧の下に知らせる）
    private(set) var truncated: Set<UUID> = []
    private let thumbs: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 600
        // プレビュー用の大きなものは 1 枚 1.6 MB ほどになるので、全体の大きさでも区切る
        c.totalCostLimit = 128 * 1024 * 1024
        return c
    }()
    /// 作っている途中のサムネイル。同じものを何度も頼まず、できたら待っている全員に渡す
    private var pendingThumbs: [String: [(NSImage) -> Void]] = [:]
    /// ClipPeek でゴミ箱に入れたファイル（⌘Z で戻すため）。1 回の操作ごとに、ゴミ箱の中の場所 → 元の場所
    private var trashed: [[(trashURL: URL, original: URL)]] = []

    enum ListResult {
        case ok([FolderEntry])
        case denied
        case missing
    }

    /// 最後に読んだ一覧。検索の 1 文字ごとにディスクを読み直さないよう、フォルダが変わるまで使い回す
    private var listCache: [UUID: (folder: RegisteredFolder, result: ListResult)] = [:]

    /// 次に一覧を求められたときに読み直す（パネルを開き直したとき。閉じている間は見張っていないため）
    func invalidateLists() { listCache.removeAll() }

    /// 1 つのフォルダだけ、次に一覧を求められたときに読み直す
    func invalidateList(_ id: UUID) { listCache.removeValue(forKey: id) }

    func isWatching(_ id: UUID) -> Bool { watchers[id] != nil }

    /// 裏で一覧を読んでいる途中か（空のフォルダと見分けるため）
    /// その場で受け取れたときも loading からは少し遅れて外れるので、もう覚えているかも見る
    func isLoading(_ id: UUID) -> Bool { loading.contains(id) && listCache[id] == nil }

    /// 裏で読んだ結果の受け渡し（呼び出し元が待っている間に読み終えたら、その場で受け取る）
    nonisolated private final class ReadBox: @unchecked Sendable {
        let lock = NSLock()
        var value: (ListResult, Bool)?
        var taken = false
    }

    func list(_ folder: RegisteredFolder) -> ListResult {
        if let c = listCache[folder.id], c.folder == folder { return c.result }
        // 裏で読む（数万件のフォルダや、応答の遅いネットワーク上のフォルダで、パネルが止まらないように）。
        // サブフォルダを含めないときは、すぐ読み終わることが多いので少しだけ待ち、間に合えばその場で返す（空の一覧がちらつかないように）。
        // 間に合わなければ前の一覧を出しておき、読み終えたら見張りの知らせと同じ形で、表示し直してもらう
        guard !loading.contains(folder.id) else { return lastList(folder) }
        loading.insert(folder.id)
        let box = ReadBox()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let read = Self.readList(folder)
            box.lock.lock()
            box.value = read
            box.lock.unlock()
            done.signal()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.loading.remove(folder.id)
                let changed = self.changedWhileLoading.remove(folder.id) != nil
                box.lock.lock()
                let taken = box.taken
                box.lock.unlock()
                // 呼び出し元がその場で受け取ったときは、もう覚えて表示している
                guard !taken else { return }
                if changed {
                    // 読んでいる間に中身が変わった: この結果は仮に出すだけにして、表示し直すときに読み直す
                    self.lastResult[folder.id] = (folder, read.0)
                } else {
                    self.store(folder, read.0, read.1)
                }
                self.notifyChange(folder.id)
                NotificationCenter.default.post(name: .folderListLoaded, object: nil)
            }
        }
        if !folder.includeSubfolders, done.wait(timeout: .now() + 0.2) == .success {
            box.lock.lock()
            let read = box.value
            if read != nil { box.taken = true }
            box.lock.unlock()
            if let (result, cut) = read {
                store(folder, result, cut)
                return result
            }
        }
        return lastList(folder)
    }

    /// 読み直している間に出しておく、前に読んだ一覧（同じ場所のものだけ）
    private func lastList(_ folder: RegisteredFolder) -> ListResult {
        if let last = lastResult[folder.id], last.folder.path == folder.path { return last.result }
        return .ok([])
    }

    /// 読み終えた一覧を覚える（サブフォルダを読み直している間は、これを出しておく）
    private var lastResult: [UUID: (folder: RegisteredFolder, result: ListResult)] = [:]
    /// 裏で読んでいるフォルダ
    private var loading: Set<UUID> = []
    /// 裏で読んでいる間に、中身が変わったと知らせがあったフォルダ
    private var changedWhileLoading: Set<UUID> = []
    /// フォルダの中身が変わったときの知らせ先（見張りを張ったときに、相手ごとに覚える）
    private var changeHandlers: [UUID: [WatchOwner: () -> Void]] = [:]

    private func notifyChange(_ id: UUID) {
        changeHandlers[id].map { Array($0.values) }?.forEach { $0() }
    }

    private func store(_ folder: RegisteredFolder, _ result: ListResult, _ cut: Bool) {
        listCache[folder.id] = (folder, result)
        lastResult[folder.id] = (folder, result)
        if cut { truncated.insert(folder.id) } else { truncated.remove(folder.id) }
    }

    /// 最後に読んだときに読めたか（読めた true、許可がなかった false、まだ読んでいない nil）
    func accessStatus(_ id: UUID) -> Bool? {
        guard let r = (listCache[id] ?? lastResult[id])?.result else { return nil }
        if case .denied = r { return false }
        return true
    }

    /// 開発時の確認用: その場で読む
    func listNow(_ folder: RegisteredFolder) -> ListResult {
        let (result, cut) = Self.readList(folder)
        store(folder, result, cut)
        return result
    }

    /// 裏のキューからも呼ぶので、インスタンスの状態に触れない。件数の上限で切ったかも返す
    nonisolated private static func readList(_ folder: RegisteredFolder) -> (ListResult, Bool) {
        var cut = false
        let result = readEntries(folder, cut: &cut)
        return (result, cut)
    }

    nonisolated private static func readEntries(_ folder: RegisteredFolder, cut: inout Bool) -> ListResult {
        let dir = URL(fileURLWithPath: folder.path, isDirectory: true).standardizedFileURL
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { return .missing }
        let keys: [URLResourceKey] = [.addedToDirectoryDateKey, .contentModificationDateKey, .fileSizeKey, .isRegularFileKey, .isDirectoryKey]
        var entries: [FolderEntry] = []
        func entry(_ u: URL, subfolder: String?) -> FolderEntry? {
            let v = try? u.resourceValues(forKeys: Set(keys))
            guard v?.isRegularFile ?? true, folder.shows(fileNamed: u.lastPathComponent) else { return nil }
            return FolderEntry(url: u,
                               added: v?.addedToDirectoryDate ?? v?.contentModificationDate ?? .distantPast,
                               modified: v?.contentModificationDate ?? .distantPast,
                               size: v?.fileSize ?? 0,
                               subfolder: subfolder)
        }
        if folder.includeSubfolders {
            // 2 階層下までたどり、平らに並べる。ディスクを読みすぎないよう、見る数にも上限を設ける
            guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: keys,
                                                          options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return .denied }
            var scanned = 0
            let base = dir.path.hasSuffix("/") ? dir.path : dir.path + "/"
            while let u = e.nextObject() as? URL {
                scanned += 1
                if scanned > 20_000 { cut = true; break }
                if (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                    if e.level > RegisteredFolder.subfolderDepth { e.skipDescendants() }
                    continue
                }
                let parent = u.deletingLastPathComponent().standardizedFileURL.path
                let rel = parent.hasPrefix(base) ? String(parent.dropFirst(base.count)) : nil
                if let x = entry(u, subfolder: (rel?.isEmpty ?? true) ? nil : rel) { entries.append(x) }
            }
            // 読めなかったときは、許可がないものとして案内する
            if scanned == 0, (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) == nil { return .denied }
        } else {
            let urls: [URL]
            do {
                urls = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
            } catch {
                return .denied
            }
            entries = urls.compactMap { entry($0, subfolder: nil) }
        }
        switch folder.sort {
        case .added: entries.sort { $0.added > $1.added }
        case .modified: entries.sort { $0.modified > $1.modified }
        case .name: entries.sort { $0.searchName.localizedStandardCompare($1.searchName) == .orderedAscending }
        }
        if folder.includeSubfolders, entries.count > RegisteredFolder.subfolderLimit {
            entries = Array(entries.prefix(RegisteredFolder.subfolderLimit))
            cut = true
        }
        return .ok(entries)
    }

    /// フォルダの中身が増えたり消えたりしたら知らせる。サブフォルダもまとめて出すときは、下の階層の変化も見張る
    func watch(_ folder: RegisteredFolder, owner: WatchOwner = .panel, onChange: @escaping () -> Void) {
        let id = folder.id
        changeHandlers[id, default: [:]][owner] = onChange
        if let w = watchers[id] {
            if w.recursive == folder.includeSubfolders, w.path == folder.path { return }
            w.cancel()
            watchers.removeValue(forKey: id)
        }
        let fire = { [weak self] in
            self?.listCache.removeValue(forKey: id)
            if self?.loading.contains(id) == true { self?.changedWhileLoading.insert(id) }
            self?.notifyChange(id)
        }
        if folder.includeSubfolders {
            guard let cancel = Self.watchRecursively(folder.path, fire) else { return }
            watchers[id] = (cancel, true, folder.path)
            return
        }
        let fd = open(folder.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete, .revoke], queue: .main)
        src.setEventHandler { [weak self, weak src] in
            // フォルダ自体が消えた・移った・ディスクが外れたときは見張りをやめる。次に一覧を読むときに張り直す
            if let src, !src.data.intersection([.delete, .rename, .revoke]).isEmpty {
                src.cancel()
                self?.watchers.removeValue(forKey: id)
            }
            fire()
        }
        src.setCancelHandler { close(fd) }
        src.resume()
        watchers[id] = ({ src.cancel() }, false, folder.path)
    }

    /// FSEvents で、下の階層を含めて見張る。止める処理を返す
    private static func watchRecursively(_ path: String, _ fire: @escaping () -> Void) -> (() -> Void)? {
        final class Box { let fire: () -> Void; init(_ f: @escaping () -> Void) { fire = f } }
        let box = Box(fire)
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passRetained(box).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        guard let stream = FSEventStreamCreate(nil, { _, info, _, _, _, _ in
            guard let info else { return }
            Unmanaged<Box>.fromOpaque(info).takeUnretainedValue().fire()
        }, &ctx, [path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5,
           FSEventStreamCreateFlags(kFSEventStreamCreateFlagNoDefer)) else {
            Unmanaged.passUnretained(box).release()
            return nil
        }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        return {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            Unmanaged.passUnretained(box).release()
        }
    }

    /// owner への知らせをやめる。知らせる相手がいなくなったフォルダは、見張りも止める
    func stopWatching(owner: WatchOwner = .panel, except ids: Set<UUID>) {
        for id in Array(changeHandlers.keys) where !ids.contains(id) {
            changeHandlers[id]?.removeValue(forKey: owner)
            guard changeHandlers[id]?.isEmpty ?? true else { continue }
            changeHandlers.removeValue(forKey: id)
            watchers.removeValue(forKey: id)?.cancel()
        }
    }

    // MARK: - サムネイル

    /// size は表示する大きさ（ポイント）。画面の倍率はここで掛ける。
    /// modified を鍵に含め、同じ名前で中身が変わったファイルに古い絵を出さない
    func thumbnail(_ url: URL, size: CGFloat, modified: Date, ready: @escaping (NSImage) -> Void) -> NSImage? {
        let key = "\(Int(size))|\(modified.timeIntervalSince1970)|\(url.path)"
        if let t = thumbs.object(forKey: key as NSString) { return t }
        if pendingThumbs[key] != nil {
            pendingThumbs[key]?.append(ready)
            return nil
        }
        pendingThumbs[key] = [ready]
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let req = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: size, height: size), scale: scale, representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { [weak self] rep, _ in
            let img = rep?.nsImage
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let waiting = self.pendingThumbs.removeValue(forKey: key) ?? []
                guard let img else { return }
                self.thumbs.setObject(img, forKey: key as NSString, cost: img.memoryCost)
                waiting.forEach { $0(img) }
            }
        }
        return nil
    }

    // MARK: - ゴミ箱

    /// ゴミ箱に入れている途中のファイル。終わるまで取り消しの記録に入らない
    private(set) var trashing: Set<URL> = []

    /// ゴミ箱に入れている途中なら、知らせて true を返す。今取り消すと、その前に消したものを戻してしまう
    func refusesUndoWhileTrashing() -> Bool {
        guard !trashing.isEmpty else { return false }
        HUD.shared.show(L("ゴミ箱に入れている途中です。終わってから取り消してください", "Still moving files to the Trash. Undo when it finishes"), duration: 1.5)
        return true
    }

    /// ゴミ箱に入れる。すでに入れている途中のものは除く
    /// （一覧が更新される前にもう一度押されると、もうないファイルを送って「入れられない」と知らせてしまうため）。
    /// 残りがなければ何もせず、completion も呼ばない（先に始めたほうが知らせる）
    func trash(_ urls: [URL], completion: @escaping @MainActor (Bool) -> Void) {
        let urls = urls.filter { !trashing.contains($0) }
        guard !urls.isEmpty else { return }
        trashing.formUnion(urls)
        NSWorkspace.shared.recycle(urls) { [weak self] moved, error in
            DispatchQueue.main.async { [weak self] in
                self?.trashing.subtract(urls)
                self?.invalidateLists()
                let batch = moved.map { (trashURL: $0.value, original: $0.key) }
                if !batch.isEmpty {
                    self?.trashed.append(batch)
                    AppModel.shared.undoJournal.record(.fileTrash)
                }
                if (self?.trashed.count ?? 0) > 20 { self?.trashed.removeFirst() }
                completion(error == nil)
            }
        }
    }

    struct UndoResult {
        var restored: [URL] = []
        /// 元の場所に同じ名前のファイルができていて戻せなかったもの（ゴミ箱に残る。Finder から戻せる）
        var blocked: [URL] = []
        /// ゴミ箱から消えていたもの
        var gone: [URL] = []

        func showMessage() {
            var messages: [String] = []
            if !restored.isEmpty {
                messages.append(restored.count == 1 ? L("「\(restored[0].lastPathComponent)」を元の場所に戻しました", "Put “\(restored[0].lastPathComponent)” back") : L("\(restored.count) 個のファイルを元の場所に戻しました", "Put \(restored.count) files back"))
            }
            if !blocked.isEmpty {
                messages.append(L("元の場所に同じ名前のファイルがあるため戻せないものがあります（\(blocked.map(\.lastPathComponent).joined(separator: "、"))）。ゴミ箱に残っています", "Some files couldn’t be put back because a file with the same name exists in the original location (\(blocked.map(\.lastPathComponent).joined(separator: ", "))). They remain in the Trash."))
            }
            if !gone.isEmpty {
                messages.append(L("ゴミ箱に見つからないものがありました（\(gone.map(\.lastPathComponent).joined(separator: "、"))）", "Some files weren’t found in the Trash (\(gone.map(\.lastPathComponent).joined(separator: ", ")))"))
            }
            HUD.shared.show(messages.isEmpty ? L("戻せるファイルはありません", "No files to put back") : messages.joined(separator: "\n"), duration: messages.count > 1 || !blocked.isEmpty ? 4 : 1.5)
        }
    }

    static func trashQuestion(_ urls: [URL]) -> String {
        urls.count == 1 ? L("「\(urls[0].lastPathComponent)」をゴミ箱に入れます", "Move “\(urls[0].lastPathComponent)” to the Trash?") : L("\(urls.count) 個のファイルをゴミ箱に入れます", "Move \(urls.count) files to the Trash?")
    }

    /// ゴミ箱に入れる前の確認。offersSuppression は「次回から確認しない」を付けるか
    static func trashAlert(_ urls: [URL], offersSuppression: Bool) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = trashQuestion(urls)
        alert.informativeText = L("履歴から消すのと違い、フォルダの中の実際のファイルが macOS のゴミ箱に移ります。直後なら ⌘Z で元の場所に戻せます。", "Unlike deleting from history, this moves the actual files in the folder to the macOS Trash. You can put them back right away with ⌘Z.")
        alert.addButton(withTitle: L("ゴミ箱に入れる", "Move to Trash"))
        alert.addButton(withTitle: L("キャンセル", "Cancel"))
        if offersSuppression {
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = L("次回から確認しない", "Don’t ask again")
        }
        return alert
    }

    /// ゴミ箱に入れた結果の知らせ。undoKey は ⌘Z を案内するか（キーを受けていない窓では、⌘Z が作業中のアプリに届くので案内しない）
    static func trashMessage(_ urls: [URL], ok: Bool, undoKey: Bool = true) -> String {
        guard ok else { return L("ゴミ箱に入れられないファイルがありました", "Some files couldn’t be moved to the Trash") }
        let what = urls.count == 1 ? L("「\(urls[0].lastPathComponent)」", "“\(urls[0].lastPathComponent)”") : L("\(urls.count) 個のファイル", "\(urls.count) files")
        guard undoKey else { return L("\(what)をゴミ箱に入れました", "Moved \(what) to the Trash") }
        return L("\(what)をゴミ箱に入れました（⌘Z で戻せます）", "Moved \(what) to the Trash (⌘Z to undo)")
    }

    /// 直前に ClipPeek でゴミ箱に入れた 1 回分だけを元の場所に戻す。それより古い分には手を付けない
    func undoTrash() -> UndoResult {
        let fm = FileManager.default
        var r = UndoResult()
        guard let batch = trashed.popLast() else { return r }
        defer { invalidateLists() }
        for t in batch {
            guard fm.fileExists(atPath: t.trashURL.path) else { r.gone.append(t.original); continue }
            if fm.fileExists(atPath: t.original.path) {
                r.blocked.append(t.original)
                continue
            }
            do {
                try fm.createDirectory(at: t.original.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.moveItem(at: t.trashURL, to: t.original)
                r.restored.append(t.original)
            } catch {
                r.blocked.append(t.original)
            }
        }
        // 戻せなかった分は記録に戻さない。残すと ⌘Z のたびにそれだけを試し、それより前の操作を戻せなくなるため
        return r
    }

    var canUndoTrash: Bool { !trashed.isEmpty }

    /// ゴミ箱に入れた分だけを 1 回戻す（フォルダ常時表示）。履歴の削除には触れない。
    /// 取り消しの順番の記録からも外す。パネルの undoLast は、自分で記録から取り出してから undoTrash を呼ぶ
    func undoNewestTrash() -> UndoResult {
        AppModel.shared.undoJournal.removeNewest(.fileTrash)
        return undoTrash()
    }

    // MARK: - 既定のフォルダ

    /// スクリーンショットの保存先（~/Pictures/ClipPeek）を作り、フォルダタブとして登録する（SPEC 4.5）
    static func ensureDefaultFolder() {
        let model = AppModel.shared
        guard model.settings.folders.isEmpty, !UserDefaults.standard.bool(forKey: DefaultsKey.didCreateDefaultFolder) else { return }
        let pics = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0].appendingPathComponent("ClipPeek", isDirectory: true)
        try? FileManager.default.createDirectory(at: pics, withIntermediateDirectories: true)
        model.updateSettings { $0.folders = [RegisteredFolder(name: L("スクリーンショット", "Screenshots"), path: pics.path)] }
        UserDefaults.standard.set(true, forKey: DefaultsKey.didCreateDefaultFolder)
    }
}

/// フォルダタブのファイルをクリップボードに書く（SPEC 6.4: 画像ファイルは画像の中身も一緒に渡す）
enum FileWriter {
    static func write(_ urls: [URL], to pb: NSPasteboard) {
        LazyImageFileProvider.current = []
        var items: [NSPasteboardItem] = []
        for u in urls {
            let p = NSPasteboardItem()
            p.setString(u.absoluteString, forType: .fileURL)
            p.setString(u.lastPathComponent, forType: .string)
            // 画像ファイル 1 つのときは、画像としても貼れるようにする
            if urls.count == 1 { provideImage(u, on: p) }
            items.append(p)
        }
        pb.writeObjects(items)
    }

    /// 画像ファイルを、ファイルとしてではなく画像として書く。書ける画像がなければ、何も書かずに false
    static func writeImages(_ urls: [URL], to pb: NSPasteboard) -> Bool {
        LazyImageFileProvider.current = []
        let items = urls.compactMap { u -> NSPasteboardItem? in
            let p = NSPasteboardItem()
            return provideImage(u, on: p) ? p : nil
        }
        return !items.isEmpty && pb.writeObjects(items)
    }

    /// 画像ファイルの中身を、貼り付け先が求めたときに読んで渡す
    /// （最大 50 MB のファイルを、貼る前にメインスレッドで読まないように）。画像でないか大きすぎれば false
    @discardableResult
    private static func provideImage(_ u: URL, on p: NSPasteboardItem) -> Bool {
        let ext = u.pathExtension.lowercased()
        guard FileRef.imageExtensions.contains(ext),
              let attrs = try? FileManager.default.attributesOfItem(atPath: u.path),
              let size = attrs[.size] as? Int, size <= 50 * 1024 * 1024,
              let native = ext == "png" ? .png : UTType(filenameExtension: ext).flatMap({ $0.conforms(to: .image) ? NSPasteboard.PasteboardType($0.identifier) : nil }) else { return false }
        let provider = LazyImageFileProvider(url: u, nativeType: native)
        // TIFF は、前と同じく小さいものだけ（作るのに時間がかかるため）
        p.setDataProvider(provider, forTypes: size <= 4 * 1024 * 1024 ? [native, .tiff] : [native])
        LazyImageFileProvider.current.append(provider)
        return true
    }

    /// ファイルの ⌘C: クリップボードに残し、ファイルタブにも記録する（SPEC 5.7）
    static func copyAndRecord(_ urls: [URL]) {
        let change = ClipboardMonitor.shared.writeOwn { pb in
            pb.clearContents()
            write(urls, to: pb)
        }
        record(urls.map(\.path), changeCount: change)
        HUD.shared.show(urls.count == 1 ? L("ファイルをコピーしました", "Copied the file") : L("\(urls.count) 個のファイルをコピーしました", "Copied \(urls.count) files"), duration: 1.2)
    }

    /// ClipPeek がクリップボードに残したファイルを、ファイルの履歴に入れる
    static func record(_ paths: [String], changeCount change: Int) {
        let model = AppModel.shared
        if model.settings.recordFiles,
           let id = model.add(.files(paths: paths, sourceBundleID: Bundle.main.bundleIdentifier, sourceAppName: ClipItem.ownSourceName),
                              imageData: nil, changeCount: change) {
            // Finder でコピーしたときと同じく、移動を追うための情報と、画像ファイルの中身を残す（SPEC 5.10）。
            // フォルダタブに出ているファイルなので、読む許可はもう得ている
            FileTracker.shared.remember(id)
            if let saved = model.history.item(id: id) { model.ensureFileImageSaved(saved) }
        }
    }
}

/// 画像ファイルの中身を、貼り付け先が求めたときに読んで渡す
final class LazyImageFileProvider: NSObject, NSPasteboardItemDataProvider {
    /// 最後に書いたもの。クリップボードが使い終えるまで持っておく
    static var current: [LazyImageFileProvider] = []
    let url: URL
    let nativeType: NSPasteboard.PasteboardType

    init(url: URL, nativeType: NSPasteboard.PasteboardType) {
        self.url = url
        self.nativeType = nativeType
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        guard let data = try? Data(contentsOf: url) else { return }
        if type == nativeType {
            // 拡張子が .png でも中身が別の形式のときは、PNG にして渡す
            if type == .png, !data.isPNG, let png = ImageCodec.png(data)?.data {
                item.setData(png, forType: type)
            } else {
                item.setData(data, forType: type)
            }
        } else if type == .tiff, let tiff = NSImage(data: data)?.tiffRepresentation {
            item.setData(tiff, forType: .tiff)
        }
    }

    func pasteboardFinishedWithDataProvider(_ pasteboard: NSPasteboard) {
        Self.current.removeAll { $0 === self }
    }
}
