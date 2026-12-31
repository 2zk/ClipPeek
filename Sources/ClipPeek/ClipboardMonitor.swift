import AppKit
import ClipPeekCore

/// クリップボードの変化を見張る。ClipPeek 自身が入れた内容は記録しない。
final class ClipboardMonitor {
    static let shared: ClipboardMonitor = {
        #if DEBUG
        TestRun.forbid("ClipboardMonitor.shared")
        #endif
        return ClipboardMonitor()
    }()
    private var timer: Timer?
    /// ClipPeek の書き込みと利用者のコピーの見分けは、ClipPeekCore の ClipboardWatch が受け持つ
    let watch = ClipboardWatch(pasteboard: .general)

    private init() {
        watch.onChange = { ImageConverter.clipboardChanged($0) }
        watch.onOwnContent = { AppModel.shared.clipboardMovedOn() }
        // 利用者が別のものをコピーしたら、順番に貼るのを終える
        watch.onUserCopy = { _ in SequencePaster.shared.flow.userCopied() }
        watch.capture = { [weak self] change, waited in
            guard let self, self.canRead else { return true }
            return AppModel.shared.capture(from: .general, changeCount: change, waited: waited)
        }
        watch.onCleared = { AppModel.shared.clipboardCleared(waited: $0) }
    }

    func start() {
        watch.skipCurrent()
        // 省電力のため、少しのずれは許す
        timer = .onMain(every: 0.3, tolerance: 0.05) { [weak self] in self?.watch.poll() }
    }

    var canRead: Bool {
        if #available(macOS 15.4, *) {
            return NSPasteboard.general.accessBehavior != .alwaysDeny
        }
        return true
    }

    /// まだ拾っていないコピーがあれば、いま拾う
    func pollNow() { watch.poll() }

    /// ClipPeek がクリップボードに書く。この変化は記録しない（ClipboardWatch.write）
    @discardableResult
    func writeOwn(_ body: (NSPasteboard) -> Void) -> Int { watch.write(body) }

    /// 文字だけを書く（中身を入れ替える）。書いたときの changeCount を返す
    @discardableResult
    func writeOwnText(_ text: String) -> Int {
        writeOwn { pb in
            pb.clearContents()
            pb.setString(text, forType: .string)
        }
    }

    /// PNG の画像を書く（中身を入れ替える）。書いたときの changeCount を返す
    @discardableResult
    func writeOwnImage(_ png: Data) -> Int {
        writeOwn { pb in
            pb.clearContents()
            ItemWriter.writeImage(png, to: pb)
        }
    }
}
