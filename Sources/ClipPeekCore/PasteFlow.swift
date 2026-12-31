import AppKit

// 貼り付けの流れ（SPEC 5.7）。書き込む → 貼り付け先が手前に来るのを待つ → ⌘V を送る → クリップボードを整える。
// 間違ったものを貼ると、別の相手に別の内容を送ることになるので、待ち時間や割り込みも含めて試験できるよう、
// 時計・⌘V・手前のアプリは PasteEnvironment と PasteDestination から受け取る

// MARK: - クリップボードの控え

/// クリップボードの中身の控え（貼った後に戻すため）
public struct PasteboardSnapshot {
    var items: [[(NSPasteboard.PasteboardType, Data)]]

    /// maxBytes を超えるときは nil
    @MainActor public static func take(_ pb: NSPasteboard = .general, maxBytes: Int = 64 * 1024 * 1024) -> PasteboardSnapshot? {
        var total = 0
        var out: [[(NSPasteboard.PasteboardType, Data)]] = []
        for item in pb.pasteboardItems ?? [] {
            var entries: [(NSPasteboard.PasteboardType, Data)] = []
            for t in item.types {
                guard let d = item.data(forType: t) else { continue }
                total += d.count
                if total > maxBytes { return nil }
                entries.append((t, d))
            }
            out.append(entries)
        }
        return PasteboardSnapshot(items: out)
    }

    @MainActor public func restore(to pb: NSPasteboard) {
        pb.clearContents()
        let items = items.map { entries -> NSPasteboardItem in
            let i = NSPasteboardItem()
            for (t, d) in entries { i.setData(d, forType: t) }
            return i
        }
        if !items.isEmpty { pb.writeObjects(items) }
    }
}

// MARK: - クリップボードの変化を見分ける

/// クリップボードの変化を見て、ClipPeek が書いたものと利用者のコピーを見分ける
@MainActor
public final class ClipboardWatch {
    public let pasteboard: NSPasteboard
    /// どちらの変化でも、初めに呼ぶ
    public var onChange: (Int) -> Void = { _ in }
    /// ClipPeek が別の内容に入れ替えた（貼るために一時的に書いたものと、元に戻したものでは呼ばない）
    public var onOwnContent: () -> Void = {}
    /// 利用者がコピーした（または、ほかのアプリがクリップボードを空にした）。1 つの変化につき 1 回だけ呼ぶ
    public var onUserCopy: (Int) -> Void = { _ in }
    /// 利用者のコピーを取り込む。まだ中身がないときは false を返す。その間は、中身が来るまで繰り返し呼ぶ。
    /// 2 つ目の値は、変化を見つけてから中身を待った秒数（コピーしたときの手前のアプリなどを、さかのぼって確かめるため）
    public var capture: (Int, TimeInterval) -> Bool = { _, _ in true }
    /// ほかのアプリがクリップボードを空にした（中身を待っても来なかった）。値は、空になったのを見つけてからの秒数
    public var onCleared: (TimeInterval) -> Void = { _ in }
    /// 空にしてから中身を書くまでに間のあるアプリを待つ時間。
    /// changeCount は空にしたときに変わり、書いたときには変わらないので、ここで待たないと中身を取りこぼす
    public static let contentWait: TimeInterval = 1
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    /// 中身が来るのを待っている変化
    private var waiting: (change: Int, since: TimeInterval)?

    private var lastChange: Int
    /// ClipPeek が書いた変化（値は、空にされたときの見張りをそのまま続けるか）
    private var ownChanges: [Int: Bool] = [:]
    private var polling = false
    private var pollAgain = false

    public init(pasteboard: NSPasteboard) {
        self.pasteboard = pasteboard
        lastChange = pasteboard.changeCount
    }

    /// 今の内容を、もう見たものとして扱う
    public func skipCurrent() { lastChange = pasteboard.changeCount }

    /// まだ拾っていない変化があれば、いま拾う。
    /// HTML だけのコピーを文字にするときなど、取り込みの途中でほかの処理が動き、ここへまた入ってくることがある。
    /// 重ねて取り込まず、いまの分を終えてからもう一度確かめる
    public func poll() {
        guard !polling else { pollAgain = true; return }
        polling = true
        defer { polling = false }
        repeat {
            pollAgain = false
            pollOnce()
        } while pollAgain
    }

    private func pollOnce() {
        let c = pasteboard.changeCount
        if let w = waiting {
            // 中身が来ないまま別の内容に替わったときも、一度は空にされたものとして扱う
            // （パスワード管理アプリが空にした直後に、利用者がコピーした場合など）
            let waited = now() - w.since
            let captured = c == w.change && capture(c, waited)
            if !captured, c == w.change, waited < Self.contentWait { return }
            waiting = nil
            if !captured { onCleared(waited) }
        }
        guard c != lastChange else { return }
        lastChange = c
        onChange(c)
        if let keepsClearWatch = ownChanges.removeValue(forKey: c) {
            // ClipPeek が自分で書いた: その前の内容は「直前の内容」ではなくなる。
            // ただし、貼るために一時的に書いたものと、元に戻したものは別（後でパスワード管理アプリなどが空にしたら、元の内容を履歴から消せるように）
            if !keepsClearWatch { onOwnContent() }
            return
        }
        onUserCopy(c)
        if !capture(c, 0) { waiting = (c, now()) }
    }

    /// 中身を待っている変化があれば、いま決める（終了や、履歴を切り替える前）
    public func settle() {
        poll()
        guard let w = waiting else { return }
        waiting = nil
        onCleared(now() - w.since)
    }

    /// ClipPeek がクリップボードに書く。この変化は、利用者のコピーとして扱わない。
    /// keepsClearWatch: 貼るために一時的に書くときと、元の内容に戻すとき。空にされたときの見張りを解かない
    @discardableResult
    public func write(keepsClearWatch: Bool = false, _ body: (NSPasteboard) -> Void) -> Int {
        // 利用者の直前のコピーを、ClipPeek の書き込みで取りこぼさないよう、先に拾う。
        // （取り込みの途中でここへ入ったときは拾えない。取り込みの数十ミリ秒の間に、さらに別のコピーと貼り付けが重なったときだけ）
        poll()
        body(pasteboard)
        let c = pasteboard.changeCount
        ownChanges[c] = keepsClearWatch
        if ownChanges.count > 50, let oldest = ownChanges.keys.min() { ownChanges.removeValue(forKey: oldest) }
        return c
    }

    /// 貼るために一時的に入れる。ほかのクリップボード管理アプリに残りにくくする印を付ける
    func writeTemporary(_ body: (NSPasteboard) -> Void) -> Int {
        write(keepsClearWatch: true) { pb in
            pb.clearContents()
            body(pb)
            pb.setData(Data(), forType: Self.transientType)
            pb.setData(Data(), forType: Self.autoGeneratedType)
        }
    }

    static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    static let autoGeneratedType = NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType")
}

// MARK: - 外とのつながり

/// 貼り付け先のアプリ
@MainActor
public protocol PasteDestination {
    var isFrontmost: Bool { get }
    var isTerminated: Bool { get }
    func activate()
}

/// 貼り付けに使う、macOS の時計とキー入力
@MainActor
public protocol PasteEnvironment: AnyObject {
    var now: Date { get }
    func after(_ delay: TimeInterval, _ body: @escaping @MainActor () -> Void)
    /// ⌘V を送る許可（アクセシビリティ）があるか
    var canSendKeys: Bool { get }
    /// ⌃ ⌥ ⇧ のどれかを押しているか
    var modifiersHeld: Bool { get }
    /// ClipPeek の窓がキー入力を受けているか。貼り付け先が手前でも、その間に ⌘V を送ると ClipPeek の窓に入ってしまう
    var ownWindowHasKey: Bool { get }
    /// ClipPeek の窓からキーを手放し、手前のアプリに返す
    func yieldKey()
    func sendCommandV()
}

/// 貼り付けに関わる設定
public struct PasteOptions: Sendable {
    /// 選んだ後に自動で貼り付ける
    public var autoPaste: Bool
    /// 貼った後にクリップボードを戻すまでの待ち時間
    public var restoreDelay: TimeInterval

    public init(autoPaste: Bool, restoreDelay: TimeInterval) {
        self.autoPaste = autoPaste
        self.restoreDelay = restoreDelay
    }
}

// MARK: - 1 回の貼り付け

@MainActor
public final class PasteFlow {
    /// 貼った後のクリップボードの扱い（SPEC 5.7 の表）
    public enum After {
        /// 貼ったものをそのまま残す（履歴の項目）
        case keep
        /// 貼る前の内容に戻す（スニペット、まとめて貼る、エディタ）
        case restorePrevious
        /// 別のものを入れる（書式なしで貼った後に、元の項目へ戻す）
        case put((NSPasteboard) -> Void)
    }

    /// 自動では貼れず、クリップボードに入れただけになった理由
    public enum Notice: Equatable, Sendable {
        case noPermission
        case targetNotInFront
        /// ⌘V を送る前に、クリップボードが別の内容に変わった（利用者のコピーなど。変わった内容のまま残す）
        case clipboardChanged
    }

    let clipboard: ClipboardWatch
    let environment: PasteEnvironment
    let options: () -> PasteOptions
    private let maxSnapshotBytes: Int
    public var onNotice: (Notice) -> Void = { _ in }
    /// 貼る前の内容に戻した（戻す前の内容の番号、戻した後の番号）
    var onRestored: (Int, Int) -> Void = { _, _ in }

    /// まだ戻していない、一時的に貼る前のクリップボード
    private var pendingRestore: (id: Int, after: After, snapshot: PasteboardSnapshot?, before: Int)?
    private var nextRestoreID = 0
    /// 自動で貼っている途中（書いてから、貼り付け先が読み終えるまで）。順番に貼る 1 件も含む。
    /// その間は、ほかの貼り付けや、クリップボードを戻すことを待たせる（先の ⌘V で別の内容が貼られないように）
    private(set) var inFlight = false
    private var waiting: [() -> Void] = []

    public init(clipboard: ClipboardWatch, environment: PasteEnvironment, maxSnapshotBytes: Int = 64 * 1024 * 1024,
                options: @escaping () -> PasteOptions) {
        self.clipboard = clipboard
        self.environment = environment
        self.maxSnapshotBytes = maxSnapshotBytes
        self.options = options
    }

    func takeSnapshot() -> PasteboardSnapshot? { .take(clipboard.pasteboard, maxBytes: maxSnapshotBytes) }

    /// 貼っている途中なら、終わってから行う。first: 待っているほかのものより先に行う
    public func whenIdle(first: Bool = false, _ action: @escaping () -> Void) {
        guard inFlight else { return action() }
        waiting.insert(action, at: first ? 0 : waiting.count)
    }

    /// 書き込み、⌘V を送り、少し待ってからクリップボードを整える。
    /// then は ⌘V を送った後に呼ぶ（スニペットのカーソル位置へ戻すときなど）。
    /// delivered は、⌘V を送ったか、自動では貼らずにクリップボードへ入れたとき（この後で利用者が ⌘V を押す設定）に呼ぶ。
    /// 貼るつもりの場所へ渡せなかったとき（貼り付け先を手前に出せなかったとき）は呼ばない
    public func paste(target: PasteDestination?, after: After, then: (@MainActor () -> Void)? = nil, delivered: (() -> Void)? = nil,
                      write: @escaping (NSPasteboard) -> Void) {
        whenIdle { [weak self] in self?.pasteNow(target: target, after: after, then: then, delivered: delivered, write: write) }
    }

    private func pasteNow(target: PasteDestination?, after: After, then: (@MainActor () -> Void)?, delivered: (() -> Void)?,
                          write: @escaping (NSPasteboard) -> Void) {
        let options = options()
        var snapshot: PasteboardSnapshot?
        var temporary = false
        var after = after
        // 利用者の直前のコピーを拾ってから、貼る前の印を取る（拾うと、順番に貼るのが終わることがある）
        clipboard.poll()
        let before = clipboard.pasteboard.changeCount
        if options.autoPaste {
            switch after {
            case .keep: break
            case .put: temporary = true
            case .restorePrevious:
                snapshot = takeSnapshot()
                // 控えを取れないとき（大きすぎるなど）は戻さない。貼ったものはそのまま残す
                temporary = snapshot != nil
            }
        }
        if case .restorePrevious = after, snapshot == nil { after = .keep }
        let change = temporary ? clipboard.writeTemporary(write) : clipboard.write { pb in
            pb.clearContents()
            write(pb)
        }
        guard options.autoPaste else { delivered?(); return }
        guard environment.canSendKeys else {
            delivered?()
            onNotice(.noPermission)
            return
        }
        nextRestoreID += 1
        let restoreID = nextRestoreID
        if temporary { pendingRestore = (restoreID, after, snapshot, before) }
        inFlight = true
        bringToFront(target)
        let delay = options.restoreDelay
        waitForModifierRelease { [weak self] in
            self?.waitForFrontmost(target) { ok in
                guard let self else { return }
                // 誤った場所へ送らないことと（SPEC 4.6）、待っている間に利用者がコピーしたものを代わりに貼らないことを優先する
                let changed = self.clipboard.pasteboard.changeCount != change
                guard ok, !changed else {
                    self.finishRestore(restoreID)
                    self.onNotice(changed ? .clipboardChanged : .targetNotInFront)
                    self.endInFlight()
                    return
                }
                self.environment.sendCommandV()
                delivered?()
                if let then { self.environment.after(0.15, then) }
                // 貼り付け先が読み終える（クリップボードを戻す）まで、次の貼り付けを待たせる
                self.environment.after(delay + 0.05) { [weak self] in self?.endInFlight() }
                self.environment.after(delay) { [weak self] in self?.restore(restoreID, change: change) }
            }
        }
    }

    private func restore(_ id: Int, change: Int) {
        // 待っている間に、戻す内容が差し替わっていることがある（redirectRestore）。何もなければ、貼ったものを残す
        guard let pending = pendingRestore, pending.id == id else { return }
        finishRestore(id)
        // 待っている間に利用者が別のものをコピーしたときは、戻さない
        guard clipboard.pasteboard.changeCount == change else { return }
        switch pending.after {
        case .keep: break
        case .restorePrevious:
            if let snapshot = pending.snapshot {
                let restored = clipboard.write(keepsClearWatch: true) { snapshot.restore(to: $0) }
                onRestored(pending.before, restored)
            }
        case .put(let w):
            clipboard.write { pb in
                pb.clearContents()
                w(pb)
            }
        }
    }

    /// 順番に貼るための 1 件: 一時的な印を付けて書き、⌘V を送る。クリップボードは戻さない（終えるときにまとめて戻す）
    /// 修飾キーを離すまで待ってから書くので、続けて押したときに後の項目で上書きされない
    /// isCurrent: 書く直前に確かめる。直前に利用者がコピーして順番に貼るのを終えていたら、書かずにやめる
    /// unavailable: 途中で許可を外されていて ⌘V を送れないとき（送ったつもりで先へ進まないように）
    func pasteForSequence(isCurrent: @escaping () -> Bool, unavailable: @escaping () -> Void,
                          write: @escaping (NSPasteboard) -> Void, done: @escaping (Int) -> Void) {
        whenIdle { [weak self] in
            guard let self, isCurrent() else { return }
            self.inFlight = true
            self.waitForModifierRelease { [weak self] in
                guard let self else { return }
                // 利用者の直前のコピーを先に拾う（拾うと順番に貼るのが終わる）。終わっていたら、利用者のコピーを上書きしない
                self.clipboard.poll()
                guard isCurrent(), self.environment.canSendKeys else {
                    if isCurrent() { unavailable() }
                    self.endInFlight()
                    return
                }
                let change = self.clipboard.writeTemporary(write)
                self.environment.sendCommandV()
                // 貼り付け先が読み終えるまで、ほかの貼り付けも、終えてクリップボードを戻すことも待たせる
                self.environment.after(self.options().restoreDelay) { [weak self] in self?.endInFlight() }
                done(change)
            }
        }
    }

    /// 戻すのを待っている間に順番に貼るのが終わった。戻す先が順番に貼るために入れた内容（番号 before）なら、
    /// 始める前の内容へ直接戻す
    func redirectRestore(before: Int, to snapshot: PasteboardSnapshot) {
        guard let pending = pendingRestore, pending.before == before, case .restorePrevious = pending.after else { return }
        pendingRestore?.snapshot = snapshot
    }

    private func finishRestore(_ id: Int) {
        if pendingRestore?.id == id { pendingRestore = nil }
    }

    /// 貼り終えた。待っているものを、次の貼り付けが始まるまで順に行う
    private func endInFlight() {
        inFlight = false
        while !inFlight, !waiting.isEmpty { waiting.removeFirst()() }
    }

    /// 貼り付け先を手前に出し、キー入力も渡す。ClipPeek の窓はアプリを手前にせずにキーを受けるので、手前に出すだけでは足りない
    func bringToFront(_ target: PasteDestination?) {
        guard let target else { return }
        environment.yieldKey()
        if !target.isFrontmost { target.activate() }
    }

    /// 貼り付け先が手前に来て、キーを受けるまで待つ（最大 1 秒）
    func waitForFrontmost(_ target: PasteDestination?, _ then: @escaping (Bool) -> Void) {
        waitForFrontmost(target, deadline: environment.now.addingTimeInterval(1), then)
    }

    private func waitForFrontmost(_ target: PasteDestination?, deadline: Date, _ then: @escaping (Bool) -> Void) {
        guard let target else { return then(true) }
        if target.isFrontmost, !environment.ownWindowHasKey { return then(true) }
        if target.isTerminated || environment.now > deadline { return then(false) }
        environment.after(0.05) { [weak self] in self?.waitForFrontmost(target, deadline: deadline, then) }
    }

    /// ⌃ ⌥ ⇧ を離すまで少し待つ（押したままだと、⌘V に混ざるアプリがあるため）
    private func waitForModifierRelease(_ then: @escaping @MainActor () -> Void) {
        waitForModifierRelease(deadline: environment.now.addingTimeInterval(0.8), then)
    }

    private func waitForModifierRelease(deadline: Date, _ then: @escaping @MainActor () -> Void) {
        if !environment.modifiersHeld || environment.now > deadline {
            environment.after(0.06, then)
            return
        }
        environment.after(0.03) { [weak self] in self?.waitForModifierRelease(deadline: deadline, then) }
    }
}

// MARK: - 順番に貼る（SPEC 5.7）

/// 順番に貼るときの、キーの登録と画面の表示
@MainActor
public protocol SequencePasteHost: AnyObject {
    /// 始める用意をする（キーの登録、進み具合の表示）。「次を貼る」のキーを使えなければ false
    func sequenceWillStart() -> Bool
    func sequenceProgress(_ progress: String, next: String?)
    /// 終わった（始める用意ができなかったときも呼ぶ）。キーと表示を片付ける
    func sequenceEnded()
    func sequenceNotice(_ notice: SequencePasteFlow.Notice)
}

/// 選んだ項目を、キーを押すたびに 1 つずつ貼る
@MainActor
public final class SequencePasteFlow {
    public struct Entry {
        public var label: String
        public var write: (NSPasteboard) -> Void
        public init(label: String, write: @escaping (NSPasteboard) -> Void) {
            self.label = label
            self.write = write
        }
    }

    /// 始められなかった、または終わった理由
    public enum Notice: Equatable, Sendable {
        case autoPasteOff, noPermission, keysTaken
        case targetNotInFront, permissionRemoved, userCopied, idle, stopped, completed
    }

    private let paster: PasteFlow
    public weak var host: SequencePasteHost?

    private var entries: [Entry] = []
    private var state = PasteSequence(count: 0)
    private var snapshot: PasteboardSnapshot?
    /// 最後に ClipPeek が貼るために入れた内容（これが残っていれば、終えるときに元へ戻す）
    private var lastChange: Int?
    /// 始めるたびに増やす。前の並びの後始末が、新しい並びを終わらせないように
    private var generation = 0
    /// 1 件を貼っている途中（⌘V を送り終えるまで）。その間に押されたキーは、終わってから順に行う
    private var pasting = false
    /// 始めてから、1 件目を貼るまで（貼り付け先が手前に来るのを待っている間）。
    /// ここで貼ると手前の別のアプリに入るので、「次を貼る」は 1 件目の後に回す
    private var starting = false
    private var queued: [() -> Void] = []
    /// 最後の 1 件を貼った後の終わらせる処理の番号（その前に「1 つ戻る」を押したら番号を変えて取り消す）
    private var finishID = 0

    public init(paster: PasteFlow) {
        self.paster = paster
        paster.onRestored = { [weak self] in self?.clipboardRestored(from: $0, to: $1) }
    }

    public var isActive: Bool { !entries.isEmpty }

    /// 始める。1 件目は、すぐに target（パネルを開く前のアプリ）へ貼る
    public func start(_ entries: [Entry], target: PasteDestination?) {
        // 前の並びの 1 件を貼り終えて、クリップボードを戻してから、控えを取る
        paster.whenIdle { [weak self] in self?.startNow(entries, target: target) }
    }

    private func startNow(_ entries: [Entry], target: PasteDestination?) {
        if isActive { finish(restore: true, nil) }
        guard entries.count > 0 else { return }
        guard paster.options().autoPaste else { host?.sequenceNotice(.autoPasteOff); return }
        guard paster.environment.canSendKeys else { host?.sequenceNotice(.noPermission); return }
        generation += 1
        pasting = false
        starting = true
        queued = []
        self.entries = entries
        state = PasteSequence(count: entries.count, now: paster.environment.now)
        snapshot = paster.takeSnapshot()
        guard host?.sequenceWillStart() ?? true else {
            // 次へ進むキーがないと、1 件目を貼ったところで止まってしまう
            finish(restore: true, .keysTaken)
            return
        }
        paster.bringToFront(target)
        // 貼り付け先が手前に来たのを確かめてから、1 件目を貼る
        let gen = generation
        paster.waitForFrontmost(target) { [weak self] ok in
            guard let self, self.generation == gen else { return }
            if !ok { return self.finish(restore: true, .targetNotInFront) }
            self.starting = false
            self.pasteNext()
        }
    }

    /// 貼っている途中か、1 件目をまだ貼っていないなら、終わってから行う
    private func serial(_ action: @escaping () -> Void) {
        if pasting || starting { queued.append(action) } else { action() }
    }

    public func pasteNext() {
        serial { [weak self] in
            guard let self, self.isActive, let i = self.state.advance(now: self.paster.environment.now) else { return }
            self.paste(i)
        }
    }

    public func back() {
        // まだ何も貼っていないので、戻る先がない
        guard !starting else { return }
        serial { [weak self] in
            guard let self, self.isActive, let i = self.state.back(now: self.paster.environment.now) else { return }
            // 最後の 1 件の後に予約した終わらせる処理は取り消す（戻って貼り直した直後に、元のクリップボードへ戻されないように）
            self.finishID += 1
            self.paste(i)
        }
    }

    public func skip() {
        guard isActive, !pasting, !starting else { return }
        state.skip(now: paster.environment.now)
        if state.isFinished { finish(restore: true, .stopped) } else { updateProgress() }
    }

    public func stop() { finish(restore: true, .stopped) }

    /// 利用者が別のものをコピーした。その内容を残して終える
    public func userCopied() { finish(restore: false, .userCopied) }

    /// 長い間貼っていなければ終える。ときどき呼ぶ
    public func checkIdle() {
        if state.isIdle(now: paster.environment.now) { finish(restore: true, .idle) }
    }

    private func paste(_ index: Int) {
        updateProgress()
        pasting = true
        let gen = generation
        paster.pasteForSequence(isCurrent: { [weak self] in self?.generation == gen }, unavailable: { [weak self] in
            self?.finish(restore: true, .permissionRemoved)
        }, write: entries[index].write) { [weak self] change in
            guard let self, self.generation == gen else { return }
            self.lastChange = change
            // 貼り付け先がクリップボードを読み終えるまで、次の項目を書かない
            // （⌘V を送ってすぐに次を書くと、反応の遅いアプリでは次の項目が先に貼られてしまう）。
            // 待つ長さは、貼った後にクリップボードを戻すまでの設定と同じ
            self.paster.environment.after(self.paster.options().restoreDelay) { [weak self] in
                guard let self, self.generation == gen else { return }
                self.pasting = false
                if self.state.isFinished {
                    self.queued = []
                    // 最後の 1 件を貼り終えるのを待ってから、元のクリップボードに戻す（すでに待ったので少しだけ）
                    self.finishID += 1
                    let id = self.finishID
                    self.paster.environment.after(0.2) { [weak self] in
                        guard let self, self.generation == gen, self.finishID == id else { return }
                        self.finish(restore: true, .completed)
                    }
                } else if !self.queued.isEmpty {
                    let next = self.queued.removeFirst()
                    next()
                }
            }
        }
    }

    /// 途中でスニペットなどを貼り、クリップボードを貼る前の内容に戻した。
    /// 戻したのが順番に貼るために入れた内容なら、終えるときに元の内容へ戻せるよう、新しい印に付け替える
    private func clipboardRestored(from before: Int, to after: Int) {
        if isActive, lastChange == before { lastChange = after }
    }

    private func finish(restore: Bool, _ notice: Notice?) {
        guard isActive else { return }
        generation += 1
        pasting = false
        starting = false
        queued = []
        host?.sequenceEnded()
        // 待っている間に利用者がコピーしたもの（ClipPeek が入れたものではない）は、上書きしない
        if restore, let snapshot, let lastChange {
            let clipboard = paster.clipboard
            if clipboard.pasteboard.changeCount == lastChange {
                // ⌘V を送った直後なら、貼り付け先が読み終えてから戻す（戻した内容が貼られないように）
                paster.whenIdle(first: true) {
                    guard clipboard.pasteboard.changeCount == lastChange else { return }
                    clipboard.write(keepsClearWatch: true) { snapshot.restore(to: $0) }
                }
            } else {
                paster.redirectRestore(before: lastChange, to: snapshot)
            }
        }
        entries = []
        snapshot = nil
        lastChange = nil
        if let notice { host?.sequenceNotice(notice) }
    }

    private func updateProgress() {
        host?.sequenceProgress(state.progress, next: state.isFinished ? nil : entries[state.next].label)
    }
}
