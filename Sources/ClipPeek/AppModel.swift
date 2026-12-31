import AppKit
import ClipPeekCore

/// 一時停止の状態を、メニューなどに出す文にする（状態そのものは ClipPeekCore の PauseState）
extension PauseState {
    var label: String? {
        guard isActive else { return nil }
        switch self {
        case .none: return nil
        case .once: return L("次の 1 回は記録しません", "Not recording the next copy")
        case .until(let d):
            let f = DateFormatter()
            f.dateFormat = "H:mm"
            return L("\(f.string(from: d)) まで記録を一時停止中", "Recording paused until \(f.string(from: d))")
        case .indefinite: return L("記録を一時停止中", "Recording paused")
        }
    }
}

final class AppModel {
    static let shared: AppModel = {
        #if DEBUG
        TestRun.forbid("AppModel.shared")
        #endif
        return AppModel()
    }()

    private(set) var settings = AppSettings()
    /// 今の履歴。一時履歴モードの間は、保存しない一時的な履歴に入れ替える（SPEC 10 章）
    private(set) var history = HistoryStore()
    /// パネルで行った削除・ゴミ箱の順番。⌘Z で新しいものから戻す（SPEC 5.9）
    var undoJournal = UndoJournal()
    var snippets = SnippetLibrary() {
        didSet {
            guard !loadingSnippets else { return }
            scheduleSnippetSave()
            SnippetSyncService.shared.localChanged()
            let before = oldValue.assignedShortcuts(), after = snippets.assignedShortcuts()
            if before.map(\.0) != after.map(\.0) || before.map(\.1) != after.map(\.1) {
                SnippetShortcutCenter.shared.scheduleRefresh()
            }
            // 編集の窓は写しを持つので、どこから変えても取り込み直してもらう（古い写しで上書きさせない）
            NotificationCenter.default.post(name: .snippetsChanged, object: nil)
        }
    }
    /// ファイルから読んだスニペットを入れている間。書き直し・同期・ショートカットの登録をしない
    /// （同期は SnippetSyncService.start、ショートカットは GlobalShortcutCenter.start で、このあと始める）
    private var loadingSnippets = false
    /// 前回の同期でそろえた内容。スニペットと同じファイルに保存する
    private(set) var snippetSyncBase: SnippetSyncBase?
    var drafts = DraftBook()
    private(set) var store: EncryptedStore?
    /// 起動時の読み込みで起きたこと（パネルの上部に出す）
    var storageError: String? {
        storageProblems.isEmpty ? nil : storageProblems.map(\.message).joined(separator: L("", " "))
    }
    /// setAside: 読めなかったデータを別の場所に残した、という知らせ（それを消したら出さない）
    private var storageProblems: [(message: String, setAside: Bool)] = []

    var pause: PauseState = .none {
        didSet {
            // 「再開するまで」などは起動し直しても続ける（知らないうちに記録が戻らないように）
            if let v = pause.storedValue { UserDefaults.standard.set(v, forKey: DefaultsKey.recordingPause) }
            else { UserDefaults.standard.removeObject(forKey: DefaultsKey.recordingPause) }
            pauseTimer?.invalidate()
            pauseTimer = nil
            // 時間を決めた一時停止は、時間が来たら止める（アイコンとメニューを元に戻すため）
            if case .until(let end) = pause {
                pauseTimer = .onMain(at: end) { [weak self] in
                    if case .until = self?.pause { self?.pause = .none }
                }
            }
            NotificationCenter.default.post(name: .statusChanged, object: nil)
        }
    }
    private var pauseTimer: Timer?
    /// 最後に「見た目の大きさでコピー」した画像（履歴から消した後も、クリップボードに残っていれば入れ替えるため）
    private var lastShrunkCopy: (source: String, hash: String)?
    /// 次に履歴を保存し終えてから消す画像など
    private var blobsToDelete: [UUID] = []

    /// 前回パネルを開いてから記録しなかったもの
    private(set) var skippedSincePanel: [(Date, PrivacyFilter.Reason)] = []
    /// 消された内容を履歴からも消すための見張り（SPEC 10 章）
    var clearWatch = ClearedContentWatch()
    /// 画像ファイルの中身を保存している途中の項目
    private var savingFileImages: Set<UUID> = []
    /// いま取り込んでいるクリップボードの変化
    var capturingChange: Int?
    /// 裏で PNG に変換している画像を、終わったときに記録してよいか
    var pendingCaptures = PendingCaptures()
    /// その変換の仕事（古い順）。1 つずつ行う
    var captureJobs: [CaptureJob] = []
    let captureQueue = DispatchQueue(label: "ClipPeek.capture", qos: .userInitiated)
    /// 最後に記録したクリップボードの内容（直近の履歴を消すときにクリップボードも空にするため）
    private(set) var lastRecorded: (changeCount: Int, itemID: UUID)?

    private let saveQueue = DispatchQueue(label: "ClipPeek.save", qos: .utility)
    private var saveWork: DispatchWorkItem?
    /// サムネイル（大きさごと）。画素数をコストにして、全体の大きさで区切る
    private let thumbCache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.totalCostLimit = 64 * 1024 * 1024
        return c
    }()
    /// 裏で作っているサムネイルと、できたら知らせる先
    private var thumbWaiting: [String: [(NSImage) -> Void]] = [:]
    /// 作れなかったサムネイル（行を描くたびに読み直さない）
    private var thumbFailed = Set<String>()
    /// 直前に見た画像（矢印で行き来するたびに、復号と読み込みをし直さないため）
    private let imageCache: NSCache<NSUUID, NSImage> = {
        let c = NSCache<NSUUID, NSImage>()
        c.countLimit = 6
        return c
    }()
    /// 保存に失敗したことを、続けて何度も知らせないため
    private var lastSaveFailureNotice: Date?

    // MARK: - 読み込み

    func load() {
        if let data = UserDefaults.standard.data(forKey: DefaultsKey.settings),
           !data.isEmpty {
            do {
                // 範囲の外の値（前の版で保存したものなど）は、読み込むときに直す
                settings = try JSONDecoder().decode(AppSettings.self, from: data).clamped()
            } catch {
                // 既定値で始めると次の保存で上書きするので、読めなかったものを別のキーに残す
                UserDefaults.standard.set(data, forKey: DefaultsKey.settingsUnreadable)
                NSLog("ClipPeek: 設定を読めませんでした: \(error)")
                // 除外アプリなども既定に戻るので、黙って始めない
                settings = .afterUnreadable
                addStorageProblem(L("設定を読めなかったため、既定の設定で始めました。履歴が消えないよう、件数と保存期間は無制限にしています。除外アプリなどと合わせて、設定で確かめてください。", "Settings couldn't be read, so ClipPeek started with the defaults. To keep your history, the item and retention limits are set to unlimited. Check these, your excluded apps, and other settings."))
            }
        }
        applySettingsToHistory()
        // 前の起動から続く一時停止（時間が過ぎていれば、保存したものも消える）
        pause = PauseState(storedValue: UserDefaults.standard.string(forKey: DefaultsKey.recordingPause)) ?? .none
        do {
            let key = try EncryptionKey.loadOrCreate()
            switch try EncryptedStore.open(directory: AppPaths.dataDirectory, key: key) {
            case .ready(let store):
                load(from: store)
            case .startedOver(let store):
                load(from: store)
                addStorageProblem(L("保存していたデータは、別の鍵か古い形式で書かれていて読めないため、別の場所（unreadable フォルダ）に残して新しく始めました。", "Saved data was written with a different key or in an older format, so it was kept in the “unreadable” folder and ClipPeek started fresh."), setAside: true)
            case .newerFormat(let version):
                addStorageProblem(L("保存してあるデータは新しい ClipPeek のもの（形式 \(version)）なので、読めません。データはそのまま残し、この起動中の内容は保存せず、画像は履歴に入れません。", "The saved data is from a newer version of ClipPeek (format \(version)) and can't be read. It was left unchanged. Until ClipPeek is updated, nothing will be saved and images won't be added to history."))
            }
        } catch {
            addStorageProblem(L("履歴を保存する場所を用意できませんでした（\(error.localizedDescription)）。この起動中の履歴は保存されず、画像は履歴に入りません。", "Couldn't prepare a place to save history (\(error.localizedDescription)). Until ClipPeek is relaunched, history won't be saved and images won't be added."))
            NSLog("ClipPeek: \(error)")
        }
    }

    /// 読み込みで起きたことを、パネルの上部の知らせに足す
    private func addStorageProblem(_ message: String, setAside: Bool = false) {
        storageProblems.append((message, setAside))
        NSLog("ClipPeek: \(message)")
    }

    private func load(from store: EncryptedStore) {
        self.store = store
        // 履歴
        let loaded = store.loadItems()
        history.replaceAll(loaded.items)
        if let error = loaded.blocked {
            addStorageProblem(L("保存していた履歴を開けませんでした（\(error.localizedDescription)）。そのまま残し、この起動中の履歴は保存しません。", "Saved history couldn't be opened (\(error.localizedDescription)). It was left unchanged, and history won't be saved until ClipPeek is relaunched."))
        }
        if loaded.setAside > 0 {
            addStorageProblem(L("履歴のうち \(loaded.setAside) 件が壊れていて読めなかったため、別の場所に残しました。", "\(loaded.setAside) history \(loaded.setAside == 1 ? "item was" : "items were") damaged and set aside."), setAside: true)
        }
        if loaded.unopened > 0 {
            addStorageProblem(L("履歴のうち \(loaded.unopened) 件のファイルを開けませんでした。ファイルはそのまま残しています。", "\(loaded.unopened) history \(loaded.unopened == 1 ? "file" : "files") couldn't be opened and \(loaded.unopened == 1 ? "was" : "were") left unchanged."))
        }
        // スニペット。読める分だけを読むことはしない（欠けた分を、同期が「消した」と取り違えるため）
        let snippetsFile = read(SnippetsFile.self, StoreFile.snippets, L("スニペット", "snippets"), from: store)
        if let file = snippetsFile.value {
            loadingSnippets = true
            snippets = file.library
            loadingSnippets = false
            snippetSyncBase = file.syncBase
        } else if !store.isBlocked(StoreFile.snippets) {
            // 初めての起動や、読めずに移したときは、見本を入れて保存する。
            // 同期しているときは空で始める（見本を、ほかの Mac にまで足さないように）
            snippets = settings.snippetSyncFolder == nil ? .sample(english: Lang.isEnglish) : SnippetLibrary()
        }
        if snippetsFile.needsSave { saveSnippets() }
        // 下書き
        let book = read(DraftBook.self, StoreFile.drafts, L("エディタの下書き", "editor drafts"), from: store, salvage: DraftBook.salvage)
        if let d = book.value { drafts = d }
        if book.needsSave { saveDrafts() }
        expireDrafts()
        prune()
        // 開けない項目があるときは、その項目が使う画像を消さないよう、片付けを次の起動に回す
        if loaded.blocked == nil, loaded.unopened == 0 {
            store.removeOrphanBlobs(keeping: Set(history.items.flatMap(\.blobIDs)), setAside: loaded.setAside > 0)
        }
        prepareSearch()
    }

    /// 「貼った後」の控えのうち、期限を過ぎたものを消す
    func expireDrafts() {
        let before = drafts.pasted.count
        drafts.expire(limit: settings.draftPastedLimit, lifetime: TimeInterval(settings.draftPastedDays) * 86400)
        if drafts.pasted.count != before { saveDrafts(removed: true) }
    }

    /// 検索の用意を裏で済ませておく（長い項目が多いと、初めて検索したときにパネルが止まるため）。
    /// 少しずつ渡し、途中で検索されても、済んだ分は使えるようにする
    private func prepareSearch() {
        // 用意の途中で履歴が変わったら、残りだけで始め直す
        searchPreparation?.cancel()
        let target = history
        let items = target.itemsToPrepare
        guard !items.isEmpty else { return searchPreparation = nil }
        searchPreparation = Task {
            for start in stride(from: 0, to: items.count, by: 50) {
                let chunk = Array(items[start..<min(start + 50, items.count)])
                let prepared = await Task.detached(priority: .utility) { PreparedSearch(chunk) }.value
                target.addPrepared(prepared)
                if Task.isCancelled { return }
            }
        }
    }
    private var searchPreparation: Task<Void, Never>?

    /// 名前の付いたファイルを読む。needsSave: 読んだ内容で保存し直す（しないと、次の起動でも同じことが起きる）
    private func read<T: Decodable>(_ type: T.Type, _ name: String, _ label: String, from store: EncryptedStore,
                                    salvage: ((Data) throws -> (value: T, skipped: Int))? = nil) -> (value: T?, needsSave: Bool) {
        switch store.load(type, name: name, salvage: salvage) {
        case .missing:
            return (nil, false)
        case .loaded(let v):
            return (v, false)
        case .partial(let v, let skipped):
            addStorageProblem(L("\(label)のうち \(skipped) 件を読めなかったため、元のファイルを別の場所に残し、読めた分だけを使っています。", "\(skipped) saved entries in \(label) couldn't be read. The original file was set aside, and the rest was loaded."), setAside: true)
            return (v, true)
        case .restoredPrevious(let v):
            addStorageProblem(L("最後に保存した\(label)を読めなかったため、その 1 つ前の内容に戻しました。", "The latest saved \(label) couldn't be read, so the previous version was restored."))
            return (v, true)
        case .setAside(let error):
            NSLog("ClipPeek: \(name) を読めませんでした: \(error)")
            addStorageProblem(L("保存していた\(label)を読めなかったため、別の場所に残して新しく始めました。", "Saved \(label) couldn't be read, so it was set aside and ClipPeek started fresh."), setAside: true)
            return (nil, false)
        case .blocked(let error):
            addStorageProblem(L("保存していた\(label)のファイルを開けませんでした（\(error.localizedDescription)）。ファイルはそのまま残し、この起動中の\(label)は保存しません。", "The saved \(label) file couldn't be opened (\(error.localizedDescription)). It was left unchanged, and \(label) won't be saved until ClipPeek is relaunched."))
            return (nil, false)
        }
    }

    func updateSettings(_ change: (inout AppSettings) -> Void) {
        var s = settings
        change(&s)
        // 設定画面の数値欄は負の数なども通すので、保存の前に範囲に収める
        s = s.clamped()
        guard s != settings else { return }
        settings = s
        if let data = try? JSONEncoder().encode(s) { UserDefaults.standard.set(data, forKey: DefaultsKey.settings) }
        applySettingsToHistory()
        NotificationCenter.default.post(name: .settingsChanged, object: nil)
    }

    private func applySettingsToHistory() {
        savedHistory.map(apply)
        apply(history)
    }

    private func apply(_ history: HistoryStore) {
        history.limits = settings.limits
        history.sortOrder = settings.sortOrder
        history.keepDuplicates = settings.keepDuplicates
    }

    // MARK: - 保存

    func historyDidChange(save: Bool = true) {
        if save { scheduleSave() }
        // 加えたものや、取り消して戻したものを、次に検索する前に用意しておく
        prepareSearch()
        NotificationCenter.default.post(name: .historyChanged, object: nil)
    }

    func scheduleSave() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveNow() }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
    }

    func saveNow() {
        let doomed = blobsToDelete
        blobsToDelete = []
        // 一時的な履歴は保存しない（普段の履歴は、モードに入るときに保存してある）。消す画像は一時的な項目のものなので、すぐ消す
        guard let store, !temporaryMode else {
            doomed.forEach { store?.deleteBlob(id: $0) }
            return
        }
        save(history.items, to: store, thenDelete: doomed)
    }

    private func save(_ items: [ClipItem], to store: EncryptedStore, thenDelete doomed: [UUID]) {
        saveQueue.async { [self] in
            do {
                // 変わった項目だけを書く
                try store.saveItems(items)
                // 書き終えてから、もう使わない画像を消す（書けなかったときは残し、次の起動の片付けに任せる）
                doomed.forEach { store.deleteBlob(id: $0) }
            } catch { reportSaveFailure(L("履歴", "history"), error) }
        }
    }

    /// 履歴を今すぐ保存する（消した内容を、待っている間に落ちてもファイルに残さないため）
    private func saveImmediately() {
        saveWork?.cancel()
        saveNow()
    }

    /// もう使わない画像などを、次に履歴を保存し終えてから消す。
    /// 先に消すと、履歴を書く前に落ちたとき、中身のない項目が残るため
    private func deleteBlobAfterSave(_ id: UUID) {
        blobsToDelete.append(id)
        scheduleSave()
    }

    private var snippetSaveWork: DispatchWorkItem?

    /// 編集の窓では 1 文字ごとに変わるので、少しまとめてから書く
    private func scheduleSnippetSave() {
        snippetSaveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveSnippets() }
        snippetSaveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    func saveSnippets() {
        snippetSaveWork?.cancel()
        snippetSaveWork = nil
        guard let store else { return }
        let file = SnippetsFile(library: snippets, syncBase: snippetSyncBase)
        saveQueue.async { [self] in
            do { try store.write(file, name: StoreFile.snippets) } catch { reportSaveFailure(L("スニペット", "snippets"), error) }
        }
    }

    /// 同期の結果を入れる。library は、手元が変わるときだけ渡す
    func applySync(library: SnippetLibrary?, base: SnippetSyncBase) {
        guard library != nil || base != snippetSyncBase else { return }
        snippetSyncBase = base
        if let library { snippets = library }
        saveSnippets()
    }

    /// removed: 利用者が控えを消した。1 つ前の保存にも残さない
    func saveDrafts(removed: Bool = false) {
        guard let store, !temporaryMode else { return }
        let d = drafts
        saveQueue.async { [self] in
            do { try store.write(d, name: StoreFile.drafts, keepsPrevious: !removed) } catch { reportSaveFailure(L("エディタの下書き", "the editor draft"), error) }
        }
    }

    /// 保存できなかったことを知らせる（ディスクがいっぱいのときなどに、黙って失わないように）。保存の列から呼ぶ
    nonisolated private func reportSaveFailure(_ what: String, _ error: Error) {
        // 読めないまま残しているファイルには書かない。起動したときに知らせてあるので、保存のたびには言わない
        if error is EncryptedStore.WriteBlocked { return }
        NSLog("ClipPeek: \(what)の保存に失敗 \(error)")
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let last = self.lastSaveFailureNotice, Date().timeIntervalSince(last) < 60 { return }
            self.lastSaveFailureNotice = Date()
            HUD.shared.show(L("\(what)を保存できませんでした（\(error.localizedDescription)）。ディスクの空きを確かめてください", "Couldn't save \(what) (\(error.localizedDescription)). Check that there's enough free disk space."), duration: 6)
        }
    }

    /// 終了の前に、保存を待つ
    func flush() {
        saveImmediately()
        saveDrafts()
        saveSnippets()
        saveQueue.sync {}
    }

    private enum Termination { case none, preparing, ready }
    private var termination = Termination.none

    /// 終了の前の片付けと保存。普通の終了でもシグナルでの終了でも、必ずここを 1 回だけ通す。
    /// 保存まで終わっていれば true。片付けの途中でまた呼ばれたときは false（先に始めたほうに任せる）
    @discardableResult
    func prepareForTermination() -> Bool {
        guard termination == .none else { return termination == .ready }
        termination = .preparing
        ClipboardMonitor.shared.watch.settle()
        settlePendingCaptures()
        // 一時的な履歴と下書きは残さない（普段の下書きに戻してから保存する）
        exitTemporaryMode()
        TemporaryFiles.removeAll()
        if settings.clearOnQuit { clearForMaintenance() }
        EditorController.shared.syncDraftForTermination()
        flush()
        termination = .ready
        return true
    }

    // MARK: - 取り込み

    func noteSkipped(_ reason: PrivacyFilter.Reason) {
        skippedSincePanel.append((Date(), reason))
        if skippedSincePanel.count > 50 { skippedSincePanel.removeFirst() }
        NotificationCenter.default.post(name: .statusChanged, object: reason)
        Notifier.shared.noteSkipped(reason)
    }

    func resetSkipped() { skippedSincePanel.removeAll() }

    /// ClipPeek が文字をクリップボードに入れ、テキストの履歴にも残す。クリップボードに残すコピーは、普通のコピーと同じく記録する（SPEC 5.7）
    func copyAndRecord(_ text: String, source: String = ClipItem.ownSourceName) {
        let change = ClipboardMonitor.shared.writeOwnText(text)
        recordOwnText(text, source: source, changeCount: change)
    }

    /// ClipPeek 自身が出した文字を、テキストの履歴に残す。
    /// 普通のコピーと同じく、一時停止中・大きすぎるとき・秘密に見える形のときは記録しない
    /// （ClipPeek 自身の書き込みは見張りの取り込みを通らないので、ここで同じ判定をする）
    func recordOwnText(_ text: String, source: String = ClipItem.ownSourceName, changeCount: Int?) {
        if let reason = CaptureRules.ownTextSkipReason(text, pause: pause, maxLength: settings.maxTextLength,
                                                       excludeSensitive: settings.excludeSensitivePatterns,
                                                       extraPatterns: PrivacyFilter.parsePatterns(settings.customSensitivePatterns)) {
            noteSkipped(reason)
            return
        }
        add(.text(text, sourceBundleID: Bundle.main.bundleIdentifier, sourceAppName: source), imageData: nil, changeCount: changeCount)
    }

    /// ClipPeek の画面からコピーした画像（形式や大きさを変えたもの）を履歴に残す。
    /// 普通のコピーと同じく、1 件の大きさの上限を超えたものは記録しない（SPEC 5.4）
    @discardableResult
    func recordOwnImage(_ item: ClipItem, data: Data, changeCount: Int?) -> UUID? {
        guard data.count <= settings.maxImageBytes else {
            noteSkipped(.tooLarge)
            return nil
        }
        return add(item, imageData: data, changeCount: changeCount)
    }

    /// 履歴に加える。重複のときは画像を保存しない。
    /// 一時停止中は、ClipPeek 自身のコピー・スクリーンショット・注釈を付けた画像も含めて、何も加えない（SPEC 10 章）。
    /// 「次の 1 回だけ」は、ほかのアプリでのコピーなら取り込む側が使い切ってから呼ぶ。ここでは止めるだけで、使い切らない。
    /// late: 裏で変換してから加えるときの、コピーした時刻と、まだクリップボードにあるか。
    /// 変換の間に「次の 1 回だけ」にしたときは、その前のコピーなので記録する（1 回も使い切らない）
    @discardableResult
    func add(_ item: ClipItem, imageData: Data?, rich: RichContent? = nil, changeCount: Int?, late: (copiedAt: Date, onClipboard: Bool)? = nil) -> UUID? {
        guard !pause.isActive || (late != nil && pause == .once) else {
            noteSkipped(.paused)
            return nil
        }
        // 保存先を用意できなかった起動では、画像の中身を置く場所がない。起動したときに知らせてあるので、コピーのたびには言わない
        if imageData != nil, store == nil { return nil }
        var item = item
        if imageData != nil { item.imageBlobID = UUID() }
        let result = history.add(item, now: late?.copiedAt ?? Date())
        let id: UUID
        switch result {
        case .added(let newID):
            id = newID
            if let imageData, let blob = item.imageBlobID {
                do {
                    guard let store else { throw CocoaError(.fileNoSuchFile) }
                    try store.writeBlob(imageData, id: blob)
                } catch {
                    // 中身のない画像の項目を残さない
                    history.remove([newID])
                    reportSaveFailure(L("画像", "the image"), error)
                    return nil
                }
            }
            if let rich { attachRich(rich, to: newID) }
        case .movedExisting(let existing):
            id = existing
            // 中身が同じでも、書式は新しいほうを使う
            if let rich { attachRich(rich, to: existing) }
        case .matchedPinned(let existing):
            id = existing
        }
        // 変換に時間のかかった画像が後から届いても、新しいコピーの記録を古いもので上書きしない
        if let changeCount, changeCount >= lastRecorded?.changeCount ?? .min { lastRecorded = (changeCount, id) }
        // 前からある内容をもう一度コピーしたとき（先頭に移したとき）も、空にされたら消す対象にする
        if late?.onClipboard ?? (changeCount != nil && changeCount == capturingChange) {
            switch result {
            case .added(let x), .movedExisting(let x): clearWatch.recorded(x, at: late?.copiedAt ?? Date())
            case .matchedPinned: break
            }
        }
        prune()
        historyDidChange()
        return id
    }

    /// 消された内容を、取り消しの対象にせずに消す（パスワードなどを残さないため）
    func removeClearedItem(_ id: UUID) {
        // 記録した後で一時履歴モードに入っていれば、脇に置いた普段の履歴から消す
        if temporaryMode, let store, let normal = savedHistory, let item = normal.item(id: id), !item.pinned {
            normal.remove([id])
            imageCache.removeObject(forKey: id as NSUUID)
            save(normal.items, to: store, thenDelete: item.blobIDs)
            return
        }
        guard let item = history.item(id: id), !item.pinned else { return }
        history.remove([id])
        discardContent(item)
        historyDidChange(save: false)
        saveImmediately()
    }

    /// この上限にしたら消える、普段の履歴の件数（設定を読み込む前に知らせる。SPEC 11 章）
    func countOverLimit(_ limits: HistoryLimits) -> Int {
        HistoryStore.overLimit((savedHistory ?? history).items, limits: limits).count
    }

    /// 上限を超えたものと、取り消しの期限が切れたものを片付ける。履歴が変わったら true
    @discardableResult
    func prune() -> Bool {
        let removed = history.prune()
        removed.forEach(discardContent)
        discardExpiredUndo()
        return !removed.isEmpty
    }

    /// もう ⌘Z で戻せない項目（期限切れと、控えの上限を超えたもの）の画像などを消す
    private func discardExpiredUndo() { history.expiredUndoItems().forEach(discardContent) }

    private func discardContent(_ item: ClipItem) {
        item.blobIDs.forEach(deleteBlobAfterSave)
        imageCache.removeObject(forKey: item.id as NSUUID)
    }

    /// 画像に写っている文字を覚える（画像タブの検索に使う。SPEC 5.6）。読む間に画像が差し替わっていたら捨てる。
    /// 一覧の表示は変わらないので、パネルは読み込み直さずに保存だけする
    func setOCRText(_ id: UUID, _ text: String, blob: UUID) {
        guard var item = history.item(id: id), item.imageBlobID == blob, item.ocrText != text else { return }
        item.ocrText = text
        history.update(item)
        scheduleSave()
    }

    // MARK: - 履歴の読み込み（SPEC 10 章）

    typealias ImportCounts = (added: Int, skipped: Int, pruned: Int)

    /// 書き出したファイルの項目を、今の履歴に足す。上限を超えた古いものは、普段どおり片付ける。
    /// 読んで暗号化し直すのは重いので裏で行い、終わったら completion を呼ぶ。
    /// 保存できないときと、一時履歴モードの間（読んでいる間に入ったときも）は、何も足さず nil を渡す
    func importHistory(from url: URL, password: String, completion: @escaping @MainActor (Result<ImportCounts?, Error>) -> Void) {
        guard let store, !store.itemsBlocked, !temporaryMode else { return completion(.success(nil)) }
        let hashes = Set(history.items.map(\.contentHash))
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            var saved: [UUID] = []
            let result = Result {
                try HistoryArchive.read(from: url, password: password, existingHashes: hashes) { data, id in
                    do { try store.writeBlob(data, id: id) } catch {
                        reportSaveFailure(L("読み込んだ画像", "the imported image"), error)
                        return false
                    }
                    saved.append(id)
                    return true
                }
            }
            let written = saved
            DispatchQueue.main.async {
                do {
                    let imported = try result.get()
                    guard !self.temporaryMode else {
                        written.forEach(store.deleteBlob)
                        return completion(.success(nil))
                    }
                    let added = self.history.addImported(imported.items)
                    let removed = self.history.prune()
                    removed.forEach(self.discardContent)
                    // 使われなかった画像を消す
                    Set(written).subtracting(added.flatMap(\.blobIDs)).forEach(store.deleteBlob)
                    self.historyDidChange()
                    let ids = Set(added.map(\.id))
                    let pruned = removed.filter { ids.contains($0.id) }.count
                    completion(.success((added.count - pruned, imported.skipped + imported.items.count - added.count, pruned)))
                } catch {
                    written.forEach(store.deleteBlob)
                    completion(.failure(error))
                }
            }
        }
    }

    // MARK: - 一時履歴モード（SPEC 10 章、4.6）

    private(set) var temporaryMode = false
    /// モードの間、脇に置いておく普段の履歴と下書き
    private var savedHistory: HistoryStore?
    private var savedDrafts: DraftBook?

    /// 一時履歴モードに入る、または終える（メニューとショートカットから）
    func toggleTemporaryMode() {
        if temporaryMode { requestExitTemporaryMode() } else { enterTemporaryMode() }
    }

    /// 普段の履歴とピン留め、エディタの下書きと控えを隠し、一時的なものだけを使う
    func enterTemporaryMode() {
        guard !temporaryMode else { return }
        // 中身を待っているコピーと変換中の画像は、コピーしたときの履歴に入れてから切り替える
        ClipboardMonitor.shared.watch.settle()
        settlePendingCaptures()
        EditorController.shared.syncDraftForModeChange()
        // 普段の履歴の画像を、見せたままにしない
        QuickLookTemp.shared.removeAll()
        saveImmediately()
        saveDrafts()
        savedHistory = history
        savedDrafts = drafts
        let temp = HistoryStore()
        history = temp
        apply(temp)
        drafts = DraftBook()
        temporaryMode = true
        EditorController.shared.reloadDraftForModeChange()
        NotificationCenter.default.post(name: .statusChanged, object: nil)
        NotificationCenter.default.post(name: .settingsChanged, object: nil)
        historyDidChange(save: false)
        HUD.shared.show(L("一時履歴モードにしました。普段の履歴とピン留めを隠しています", "Temporary history mode is on. Your usual history and pins are hidden."))
    }

    /// モードを終える。一時的な下書きが空でなければ、どうするかを選んでもらう（4.6）
    func requestExitTemporaryMode() {
        guard temporaryMode else { return }
        EditorController.shared.syncDraftForModeChange()
        let draft = drafts.current
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return exitTemporaryMode() }
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = L("一時的な下書きがあります", "You have a temporary draft")
        a.informativeText = L("一時履歴モードを終えると、この下書きは消えます。", "This draft will be discarded when you leave temporary history mode.")
        a.addButton(withTitle: L("破棄する", "Discard"))
        a.addButton(withTitle: L("クリップボードにコピーして破棄する", "Copy to Clipboard and Discard"))
        a.addButton(withTitle: L("やめる（モードを続ける）", "Cancel (Stay in Mode)"))
        switch a.runModal() {
        case .alertFirstButtonReturn:
            exitTemporaryMode()
        case .alertSecondButtonReturn:
            exitTemporaryMode()
            // 普段の履歴に戻してからコピーするので、この下書きは普段の履歴に残る
            copyAndRecord(draft)
        default:
            break
        }
    }

    /// 一時的な履歴と下書きを消して、普段の表示に戻す（確かめずに。終了するときにも使う）
    func exitTemporaryMode() {
        guard temporaryMode, let normal = savedHistory else { return }
        ClipboardMonitor.shared.watch.settle()
        settlePendingCaptures()
        (history.items + history.discardUndo()).forEach(discardContent)
        TemporaryFiles.removeAll()
        history = normal
        drafts = savedDrafts ?? drafts
        savedHistory = nil
        savedDrafts = nil
        temporaryMode = false
        clearThumbnails()
        EditorController.shared.reloadDraftForModeChange()
        NotificationCenter.default.post(name: .statusChanged, object: nil)
        NotificationCenter.default.post(name: .settingsChanged, object: nil)
        historyDidChange(save: false)
        HUD.shared.show(L("一時履歴モードを終えました。一時的な履歴は消しました", "Left temporary history mode. Temporary history was deleted."))
    }

    /// URL のページの題を覚える（一覧に出し、検索でも見つかるように。SPEC 5.3）
    func setPageTitle(_ id: UUID, _ title: String) {
        guard var item = history.item(id: id), item.pageTitle != title else { return }
        item.pageTitle = title
        history.update(item)
        historyDidChange()
    }

    // MARK: - 書式（RTF・HTML）

    /// 項目に書式を付ける。中身は別の暗号化ファイルに置く。書けなかったときは、書式なしの項目のままにする
    private func attachRich(_ rich: RichContent, to id: UUID) {
        guard let store, var item = history.item(id: id), let data = try? JSONEncoder().encode(rich) else { return }
        let blob = UUID()
        do { try store.writeBlob(data, id: blob) } catch { return reportSaveFailure(L("書式", "the formatting"), error) }
        if let old = item.richBlobID { deleteBlobAfterSave(old) }
        item.richBlobID = blob
        history.update(item)
    }

    /// 書式なしでコピーし直したときに、前の書式を外す（新しくコピーした内容に合わせる。SPEC 5.4）
    func removeRich(_ id: UUID) {
        guard var item = history.item(id: id), !item.pinned, let old = item.richBlobID else { return }
        item.richBlobID = nil
        history.update(item)
        deleteBlobAfterSave(old)
        historyDidChange()
    }

    /// 書式付きの見た目（なければ nil）
    func attributedText(for item: ClipItem) -> NSAttributedString? {
        guard item.hasRichText, let rich = richContent(for: item) else { return nil }
        return RichText.attributed(rtf: rich.rtf, html: rich.html)
    }

    /// 項目の書式
    func richContent(for item: ClipItem) -> RichContent? {
        guard let blob = item.richBlobID, let data = store?.readBlob(id: blob) else { return nil }
        return try? JSONDecoder().decode(RichContent.self, from: data)
    }

    // MARK: - 削除

    func delete(_ ids: [UUID]) {
        guard !history.delete(ids).isEmpty else { return }
        undoJournal.record(.historyDelete)
        discardExpiredUndo()
        historyDidChange()
    }

    /// 直前の削除を取り消す。戻した項目と、同じ内容がすでに履歴にあるため戻さなかったものがあるかを返す
    func undoDelete() -> (restored: [ClipItem], hadDuplicates: Bool)? {
        guard let r = history.undoDeleteMerging() else { return nil }
        r.dropped.forEach(discardContent)
        historyDidChange()
        return (r.restored, !r.dropped.isEmpty)
    }

    /// 直近の履歴を消す（SPEC 5.4）。「すべて」以外は 10 秒間だけ取り消せる。
    /// includingUnreadable: 読めなかったデータも消す（「すべて」のときだけ。確認の画面で知らせてから渡す）
    func clearRecent(_ range: ClearRange, includingUnreadable: Bool = false) {
        // 変換中でまだ履歴にない画像も消す対象。クリップボードにあれば、下で空にする
        let pendingOnClipboard = pendingCaptures.isCurrent(changeCount: NSPasteboard.general.changeCount)
        pendingCaptures.cancelAll()
        let since = range.since()
        // 「すべて」のほかは、10 秒間だけ取り消せるように控えておく
        let undoable = since.map { history.clearForUndo(since: $0) }
        let removed = undoable?.removed ?? history.clear(since: nil)
        // 先に個別に消していて、もう ⌘Z で戻せなくなる項目（「すべて」では、控えをすべて捨てる）
        let forgotten = undoable?.forgotten ?? history.discardUndo()
        // 今のクリップボードの内容が消す範囲に入っていれば、クリップボードも空にする
        if pendingOnClipboard || clipboardMatches(removed + forgotten) {
            ClipboardMonitor.shared.writeOwn { $0.clearContents() }
        }
        forgotten.forEach(discardContent)
        historyDidChange()
        guard let batch = undoable?.batch else {
            // 前に消した分の「取り消す」が出ていれば、もう戻せないので片付ける
            HUD.shared.hideAction()
            let unreadable = includingUnreadable ? Result { try removeUnreadable() } : nil
            removed.forEach(discardContent)
            TemporaryFiles.removeAll()
            saveImmediately()
            switch unreadable {
            case nil:
                HUD.shared.show(L("履歴をすべて消しました（ピン留めは残しています）", "Cleared all history (pinned items were kept)"))
            case .success:
                HUD.shared.show(L("履歴と、読めなかったデータをすべて消しました（ピン留めは残しています）", "Cleared all history and unreadable data (pinned items were kept)"), duration: 3)
            case .failure(let error):
                HUD.shared.show(L("履歴は消しましたが、読めなかったデータを消せませんでした（\(error.localizedDescription)）", "History was cleared, but unreadable data couldn’t be deleted (\(error.localizedDescription))"), duration: 6)
            }
            return
        }
        // 消したときの履歴に戻す（その間に一時履歴モードを切り替えても、別の履歴に入れないように）
        let from = history
        HUD.shared.show(L("\(removed.count) 件の履歴を消しました", "Deleted \(removed.count) \(removed.count == 1 ? "item" : "items") from history"), actionTitle: L("取り消す", "Undo"), duration: 10) { [weak self] in
            guard let self, self.history === from, let dropped = from.restoreCleared(batch) else {
                HUD.shared.show(L("戻せる項目はありません", "Nothing to restore"), duration: 1.5)
                return
            }
            dropped.forEach(self.discardContent)
            self.historyDidChange()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 10.5) { [weak self] in
            guard let self else { return }
            from.discardCleared(batch).forEach(self.discardContent)
        }
    }

    /// 読めずに別の場所へ残したデータの量（バイト）。なければ nil
    var unreadableSize: Int? { EncryptedStore.unreadableSize(in: AppPaths.dataDirectory) }

    /// 「履歴をすべて消す」で、読めなかったデータも消すか。
    /// 一時履歴モードの間に消すのは一時的な履歴だけなので、普段のデータには触れない
    var clearsUnreadable: Bool { !temporaryMode && unreadableSize != nil }

    /// 読めなかったデータをすべて消す（SPEC 10 章）。戻せない
    func removeUnreadable() throws {
        // 途中で失敗しても、消えた分を設定とパネルの表示に反映する
        defer { NotificationCenter.default.post(name: .statusChanged, object: nil) }
        try EncryptedStore.removeUnreadable(in: AppPaths.dataDirectory)
        storageProblems.removeAll(where: \.setAside)
    }

    /// 終了時・定期的に履歴を消す（ピン留めは残す。取り消しは出さない。SPEC 9 章）。
    /// 読めなかったデータは残す（中にスニペットがあるかもしれず、確かめずに消すと戻せないため）。
    /// クリップボードはそのままにする（コピーした直後に時期が来ても、貼る前に消えないように）
    func clearForMaintenance() {
        // 一時履歴モードの間は、脇に置いた普段の履歴を消す（一時的な履歴は、モードを終えると消えるので触らない）
        if let normal = savedHistory {
            let removed = normal.clearForMaintenance()
            guard let store, !removed.isEmpty else { return }
            removed.forEach { imageCache.removeObject(forKey: $0.id as NSUUID) }
            save(normal.items, to: store, thenDelete: removed.flatMap(\.blobIDs))
            return
        }
        pendingCaptures.cancelAll()
        let removed = history.clearForMaintenance()
        guard !removed.isEmpty else { return }
        removed.forEach(discardContent)
        historyDidChange()
    }

    /// 定期的に履歴を消す時期になっていれば消す。初めてオンにしたときは、今を起点にする
    func runPeriodicClearIfDue(now: Date = Date()) {
        let mode = settings.periodicClear
        guard mode != .off else { return }
        // 初めてのときと、時計が戻ったときは、今を起点にし直す（消さない）
        guard let last = settings.lastPeriodicClear, now >= last else {
            updateSettings { $0.lastPeriodicClear = now }
            return
        }
        guard mode.isDue(last: last, now: now) else { return }
        clearForMaintenance()
        updateSettings { $0.lastPeriodicClear = now }
    }

    /// いまのクリップボードの中身が、これらの項目のどれかと同じか
    /// （ClipPeek 自身が貼った後に残した内容も含めて確かめるため、中身で比べる）
    private func clipboardMatches(_ items: [ClipItem]) -> Bool {
        let pb = NSPasteboard.general
        if let last = lastRecorded, pb.changeCount == last.changeCount, items.contains(where: { $0.id == last.itemID }) {
            return true
        }
        if let s = pb.string(forType: .string), items.contains(where: { $0.kind == .text && $0.text == s }) {
            return true
        }
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            let paths = urls.map(\.path)
            if items.contains(where: { ($0.files ?? []).map(\.originalPath) == paths || ($0.files ?? []).map(\.effectivePath) == paths }) { return true }
        }
        if items.contains(where: { $0.kind == .image }), let png = pb.data(forType: .png) {
            let h = ClipItem.imageHash(png)
            if items.contains(where: { $0.contentHash == h }) { return true }
        }
        return false
    }

    // MARK: - 注釈（SPEC 9.2）

    func blobData(_ id: UUID) -> Data? { store?.readBlob(id: id) }

    /// 暗号化したファイルを読む処理。裏で読むときに使う
    var blobReader: @Sendable (UUID) -> Data? {
        let store = store
        return { store?.readBlob(id: $0) }
    }

    /// 残してある注釈と、編集前の画像。どちらかでも読めなければ nil（注釈のない画像として開く）
    func savedAnnotation(for item: ClipItem) -> (original: Data, document: AnnotationDocument)? {
        guard let ob = item.originalImageBlobID, let original = blobData(ob),
              let ab = item.annotationBlobID, let json = blobData(ab),
              let document = try? JSONDecoder().decode(AnnotationDocument.self, from: json) else { return nil }
        return (original, document)
    }

    /// 履歴の画像を、編集後の画像で置き換える。編集前の画像と注釈を残し、あとから直せるようにする。
    /// 初めて直したときは、今の画像（currentIsOriginal が false か、画像でない項目なら original）を編集前の画像として残す
    @discardableResult
    func replaceImage(itemID: UUID, png: Data, pixelSize: CGSize, original: Data?, document: Data, currentIsOriginal: Bool = true) -> Bool {
        // 消した後の項目も、⌘Z や「取り消す」で戻せる間は置き換える（塗りつぶす前の画像が戻ってこないように）
        guard let store, var item = history.itemOrHeld(id: itemID) else { return false }
        let newBlob = UUID(), docBlob = UUID()
        do {
            try store.writeBlob(png, id: newBlob)
            try store.writeBlob(document, id: docBlob)
        } catch {
            reportSaveFailure(L("画像", "the image"), error)
            return false
        }
        if item.originalImageBlobID == nil {
            if currentIsOriginal, item.kind == .image, let old = item.imageBlobID {
                item.originalImageBlobID = old
            } else if let original {
                let ob = UUID()
                if (try? store.writeBlob(original, id: ob)) != nil { item.originalImageBlobID = ob }
                if let old = item.imageBlobID { deleteBlobAfterSave(old) }
            }
        } else if let old = item.imageBlobID {
            deleteBlobAfterSave(old)
        }
        if let oldDoc = item.annotationBlobID { deleteBlobAfterSave(oldDoc) }
        item.imageBlobID = newBlob
        item.ocrText = nil
        item.annotationBlobID = docBlob
        item.imageWidth = Int(pixelSize.width)
        item.imageHeight = Int(pixelSize.height)
        item.imageBytes = png.count
        if item.kind == .image { item.contentHash = ClipItem.imageHash(png) }
        history.update(item)
        imageCache.removeObject(forKey: item.id as NSUUID)
        clearThumbnails()
        historyDidChange()
        return true
    }

    /// 編集した画像を、新しい項目として入れる。同じ画像を前に直していたら、その項目を更新する（SPEC 9.2）
    @discardableResult
    func upsertEditedImage(key: String, png: Data, pixelSize: CGSize, original: Data, document: Data) -> UUID? {
        if let existing = history.items.first(where: { $0.editedFrom == key }) {
            // 確定した後の項目でも、今の（焼き込んだ）画像ではなく、元の画像を編集前として残す
            return replaceImage(itemID: existing.id, png: png, pixelSize: pixelSize, original: original, document: document,
                                currentIsOriginal: false) ? existing.id : nil
        }
        var item = ClipItem.image(png: png, width: Int(pixelSize.width), height: Int(pixelSize.height),
                                  sourceBundleID: Bundle.main.bundleIdentifier, sourceAppName: ClipItem.editedSourceName)
        item.editedFrom = key
        guard let id = add(item, imageData: png, changeCount: nil) else { return nil }
        // 編集前の画像と注釈を残す（新しく入った項目のときだけ）
        guard let store, var added = history.item(id: id), added.editedFrom == key, added.originalImageBlobID == nil else { return id }
        let ob = UUID(), db = UUID()
        guard (try? store.writeBlob(original, id: ob)) != nil, (try? store.writeBlob(document, id: db)) != nil else { return id }
        added.originalImageBlobID = ob
        added.annotationBlobID = db
        history.update(added)
        scheduleSave()
        return id
    }

    /// クリップボードに編集前の画像が残っていれば、編集後の画像に入れ替える（塗りつぶす前の画像を貼らないため）。
    /// ClipPeek が貼った後に書き戻したときなど、記録した後に入れ直された場合も見つかるよう、中身のハッシュで比べる
    func replaceClipboardIfShowing(itemID: UUID?, previousHashes: Set<String>, png: Data) {
        let pb = NSPasteboard.general
        var showing = false
        if let itemID, let last = lastRecorded, last.itemID == itemID, pb.changeCount == last.changeCount { showing = true }
        if !showing, let current = pb.data(forType: .png), previousHashes.contains(ClipItem.imageHash(current)) { showing = true }
        guard showing else { return }
        let change = ClipboardMonitor.shared.writeOwnImage(png)
        if let itemID { lastRecorded = (change, itemID) }
    }

    /// 「見た目の大きさでコピー」した画像を、縮める前の画像と結び付けて覚える
    func noteShrunkCopy(itemID: UUID?, source: String, hash: String) {
        lastShrunkCopy = (source, hash)
        guard let itemID, var item = history.item(id: itemID), item.shrunkFrom != source else { return }
        item.shrunkFrom = source
        history.update(item)
        scheduleSave()
    }

    /// 撮った画像を編集したとき、それを縮めてコピーしておいた画像も、編集後の画像から作り直す
    /// （塗りつぶす前の内容を、縮めたほうに残さないため。SPEC 9.2）。sources は、編集する前の画像のハッシュ
    func updateShrunkCopies(of sources: Set<String>, image: CGImage, png: Data, scale: CGFloat) {
        // 消した後、まだ戻せるものも作り直す
        let items = (history.items + history.restorableItems).filter { $0.shrunkFrom.map(sources.contains) ?? false }
        let last = lastShrunkCopy.flatMap { sources.contains($0.source) ? $0 : nil }
        guard !items.isEmpty || last != nil else { return }
        guard let small = scale > 1 ? ImageCodec.resample(image, factor: 1 / scale) : image,
              let smallPNG = ImageCodec.encode(small, type: .png, dpi: 72) else {
            HUD.shared.show(L("縮めてコピーした画像は、編集前のままです", "The smaller copy still shows the unedited image"), duration: 4)
            return
        }
        let source = ClipItem.imageHash(png), hash = ClipItem.imageHash(smallPNG)
        var before = Set(items.map(\.contentHash))
        if let last { before.insert(last.hash) }
        for var item in items {
            guard let store else { break }
            let blob = UUID()
            do { try store.writeBlob(smallPNG, id: blob) } catch {
                reportSaveFailure(L("画像", "the image"), error)
                continue
            }
            if let old = item.imageBlobID { deleteBlobAfterSave(old) }
            item.imageBlobID = blob
            item.ocrText = nil
            item.imageWidth = small.width
            item.imageHeight = small.height
            item.imageBytes = smallPNG.count
            item.contentHash = hash
            item.shrunkFrom = source
            history.update(item)
            imageCache.removeObject(forKey: item.id as NSUUID)
        }
        if last != nil { lastShrunkCopy = (source, hash) }
        replaceClipboardIfShowing(itemID: items.first?.id, previousHashes: before, png: smallPNG)
        guard !items.isEmpty else { return }
        clearThumbnails()
        historyDidChange()
    }

    /// 注釈を確定する: 編集前の画像と注釈を消す。注釈は画像に焼き込まれた状態になる
    func finalizeAnnotations(_ id: UUID) {
        guard var item = history.item(id: id) else { return }
        [item.originalImageBlobID, item.annotationBlobID].compactMap { $0 }.forEach(deleteBlobAfterSave)
        item.originalImageBlobID = nil
        item.annotationBlobID = nil
        item.annotationsFinalized = true
        history.update(item)
        historyDidChange()
    }

    /// クリップボードに残すコピーを記録したとき、その印を覚える
    func noteRecorded(changeCount: Int, itemID: UUID) { lastRecorded = (changeCount, itemID) }

    // MARK: - 画像

    /// 項目の画像。外付けなどの元のファイルしかなく、読めると分かっていないときは nil（待たされないように）
    func imageData(for item: ClipItem) -> Data? { canReadImageNow(item) ? imageReader(for: item)() : nil }

    /// 項目の画像を読む処理。必要な値はここ（メインスレッド）で取り出すので、読むのは裏で行ってよい
    private func imageReader(for item: ClipItem) -> @Sendable () -> Data? {
        let store = store, limit = settings.maxImageBytes
        return {
            if let blob = item.imageBlobID, let d = store?.readBlob(id: blob) { return d }
            if item.kind == .file, let f = item.files?.first, f.isImageFile {
                // 大きすぎるファイルは読まない（パネルが止まらないように）
                let path = f.effectivePath
                guard let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int, size <= limit else { return nil }
                return try? Data(contentsOf: URL(fileURLWithPath: path))
            }
            return nil
        }
    }

    /// 項目の画像を、待たされずに読めるか（保存した中身があるか、元のファイルがあると分かっている）
    private func canReadImageNow(_ item: ClipItem) -> Bool {
        item.imageBlobID != nil || (item.files ?? []).contains { FileProbe.shared.exists($0.effectivePath) == true }
    }

    func image(for item: ClipItem) -> NSImage? {
        if let img = imageCache.object(forKey: item.id as NSUUID) { return img }
        guard let img = imageData(for: item).flatMap(NSImage.init(data:)) else { return nil }
        imageCache.setObject(img, forKey: item.id as NSUUID)
        return img
    }

    /// 作ったサムネイルと、作れなかった記録を捨てる（作っている途中のものは、できたときに入る）
    private func clearThumbnails() {
        thumbCache.removeAllObjects()
        thumbFailed.removeAll()
    }

    /// サムネイルを裏で作る。できていればすぐ返し、まだなら nil を返して、できたら ready を呼ぶ（メインスレッド）。
    /// 大きな画像を並べたグリッドや、複数の画像ファイルを開いたときに、パネルが固まらないように
    func thumbnailAsync(for item: ClipItem, size: CGFloat, ready: @escaping (NSImage) -> Void) -> NSImage? {
        // 大きさごとに持つ（一覧の小さいものと、プレビューの大きいものを取り違えない）
        // 注釈で画像を差し替えたとき、作りかけだった前の絵を新しいものとして覚えないよう、中身の id も入れる
        // 複数の画像ファイルは、移動先が分かったら作り直すように、今のパスも入れる
        let moved = (item.files ?? []).compactMap(\.currentPath).joined(separator: "\n")
        let key = "\(item.id.uuidString)-\(item.imageBlobID?.uuidString ?? "")-\(Int(size))-\(moved)"
        if let t = thumbCache.object(forKey: key as NSString) { return t }
        guard !thumbFailed.contains(key) else { return nil }
        if thumbWaiting[key] != nil {
            thumbWaiting[key]?.append(ready)
            return nil
        }
        // 外付けやネットワーク上のファイルは、あると分かってから読む（分かったら一覧を描き直すので、そのとき作る）
        guard canReadImageNow(item) else { return nil }
        // 読み込みと復号も、絵の作り直しも裏で行う
        let stacked = item.kind == .file && item.isAllImageFiles && (item.files?.count ?? 0) > 1 ? item.files : nil
        let read = imageReader(for: item)
        thumbWaiting[key] = [ready]
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let made: NSImage? = if let stacked {
                AppModel.stackedThumbnail(stacked.lazy.map(\.effectivePath).filter(FileManager.default.fileExists(atPath:)).prefix(3)
                    .map { URL(fileURLWithPath: $0) }, size: size)
            } else {
                read().flatMap { AppModel.downsample($0, size: size) }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let callbacks = self.thumbWaiting.removeValue(forKey: key) ?? []
                guard let made else { self.thumbFailed.insert(key); return }
                self.thumbCache.setObject(made, forKey: key as NSString, cost: made.memoryCost)
                callbacks.forEach { $0(made) }
            }
        }
        return nil
    }

    /// 画像のデータから、size（ポイント）に収まる縮小画像を作る。元の画像を丸ごと読み込まない
    nonisolated static func downsample(_ data: Data, size: CGFloat) -> NSImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = ImageCodec.thumbnail(src, maxPixels: Int(size * 2)) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) / 2, height: CGFloat(cg.height) / 2))
    }

    /// 画像ファイルを少しずつずらして重ねた絵（奥から順に描く）
    nonisolated static func stackedThumbnail(_ urls: [URL], size: CGFloat) -> NSImage? {
        let images: [CGImage] = urls.compactMap { u in
            guard let src = CGImageSourceCreateWithURL(u as CFURL, nil) else { return nil }
            return ImageCodec.thumbnail(src, maxPixels: Int(size * 2))
        }
        guard !images.isEmpty else { return nil }
        let canvas = NSSize(width: size, height: size)
        let step = size * 0.08
        let card = size - step * CGFloat(images.count - 1)
        return NSImage(size: canvas, flipped: false) { _ in
            for (i, cg) in images.reversed().enumerated() {
                let depth = CGFloat(images.count - 1 - i)
                let w = CGFloat(cg.width), h = CGFloat(cg.height)
                let scale = min(card / w, card / h)
                // 奥の絵ほど右上にずらす
                let r = NSRect(x: step * depth + (card - w * scale) / 2, y: step * depth + (card - h * scale) / 2,
                               width: w * scale, height: h * scale)
                NSColor.white.setFill()
                let frame = r.insetBy(dx: -1, dy: -1)
                frame.fill()
                NSColor.black.withAlphaComponent(0.25).setStroke()
                NSBezierPath(rect: frame).stroke()
                NSImage(cgImage: cg, size: r.size).draw(in: r)
            }
            return true
        }
    }

    /// Finder でコピーした画像ファイルの中身を、パネルで初めて表示したときに保存する（SPEC 5.10）
    func ensureFileImageSaved(_ item: ClipItem) {
        guard let store, settings.saveImageFileContents, item.kind == .file, item.imageBlobID == nil,
              let files = item.files, files.count == 1, let f = files.first, f.isImageFile else { return }
        guard !savingFileImages.contains(item.id) else { return }
        savingFileImages.insert(item.id)
        let url = URL(fileURLWithPath: f.effectivePath)
        let limit = settings.maxImageBytes
        // 大きな画像の読み込みで、メインの処理を止めない
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let loaded: (Data, Int, Int)? = {
                guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                      let size = attrs[.size] as? Int, size <= limit,
                      let data = try? Data(contentsOf: url), let rep = NSBitmapImageRep(data: data) else { return nil }
                return (data, rep.pixelsWide, rep.pixelsHigh)
            }()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.savingFileImages.remove(item.id)
                guard let (data, w, h) = loaded, var updated = self.history.item(id: item.id), updated.imageBlobID == nil else { return }
                let blob = UUID()
                do { try store.writeBlob(data, id: blob) } catch { return }
                updated.imageBlobID = blob
                updated.imageWidth = w
                updated.imageHeight = h
                updated.imageBytes = data.count
                self.history.update(updated)
                self.scheduleSave()
                NotificationCenter.default.post(name: .fileImageSaved, object: item.id)
            }
        }
    }

    /// 移動を追った結果を入れる（FileTracker）。覚えただけのときは、見た目が変わらないので描き直さない
    func updateTrackedFiles(_ item: ClipItem, redraw: Bool) {
        history.update(item)
        if redraw { historyDidChange() } else { scheduleSave() }
    }

    /// ファイルの今のパスを確かめる。見つからなければ false。まだ分からないものは、あるものとして扱う
    func fileExists(_ ref: FileRef) -> Bool {
        FileProbe.shared.exists(ref.effectivePath) ?? true
    }
}

extension NSImage {
    /// キャッシュのコストに使う、おおよそのメモリの大きさ（画素数 × 4 バイト。画素が分からなければポイントの 2 倍で見積もる）
    var memoryCost: Int {
        let px = representations.map { $0.pixelsWide * $0.pixelsHigh }.max() ?? 0
        let pixels = px > 0 ? px : Int(size.width * 2) * Int(size.height * 2)
        return max(1, pixels * 4)
    }
}
