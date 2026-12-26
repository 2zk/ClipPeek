import AppKit
import Carbon.HIToolbox
import ClipPeekCore
import QuickLookUI

/// キー入力を受けるが、ClipPeek を手前のアプリにしないパネル。
/// 貼り付け先のアプリを手前に残したまま操作できる。
final class KeyPanel: NSPanel {
    /// true を返したキーはパネルの操作として使い、検索欄には渡さない
    var keyHandler: ((NSEvent) -> Bool)?

    /// キーを受けてよいか。フォルダ常時表示の小窓は、クリックされたときだけ true にする
    /// （出し続けるので、ほかの窓を閉じたときに macOS が次のキーの窓として選ばないように）
    var acceptsKey = true
    override var canBecomeKey: Bool { acceptsKey && !Self.yieldingKey }

    /// 窓を隠してキーを作業中のアプリに返している間か。
    /// macOS は隠した窓の代わりに、ClipPeek のほかの窓（固定ウィンドウなど）へキーを渡そうとするので、その間は受けない
    private static var yieldingKey = false

    /// 隠して、キーを作業中のアプリに返す
    func orderOutYieldingKey() {
        Self.yieldingKey = true
        defer { Self.yieldingKey = false }
        orderOut(nil)
    }
    override var canBecomeMain: Bool { false }

    /// 日本語入力の変換中か。変換中はどのキーも日本語入力の操作に使う（SPEC 4.2、12.2）。
    var isComposingText: Bool {
        (firstResponder as? NSTextView)?.hasMarkedText() ?? false
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, !isComposingText, let h = keyHandler, h(event) { return }
        super.sendEvent(event)
    }

    /// ⌃Return は、検索欄の文字入力の部品が「選んだところのメニュー」として先に受け取ってしまう。
    /// パネルの右クリックメニュー（SPEC 5.9）に使うため、先にパネルで受ける
    /// ⌘A も「編集」メニューの「すべてを選択」が先に受け取るので、フォルダタブの全選択（SPEC 6.4）のために先に受ける。
    /// パネルで使わないとき（検索欄に文字があるときなど）は、そのままメニューに渡る
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let code = Int(event.keyCode)
        let takesFirst = (mods == .control && [kVK_Return, kVK_ANSI_KeypadEnter].contains(code)) || (mods == .command && code == kVK_ANSI_A)
        if event.type == .keyDown, takesFirst,
           !isComposingText, let h = keyHandler, h(event) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    // MARK: Quick Look（SPEC 6.4）。パネルが操作中のウインドウのあいだ、Quick Look の中身を受け持つ

    var quickLookSource: QuickLookSource?
    /// Quick Look が閉じた（閉じるボタンなど、どの閉じ方でも呼ばれる）
    var onQuickLookEnded: (() -> Void)?

    // 継承元の宣言にスレッドの指定がないだけで、Quick Look はメインスレッドで呼ぶ
    nonisolated override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        MainActor.assumeIsolated { quickLookSource != nil }
    }

    nonisolated override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel?.dataSource = quickLookSource
            panel?.delegate = quickLookSource
        }
    }

    nonisolated override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel?.dataSource = nil
            panel?.delegate = nil
            onQuickLookEnded?()
        }
    }
}

/// Quick Look の窓はアプリに 1 つしかないので、パネルと小窓のどちらが出したものかを覚えておく
enum QuickLookOwnership {
    static weak var owner: AnyObject?
}

/// Quick Look に見せるファイル
final class QuickLookSource: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    var urls: [URL] = []
    /// Quick Look の窓がキーを持っているときに、↑↓・Space・Esc などをパネルの操作に回す
    var onKey: ((NSEvent) -> Bool)?

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { urls.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        urls.indices.contains(index) ? urls[index] as NSURL : nil
    }

    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard let event, event.type == .keyDown else { return false }
        return onKey?(event) ?? false
    }

}
