import AppKit
import ClipPeekCore

// MARK: - どこからでも使えるショートカット（SPEC 12.1）

/// 設定の割り当てに合わせて、ショートカットを登録し直す。登録できなかったものを覚えて、設定画面で知らせる
final class GlobalShortcutCenter {
    static let shared = GlobalShortcutCenter()
    private var registered: [UInt32] = []
    /// 登録した id と機能（記録を終えて登録し直したときに、登録できなかった機能を数え直すため）
    private var actions: [UInt32: GlobalAction] = [:]
    private var current = GlobalShortcuts()
    private var started = false
    /// 登録できなかった機能（ほかのアプリが同じキーを使っているときなど）
    private(set) var failed: Set<GlobalAction> = []

    func start() {
        guard !started else { return }
        started = true
        refresh(force: true)
        NotificationCenter.default.observeOnMain(.settingsChanged) { [weak self] _ in
            self?.refresh(force: false)
        }
        NotificationCenter.default.observeOnMain(.hotKeysResumed) { [weak self] _ in
            guard let self else { return }
            // ショートカットの記録中に登録したものは、記録を終えたときに登録できたかが決まる
            self.failed.formUnion(self.actions.filter { !HotKeyCenter.shared.isActive($0.key) }.map(\.value))
            NotificationCenter.default.post(name: .globalShortcutsRegistered, object: nil)
        }
    }

    func refresh(force: Bool) {
        let s = AppModel.shared.settings.shortcuts
        guard force || s != current else { return }
        current = s
        registered.forEach(HotKeyCenter.shared.unregister)
        registered.removeAll()
        actions.removeAll()
        failed.removeAll()
        // スニペットのショートカットを先に外す。同じキーが残っていると、こちらの登録が失敗するため
        SnippetShortcutCenter.shared.unregisterAll()
        for (action, k) in s.effective {
            let combo = HotKeyCenter.Combo(keyCode: k.keyCode, modifiers: k.modifiers)
            if let id = HotKeyCenter.shared.register(combo, handler: { Self.fire(action) }) {
                registered.append(id)
                actions[id] = action
            } else {
                failed.insert(action)
            }
        }
        // スニペットのショートカットは、ClipPeek の機能と重ならないものだけを登録するので、あわせて登録し直す
        SnippetShortcutCenter.shared.refresh()
        NotificationCenter.default.post(name: .globalShortcutsRegistered, object: nil)
    }

    /// そのキーを使っている ClipPeek の機能の名前
    func name(for k: KeyShortcut) -> String? {
        AppModel.shared.settings.shortcuts.action(using: k)?.localizedTitle
    }

    /// メニューの項目に、割り当てたキーを右端の記号で出す。メニューでは表せないキー（F5 や Space など）は題に添える
    static func show(_ action: GlobalAction, in item: NSMenuItem) {
        guard let k = AppModel.shared.settings.shortcuts.shortcut(for: action) else { return }
        guard k.keyLabel.count == 1, let ch = k.keyLabel.lowercased().first, !ch.isWhitespace else {
            item.title += hint(action)
            return
        }
        item.keyEquivalent = String(ch)
        item.keyEquivalentModifierMask = k.modifierFlags
    }

    /// メニューなどに添える「（⌃⌘V）」。割り当てがなければ空
    static func hint(_ action: GlobalAction) -> String {
        AppModel.shared.settings.shortcuts.shortcut(for: action).map { L("（\($0.display)）", " (\($0.display))") } ?? ""
    }

    static func fire(_ action: GlobalAction) {
        // エディタが手前にあるときは、選んだものをエディタに入れるパネルにする
        let insert = EditorController.shared.window.isKeyWindow
        let model = AppModel.shared
        switch action {
        case .panel:
            // 開いているパネルで同じキーを押したら閉じる（同じキーで開け閉めできるように）。固定中は前に出すだけ
            let panel = PanelController.shared
            if panel.isVisible, panel.window.isKeyWindow, !panel.fixed, !insert {
                panel.close()
            } else {
                panel.show(insertMode: insert)
            }
        case .historyText: PanelController.shared.show(tab: .history(.text), insertMode: insert)
        case .snippets: PanelController.shared.show(tab: .snippets, insertMode: insert)
        case .editor: EditorController.shared.toggleFromShortcut()
        case .plainPaste: PasteService.shared.pastePlainFromClipboard()
        case .folderTab:
            let folders = model.settings.folders
            guard !folders.isEmpty else {
                HUD.shared.show(L("フォルダが登録されていません。設定の「フォルダタブ」で登録してください", "No folders have been added. Add one in Settings > Folder Tabs"), duration: 3)
                return
            }
            let last = model.settings.lastFolderTab.flatMap(PanelTab.init(key:))
            let tab = last.flatMap { t in PanelTab.all.contains(t) ? t : nil } ?? PanelTab.all.first { $0.registeredFolder != nil } ?? .folder(folders[0].id)
            PanelController.shared.show(tab: tab)
        case .folderPeek: FolderPeekController.shared.toggleFromShortcut()
        case .screenshotRegion: ScreenshotController.shared.startRegion()
        case .screenshotWindow: ScreenshotController.shared.startWindow()
        case .screenshotFull: ScreenshotController.shared.captureFullScreen()
        case .screenText: ScreenshotController.shared.startTextRecognition()
        case .screenshotDelayed: ScreenshotController.shared.startDelayed(seconds: model.settings.screenshot.delaySeconds)
        case .screenshotRetake: ScreenshotController.shared.retakeLastRegion()
        case .colorPick: ColorPicker.start()
        case .temporaryMode:
            model.toggleTemporaryMode()
        case .settings: WindowManager.shared.showSettings()
        }
    }

    // MARK: macOS 標準のショートカットとの重なり

    /// システム設定の「キーボードショートカット」の今の割り当て
    /// 設定画面を描くたびに読み直さないよう、少しの間（5 秒）覚えておく
    private static var cachedSystem: (date: Date, entries: [SystemShortcuts.Entry])?

    static func systemEntries() -> [SystemShortcuts.Entry] {
        if let c = cachedSystem, Date().timeIntervalSince(c.date) < 5 { return c.entries }
        let domain = UserDefaults.standard.persistentDomain(forName: "com.apple.symbolichotkeys")
        let entries = SystemShortcuts.entries(symbolicHotKeys: domain?["AppleSymbolicHotKeys"] as? [String: Any])
        cachedSystem = (Date(), entries)
        return entries
    }

    /// 割り当てようとしているキーが、ほかと重なっていればその説明（割り当ては止めない）
    static func conflictNote(_ k: KeyShortcut, for action: GlobalAction) -> String? {
        if let other = AppModel.shared.settings.shortcuts.action(using: k, except: action) {
            return L("「\(other.title)」と重なっています", "Conflicts with “\(other.localizedTitle)”")
        }
        if let s = AppModel.shared.snippets.owner(of: k, except: UUID())?.localizedName {
            return L("\(s)と重なっています（こちらが優先され、スニペットのショートカットは使えなくなります）", "Conflicts with \(s) (this one takes priority, and the snippet’s shortcut won’t work)")
        }
        if let sys = SystemShortcuts.conflict(k, in: systemEntries()) {
            return L("macOS の「\(sys.name.ja)」と重なっています。システム設定で macOS 側の割り当てを外すと使えます", "Conflicts with the macOS shortcut “\(sys.name.en)”. Turn it off in System Settings to use this one")
        }
        return nil
    }
}

extension SnippetLibrary.ShortcutOwner {
    /// 重なりを知らせる文に入れる名前
    var localizedName: String {
        switch self {
        case .folder(let title): return L("フォルダ「\(title)」", "the folder “\(title)”")
        case .snippet(let title): return L("スニペット「\(title)」", "the snippet “\(title)”")
        }
    }
}

extension KeyShortcut {
    /// 保存する修飾キーの値と、AppKit の修飾キーの対応
    private static let flagPairs: [(UInt32, NSEvent.ModifierFlags)] = [(cmd, .command), (shift, .shift), (option, .option), (control, .control)]

    /// 押されている修飾キーから、保存する値を作る
    static func modifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        flagPairs.reduce(0) { flags.contains($1.1) ? $0 | $1.0 : $0 }
    }

    /// メニューに出す修飾キー
    var modifierFlags: NSEvent.ModifierFlags {
        Self.flagPairs.reduce(into: []) { if modifiers & $1.0 != 0 { $0.insert($1.1) } }
    }
}
