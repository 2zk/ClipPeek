import AppKit
import Carbon.HIToolbox
import ClipPeekCore
import SwiftUI

/// 設定の窓のツールバー。選んだペインを窓の題にし、次に開くときのために覚える
final class SettingsTabController: NSTabViewController {
    /// 幅は変えない。高さは利用者が変えられ、次に開くときのために覚える
    static let width: CGFloat = 640
    static let defaultHeight: CGFloat = 580
    static let minHeight: CGFloat = 420

    static var savedContentSize: NSSize {
        let h = UserDefaults.standard.double(forKey: DefaultsKey.settingsContentHeight)
        return NSSize(width: width, height: h >= minHeight ? h : defaultHeight)
    }

    /// ⌃Tab / ⌃⇧Tab で次 / 前のペイン、⌃1〜⌃8 で直接選ぶ（パネルのタブと同じ操作）。
    /// ペインのツールバーは Tab の移動先に入らないため、キーボードだけでも切り替えられるようにする
    func handleKey(_ e: NSEvent) -> Bool {
        let mods = e.modifierFlags.intersection([.command, .control, .option, .shift])
        let n = tabViewItems.count
        guard n > 0 else { return false }
        if e.keyCode == UInt16(kVK_Tab), mods == .control || mods == [.control, .shift] {
            let delta = mods.contains(.shift) ? -1 : 1
            selectedTabViewItemIndex = (selectedTabViewItemIndex + delta + n) % n
            return true
        }
        if mods == .control, let k = e.charactersIgnoringModifiers.flatMap({ Int($0) }), (1...n).contains(k) {
            selectedTabViewItemIndex = k - 1
            return true
        }
        return false
    }

    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        guard let id = tabViewItem?.identifier as? String, let pane = SettingsPane(rawValue: id) else { return }
        view.window?.title = pane.title
        // 組み立ての途中で選ばれたものは覚えない（利用者が選んだものだけ）
        if view.window?.isVisible == true { UserDefaults.standard.set(id, forKey: DefaultsKey.settingsLastPane) }
    }
}

/// 設定の窓。ペインを切り替えるキーを、文字の欄などより先に受け取る
final class SettingsWindow: NSWindow {
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, let tabs = contentViewController as? SettingsTabController, tabs.handleKey(event) { return }
        super.sendEvent(event)
    }
}

/// 設定とスニペット編集の通常のウィンドウ
final class WindowManager: NSObject, NSWindowDelegate {
    static let shared = WindowManager()
    private var settingsWindow: NSWindow?
    private var snippetsWindow: NSWindow?

    /// anchor は、パネルから開いたときのパネルの枠（その画面に開く）
    func showSettings(from anchor: CGRect? = nil) {
        if settingsWindow == nil {
            // macOS の設定の窓と同じく、ツールバーでペインを切り替える。窓の題はペインの名前にする
            // 前回見ていたペイン。ペインを並べると先頭が選ばれて上書きされるので、その前に読む
            let last = UserDefaults.standard.string(forKey: DefaultsKey.settingsLastPane).flatMap(SettingsPane.init(rawValue:)) ?? .general
            let tabs = SettingsTabController()
            tabs.tabStyle = .toolbar
            // 開くときは前回のペインをそのまま出す（切り替えの動きは、開いた後に利用者が選んだときだけ）
            tabs.transitionOptions = []
            // どのペインも同じ編集中の設定を見る（ペインごとに古い写しで上書きしない）
            let vm = SettingsViewModel()
            for (i, pane) in SettingsPane.allCases.enumerated() {
                let host = SettingsPaneController(rootView: SettingsView(model: vm, pane: pane))
                // ペインの望む大きさは決めない。決めると、その大きさに縛られて窓の高さを変えられず、
                // 切り替えのたびに窓がその大きさに戻る。窓の大きさは下の setContentSize と利用者が決める
                host.title = pane.title
                let item = NSTabViewItem(viewController: host)
                item.identifier = pane.rawValue
                item.label = pane.title
                item.image = NSImage(systemSymbolName: pane.symbol, accessibilityDescription: pane.title)
                item.toolTip = "⌃\(i + 1)"
                tabs.addTabViewItem(item)
            }
            let w = SettingsWindow(contentViewController: tabs)
            // 設定の窓は、しまうボタンを使わない。項目が多いペインを見渡せるよう、高さだけ変えられる
            w.styleMask = [.titled, .closable, .resizable]
            w.toolbarStyle = .preference
            w.contentMinSize = NSSize(width: SettingsTabController.width, height: SettingsTabController.minHeight)
            w.contentMaxSize = NSSize(width: SettingsTabController.width, height: 10_000)
            w.setContentSize(SettingsTabController.savedContentSize)
            w.isReleasedWhenClosed = false
            w.delegate = self
            settingsWindow = w
            // 前回見ていたペインから開く
            tabs.selectedTabViewItemIndex = SettingsPane.allCases.firstIndex(of: last) ?? 0
            w.title = last.title
            // 「視差効果を減らす」のときは動かさない
            tabs.transitionOptions = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? [] : [.crossfade, .allowUserInteraction]
        }
        present(settingsWindow!, from: anchor)
    }

    /// 設定の窓を開き、指定したペインを出す
    func showSettings(pane: SettingsPane, from anchor: CGRect? = nil) {
        showSettings(from: anchor)
        guard let tabs = settingsWindow?.contentViewController as? SettingsTabController,
              let i = SettingsPane.allCases.firstIndex(of: pane) else { return }
        tabs.selectedTabViewItemIndex = i
    }

    func showSnippets(from anchor: CGRect? = nil) {
        if snippetsWindow == nil {
            let host = NSHostingController(rootView: SnippetEditorView(model: SnippetEditorModel()))
            // 選んだものによって中身の高さが変わっても、窓の大きさは変えない。
            // 最小の大きさだけは SnippetEditorView の frame から決める。
            // [] にすると、窓を出したときに contentMinSize が 0 に戻され、使えない大きさまで縮められてしまう
            host.sizingOptions = [.minSize]
            let w = NSWindow(contentViewController: host)
            w.title = L("スニペットの編集", "Edit Snippets")
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            w.setContentSize(NSSize(width: 720, height: 480))
            w.isReleasedWhenClosed = false
            w.delegate = self
            snippetsWindow = w
        }
        present(snippetsWindow!, from: anchor)
    }

    private func present(_ w: NSWindow, from anchor: CGRect?) {
        PanelController.shared.closeUnlessFixed()
        NSApp.activate(ignoringOtherApps: true)
        if !w.isVisible {
            if let area = anchor.flatMap({ WindowPlacement.screen(containing: $0, in: NSScreen.screens.map(\.visibleFrame)) }) {
                // center() は開いた元の画面を選べないので、同じように中央の少し上へ自分で置く
                w.setFrameOrigin(WindowPlacement.centered(w.frame.size, in: area, lift: max(0, area.height - w.frame.height) / 6).origin)
            } else {
                w.center()
            }
        }
        WindowFrameBorder.install(on: w)
        w.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        if (notification.object as? NSWindow) === snippetsWindow { AppModel.shared.saveSnippets() }
        if (notification.object as? NSWindow) === settingsWindow { saveSettingsHeight() }
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        if (notification.object as? NSWindow) === settingsWindow { saveSettingsHeight() }
    }

    /// 設定の窓の高さを、次に開くときのために覚える
    private func saveSettingsHeight() {
        guard let tabs = settingsWindow?.contentViewController as? SettingsTabController else { return }
        let h = tabs.view.frame.height
        if h >= SettingsTabController.minHeight { UserDefaults.standard.set(Double(h), forKey: DefaultsKey.settingsContentHeight) }
    }
}

extension NSScreen {
    /// ポインタのある画面。見つからなければ主画面
    static var underMouse: NSScreen? {
        let mouse = NSEvent.mouseLocation
        return screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? main ?? screens.first
    }

    /// 開いた元の窓（anchor）のある画面の、使える範囲。なければポインタのある画面
    static func visibleFrame(near anchor: CGRect?) -> CGRect? {
        WindowPlacement.screen(anchor: anchor, visibleFrames: screens.map(\.visibleFrame), fallback: underMouse?.visibleFrame)
    }
}

extension NSWindow {
    /// area の中央に置く。中身に要る幅や高さが size より大きいと、表示するときに窓が右と下にだけ広がるので、
    /// 先に配置を済ませ、広がった後の大きさで中央に合わせる
    func center(size: CGSize, in area: CGRect) {
        setFrame(WindowPlacement.centered(size, in: area), display: false)
        layoutIfNeeded()
        setFrame(WindowPlacement.centered(frame.size, in: area), display: false)
    }
}
