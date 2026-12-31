import Foundation

/// 設定の書き出し・読み込み（SPEC 11 章。Mac を移るときに使う）
public enum SettingsTransfer {
    public static let formatID = "io.github.2zk.ClipPeek.settings"
    public static let formatVersion = 1

    private struct Envelope: Codable {
        var format: String
        var version: Int
        var exportedAt: Date
        var settings: AppSettings
    }

    public enum ImportError: Error, Equatable {
        /// ClipPeek の設定ファイルではない
        case notSettingsFile
        /// これより新しい ClipPeek で書き出したもの
        case newerVersion(Int)
    }

    /// この Mac だけの状態（ウインドウの位置、最後のタブ、初回の案内を済ませたかなど）は書き出さない
    public static func export(_ settings: AppSettings, now: Date = Date()) throws -> Data {
        var s = settings
        let blank = AppSettings()
        s.lastTab = blank.lastTab
        s.lastPanelFrame = nil
        s.editorFrame = nil
        s.didOnboard = blank.didOnboard
        s.lastPeriodicClear = nil
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        return try enc.encode(Envelope(format: formatID, version: formatVersion, exportedAt: now, settings: s))
    }

    /// 読み込むと、記録や送り先がゆるくなる設定（確かめる画面で知らせる）
    public enum PrivacyChange: Equatable, Sendable {
        case sensitivePatternsOff
        case concealedRecorded
        case transientRecorded
        case universalClipboardRecorded
        case excludedAppsRemoved(Int)
        case customPatternsChanged
        case clearedContentKept
        case linkPreviewAutomatic
        case snippetSyncFolder(String?)
    }

    public static func privacyChanges(from current: AppSettings, to new: AppSettings) -> [PrivacyChange] {
        var out: [PrivacyChange] = []
        if current.excludeSensitivePatterns, !new.excludeSensitivePatterns { out.append(.sensitivePatternsOff) }
        if current.skipConcealed, !new.skipConcealed { out.append(.concealedRecorded) }
        if current.skipTransient, !new.skipTransient { out.append(.transientRecorded) }
        if !current.recordUniversalClipboard, new.recordUniversalClipboard { out.append(.universalClipboardRecorded) }
        let removed = Set(current.excludedBundleIDs).subtracting(new.excludedBundleIDs).count
        if removed > 0 { out.append(.excludedAppsRemoved(removed)) }
        if current.customSensitivePatterns != new.customSensitivePatterns { out.append(.customPatternsChanged) }
        if current.removeClearedContent, !new.removeClearedContent { out.append(.clearedContentKept) }
        if current.linkPreview != .automatic, new.linkPreview == .automatic { out.append(.linkPreviewAutomatic) }
        if current.snippetSyncFolder != new.snippetSyncFolder { out.append(.snippetSyncFolder(new.snippetSyncFolder)) }
        return out
    }

    /// 読み込むと、履歴が消えやすくなる設定（確かめる画面で知らせる）
    public enum HistoryChange: Equatable, Sendable {
        /// 件数か保存期間の上限が、今より小さくなる
        case limitsReduced
        case clearOnQuit
        case periodicClear(PeriodicClear)
    }

    public static func historyChanges(from current: AppSettings, to new: AppSettings) -> [HistoryChange] {
        var out: [HistoryChange] = []
        // nil は無制限
        func reduced(_ a: Int?, _ b: Int?) -> Bool { (b ?? .max) < (a ?? .max) }
        if ClipKind.allCases.contains(where: {
            reduced(current.limits.maxCount(for: $0), new.limits.maxCount(for: $0))
                || reduced(current.limits.maxAgeDays(for: $0), new.limits.maxAgeDays(for: $0))
        }) { out.append(.limitsReduced) }
        if !current.clearOnQuit, new.clearOnQuit { out.append(.clearOnQuit) }
        if new.periodicClear != .off, new.periodicClear != current.periodicClear { out.append(.periodicClear(new.periodicClear)) }
        return out
    }

    /// 読み込んだ設定に、この Mac だけの状態を引き継いで返す
    public static func importing(_ data: Data, keepingStateOf current: AppSettings) throws -> AppSettings {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        guard let env = try? dec.decode(Envelope.self, from: data), env.format == formatID else {
            throw ImportError.notSettingsFile
        }
        guard env.version <= formatVersion else { throw ImportError.newerVersion(env.version) }
        var s = env.settings.clamped()
        s.lastTab = current.lastTab
        s.lastPanelFrame = current.lastPanelFrame
        s.editorFrame = current.editorFrame
        s.didOnboard = current.didOnboard
        // 読み込んだ時点を起点にする（古い起点のまま、読み込んだ直後に履歴を消さないため）
        s.lastPeriodicClear = Date()
        return s
    }
}

extension AppSettings {
    /// 保存した設定を読めなかったときに使う設定。既定値のうち、履歴の上限だけは無制限にする
    /// （無制限や大きな上限にしていた人の履歴を、既定の上限で消さないように）
    public static var afterUnreadable: AppSettings {
        var s = AppSettings()
        s.limits = .unlimited
        return s
    }

    /// 数の設定を、設定画面で選べる範囲に収める。読み込んだファイルの値が極端でも、
    /// 履歴をすべて消したり、貼り付けが止まったりしないように
    public func clamped() -> AppSettings {
        var s = self
        func clamp<T: Comparable>(_ v: T, _ r: ClosedRange<T>) -> T { min(max(v, r.lowerBound), r.upperBound) }
        // 件数・日数の上限: 0 以下は「無制限」（設定画面と同じ扱い）
        func limit(_ v: Int?) -> Int? { v.flatMap { $0 > 0 ? min($0, 1_000_000) : nil } }
        s.restoreDelay = clamp(s.restoreDelay.isFinite ? s.restoreDelay : 0.5, 0.2...3)
        s.limits = HistoryLimits(maxTextCount: limit(s.limits.maxTextCount), textMaxAgeDays: limit(s.limits.textMaxAgeDays),
                                 maxImageCount: limit(s.limits.maxImageCount), imageMaxAgeDays: limit(s.limits.imageMaxAgeDays),
                                 maxFileCount: limit(s.limits.maxFileCount), fileMaxAgeDays: limit(s.limits.fileMaxAgeDays))
        s.maxTextLength = clamp(s.maxTextLength, 1_000...10_000_000)
        s.maxImageBytes = clamp(s.maxImageBytes, 1024 * 1024...500 * 1024 * 1024)
        s.listExcerptLength = clamp(s.listExcerptLength, 10...1_000)
        s.draftUnfinishedLimit = clamp(s.draftUnfinishedLimit, 1...100)
        s.draftPastedLimit = clamp(s.draftPastedLimit, 0...100)
        s.draftPastedDays = clamp(s.draftPastedDays, 1...365)
        s.fixedAutoHideSeconds = clamp(s.fixedAutoHideSeconds, 0...3600)
        let secs = s.screenshot.thumbnailSeconds
        s.screenshot.thumbnailSeconds = clamp(secs.isFinite ? secs : 5, 2...30)
        return s
    }
}
