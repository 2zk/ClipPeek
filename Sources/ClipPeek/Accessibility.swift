import AppKit
import ApplicationServices
import Carbon.HIToolbox

// MARK: - アクセシビリティ（ウィンドウ名、貼り付け）

enum AX {
    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// アクセシビリティの問い合わせを待つ長さを短くする（既定は約 6 秒）。起動時に 1 回呼ぶ。
    /// 応答しないアプリが 1 つあると、貼り付け先のメニューを出すまでなどに何秒も止まってしまうため
    static func limitMessagingTimeout() {
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1.0)
    }

    static func promptForTrust() {
        let opts = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
    }

    static func focusedWindow(pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        var value: CFTypeRef?
        for name in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            // 相手のアプリが返す値なので、型を確かめてから使う
            if AXUIElementCopyAttributeValue(app, name as CFString, &value) == .success, let v = value,
               CFGetTypeID(v) == AXUIElementGetTypeID() {
                return (v as! AXUIElement)
            }
        }
        return nil
    }

    static func windows(pid: pid_t) -> [AXUIElement] {
        let app = AXUIElementCreateApplication(pid)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let arr = value as? [AXUIElement] else { return [] }
        return arr
    }

    static func title(_ window: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &value) == .success else { return nil }
        let s = value as? String
        return (s?.isEmpty ?? true) ? nil : s
    }

    /// ウィンドウがまだあるか
    static func isAlive(_ window: AXUIElement) -> Bool {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(window, kAXRoleAttribute as CFString, &value)
        return err == .success
    }

    static func raise(_ window: AXUIElement) {
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
    }

    /// ⌘V を送る
    static func sendCommandV() {
        let src = CGEventSource(stateID: .combinedSessionState)
        let vKey = CGKeyCode(kVK_ANSI_V)
        let down = CGEvent(keyboardEventSource: src, virtualKey: vKey, keyDown: true)
        down?.flags = .maskCommand
        let up = CGEvent(keyboardEventSource: src, virtualKey: vKey, keyDown: false)
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }

    /// ← を count 回送る（スニペットの {{cursor}} の位置へ戻す。SPEC 7.3）
    static func sendLeftArrows(_ count: Int) {
        let src = CGEventSource(stateID: .combinedSessionState)
        for _ in 0..<min(count, 5_000) {
            CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_LeftArrow), keyDown: true)?.post(tap: .cghidEventTap)
            CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_LeftArrow), keyDown: false)?.post(tap: .cghidEventTap)
        }
    }
}

/// 貼り付け先（SPEC 3 章「貼り付け先」）
struct PasteTarget {
    let app: NSRunningApplication
    var window: AXUIElement?
    var windowTitle: String?

    static func capture(_ app: NSRunningApplication) -> PasteTarget {
        var t = PasteTarget(app: app)
        if AX.isTrusted, let w = AX.focusedWindow(pid: app.processIdentifier) {
            t.window = w
            t.windowTitle = AX.title(w)
        }
        return t
    }

    var appName: String { app.localizedName ?? app.bundleIdentifier ?? "?" }

    var displayName: String {
        if let windowTitle, windowTitle != appName { return "\(appName) — \(windowTitle)" }
        return appName
    }

    func isSameWindow(as other: PasteTarget) -> Bool {
        guard app.processIdentifier == other.app.processIdentifier else { return false }
        if let a = window, let b = other.window { return CFEqual(a, b) }
        return windowTitle == other.windowTitle
    }
}

/// 最後に手前にあった ClipPeek 以外のアプリを覚えておく
final class FocusTracker {
    static let shared = FocusTracker()
    private(set) var lastExternalApp: NSRunningApplication?
    /// 最後に操作していたのが ClipPeek のエディタか（固定ウィンドウで選んだものを、エディタに入れるため。SPEC 4.3）。
    /// エディタは ClipPeek を手前のアプリにしないので、ほかのアプリのクリックや切り替えで外す
    private(set) var editorHadFocus = false {
        didSet {
            if editorHadFocus != oldValue { NotificationCenter.default.post(name: .editorFocusChanged, object: nil) }
        }
    }
    private var mouseMonitor: Any?

    func noteEditorFocus() { editorHadFocus = true }
    func clearEditorFocus() { editorHadFocus = false }
    /// 少し前まで手前にあったアプリ（コピーの直後に切り替えても、どこでコピーしたかを確かめるため）
    private var front: String?
    private var recentlyLeft: [(date: Date, bundleID: String)] = []

    func start() {
        // ほかのアプリの窓をクリックしたら、エディタからは離れたとみなす
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.editorHadFocus = false
        }
        lastExternalApp = currentExternalFrontmost()
        front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        NSWorkspace.shared.notificationCenter.observeOnMain(NSWorkspace.didActivateApplicationNotification) { [weak self] note in
            guard let self, let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            if let front = self.front {
                self.recentlyLeft.append((Date(), front))
                self.recentlyLeft.removeAll { Date().timeIntervalSince($0.date) > 5 }
            }
            self.front = app.bundleIdentifier
            if app.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                self.lastExternalApp = app
                self.editorHadFocus = false
            }
        }
    }

    /// 今と、ここ数秒の間に手前にあったアプリ
    func recentBundleIDs(within seconds: TimeInterval) -> Set<String> {
        var ids = Set(recentlyLeft.filter { Date().timeIntervalSince($0.date) <= seconds }.map(\.bundleID))
        if let f = NSWorkspace.shared.frontmostApplication?.bundleIdentifier { ids.insert(f) }
        return ids
    }

    func currentExternalFrontmost() -> NSRunningApplication? {
        if let f = NSWorkspace.shared.frontmostApplication, f.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            return f
        }
        return lastExternalApp
    }
}
