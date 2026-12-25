import AppKit
import ClipPeekCore
import Combine
import Sparkle

// MARK: - アップデート（SPEC 11.7）

/// 新しい版の確認・ダウンロード・入れ替えは Sparkle が行う。ここは設定とのつなぎと、知らせ方を受け持つ。
/// 外と通信するのはここと URL のページ情報の取得だけ（SPEC 10 章）。利用者のデータは送らない
final class Updater: NSObject, ObservableObject {
    static let shared = Updater()

    /// いま確かめられるか（確かめている途中や、更新を確かめられない組み立てでは false）
    @Published private(set) var canCheck = false
    @Published private(set) var lastCheck: Date?
    /// 自動の確認で見つけて、まだ見ていない新しい版
    @Published private(set) var pendingVersion: String?
    /// 更新を確かめられる組み立てか（公開鍵のない開発用の組み立てなどでは false）
    let isAvailable = UpdateConfiguration.isUsable(
        feedURL: Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String,
        publicKey: Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String)

    private var controller: SPUStandardUpdaterController?
    private var observations: Set<AnyCancellable> = []

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }

    static var currentBuild: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
    }

    /// 設定に出す版。配布版はビルド番号が版と同じなので、版だけを出す
    static var versionLabel: String {
        currentBuild == currentVersion ? currentVersion : L("\(currentVersion)（ビルド \(currentBuild)）", "\(currentVersion) (build \(currentBuild))")
    }

    func start() {
        guard isAvailable, controller == nil else { return }
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: self)
        let updater = controller.updater
        // 始める前に設定を入れる（自動の確認をオフにしているのに、起動時に確かめないように）
        self.controller = controller
        applySettings()
        do { try updater.start() } catch {
            NSLog("ClipPeek: アップデートの確認を始められませんでした: \(error)")
            self.controller = nil
            return
        }
        updater.publisher(for: \.canCheckForUpdates).receive(on: RunLoop.main)
            .sink { [weak self] in self?.canCheck = $0 }.store(in: &observations)
        updater.publisher(for: \.lastUpdateCheckDate).receive(on: RunLoop.main)
            .sink { [weak self] in self?.lastCheck = $0 }.store(in: &observations)
        NotificationCenter.default.observeOnMain(.settingsChanged) { [weak self] _ in self?.applySettings() }
    }

    /// ClipPeek の設定を Sparkle に渡す（設定の書き出し・読み込みでも同じ値になるよう、ClipPeek の設定を元にする）
    private func applySettings() {
        guard let updater = controller?.updater else { return }
        let s = AppModel.shared.settings
        // 同じ値を入れても次の確認の予約がやり直しになるので、変わったときだけ入れる
        if updater.automaticallyChecksForUpdates != s.autoCheckUpdates { updater.automaticallyChecksForUpdates = s.autoCheckUpdates }
        if updater.updateCheckInterval != s.updateFrequency.interval { updater.updateCheckInterval = s.updateFrequency.interval }
    }

    /// 今すぐ確かめる。自動の確認で見つけた版があれば、その案内を出す
    func check() { controller?.updater.checkForUpdates() }
}

extension Updater: SPUUpdaterDelegate {
    /// シートや確認の画面が出ていると macOS が終了を止め、入れ替えが進まない。なくなるまで再起動を待ってもらう。
    /// シートはこちらで閉じる。確認の画面やファイルの選択は、利用者が答えるのを待つ
    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem, untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        Self.closeSheets()
        guard Self.isBlockingTermination else { return false }
        Timer.onMain(at: Date().addingTimeInterval(0.2)) { [weak self] in self?.relaunchWhenReady(installHandler) }
        return true
    }

    private func relaunchWhenReady(_ installHandler: @escaping () -> Void) {
        Self.closeSheets()
        // シートは閉じる動きが終わるまで残ることがあるので、その場で繰り返さず、間をおいて確かめ直す
        guard Self.isBlockingTermination else { return installHandler() }
        Timer.onMain(at: Date().addingTimeInterval(0.2)) { [weak self] in self?.relaunchWhenReady(installHandler) }
    }

    private static var isBlockingTermination: Bool {
        NSApp.modalWindow != nil || NSApp.windows.contains { $0.attachedSheet != nil }
    }

    private static func closeSheets() {
        // 確認の画面の上に出たシートには触れない
        guard NSApp.modalWindow == nil else { return }
        for window in NSApp.windows {
            guard let sheet = window.attachedSheet else { continue }
            window.endSheet(sheet)
            sheet.orderOut(nil)
        }
    }
}

extension Updater: SPUStandardUserDriverDelegate {
    var supportsGentleScheduledUpdateReminders: Bool { true }

    /// 自動の確認で見つけたときは、作業中の手前の操作を奪わないよう、案内の画面を出さずに小さく知らせる
    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool {
        false
    }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        guard !handleShowingUpdate else { return }
        let version = update.displayVersionString
        pendingVersion = version
        HUD.shared.show(L("新しい ClipPeek（\(version)）があります。いまの版は \(Self.currentVersion) です", "A new version of ClipPeek (\(version)) is available. You have \(Self.currentVersion)."),
                        actionTitle: L("内容を見る", "View Update"), duration: 10) { [weak self] in self?.check() }
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) { pendingVersion = nil }

    func standardUserDriverWillFinishUpdateSession() { pendingVersion = nil }
}
