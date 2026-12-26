import AppKit
import Carbon.HIToolbox
import UserNotifications
import ClipPeekCore
import ServiceManagement
import SwiftUI

/// 許可の状態（SPEC 13.1）
enum Permissions {
    static var pasteboardBehavior: String {
        if #available(macOS 15.4, *) {
            switch NSPasteboard.general.accessBehavior {
            case .alwaysAllow: return L("常に許可", "Always allow")
            case .alwaysDeny: return L("常に拒否", "Always deny")
            case .ask: return L("毎回確認", "Ask each time")
            default: return L("未設定（初めて読むときに確認が出ます）", "Not set (you'll be asked the first time)")
            }
        }
        return L("許可は不要", "Not required")
    }

    static var pasteboardAlwaysAllowed: Bool {
        if #available(macOS 15.4, *) { return NSPasteboard.general.accessBehavior == .alwaysAllow }
        return true
    }

    /// 自動の貼り付けに使う許可の、システム設定での表示名。
    /// macOS 27 で「アクセシビリティ」から「デバイスの制御とデータへのアクセス」に変わった
    static var accessibilityName: String {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
            ? L("デバイスの制御とデータへのアクセス", "Device Control & Data Access") : L("アクセシビリティ", "Accessibility")
    }

    static func openAccessibilitySettings() {
        AX.promptForTrust()
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    /// スクリーンショットに使う許可の、システム設定での表示名。macOS 15 で名前が変わった
    static var screenCaptureName: String {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 15 ? L("画面収録とシステムオーディオ録音", "Screen & System Audio Recording") : L("画面収録", "Screen Recording")
    }

    static var screenCaptureAllowed: Bool { CGPreflightScreenCaptureAccess() }

    static func openScreenCaptureSettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
    }

    static func openKeyboardShortcutSettings() {
        open("x-apple.systempreferences:com.apple.Keyboard-Settings.extension")
    }

    static func openNotificationSettings() {
        open("x-apple.systempreferences:com.apple.Notifications-Settings.extension")
    }

    static func openFilesAndFoldersSettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")
    }

    /// 通知の許可の状態（求めるのは初めて知らせるときなので、ここでは確かめるだけ。SPEC 13.1）
    static func notificationStatus(_ done: @escaping @MainActor (String) -> Void) {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return done(L("使えません（.app として動かしていません）", "Unavailable (not running as an .app)")) }
        UNUserNotificationCenter.current().getNotificationSettings { s in
            let text: String
            switch s.authorizationStatus {
            case .authorized, .provisional, .ephemeral: text = L("許可済み", "Allowed")
            case .denied: text = L("未許可", "Not allowed")
            case .notDetermined: text = L("まだ求めていません", "Not requested yet")
            @unknown default: text = L("不明", "Unknown")
            }
            DispatchQueue.main.async { done(text) }
        }
    }

    static func openPasteboardSettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Pasteboard")
    }

    private static func open(_ s: String) {
        if let u = URL(string: s) { NSWorkspace.shared.open(u) }
    }
}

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

    func showSettings() {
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
        present(settingsWindow!)
    }

    /// 設定の窓を開き、指定したペインを出す
    func showSettings(pane: SettingsPane) {
        showSettings()
        guard let tabs = settingsWindow?.contentViewController as? SettingsTabController,
              let i = SettingsPane.allCases.firstIndex(of: pane) else { return }
        tabs.selectedTabViewItemIndex = i
    }

    func showSnippets() {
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
        present(snippetsWindow!)
    }

    private func present(_ w: NSWindow) {
        PanelController.shared.close()
        NSApp.activate(ignoringOtherApps: true)
        if !w.isVisible { w.center() }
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

enum LoginItem {
    static func set(_ on: Bool) {
        do {
            if on {
                if SMAppService.mainApp.status != .enabled { try SMAppService.mainApp.register() }
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            NSLog("ClipPeek: ログイン項目の設定に失敗 \(error)")
        }
    }
}

extension NSScreen {
    /// ポインタのある画面。見つからなければ主画面
    static var underMouse: NSScreen? {
        let mouse = NSEvent.mouseLocation
        return screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? main ?? screens.first
    }
}
