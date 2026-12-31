import AppKit
import XCTest
@testable import ClipPeekCore

/// 貼り付けの流れの試験。時計は仮想のものを進め、クリップボードは試験専用のもの（普段のクリップボードには触れない）を使う
@MainActor
private final class Bench: PasteEnvironment, SequencePasteHost {
    /// ⌘V を受け取って、少し後にクリップボードを読むアプリ
    final class App: PasteDestination {
        unowned let bench: Bench
        /// 手前に出すように頼まれてから、出るまでの時間。nil なら出ない
        var activationDelay: TimeInterval? = 0.1
        /// ⌘V を受け取ってから、クリップボードを読むまでの時間
        var readDelay: TimeInterval = 0.02
        var isTerminated = false
        var pasted: [String] = []

        init(_ bench: Bench) { self.bench = bench }
        var isFrontmost: Bool { bench.front === self }
        func activate() {
            guard let activationDelay else { return }
            bench.after(activationDelay) { self.bench.front = self }
        }
    }

    let pasteboard = NSPasteboard.withUniqueName()
    lazy var clipboard = ClipboardWatch(pasteboard: pasteboard)
    lazy var paster = PasteFlow(clipboard: clipboard, environment: self, maxSnapshotBytes: 10_000) { [unowned self] in
        PasteOptions(autoPaste: autoPaste, restoreDelay: 0.5)
    }
    lazy var sequence = SequencePasteFlow(paster: paster)
    lazy var app = App(self)
    var front: App?

    var autoPaste = true
    var canSendKeys = true
    /// ClipPeek の窓がキーを受けている。yieldKey で手放せるか
    var ownWindowHasKey = false
    var canYieldKey = true
    func yieldKey() { if canYieldKey { ownWindowHasKey = false } }
    /// ⌘V を、貼り付け先ではなく ClipPeek の窓に送ってしまった
    var pastedIntoOwnWindow = false
    var modifiersHeld = false
    var keysAvailable = true
    private(set) var now = Date(timeIntervalSinceReferenceDate: 0)
    private var work: [(at: Date, order: Int, body: @MainActor () -> Void)] = []
    private var order = 0

    /// ClipPeek が利用者のコピーとして拾ったもの（履歴に記録するもの）
    var recorded: [String] = []
    /// クリップボードを空にされたとみなした回数
    var cleared = 0
    /// 空になったのを見つけてから、そうみなすまでの秒数
    var waited: TimeInterval = 0
    var notices: [PasteFlow.Notice] = []
    var sequenceNotices: [SequencePasteFlow.Notice] = []
    var progress: [String] = []
    var sequenceRunning = false

    init(original: String = "元の内容") {
        front = app
        pasteboard.clearContents()
        pasteboard.setString(original, forType: .string)
        clipboard.skipCurrent()
        paster.onNotice = { [unowned self] in notices.append($0) }
        sequence.host = self
        clipboard.now = { [unowned self] in now.timeIntervalSinceReferenceDate }
        clipboard.onUserCopy = { [unowned self] _ in sequence.userCopied() }
        clipboard.capture = { [unowned self] _, _ in
            guard !text.isEmpty else { return false }
            recorded.append(text)
            return true
        }
        clipboard.onCleared = { [unowned self] in cleared += 1; waited = $0 }
        // 普段と同じく、0.3 秒ごとにクリップボードを見張る
        everyPoll()
    }

    private func everyPoll() { after(0.3) { [unowned self] in clipboard.poll(); everyPoll() } }

    func close() { pasteboard.releaseGlobally() }

    var text: String { pasteboard.string(forType: .string) ?? "" }
    var isMarkedTemporary: Bool { pasteboard.types?.contains(ClipboardWatch.transientType) ?? false }

    func after(_ delay: TimeInterval, _ body: @escaping @MainActor () -> Void) {
        order += 1
        work.append((now.addingTimeInterval(delay), order, body))
    }

    /// ⌘V を送ったときにクリップボードにあったもの
    var sent: [String] = []
    /// ⌘V を受け取ったアプリが、まだ読んでいない
    var isReading: Bool { sent.count > app.pasted.count }

    func sendCommandV() {
        if ownWindowHasKey { pastedIntoOwnWindow = true }
        guard let app = front else { return }
        sent.append(text)
        after(app.readDelay) { [unowned self] in app.pasted.append(text) }
    }

    /// 時計を進め、その間に来る仕事を順に行う
    func advance(_ seconds: TimeInterval) {
        let end = now.addingTimeInterval(seconds)
        while let i = work.indices.filter({ work[$0].at <= end }).min(by: { (work[$0].at, work[$0].order) < (work[$1].at, work[$1].order) }) {
            let w = work.remove(at: i)
            now = max(now, w.at)
            w.body()
        }
        now = end
    }

    func userCopies(_ s: String) {
        pasteboard.clearContents()
        pasteboard.setString(s, forType: .string)
    }

    /// スニペットなどを貼る（貼った後は元に戻す）
    func pasteText(_ s: String, to target: App? = nil, delivered: (() -> Void)? = nil) {
        paster.paste(target: target ?? app, after: .restorePrevious, delivered: delivered) { $0.setString(s, forType: .string) }
    }

    func startSequence(_ texts: String...) {
        sequence.start(texts.map { t in .init(label: t) { $0.setString(t, forType: .string) } }, target: app)
    }

    // SequencePasteHost
    func sequenceWillStart() -> Bool {
        sequenceRunning = keysAvailable
        return keysAvailable
    }
    func sequenceProgress(_ progress: String, next: String?) { self.progress.append(progress + (next.map { " 次:\($0)" } ?? "")) }
    func sequenceEnded() { sequenceRunning = false }
    func sequenceNotice(_ notice: SequencePasteFlow.Notice) { sequenceNotices.append(notice) }
}

// MARK: - 1 回の貼り付け

@MainActor
final class PasteFlowTests: XCTestCase {
    private var b: Bench!

    override func setUp() async throws { b = Bench() }
    override func tearDown() async throws { b.close(); b = nil }

    func testHistoryItemStaysOnClipboard() {
        b.paster.paste(target: b.app, after: .keep) { $0.setString("履歴の項目", forType: .string) }
        b.advance(2)
        XCTAssertEqual(b.app.pasted, ["履歴の項目"])
        XCTAssertEqual(b.text, "履歴の項目")
        XCTAssertFalse(b.isMarkedTemporary)
        XCTAssertEqual(b.recorded, [], "ClipPeek が入れたものは、利用者のコピーとして記録しない")
    }

    func testRestoresEveryTypeAndItem() {
        let first = NSPasteboardItem(), second = NSPasteboardItem()
        first.setString("太字", forType: .string)
        first.setData(Data("rtf".utf8), forType: .rtf)
        second.setString("2 つ目", forType: .string)
        b.pasteboard.clearContents()
        b.pasteboard.writeObjects([first, second])

        b.pasteText("スニペット")
        XCTAssertEqual(b.text, "スニペット")
        XCTAssertTrue(b.isMarkedTemporary)
        b.advance(2)
        XCTAssertEqual(b.app.pasted, ["スニペット"])
        XCTAssertFalse(b.isMarkedTemporary)
        XCTAssertEqual(b.pasteboard.pasteboardItems?.map { $0.string(forType: .string) }, ["太字", "2 つ目"])
        XCTAssertEqual(b.pasteboard.pasteboardItems?.first?.data(forType: .rtf), Data("rtf".utf8))
        XCTAssertEqual(b.recorded, ["太字\n2 つ目"], "貼る直前の、まだ拾っていなかったコピーだけを記録する")
    }

    func testPutsOriginalItemAfterPlainPaste() {
        b.paster.paste(target: b.app, after: .put({ $0.setString("書式付き", forType: .string) })) { $0.setString("書式なし", forType: .string) }
        b.advance(2)
        XCTAssertEqual(b.app.pasted, ["書式なし"])
        XCTAssertEqual(b.text, "書式付き")
        XCTAssertFalse(b.isMarkedTemporary)
        XCTAssertEqual(b.recorded, [])
    }

    /// 戻すまでの待ち時間ぎりぎりに読むアプリでも、貼ったものが入る
    func testSlowAppStillGetsPastedText() {
        b.app.readDelay = 0.45
        b.pasteText("スニペット")
        b.advance(2)
        XCTAssertEqual(b.app.pasted, ["スニペット"])
        XCTAssertEqual(b.text, "元の内容")
    }

    func testKeepsUserCopyMadeWhileWaiting() {
        b.pasteText("スニペット")
        b.advance(0.2)
        b.userCopies("利用者のコピー")
        b.advance(2)
        XCTAssertEqual(b.app.pasted, ["スニペット"])
        XCTAssertEqual(b.text, "利用者のコピー")
        XCTAssertEqual(b.recorded, ["利用者のコピー"])
    }

    /// 続けて貼っても、順番どおりに貼り、最後は初めの内容に戻す
    func testQuickPastesRunInOrder() {
        b.app.readDelay = 0.4
        for s in ["1", "2", "3"] { b.pasteText(s) }
        b.advance(5)
        XCTAssertEqual(b.app.pasted, ["1", "2", "3"])
        XCTAssertEqual(b.text, "元の内容")
        XCTAssertEqual(b.recorded, [])
    }

    /// 続けて貼る間にコピーしたら、残りを貼った後にそのコピーへ戻す
    func testCopyBetweenQueuedPastes() {
        b.pasteText("1")
        b.pasteText("2")
        b.advance(0.2)
        b.userCopies("利用者のコピー")
        b.advance(3)
        XCTAssertEqual(b.app.pasted, ["1", "2"])
        XCTAssertEqual(b.text, "利用者のコピー")
        XCTAssertEqual(b.recorded, ["利用者のコピー"])
    }

    // MARK: 貼り付け先

    func testWaitsForTargetToComeToFront() {
        let other = Bench.App(b)
        b.front = other
        b.app.activationDelay = 0.7
        b.pasteText("スニペット")
        b.advance(3)
        XCTAssertEqual(other.pasted, [])
        XCTAssertEqual(b.app.pasted, ["スニペット"])
        XCTAssertEqual(b.text, "元の内容")
    }

    /// 貼り付け先が手前でも、ClipPeek の窓（開いたままのエディタなど）がキーを受けていたら、手放してから貼る
    func testYieldsKeyBeforePasting() {
        b.ownWindowHasKey = true
        b.pasteText("スニペット")
        b.advance(2)
        XCTAssertEqual(b.app.pasted, ["スニペット"])
        XCTAssertFalse(b.pastedIntoOwnWindow)

        b.ownWindowHasKey = true
        b.startSequence("1", "2")
        b.advance(2)
        XCTAssertEqual(b.app.pasted, ["スニペット", "1"])
        XCTAssertFalse(b.pastedIntoOwnWindow)
    }

    /// キーを手放せないときは、ClipPeek の窓に貼らずに、クリップボードに入れたままにする
    func testNeverPastesIntoOwnWindow() {
        b.ownWindowHasKey = true
        b.canYieldKey = false
        b.pasteText("スニペット")
        b.advance(3)
        XCTAssertEqual(b.sent, [])
        XCTAssertEqual(b.notices, [.targetNotInFront])
        XCTAssertEqual(b.text, "スニペット")
        // 待っている間に手放せば貼る
        b.pasteText("次")
        b.advance(0.3)
        b.ownWindowHasKey = false
        b.advance(2)
        XCTAssertEqual(b.app.pasted, ["次"])
        XCTAssertFalse(b.pastedIntoOwnWindow)
    }

    /// 貼り付け先が出てこなければ、手前の別のアプリには貼らない。待っていた次の貼り付けは行う
    func testNeverPastesIntoAnotherApp() {
        let other = Bench.App(b)
        b.front = other
        b.app.activationDelay = nil
        var delivered = 0
        b.pasteText("宛先違い") { delivered += 1 }
        b.advance(3)
        XCTAssertEqual(other.pasted, [])
        XCTAssertEqual(b.app.pasted, [])
        XCTAssertEqual(delivered, 0)
        XCTAssertEqual(b.notices, [.targetNotInFront])
        XCTAssertEqual(b.text, "宛先違い", "⌘V で貼れるように残す")

        b.pasteText("次", to: other) { delivered += 1 }
        b.advance(3)
        XCTAssertEqual(other.pasted, ["次"])
        XCTAssertEqual(delivered, 1)
    }

    func testStopsAtOnceWhenTargetQuit() {
        b.front = nil
        b.app.activationDelay = nil
        b.app.isTerminated = true
        b.pasteText("スニペット")
        b.advance(0.2)
        XCTAssertEqual(b.notices, [.targetNotInFront])
    }

    // MARK: 自動で貼れないとき

    func testWithoutPermissionLeavesTextOnClipboard() {
        b.canSendKeys = false
        var delivered = 0
        b.pasteText("スニペット") { delivered += 1 }
        b.advance(3)
        XCTAssertEqual(b.app.pasted, [])
        XCTAssertEqual(b.text, "スニペット")
        XCTAssertEqual(b.notices, [.noPermission])
        XCTAssertEqual(delivered, 1)
    }

    func testAutoPasteOffOnlyCopies() {
        b.autoPaste = false
        b.pasteText("スニペット")
        b.advance(3)
        XCTAssertEqual(b.app.pasted, [])
        XCTAssertEqual(b.text, "スニペット")
        XCTAssertFalse(b.isMarkedTemporary)
        XCTAssertEqual(b.notices, [])
        XCTAssertEqual(b.recorded, [])
    }

    /// 元の内容が大きすぎて控えられないときは、貼ったものを残す（空にしない）
    func testTooLargeToRestore() {
        b.userCopies(String(repeating: "a", count: 20_000))
        b.pasteText("スニペット")
        b.advance(3)
        XCTAssertEqual(b.app.pasted, ["スニペット"])
        XCTAssertEqual(b.text, "スニペット")
        XCTAssertFalse(b.isMarkedTemporary)
    }

    // MARK: キー

    func testWaitsForModifiersToBeReleased() {
        b.modifiersHeld = true
        b.pasteText("スニペット")
        b.advance(0.5)
        XCTAssertEqual(b.app.pasted, [])
        b.modifiersHeld = false
        b.advance(0.2)
        XCTAssertEqual(b.app.pasted, ["スニペット"])
    }

    func testStopsWaitingForHeldModifiers() {
        b.modifiersHeld = true
        b.pasteText("スニペット")
        b.advance(1.2)
        XCTAssertEqual(b.app.pasted, ["スニペット"])
    }

    /// スニペットのカーソル移動は、⌘V を送った後に行う
    func testThenRunsAfterPaste() {
        var pastedBefore: [String]?
        b.paster.paste(target: b.app, after: .restorePrevious, then: { [b] in pastedBefore = b!.app.pasted }) { $0.setString("本文", forType: .string) }
        b.advance(2)
        XCTAssertEqual(pastedBefore, ["本文"])
    }

    /// 書いてから ⌘V を送るまでの間に利用者がコピーしたら、そのコピーを貼らない
    func testDoesNotPasteUserCopyMadeBeforeCommandV() {
        b.modifiersHeld = true
        b.pasteText("スニペット")
        b.advance(0.2)
        b.userCopies("別の相手に見せたくないコピー")
        b.modifiersHeld = false
        b.advance(3)
        XCTAssertFalse(b.app.pasted.contains("別の相手に見せたくないコピー"), "\(b.app.pasted)")
        XCTAssertEqual(b.text, "別の相手に見せたくないコピー")
        XCTAssertEqual(b.notices, [.clipboardChanged])
    }

    // MARK: 自分の書き込みの見分け

    func testClipboardWatchTellsOwnWritesApart() {
        var own = 0
        b.clipboard.onOwnContent = { own += 1 }
        b.clipboard.write { $0.clearContents(); $0.setString("コピー操作", forType: .string) }
        b.clipboard.poll()
        XCTAssertEqual(own, 1)
        b.clipboard.write(keepsClearWatch: true) { $0.clearContents(); $0.setString("一時的", forType: .string) }
        b.clipboard.poll()
        XCTAssertEqual(own, 1)
        XCTAssertEqual(b.recorded, [])
        // 書いた直後に利用者がコピーしたら、そちらは記録する
        b.clipboard.write { $0.clearContents(); $0.setString("x", forType: .string) }
        b.userCopies("利用者")
        b.clipboard.poll()
        XCTAssertEqual(b.recorded, ["利用者"])
    }

    /// 空にしてから中身を書くまでに間のあるアプリのコピーも記録し、前の項目を消さない
    func testWaitsForContentWrittenLate() {
        b.pasteboard.clearContents()
        b.advance(0.7)
        XCTAssertEqual(b.recorded, [])
        b.pasteboard.setString("遅れて書いた", forType: .string)
        b.advance(3)
        XCTAssertEqual(b.recorded, ["遅れて書いた"])
        XCTAssertEqual(b.cleared, 0)
    }

    /// 空のままなら、消されたものとみなす。1 つの変化につき 1 回だけ
    func testClearedWhenNothingFollows() {
        b.pasteboard.clearContents()
        b.advance(0.9)
        XCTAssertEqual(b.cleared, 0)
        b.advance(5)
        XCTAssertEqual(b.cleared, 1)
        XCTAssertEqual(b.recorded, [])
        // 待った時間を差し引けば、空になったのを見つけた時刻が分かる
        XCTAssertEqual(b.waited, 1.2, accuracy: 0.01)
    }

    /// 待っている間の取り込みには、待った秒数を渡す（コピーしたときの手前のアプリを、さかのぼって確かめるため）
    func testCaptureKnowsHowLongItWaited() {
        var waits: [TimeInterval] = []
        b.clipboard.capture = { [b] _, waited in waits.append(waited); return !b!.text.isEmpty }
        b.pasteboard.clearContents()
        b.advance(0.7)
        b.pasteboard.setString("遅れて書いた", forType: .string)
        b.advance(1)
        XCTAssertEqual(waits.count, 3)
        XCTAssertEqual(waits.last ?? 0, 0.6, accuracy: 0.01)
    }

    /// 空にされた直後に、利用者がコピーした・ClipPeek が書いた・終了したときも、消されたことを見落とさない
    func testClearedThenSomethingElse() {
        b.pasteboard.clearContents()
        b.advance(0.4)
        b.userCopies("次のコピー")
        b.advance(0.4)
        XCTAssertEqual(b.cleared, 1)
        XCTAssertEqual(b.recorded, ["次のコピー"])
        b.pasteboard.clearContents()
        b.advance(0.4)
        b.clipboard.write { $0.clearContents(); $0.setString("ClipPeek", forType: .string) }
        b.advance(2)
        XCTAssertEqual(b.cleared, 2)
        b.pasteboard.clearContents()
        b.clipboard.settle()
        b.clipboard.settle()
        XCTAssertEqual(b.cleared, 3)
        XCTAssertEqual(b.recorded, ["次のコピー"])
    }
}

// MARK: - 順番に貼る

@MainActor
final class SequencePasteFlowTests: XCTestCase {
    private var b: Bench!

    override func setUp() async throws { b = Bench() }
    override func tearDown() async throws { b.close(); b = nil }

    func testPastesInOrderAndRestores() {
        b.startSequence("名前", "メール", "電話")
        b.advance(1)
        XCTAssertEqual(b.app.pasted, ["名前"])
        XCTAssertTrue(b.isMarkedTemporary)
        b.sequence.pasteNext()
        b.advance(1)
        XCTAssertEqual(b.text, "メール")
        b.sequence.pasteNext()
        b.advance(2)
        XCTAssertEqual(b.app.pasted, ["名前", "メール", "電話"])
        XCTAssertEqual(b.text, "元の内容")
        XCTAssertEqual(b.progress, ["1 / 3 次:メール", "2 / 3 次:電話", "3 / 3"])
        XCTAssertEqual(b.sequenceNotices, [.completed])
        XCTAssertFalse(b.sequenceRunning)
        XCTAssertFalse(b.sequence.isActive)
        XCTAssertEqual(b.recorded, [])
    }

    /// 反応の遅いアプリで続けて押しても、項目が飛んだり入れ替わったりしない
    func testQuickKeysWithSlowApp() {
        b.app.readDelay = 0.45
        b.startSequence("1", "2", "3")
        for _ in 0..<2 { b.sequence.pasteNext() }
        b.advance(0.3)
        b.sequence.pasteNext() // 多く押しても、最後を越えない
        b.advance(5)
        XCTAssertEqual(b.app.pasted, ["1", "2", "3"])
        XCTAssertEqual(b.text, "元の内容")
    }

    /// 貼り付け先が手前に来る前に「次を貼る」を押しても、手前の別のアプリには貼らない。押した分は、1 件目を貼った後に行う
    func testNextWhileTargetIsComingToFront() {
        let other = Bench.App(b)
        b.front = other
        b.app.activationDelay = 0.7
        b.startSequence("1", "2", "3")
        b.advance(0.2)
        b.sequence.pasteNext()
        b.advance(3)
        XCTAssertEqual(other.pasted, [])
        XCTAssertEqual(b.app.pasted, ["1", "2"])
        XCTAssertTrue(b.sequence.isActive)
        b.sequence.pasteNext()
        b.advance(3)
        XCTAssertEqual(b.app.pasted, ["1", "2", "3"])
        XCTAssertEqual(b.text, "元の内容")
    }

    /// まだ何も貼っていない間は、戻る・飛ばすを無視し、終えるはすぐに効く
    func testOtherKeysWhileTargetIsComingToFront() {
        let other = Bench.App(b)
        b.front = other
        b.app.activationDelay = 0.7
        b.startSequence("1", "2")
        b.advance(0.2)
        b.sequence.back()
        b.sequence.skip()
        b.advance(3)
        XCTAssertEqual(other.pasted, [])
        XCTAssertEqual(b.app.pasted, ["1"])
        b.sequence.stop()

        b.front = other
        b.startSequence("3", "4")
        b.advance(0.2)
        b.sequence.pasteNext()
        b.sequence.stop()
        b.advance(3)
        XCTAssertFalse(b.sequence.isActive)
        XCTAssertEqual(other.pasted, [])
        XCTAssertEqual(b.app.pasted, ["1"])
        XCTAssertEqual(b.text, "元の内容")
    }

    func testBackAfterLastCancelsFinish() {
        b.startSequence("1", "2")
        b.advance(1)
        b.sequence.pasteNext()
        b.advance(0.6) // 2 件目を貼り、終わらせるのを待っている間
        XCTAssertTrue(b.sequence.isActive)
        b.sequence.back()
        b.advance(1)
        XCTAssertEqual(b.app.pasted, ["1", "2", "1"])
        XCTAssertTrue(b.sequence.isActive)
        b.sequence.pasteNext()
        b.advance(2)
        XCTAssertEqual(b.app.pasted, ["1", "2", "1", "2"])
        XCTAssertEqual(b.text, "元の内容")
        XCTAssertEqual(b.sequenceNotices, [.completed])
    }

    func testSkip() {
        b.startSequence("1", "2", "3")
        b.advance(1)
        b.sequence.skip()
        b.sequence.pasteNext()
        b.advance(2)
        XCTAssertEqual(b.app.pasted, ["1", "3"])
        XCTAssertEqual(b.text, "元の内容")
    }

    func testUserCopyEndsAndIsKept() {
        b.startSequence("1", "2")
        b.advance(1)
        b.userCopies("利用者のコピー")
        // 見張りが拾う前に「次」を押しても、コピーを上書きしない
        b.sequence.pasteNext()
        b.advance(2)
        XCTAssertEqual(b.app.pasted, ["1"])
        XCTAssertEqual(b.text, "利用者のコピー")
        XCTAssertEqual(b.sequenceNotices, [.userCopied])
        XCTAssertEqual(b.recorded, ["利用者のコピー"])
    }

    func testStopRestores() {
        b.startSequence("1", "2")
        b.advance(1)
        b.sequence.stop()
        XCTAssertEqual(b.text, "元の内容")
        XCTAssertEqual(b.sequenceNotices, [.stopped])
        b.sequence.pasteNext()
        b.advance(1)
        XCTAssertEqual(b.app.pasted, ["1"])
    }

    func testIdleEnds() {
        b.startSequence("1", "2")
        b.advance(9 * 60)
        b.sequence.checkIdle()
        XCTAssertTrue(b.sequence.isActive)
        b.advance(2 * 60)
        b.sequence.checkIdle()
        XCTAssertEqual(b.sequenceNotices, [.idle])
        XCTAssertEqual(b.text, "元の内容")
    }

    func testPermissionRemovedMidway() {
        b.startSequence("1", "2")
        b.advance(1)
        b.canSendKeys = false
        b.sequence.pasteNext()
        b.advance(1)
        XCTAssertEqual(b.app.pasted, ["1"])
        XCTAssertEqual(b.sequenceNotices, [.permissionRemoved])
        XCTAssertEqual(b.text, "元の内容")
    }

    func testDoesNotStart() {
        b.autoPaste = false
        b.startSequence("1", "2")
        b.autoPaste = true
        b.canSendKeys = false
        b.startSequence("1", "2")
        b.canSendKeys = true
        b.keysAvailable = false
        b.startSequence("1", "2")
        b.keysAvailable = true
        b.front = nil
        b.app.activationDelay = nil
        b.startSequence("1", "2")
        b.advance(3)
        XCTAssertEqual(b.sequenceNotices, [.autoPasteOff, .noPermission, .keysTaken, .targetNotInFront])
        XCTAssertEqual(b.app.pasted, [])
        XCTAssertEqual(b.text, "元の内容")
        XCTAssertFalse(b.sequenceRunning)
    }

    func testRestartReplacesRunningSequence() {
        b.startSequence("古い 1", "古い 2")
        b.advance(1)
        b.startSequence("新しい 1", "新しい 2")
        b.advance(1)
        b.sequence.pasteNext()
        b.advance(2)
        XCTAssertEqual(b.app.pasted, ["古い 1", "新しい 1", "新しい 2"])
        XCTAssertEqual(b.text, "元の内容")
    }

    // MARK: 途中で別のものを貼る

    /// 途中でスニペットを貼っても続けられ、最後は始める前の内容に戻る
    func testSnippetInTheMiddle() {
        b.startSequence("1", "2")
        b.advance(1)
        b.pasteText("スニペット")
        b.advance(1)
        XCTAssertEqual(b.text, "1")
        b.sequence.pasteNext()
        b.advance(2)
        XCTAssertEqual(b.app.pasted, ["1", "スニペット", "2"])
        XCTAssertEqual(b.text, "元の内容")
    }

    /// スニペットを貼った直後（まだ戻していない間）に終えても、始める前の内容に戻る
    func testStopRightAfterSnippet() {
        b.startSequence("1", "2")
        b.advance(1)
        b.pasteText("スニペット")
        b.advance(0.2)
        b.sequence.stop()
        b.advance(2)
        XCTAssertEqual(b.app.pasted, ["1", "スニペット"])
        XCTAssertEqual(b.text, "元の内容")
    }

    /// 次を貼った直後（貼り付け先がまだ読んでいない間）にスニペットを貼っても、どちらも正しく入る
    func testSnippetRightAfterNextWithSlowApp() {
        b.app.readDelay = 0.4
        b.startSequence("1", "2")
        b.advance(1)
        b.sequence.pasteNext()
        b.advance(0.1)
        b.pasteText("スニペット")
        b.advance(3)
        XCTAssertEqual(b.app.pasted, ["1", "2", "スニペット"])
    }

    /// 次を貼った直後（貼り付け先がまだ読んでいない間）に終えても、元の内容ではなく、選んだ項目が入る
    func testStopRightAfterNextWithSlowApp() {
        b.app.readDelay = 0.4
        b.startSequence("1", "2", "3")
        b.advance(1)
        b.sequence.pasteNext()
        b.advance(0.1)
        b.sequence.stop()
        XCTAssertFalse(b.sequence.isActive)
        b.advance(2)
        XCTAssertEqual(b.app.pasted, ["1", "2"])
        XCTAssertEqual(b.text, "元の内容")
    }

    /// 次を貼った直後に別の並びを始めても、前の項目が正しく入り、最後は初めの内容に戻る
    func testRestartRightAfterNextWithSlowApp() {
        b.app.readDelay = 0.4
        b.startSequence("古い 1", "古い 2")
        b.advance(0.2)
        b.startSequence("新しい 1", "新しい 2")
        b.advance(2)
        b.sequence.pasteNext()
        b.advance(2)
        XCTAssertEqual(b.app.pasted, ["古い 1", "新しい 1", "新しい 2"])
        XCTAssertEqual(b.text, "元の内容")
    }

    /// 次、スニペット、終えるを続けて押しても、どれも正しく入り、初めの内容に戻る
    func testStopWithSnippetWaiting() {
        b.app.readDelay = 0.4
        b.startSequence("1", "2", "3")
        b.advance(1)
        b.sequence.pasteNext()
        b.advance(0.1)
        b.pasteText("スニペット")
        b.sequence.stop()
        b.advance(3)
        XCTAssertEqual(b.app.pasted, ["1", "2", "スニペット"])
        XCTAssertEqual(b.text, "元の内容")
    }

    /// 終えた直後（まだ戻していない間）に利用者がコピーしたら、そのコピーを残す
    func testCopyRightAfterStop() {
        b.startSequence("1", "2")
        b.advance(0.2)
        b.sequence.stop()
        b.userCopies("利用者のコピー")
        b.advance(2)
        XCTAssertEqual(b.text, "利用者のコピー")
        XCTAssertEqual(b.recorded, ["利用者のコピー"])
    }

    /// スニペットを貼った直後に次を押しても、どちらも正しく入る
    func testNextRightAfterSnippetWithSlowApp() {
        b.app.readDelay = 0.4
        b.startSequence("1", "2")
        b.advance(1)
        b.pasteText("スニペット")
        b.advance(0.1)
        b.sequence.pasteNext()
        b.advance(3)
        XCTAssertEqual(b.app.pasted, ["1", "スニペット", "2"])
        XCTAssertEqual(b.text, "元の内容")
    }
}

// MARK: - 操作の組み合わせ

@MainActor
final class PasteFlowRandomTests: XCTestCase {
    /// 毎回同じ並びになる乱数
    private struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// 反応の遅いアプリで、普通の貼り付け、順番に貼る操作、キーの押しっぱなし、利用者のコピーをどう混ぜても、
    /// ⌘V を送ったときの内容が 1 回ずつ入り、クリップボードにあった内容は入らない。最後は元の内容（か、最後の利用者のコピー）に戻る
    func testAnyMixOfOperations() {
        for seed in 0..<400 {
            // 半分は利用者のコピーなし: 頼んだ普通の貼り付けが、すべて順番どおりに入ることも確かめる
            check(seed: UInt64(seed), userCopies: seed.isMultiple(of: 2))
        }
    }

    private func check(seed: UInt64, userCopies: Bool) {
        var g = Seeded(state: seed)
        let b = Bench()
        defer { b.close() }
        b.app.readDelay = [0.02, 0.2, 0.45].randomElement(using: &g)!
        var log: [String] = [], plain: [String] = [], copies: [String] = []
        for step in 0..<16 {
            switch Int.random(in: 0..<13, using: &g) {
            case 0...2:
                plain.append("普通\(step)")
                log.append("普通\(step)")
                b.pasteText("普通\(step)")
            case 3...4: log.append("始める"); b.startSequence("並び\(step)-1", "並び\(step)-2", "並び\(step)-3")
            case 5...7: log.append("次"); b.sequence.pasteNext()
            case 8: log.append("戻る"); b.sequence.back()
            case 9: log.append("終える"); b.sequence.stop()
            case 10...11: log.append("キー"); b.modifiersHeld.toggle()
            // 貼り付け先が読む前のコピーは、どのアプリの ⌘V でも同じことが起きるので除く
            default:
                guard userCopies, !b.isReading else { continue }
                copies.append("コピー\(step)")
                log.append("コピー\(step)")
                b.userCopies("コピー\(step)")
            }
            let wait = [0, 0.03, 0.1, 0.4, 0.55, 0.7, 1.5].randomElement(using: &g)!
            log.append("\(wait)秒")
            b.advance(wait)
        }
        b.modifiersHeld = false
        b.advance(20)
        b.sequence.stop()
        b.advance(1)
        let what = "seed \(seed): \(log.joined(separator: " "))"
        XCTAssertEqual(b.app.pasted, b.sent, what)
        XCTAssertFalse(b.app.pasted.contains { $0 == "元の内容" || $0.hasPrefix("コピー") }, what)
        if !userCopies { XCTAssertEqual(b.app.pasted.filter { $0.hasPrefix("普通") }, plain, what) }
        XCTAssertEqual(b.text, copies.last ?? "元の内容", what)
        XCTAssertFalse(b.isMarkedTemporary, what)
        // 0.3 秒の見張りの間に続けてコピーすると、前のものは拾えないことがある
        XCTAssertEqual(b.recorded.last, copies.last, what)
        // 待ちが解けていて、この後も貼れる
        b.pasteText("最後")
        b.advance(2)
        XCTAssertEqual(b.app.pasted.last, "最後", what)
    }
}
