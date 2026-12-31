import AppKit
import Carbon.HIToolbox
import ClipPeekCore
import QuickLookUI

/// キー入力を受けるが、ClipPeek を手前のアプリにしないパネル。
/// 貼り付け先のアプリを手前に残したまま操作できる。
final class KeyPanel: NSPanel {
    /// true を返したキーはパネルの操作として使い、検索欄には渡さない
    var keyHandler: ((NSEvent) -> Bool)?

    /// キーを受けてよいか。フォルダ常時表示の小窓は、クリックしたときなど、操作に使う間だけ true にする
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
    /// ⌘W は「ファイル」メニューの「閉じる」が先に受け取り、固定まで外してしまうので、固定したまま隠す（SPEC 4.3）ために先に受ける。
    /// ⌘Z も「編集」メニューの「取り消す」が先に受け取り、後からゴミ箱に入れたファイルより先に検索欄の文字を戻してしまうので、
    /// 行った順に取り消す（SPEC 5.9）ために先に受ける。
    /// パネルで使わないとき（検索欄に文字があるときなど）は、そのままメニューに渡る。
    /// ほかの窓で使われなかったキーが回ってきても、固定ウィンドウなどが動かないよう、キーを受けている窓だけで使う
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if isKeyWindow, takesBeforeMenu(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    /// 「編集」メニューなどより先に、パネルの操作として使ったか
    func takesBeforeMenu(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let code = Int(event.keyCode)
        let takesFirst = (mods == .control && [kVK_Return, kVK_ANSI_KeypadEnter].contains(code)) || (mods == .command && [kVK_ANSI_A, kVK_ANSI_W, kVK_ANSI_Z].contains(code))
        guard event.type == .keyDown, takesFirst, !isComposingText, let h = keyHandler else { return false }
        return h(event)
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

/// Quick Look の窓はアプリに 1 つしかなく、パネルと小窓で分け合う。
/// どちらが出したものかと、窓そのものに付ける見た目・置き場所を、ここでまとめて扱う（SPEC 6.4）
enum QuickLookOwnership {
    static weak var owner: AnyObject?

    /// owner が出した Quick Look が見えているか
    static func isVisible(for owner: AnyObject) -> Bool {
        self.owner === owner && QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible
    }

    /// 枠の色を付ける前の見た目。色を付けない設定のときに戻す
    private static var originalLook: (titlebarTransparent: Bool, background: NSColor)?

    /// 枠の色。FloatPeek と同じく、窓の背景に色を付けてタイトルバーを透かし、画像の周りを色の枠にする。
    /// 初めて色を付ける前の見た目を覚えておき、色を付けないときはそれに戻す。一度も色を付けていなければ触らない
    static func applyFrameColor(_ ql: QLPreviewPanel) {
        let s = AppModel.shared.settings
        if s.quickLookFrameColored {
            if originalLook == nil { originalLook = (ql.titlebarAppearsTransparent, ql.backgroundColor) }
            ql.titlebarAppearsTransparent = true
            ql.backgroundColor = NSColor(rgba: s.quickLookFrameColor)
        } else if let originalLook {
            ql.titlebarAppearsTransparent = originalLook.titlebarTransparent
            ql.backgroundColor = originalLook.background
        }
    }

    /// 設定が変わったとき、開いている Quick Look にもすぐ反映する（パネルと小窓のどちらが出したものでも）
    static func settingsChanged() {
        if let owner, isVisible(for: owner) { applyFrameColor(QLPreviewPanel.shared()) }
    }

    /// Quick Look が window に重なっていたら、画面の空いている側（左右、足りなければ上下）へずらす。
    /// 入りきらないときは、縦横の比を保ったまま縮める。どこにも置けないときはそのままにする
    static func keep(beside window: NSWindow) {
        guard let ql = QLPreviewPanel.shared(), !ql.styleMask.contains(.fullScreen), ql.frame.intersects(window.frame),
              let screen = window.screen ?? NSScreen.main,
              let frame = QuickLookPlacement.frame(for: ql.frame.size, beside: window.frame, in: screen.visibleFrame),
              frame != ql.frame else { return }
        ql.setFrame(frame, display: true, animate: false)
    }

    /// 出している複数のファイルの中で、前後のものを見る（端まで行ったら反対の端へ）
    static func step(_ delta: Int, count: Int) {
        guard count > 1, let ql = QLPreviewPanel.shared() else { return }
        ql.currentPreviewItemIndex = ((ql.currentPreviewItemIndex + delta) % count + count) % count
    }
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
