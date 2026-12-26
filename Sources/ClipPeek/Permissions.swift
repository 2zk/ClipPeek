import AppKit
import ClipPeekCore
import ServiceManagement
import UserNotifications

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
