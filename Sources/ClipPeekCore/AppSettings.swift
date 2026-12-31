import Foundation

/// 設定（SPEC 11 章）
public struct AppSettings: Codable, Equatable, Sendable {
    public enum PanelPosition: String, Codable, CaseIterable, Sendable {
        case mouse, center, last
    }

    public enum PanelStartTab: String, Codable, CaseIterable, Sendable {
        case last, text
    }

    /// 表示言語（SPEC 11.1、13.1）。値は保存に使うので変えない
    public enum Language: String, Codable, CaseIterable, Sendable {
        case system, ja, en
    }

    /// 外観（SPEC 11.1）
    public enum Appearance: String, Codable, CaseIterable, Sendable {
        case system = "システムに従う"
        case light = "ライト"
        case dark = "ダーク"
    }

    /// 固定に切り替えたときのタブ（SPEC 4.3、11.1）
    public enum FixedTab: String, Codable, CaseIterable, Sendable {
        case unchanged = "そのまま"
        case lastFolder = "最後に見ていたフォルダタブ"
    }

    /// フォルダタブで画像をダブルクリックしたとき（SPEC 6.4、11.3）
    public enum FolderImageDoubleClick: String, Codable, CaseIterable, Sendable {
        case defaultApp = "既定のアプリで開く"
        case annotationEditor = "注釈エディタで開く"
    }

    public enum EditorPasteFormat: String, Codable, CaseIterable, Sendable {
        case markdown = "Markdown のまま"
        case rich = "書式付き"
        case stripped = "記号を外したテキスト"
    }

    public enum Separator: String, Codable, CaseIterable, Sendable {
        case newline = "改行"
        case blankLine = "空行"
        case comma = "カンマ"
        case tab = "タブ"
        case none = "区切りなし"

        public var string: String {
            switch self {
            case .newline: return "\n"
            case .blankLine: return "\n\n"
            case .comma: return ", "
            case .tab: return "\t"
            case .none: return ""
            }
        }
    }

    // 一般
    public var language: Language = .system
    public var appearance: Appearance = .system
    /// 固定ウィンドウを、操作しないと自動で隠す（秒。0 はオフ。SPEC 4.3）
    public var fixedAutoHideSeconds = 0
    public var fixedTab: FixedTab = .unchanged
    /// 下書きの控えの上限（SPEC 4.6、11.1）
    public var draftUnfinishedLimit = DraftBook.unfinishedLimit
    public var draftPastedLimit = DraftBook.pastedLimit
    public var draftPastedDays = 7
    public var launchAtLogin = true
    public var showMenuBarIcon = true
    /// Dock と ⌘Tab の一覧に出す（SPEC 4.1、11.1）
    public var showDockIcon = true
    public var panelPosition: PanelPosition = .mouse
    public var panelStartTab: PanelStartTab = .last
    public var autoPaste = true
    public var alwaysPlainText = false
    public var restoreDelay: Double = 0.5
    /// 修飾キーと Return の割り当て（SPEC 5.7、11.1）
    public var shiftReturn: ReturnAction = .plain
    public var optionReturn: ReturnAction = .sequence
    public var recordEditorOutput = true
    public var editorLineEnding: LineEnding = .lf
    public var editorIndent: String = "  "
    public var editorPasteFormat: EditorPasteFormat = .markdown
    public var editorCollapseBlankLines = false
    public var editorTrimTrailing = true
    public var editorMarkdownStyling = true
    /// パネルの文字の大きさ（SPEC 11.1）
    public var panelTextSize: PanelTextSize = .medium
    /// エディタの文字の大きさ（SPEC 11.1）
    public var editorTextSize: PanelTextSize = .medium
    /// スニペットの {{date}} の書式（SPEC 11.1）
    public var snippetDateFormat = TemplateContext.defaultDateFormat
    /// スニペットの同期に使うフォルダ（nil は同期しない。SPEC 7.4）
    public var snippetSyncFolder: String?
    /// 注釈エディタで最後に使った色と太さ（SPEC 9.1）
    public var annotationColor: RGBA = AnnotationPalette.colors[0]
    public var annotationWidth: StrokeWidth = .medium
    /// ClipPeek の窓の枠の色（SPEC 4.7）。既定では付けない。付けるときの初めの色は、FloatPeek と同じオレンジ
    public var windowFrameColored = false { didSet { mirrorWindowFrameToLegacyKeys() } }
    public var windowFrameColor: RGBA = WindowFrameColor.defaultColor { didSet { mirrorWindowFrameToLegacyKeys() } }
    /// 0.11 までの、窓ごとに分かれていた設定。古い版に戻しても選んだものが残るよう、共通の設定と同じ値を書き続ける。
    /// 読むのは、共通の設定がない保存データのときだけ
    public private(set) var quickLookFrameColored = false
    public private(set) var quickLookFrameColor: RGBA = WindowFrameColor.defaultColor
    public private(set) var annotationFrameColored = false
    public private(set) var annotationFrameColor: RGBA = WindowFrameColor.defaultColor

    private mutating func mirrorWindowFrameToLegacyKeys() {
        quickLookFrameColored = windowFrameColored
        quickLookFrameColor = windowFrameColor
        annotationFrameColored = windowFrameColored
        annotationFrameColor = windowFrameColor
    }

    // 履歴
    public var recordPlainText = true
    public var recordRTF = true
    public var recordHTML = true
    public var recordImages = true
    public var recordFiles = true
    /// PDF（プレビューなどでコピーしたもの）を画像として記録する（既定はオフ。SPEC 5.1、11.2）
    public var recordPDF = false
    /// URL を記録する（SPEC 5.1、11.2）
    public var recordURL = true
    /// カラーコードの色見本、# なしのコード、CSS のカラーネーム（SPEC 5.3、11.2）
    public var colorSwatches = true
    public var bareHexColors = false
    public var cssColorNames = false
    /// コピー・貼り付けするパスの書式（SPEC 5.10、11.2）
    public var pathFormat: PathFormat = .full
    public var limits = HistoryLimits()
    public var sortOrder: HistorySortOrder = .lastUsed
    public var keepDuplicates = false
    public var clearOnQuit = false
    /// 定期的に履歴を消す（ピン留めは残す。SPEC 9 章、11.2）
    public var periodicClear: PeriodicClear = .off
    public var maxTextLength = 100_000
    public var maxImageBytes = 50 * 1024 * 1024
    public var listExcerptLength = 100
    public var separator: Separator = .newline
    public var confirmClearAll = true
    public var saveImageFileContents = true
    /// URL のページ情報の取得（SPEC 5.3、11.2）
    public var linkPreview: LinkPreviewMode = .onDemand

    // プライバシー
    public var excludedBundleIDs: [String] = PrivacyFilter.defaultExcludedBundleIDs
    public var skipConcealed = true
    public var skipTransient = true
    public var recordUniversalClipboard = true
    public var excludeSensitivePatterns = true
    /// 自作の除外パターン（正規表現。1 行に 1 つ）
    public var customSensitivePatterns = ""
    /// 消された内容を履歴からも消す
    public var removeClearedContent = true
    /// macOS 標準のスクリーンショット（ファイル）を画像タブに記録する
    public var recordSystemScreenshots = false
    public var notifyPatternExclusion = true
    /// 一時履歴モードの間、スニペットとフォルダタブも隠す（SPEC 10 章、11.6）
    public var temporaryModeHidesSnippetsAndFolders = false

    // タブ
    public var folders: [RegisteredFolder] = []
    public var confirmTrash = true
    /// フォルダタブのサムネイルの大きさ（SPEC 11.3）
    public var folderThumbnailSize: ThumbnailSize = .medium
    public var folderImageDoubleClick: FolderImageDoubleClick = .defaultApp
    /// タブの並び順（TabLayout のキー）。ここにないタブは後ろに足す
    public var tabOrder: [String] = []
    /// パネルに出さないタブ
    public var hiddenTabs: [String] = []

    // スクリーンショット
    public var screenshot = ScreenshotSettings()

    // アップデート（SPEC 11.7）
    public var autoCheckUpdates = true
    public var updateFrequency: UpdateFrequency = .weekly

    // 状態（設定画面には出さない）
    public var lastTab: String = "text"
    /// 画像タブをサムネイルのグリッドで見せるか（SPEC 5.1）
    public var imageTabGrid = false
    /// どこからでも使えるショートカット（SPEC 12.1）
    public var shortcuts = GlobalShortcuts()
    /// 最後に見ていたフォルダタブ（固定に切り替えたとき・フォルダのショートカットで開く）
    public var lastFolderTab: String?
    public var lastPanelFrame: String?
    public var editorFrame: String?
    public var didOnboard = false
    /// 定期的に履歴を消した日時
    public var lastPeriodicClear: Date?

    public init() {}

    // 新しい項目を足しても古い保存データを読めるように、足りない項目は既定値にする
    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        language = c.value(.language, or: language)
        appearance = c.value(.appearance, or: appearance)
        fixedAutoHideSeconds = c.value(.fixedAutoHideSeconds, or: fixedAutoHideSeconds)
        fixedTab = c.value(.fixedTab, or: fixedTab)
        draftUnfinishedLimit = max(1, c.value(.draftUnfinishedLimit, or: draftUnfinishedLimit))
        draftPastedLimit = max(0, c.value(.draftPastedLimit, or: draftPastedLimit))
        draftPastedDays = max(1, c.value(.draftPastedDays, or: draftPastedDays))
        recordPDF = c.value(.recordPDF, or: recordPDF)
        recordURL = c.value(.recordURL, or: recordURL)
        colorSwatches = c.value(.colorSwatches, or: colorSwatches)
        bareHexColors = c.value(.bareHexColors, or: bareHexColors)
        cssColorNames = c.value(.cssColorNames, or: cssColorNames)
        pathFormat = c.value(.pathFormat, or: pathFormat)
        folderImageDoubleClick = c.value(.folderImageDoubleClick, or: folderImageDoubleClick)
        lastFolderTab = c.value(.lastFolderTab, or: lastFolderTab)
        launchAtLogin = c.value(.launchAtLogin, or: launchAtLogin)
        showMenuBarIcon = c.value(.showMenuBarIcon, or: showMenuBarIcon)
        showDockIcon = c.value(.showDockIcon, or: showDockIcon)
        panelPosition = c.value(.panelPosition, or: panelPosition)
        panelStartTab = c.value(.panelStartTab, or: panelStartTab)
        autoPaste = c.value(.autoPaste, or: autoPaste)
        alwaysPlainText = c.value(.alwaysPlainText, or: alwaysPlainText)
        restoreDelay = c.value(.restoreDelay, or: restoreDelay)
        shiftReturn = c.value(.shiftReturn, or: shiftReturn)
        optionReturn = c.value(.optionReturn, or: optionReturn)
        recordEditorOutput = c.value(.recordEditorOutput, or: recordEditorOutput)
        editorLineEnding = c.value(.editorLineEnding, or: editorLineEnding)
        editorIndent = c.value(.editorIndent, or: editorIndent)
        editorPasteFormat = c.value(.editorPasteFormat, or: editorPasteFormat)
        editorCollapseBlankLines = c.value(.editorCollapseBlankLines, or: editorCollapseBlankLines)
        editorTrimTrailing = c.value(.editorTrimTrailing, or: editorTrimTrailing)
        editorMarkdownStyling = c.value(.editorMarkdownStyling, or: editorMarkdownStyling)
        panelTextSize = c.value(.panelTextSize, or: panelTextSize)
        editorTextSize = c.value(.editorTextSize, or: editorTextSize)
        annotationColor = c.value(.annotationColor, or: annotationColor)
        snippetDateFormat = c.value(.snippetDateFormat, or: snippetDateFormat)
        snippetSyncFolder = c.value(.snippetSyncFolder, or: snippetSyncFolder)
        annotationWidth = c.value(.annotationWidth, or: annotationWidth)
        let oldFrame = WindowFrameColor.migrated(
            quickLook: (c.value(.quickLookFrameColored, or: true), c.value(.quickLookFrameColor, or: WindowFrameColor.defaultColor)),
            annotation: (c.value(.annotationFrameColored, or: true), c.value(.annotationFrameColor, or: WindowFrameColor.defaultColor)))
        windowFrameColored = c.value(.windowFrameColored, or: oldFrame.colored)
        windowFrameColor = WindowFrameColor.normalized(c.value(.windowFrameColor, or: oldFrame.color))
        mirrorWindowFrameToLegacyKeys() // init の中の代入では didSet は呼ばれない
        linkPreview = c.value(.linkPreview, or: linkPreview)
        recordPlainText = c.value(.recordPlainText, or: recordPlainText)
        recordRTF = c.value(.recordRTF, or: recordRTF)
        recordHTML = c.value(.recordHTML, or: recordHTML)
        recordImages = c.value(.recordImages, or: recordImages)
        recordFiles = c.value(.recordFiles, or: recordFiles)
        limits = c.value(.limits, or: limits)
        sortOrder = c.value(.sortOrder, or: sortOrder)
        keepDuplicates = c.value(.keepDuplicates, or: keepDuplicates)
        clearOnQuit = c.value(.clearOnQuit, or: clearOnQuit)
        periodicClear = c.value(.periodicClear, or: periodicClear)
        maxTextLength = c.value(.maxTextLength, or: maxTextLength)
        maxImageBytes = c.value(.maxImageBytes, or: maxImageBytes)
        listExcerptLength = c.value(.listExcerptLength, or: listExcerptLength)
        separator = c.value(.separator, or: separator)
        confirmClearAll = c.value(.confirmClearAll, or: confirmClearAll)
        saveImageFileContents = c.value(.saveImageFileContents, or: saveImageFileContents)
        excludedBundleIDs = c.value(.excludedBundleIDs, or: excludedBundleIDs)
        skipConcealed = c.value(.skipConcealed, or: skipConcealed)
        skipTransient = c.value(.skipTransient, or: skipTransient)
        recordUniversalClipboard = c.value(.recordUniversalClipboard, or: recordUniversalClipboard)
        excludeSensitivePatterns = c.value(.excludeSensitivePatterns, or: excludeSensitivePatterns)
        customSensitivePatterns = c.value(.customSensitivePatterns, or: customSensitivePatterns)
        removeClearedContent = c.value(.removeClearedContent, or: removeClearedContent)
        recordSystemScreenshots = c.value(.recordSystemScreenshots, or: recordSystemScreenshots)
        notifyPatternExclusion = c.value(.notifyPatternExclusion, or: notifyPatternExclusion)
        temporaryModeHidesSnippetsAndFolders = c.value(.temporaryModeHidesSnippetsAndFolders, or: temporaryModeHidesSnippetsAndFolders)
        folders = c.value(.folders, or: folders)
        confirmTrash = c.value(.confirmTrash, or: confirmTrash)
        folderThumbnailSize = c.value(.folderThumbnailSize, or: folderThumbnailSize)
        tabOrder = c.value(.tabOrder, or: tabOrder)
        hiddenTabs = c.value(.hiddenTabs, or: hiddenTabs)
        screenshot = c.value(.screenshot, or: screenshot)
        autoCheckUpdates = c.value(.autoCheckUpdates, or: autoCheckUpdates)
        updateFrequency = c.value(.updateFrequency, or: updateFrequency)
        lastTab = c.value(.lastTab, or: lastTab)
        imageTabGrid = c.value(.imageTabGrid, or: imageTabGrid)
        shortcuts = c.value(.shortcuts, or: shortcuts)
        lastPanelFrame = c.value(.lastPanelFrame, or: lastPanelFrame)
        editorFrame = c.value(.editorFrame, or: editorFrame)
        didOnboard = c.value(.didOnboard, or: didOnboard)
        lastPeriodicClear = c.value(.lastPeriodicClear, or: lastPeriodicClear)
    }
}

/// フォルダタブのサムネイルの大きさ
public enum ThumbnailSize: String, Codable, CaseIterable, Sendable {
    case small = "小"
    case medium = "中"
    case large = "大"

    /// グリッドの 1 つのサムネイルの一辺（ポイント）
    public var side: Double {
        switch self {
        case .small: return 72
        case .medium: return 110
        case .large: return 160
        }
    }
}

/// サムネイルの一覧のクリック（SPEC 6.4）
public enum GridClick {
    /// 複数を選んだ中の 1 つをクリックしたとき、それだけを選び直すか（Finder と同じ）。絞るなら、その番号を返す。
    /// 押す前から選ばれていた項目の上で押して、同じ項目の上で離したときに限る（範囲をドラッグして選んだ直後には絞らない）
    /// - Parameters:
    ///   - pressed: 押した項目。空いた所なら nil
    ///   - released: 離した項目
    ///   - selectionAtPress: 押す前に選ばれていた項目
    public static func narrowed(pressed: Int?, released: Int?, selectionAtPress: Set<Int>, hasModifiers: Bool) -> Int? {
        guard !hasModifiers, let pressed, pressed == released,
              selectionAtPress.count > 1, selectionAtPress.contains(pressed) else { return nil }
        return pressed
    }
}

/// グリッドの並び（SPEC 6.3、12.2）
public enum GridGeometry {
    /// 幅に収まる列の数（少なくとも 1）
    public static func columns(width: Double, itemWidth: Double, spacing: Double, inset: Double) -> Int {
        let usable = width - inset * 2 + spacing
        return max(1, Int(usable / (itemWidth + spacing)))
    }
}

/// 定期的に履歴を消す間隔
public enum PeriodicClear: String, Codable, CaseIterable, Sendable {
    case off = "オフ"
    case daily = "毎日（日付が変わったら）"
    case weekly = "毎週（週が変わったら）"

    /// 前回消してから日付（週）が変わっていれば消す時期。初めて（last が nil）のときは消さず、今を起点にする
    public func isDue(last: Date?, now: Date, calendar: Calendar = .current) -> Bool {
        guard let last else { return false }
        switch self {
        case .off: return false
        case .daily: return calendar.startOfDay(for: now) > last
        case .weekly:
            guard let week = calendar.dateInterval(of: .weekOfYear, for: now) else { return false }
            return week.start > last
        }
    }
}

/// アップデートを自動で確かめる間隔（SPEC 11.7）
public enum UpdateFrequency: String, Codable, CaseIterable, Sendable {
    case daily = "毎日"
    case weekly = "毎週"
    case monthly = "毎月"

    public var interval: TimeInterval {
        switch self {
        case .daily: return 86400
        case .weekly: return 7 * 86400
        case .monthly: return 30 * 86400
        }
    }
}

/// アプリに埋め込んだ、アップデートの設定（Info.plist）
public enum UpdateConfiguration {
    /// 更新を確かめてよいか。更新情報の場所と、それを確かめる公開鍵がそろっているときだけ。
    /// 暗号化しない http は、この Mac の中で更新を試すときだけ許す
    public static func isUsable(feedURL: String?, publicKey: String?) -> Bool {
        guard let feedURL, let url = URL(string: feedURL), let host = url.host, !host.isEmpty,
              let publicKey, Data(base64Encoded: publicKey)?.count == 32 else { return false }
        return url.scheme == "https" || (url.scheme == "http" && host == "127.0.0.1")
    }
}

/// コピー・貼り付けするパスの書式（SPEC 5.10）
public enum PathFormat: String, Codable, CaseIterable, Sendable {
    case full = "フルパスそのまま"
    case tilde = "ホームフォルダを ~ で省略"
    case quoted = "空白を含むときは引用符で囲む"

    public func apply(_ path: String, home: String = NSHomeDirectory()) -> String {
        switch self {
        case .full:
            return path
        case .tilde:
            if path == home { return "~" }
            let prefix = home.hasSuffix("/") ? home : home + "/"
            return path.hasPrefix(prefix) ? "~/" + path.dropFirst(prefix.count) : path
        case .quoted:
            guard path.contains(where: { $0 == " " || $0 == "\u{3000}" || $0 == "\t" }) else { return path }
            return "\"" + path.replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
    }
}

/// 窓の枠の見た目
public struct WindowFrameLook: Equatable, Sendable {
    public var color: RGBA
    /// 太さ（pt）
    public var width: Double
    /// 枠の内側の角の丸み（pt）
    public var innerCornerRadius: Double
}

/// 窓の枠の色（SPEC 4.7）
public enum WindowFrameColor {
    /// FloatPeek の Quick Look と同じオレンジ（#FF9500）
    public static let defaultColor = RGBA(r: 1, g: 149.0 / 255, b: 0)
    /// 枠の太さ（pt）
    public static let borderWidth: Double = 4

    /// 枠の見た目。出さないとき（オフ、フルスクリーン）は nil
    public static func look(colored: Bool, color: RGBA, fullScreen: Bool, osMajorVersion: Int) -> WindowFrameLook? {
        guard colored, !fullScreen else { return nil }
        // 窓の角の丸みに合わせ、枠の太さが角でも同じに見えるようにする。macOS 26 以降は窓の角が大きく丸い
        let outer: Double = osMajorVersion >= 26 ? 16 : 10
        return WindowFrameLook(color: normalized(color), width: borderWidth, innerCornerRadius: outer - borderWidth)
    }

    /// 0.11 までの、窓ごとの 2 つの設定（オン・オフと色）から、共通の設定を決める。
    /// 0.11 までは既定がオンで、触っていなくても「オン・オレンジ」と保存されている。色を選んで使っていたときだけオンにし、
    /// 触っていないときと、片方でもオフにしていたときは、オフにする。色は、枠を出していた窓の、既定から変えたものを使う
    public static func migrated(quickLook: (colored: Bool, color: RGBA), annotation: (colored: Bool, color: RGBA)) -> (colored: Bool, color: RGBA) {
        let both = [quickLook, annotation]
        let shown = both.filter(\.colored)
        let colors = (shown.isEmpty ? both : shown).map { normalized($0.color) }
        let chosen = colors.first { $0 != defaultColor }
        return (shown.count == both.count && chosen != nil, chosen ?? defaultColor)
    }

    /// 読めない値（範囲外や数でないもの）は既定の色に戻す。枠は透かさないので、不透明にする
    public static func normalized(_ c: RGBA) -> RGBA {
        let ok = [c.r, c.g, c.b].allSatisfy { $0.isFinite && (0...1).contains($0) }
        return ok ? RGBA(r: c.r, g: c.g, b: c.b, a: 1) : defaultColor
    }
}
