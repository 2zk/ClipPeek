import AppKit
import ClipPeekCore
import UserNotifications

// MARK: - macOS の通知（SPEC 4.1、13.1）


/// メニューバーアイコンを隠しているときに、アイコンで知らせていたこと（記録しなかったこと）を通知で知らせる。
/// 通知が許可されていないときは、次にパネルを開いたときの上部の表示だけで知らせる（パネル側で行う）
final class Notifier {
    static let shared = Notifier()
    /// 続けて記録しなかったときに通知を重ねない
    private let quietInterval: TimeInterval = 60
    private var lastPosted: Date?
    private var pending: [PrivacyFilter.Reason] = []
    private var flushWork: DispatchWorkItem?

    /// 通知は .app として動いているときだけ使える（swift run などでは使わない）
    private var available: Bool { Bundle.main.bundleURL.pathExtension == "app" }
    private let presenter = Presenter()

    /// ClipPeek の窓を使っている間も、通知を出す
    private final class Presenter: NSObject, UNUserNotificationCenterDelegate {
        func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
            completionHandler([.banner, .list])
        }
    }

    func noteSkipped(_ reason: PrivacyFilter.Reason) {
        let s = AppModel.shared.settings
        guard available, !s.showMenuBarIcon, reason != .paused else { return }
        if reason == .pattern, !s.notifyPatternExclusion { return }
        pending.append(reason)
        // 少し待ってまとめる。直前に知らせたばかりなら、静かな間隔が過ぎてから 1 回だけ知らせる
        let wait = lastPosted.map { max(1, quietInterval - Date().timeIntervalSince($0)) } ?? 1
        guard flushWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in self?.flush() }
        flushWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
    }

    private func flush() {
        flushWork = nil
        let reasons = pending
        pending.removeAll()
        guard !reasons.isEmpty else { return }
        lastPosted = Date()
        let kinds = Array(Set(reasons.map(\.rawValue))).sorted().map(T).joined(separator: L("、", ", "))
        let body = reasons.count == 1 ? L("理由: \(kinds)", "Reason: \(kinds)") : L("\(reasons.count) 件（\(kinds)）", "\(reasons.count) items (\(kinds))")
        post(title: L("記録しませんでした", "Not recorded"), body: body)
    }

    private func post(title: String, body: String) {
        let center = UNUserNotificationCenter.current()
        if center.delegate == nil { center.delegate = presenter }
        // どのスレッドで返るかは決まっていないので、ここから先はこのクラスの状態に触れない
        center.getNotificationSettings { settings in
            switch settings.authorizationStatus {
            case .notDetermined:
                // 初めて知らせるときに許可を求める（SPEC 13.1）
                UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { granted, _ in
                    if granted { Self.deliver(title: title, body: body) }
                }
            case .authorized, .provisional:
                Self.deliver(title: title, body: body)
            default:
                break
            }
        }
    }

    nonisolated private static func deliver(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.threadIdentifier = "skipped"
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}
