import AppKit
import ClipPeekCore

enum PanelTab: Equatable {
    case history(HistoryTab)
    case snippets
    /// 登録フォルダ（SPEC 6 章）
    case folder(UUID)

    private static var availableKeys: [String] {
        TabLayout.builtinKeys + AppModel.shared.settings.folders.map { PanelTab.folder($0.id).key }
    }

    /// パネルに出すタブ。設定の並び順と表示・非表示に従う（SPEC 11.3）。
    /// 既定の並びは、テキスト、スニペット、画像、ファイル、登録フォルダ
    static var all: [PanelTab] {
        let s = AppModel.shared.settings
        var hidden = Set(s.hiddenTabs)
        // 一時履歴モードで、画面に映したくないときは、スニペットとフォルダタブも隠す（SPEC 10 章）
        if AppModel.shared.temporaryMode, s.temporaryModeHidesSnippetsAndFolders {
            hidden.formUnion(availableKeys.filter { !["text", "image", "file"].contains($0) })
        }
        return TabLayout.visible(available: availableKeys, order: s.tabOrder, hidden: hidden).compactMap(PanelTab.init(key:))
    }

    /// 非表示のタブも含めた並び（設定画面用）
    static var allIncludingHidden: [PanelTab] {
        TabLayout.ordered(available: availableKeys, order: AppModel.shared.settings.tabOrder).compactMap(PanelTab.init(key:))
    }

    /// 表示しているタブがないときに戻る先
    static var fallback: PanelTab { all.first ?? .history(.text) }

    /// 登録フォルダのタブ
    var isFolder: Bool {
        if case .folder = self { return true }
        return false
    }

    /// 履歴のタブ（テキスト・画像・ファイル）
    var isHistory: Bool {
        if case .history = self { return true }
        return false
    }

    var registeredFolder: RegisteredFolder? {
        guard case .folder(let id) = self else { return nil }
        return AppModel.shared.settings.folders.first { $0.id == id }
    }

    var title: String {
        switch self {
        case .history(.text): return L("テキスト", "Text")
        case .history(.image): return L("画像", "Images")
        case .history(.file): return L("ファイル", "Files")
        case .snippets: return L("スニペット", "Snippets")
        case .folder: return registeredFolder?.name ?? L("フォルダ", "Folder")
        }
    }

    /// 設定で隠したタブを開こうとしたときの知らせ
    var hiddenNotice: String { L("「\(title)」タブは設定で非表示にしています", "The “\(title)” tab is hidden in Settings") }

    var key: String {
        switch self {
        case .history(let t): return t.rawValue
        case .snippets: return "snippets"
        case .folder(let id): return "folder:" + id.uuidString
        }
    }

    init?(key: String) {
        if key == "snippets" { self = .snippets; return }
        if key.hasPrefix("folder:"), let id = UUID(uuidString: String(key.dropFirst("folder:".count))) {
            self = .folder(id)
            return
        }
        guard let t = HistoryTab(rawValue: key) else { return nil }
        self = .history(t)
    }
}

enum PanelRow {
    case item(ClipItem)
    case snippet(SnippetFolder, Snippet)
    /// スニペットのフォルダ（開くと、中のスニペットを並べる。SPEC 7.2）
    case snippetFolder(SnippetFolder)
    case file(FolderEntry)

    var id: String {
        switch self {
        case .item(let i): return i.id.uuidString
        case .snippet(_, let s): return s.id.uuidString
        case .snippetFolder(let f): return f.id.uuidString
        case .file(let f): return f.url.path
        }
    }

    var clipItem: ClipItem? {
        if case .item(let i) = self { return i }
        return nil
    }

    var snippet: Snippet? {
        if case .snippet(_, let s) = self { return s }
        return nil
    }

    var snippetFolder: SnippetFolder? {
        if case .snippetFolder(let f) = self { return f }
        return nil
    }

    var folderEntry: FolderEntry? {
        if case .file(let f) = self { return f }
        return nil
    }
}

/// 右クリックメニューの右端に出す、パネルの中で使えるキー（SPEC 5.9）
struct MenuKey {
    let key: String
    let modifiers: NSEvent.ModifierFlags

    static func command(_ key: String) -> MenuKey { MenuKey(key: key, modifiers: .command) }
    static func `return`(_ modifiers: NSEvent.ModifierFlags = []) -> MenuKey { MenuKey(key: "\r", modifiers: modifiers) }
    /// NSBackspaceCharacter。メニューでは ⌫ と表示される
    static func delete(_ modifiers: NSEvent.ModifierFlags) -> MenuKey { MenuKey(key: "\u{8}", modifiers: modifiers) }
}

/// クロージャで動くメニュー項目
nonisolated final class ClosureMenuItem: NSMenuItem {
    private let handler: @MainActor () -> Void

    /// shortcut を渡すと、どこからでも使えるショートカットを、メニューの右端にキーの記号で出す（macOS のメニューの決まり）
    @MainActor init(title: String, keyEquivalent: String = "", shortcut: GlobalAction? = nil, handler: @escaping @MainActor () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: keyEquivalent)
        target = self
        if let shortcut { GlobalShortcutCenter.show(shortcut, in: self) }
    }

    required init(coder: NSCoder) { fatalError() }

    @MainActor @objc private func run() { handler() }
}

/// 使い回す書式（セルやプレビューのたびに作らない）
enum Formatters {
    /// 「3 分前」のような書き方。1 秒未満は macOS が「0 秒後」と返し、時計のずれで未来にもなるので、「たった今」にする
    static func ago(_ date: Date, short: Bool = false) -> String {
        let now = Date()
        guard now.timeIntervalSince(date) >= 1 else { return L("たった今", "Just now") }
        return (short ? relativeShort : relative).localizedString(for: date, relativeTo: now)
    }

    private static let relative: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.locale = Lang.locale
        return f
    }()

    private static let relativeShort: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.locale = Lang.locale
        f.unitsStyle = .short
        return f
    }()
}
