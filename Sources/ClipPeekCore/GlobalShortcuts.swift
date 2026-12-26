import Foundation

/// どこからでも使えるショートカットの機能（SPEC 12.1）
public enum GlobalAction: String, CaseIterable, Codable, Sendable {
    case panel
    case historyText
    case snippets
    case editor
    case plainPaste
    case folderTab
    case folderPeek
    case screenshotRegion
    case screenshotWindow
    case screenshotFull
    case screenText
    case screenshotDelayed
    case screenshotRetake
    case colorPick
    case temporaryMode
    case settings

    public var title: String {
        switch self {
        case .panel: return "パネルを開く"
        case .historyText: return "履歴（テキストタブ）を開く"
        case .snippets: return "スニペットを開く"
        case .editor: return "エディタを開く"
        case .plainPaste: return "書式なしで貼る（パネルを開かずに）"
        case .folderTab: return "フォルダタブを開く"
        case .folderPeek: return "フォルダ常時表示を出す・隠す"
        case .screenshotRegion: return "スクリーンショット（範囲選択）"
        case .screenshotWindow: return "ウィンドウを撮る"
        case .screenshotFull: return "画面全体を撮る"
        case .screenText: return "画面の文字を読み取る"
        case .screenshotDelayed: return "数秒後に撮る"
        case .screenshotRetake: return "前回の範囲で撮り直す"
        case .colorPick: return "画面の色を取る"
        case .temporaryMode: return "一時履歴モードの切り替え"
        case .settings: return "設定を開く"
        }
    }

    /// 既定（SPEC 12.1）。ほかのアプリのキーを取らないよう、パネルだけに割り当てる。キーコードは macOS の仮想キーコード
    public var defaultShortcut: KeyShortcut? {
        self == .panel ? KeyShortcut(keyCode: 9, modifiers: KeyShortcut.control | KeyShortcut.cmd, keyLabel: "V") : nil
    }
}

/// 利用者が変えたショートカット。変えていない機能は既定のまま
public struct GlobalShortcuts: Codable, Equatable, Sendable {
    /// 割り当て直したもの
    public var assigned: [String: KeyShortcut] = [:]
    /// 外したもの（既定があっても使わない）
    public var removed: Set<String> = []

    public init() {}

    private enum CodingKeys: String, CodingKey { case assigned, removed }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        assigned = c.value(.assigned, or: [:])
        removed = c.value(.removed, or: [])
    }

    public func shortcut(for action: GlobalAction) -> KeyShortcut? {
        if removed.contains(action.rawValue) { return nil }
        return assigned[action.rawValue] ?? action.defaultShortcut
    }

    /// 割り当てる。nil は外す
    public mutating func set(_ shortcut: KeyShortcut?, for action: GlobalAction) {
        let key = action.rawValue
        if let shortcut {
            removed.remove(key)
            if shortcut == action.defaultShortcut { assigned.removeValue(forKey: key) } else { assigned[key] = shortcut }
        } else {
            assigned.removeValue(forKey: key)
            if action.defaultShortcut != nil { removed.insert(key) } else { removed.remove(key) }
        }
    }

    public mutating func reset(_ action: GlobalAction) {
        assigned.removeValue(forKey: action.rawValue)
        removed.remove(action.rawValue)
    }

    /// 今の割り当て（機能の並び順）
    public var effective: [(GlobalAction, KeyShortcut)] {
        GlobalAction.allCases.compactMap { a in shortcut(for: a).map { (a, $0) } }
    }

    /// そのキーを使っている機能（except は除く）
    public func action(using k: KeyShortcut, except: GlobalAction? = nil) -> GlobalAction? {
        effective.first { $0.0 != except && $0.1.sameKeys(as: k) }?.0
    }
}

extension KeyShortcut {
    /// キーと修飾キーが同じか（表示の名前は比べない）
    public func sameKeys(as other: KeyShortcut) -> Bool {
        keyCode == other.keyCode && modifiers == other.modifiers
    }

    /// どこからでも使えるショートカットに使えるか。
    /// ⌃ か ⌥ を含むもの、または ⇧⌘ の組み合わせ（macOS 標準の ⇧⌘4 を置き換えたい人のため。SPEC 12.1）
    public var isUsableGlobally: Bool {
        isUsable || (modifiers & KeyShortcut.cmd != 0 && modifiers & KeyShortcut.shift != 0)
    }
}

/// macOS 標準のショートカット（システム設定の「キーボードショートカット」）との重なりを調べる（SPEC 12.1）
public enum SystemShortcuts {
    public struct Entry: Equatable, Sendable {
        public var id: Int
        public var name: Bilingual
        public var keyCode: UInt32
        public var modifiers: UInt32
        public var enabled: Bool
    }

    /// よく使う標準のショートカット。設定を一度も変えていないと、システムの設定ファイルに載らないので既定を持つ
    static let known: [Entry] = {
        func label(_ ja: String) -> Bilingual { Bilingual(ja, EnglishLabels.table[ja] ?? ja) }
        let s = KeyShortcut.shift, m = KeyShortcut.cmd, c = KeyShortcut.control, o = KeyShortcut.option
        return [
            Entry(id: 28, name: label("画面のピクチャをファイルとして保存"), keyCode: 20, modifiers: s | m, enabled: true),
            Entry(id: 29, name: label("画面のピクチャをクリップボードにコピー"), keyCode: 20, modifiers: c | s | m, enabled: true),
            Entry(id: 30, name: label("選択部分のピクチャをファイルとして保存"), keyCode: 21, modifiers: s | m, enabled: true),
            Entry(id: 31, name: label("選択部分のピクチャをクリップボードにコピー"), keyCode: 21, modifiers: c | s | m, enabled: true),
            Entry(id: 184, name: label("スクリーンショットと収録のオプション"), keyCode: 23, modifiers: s | m, enabled: true),
            Entry(id: 64, name: label("Spotlight 検索を表示"), keyCode: 49, modifiers: m, enabled: true),
            Entry(id: 65, name: label("Finder の検索ウインドウを表示"), keyCode: 49, modifiers: o | m, enabled: true),
            Entry(id: 60, name: label("前の入力ソースを選択"), keyCode: 49, modifiers: c, enabled: true),
            Entry(id: 61, name: label("入力メニューの次のソースを選択"), keyCode: 49, modifiers: c | o, enabled: true),
            Entry(id: 32, name: label("Mission Control"), keyCode: 126, modifiers: c, enabled: true),
            Entry(id: 33, name: label("アプリケーションウインドウ"), keyCode: 125, modifiers: c, enabled: true),
            Entry(id: 79, name: label("左の操作スペースに移動"), keyCode: 123, modifiers: c, enabled: true),
            Entry(id: 81, name: label("右の操作スペースに移動"), keyCode: 124, modifiers: c, enabled: true),
        ]
    }()

    /// NSEvent の修飾キーのビット（システムの設定ファイルの書き方）を、Carbon のビットに直す
    static func carbonModifiers(fromCocoa flags: Int) -> UInt32 {
        var m: UInt32 = 0
        if flags & 0x20000 != 0 { m |= KeyShortcut.shift }
        if flags & 0x40000 != 0 { m |= KeyShortcut.control }
        if flags & 0x80000 != 0 { m |= KeyShortcut.option }
        if flags & 0x100000 != 0 { m |= KeyShortcut.cmd }
        return m
    }

    /// システムの設定（com.apple.symbolichotkeys の AppleSymbolicHotKeys）を読み、既定と合わせた一覧にする
    public static func entries(symbolicHotKeys: [String: Any]?) -> [Entry] {
        var byID = Dictionary(uniqueKeysWithValues: known.map { ($0.id, $0) })
        for (key, raw) in symbolicHotKeys ?? [:] {
            guard let id = Int(key), let dict = raw as? [String: Any] else { continue }
            let enabled = (dict["enabled"] as? Bool) ?? ((dict["enabled"] as? NSNumber)?.boolValue ?? false)
            var entry = byID[id] ?? Entry(id: id, name: Bilingual("macOS のショートカット（番号 \(id)）", "macOS shortcut (no. \(id))"), keyCode: 0, modifiers: 0, enabled: enabled)
            entry.enabled = enabled
            if let value = dict["value"] as? [String: Any], let params = value["parameters"] as? [Any], params.count >= 3,
               let code = (params[1] as? NSNumber)?.intValue, let flags = (params[2] as? NSNumber)?.intValue, code != 65535 {
                entry.keyCode = UInt32(code)
                entry.modifiers = carbonModifiers(fromCocoa: flags)
            }
            byID[id] = entry
        }
        return byID.values.filter { $0.modifiers != 0 }.sorted { $0.id < $1.id }
    }

    /// そのキーと重なる、有効な標準のショートカット
    public static func conflict(_ k: KeyShortcut, in entries: [Entry]) -> Entry? {
        entries.first { $0.enabled && $0.keyCode == k.keyCode && $0.modifiers == k.modifiers }
    }
}
