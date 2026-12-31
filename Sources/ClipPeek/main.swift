import AppKit
import ClipPeekCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        let model = AppModel.shared
        model.load()
        installTerminationSignals()
        Self.applyDockIcon()
        FolderService.ensureDefaultFolder()
        installEditMenu()
        AX.limitMessagingTimeout()
        FocusTracker.shared.start()
        StatusMenu.shared.install()
        registerShortcuts()
        FolderPeekController.shared.start()

        if !model.settings.didOnboard {
            onboard()
        } else {
            ClipboardMonitor.shared.start()
        }
        SystemScreenshotWatcher.shared.update()
        Self.applyGlobalSettings()
        NotificationCenter.default.observeOnMain(.settingsChanged) { _ in
            SystemScreenshotWatcher.shared.update()
            Self.applyDockIcon()
            Self.applyGlobalSettings()
        }
        model.runPeriodicClearIfDue()
        OCRIndexer.shared.start()
        // 前回の起動で残った一時ファイル（変換した画像、Quick Look の写し）を片付ける
        TemporaryFiles.removeAll()
        SnippetSyncService.shared.start()
        Updater.shared.start()
        // 取り消しの期限が切れた画像や、上限を超えたものを定期的に片付ける。定期的に履歴を消す時期も確かめる
        Timer.onMain(every: 300, tolerance: 30) {
            // 変わったときだけ保存して知らせる（開いているパネルを、何もないのに読み込み直さない）
            if AppModel.shared.prune() { AppModel.shared.historyDidChange() }
            AppModel.shared.runPeriodicClearIfDue()
        }
    }

    /// Dock に出すか（SPEC 4.1）。Info.plist は LSUIElement のままにして、出す設定のときだけ起動後に切り替える
    /// （逆にすると、出さない設定でも起動のたびに Dock に一瞬出る）
    static func applyDockIcon() {
        let wanted: NSApplication.ActivationPolicy = AppModel.shared.settings.showDockIcon ? .regular : .accessory
        guard NSApp.activationPolicy() != wanted else { return }
        // Dock から外すと、少し後に macOS が ClipPeek を後ろに回す。操作していた設定の窓を手前に戻す。
        // 後ろに回る前や直後に呼んでも、次のアプリを手前に出す macOS の処理に負けるので、回った知らせから少し待つ
        // （知らせが来なければ待つのをやめ、後の切り替えには手を出さない）
        if wanted == .accessory, NSApp.isActive {
            let keyWindow = NSApp.keyWindow
            var observer: NSObjectProtocol?
            let stop: @MainActor () -> Void = {
                observer.map(NotificationCenter.default.removeObserver)
                observer = nil
            }
            observer = NotificationCenter.default.observeOnMain(NSApplication.didResignActiveNotification) { _ in
                stop()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    guard let keyWindow, keyWindow.isVisible else { return }
                    NSApp.activate(ignoringOtherApps: true)
                    keyWindow.makeKeyAndOrderFront(nil)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { stop() }
        }
        NSApp.setActivationPolicy(wanted)
    }

    /// アプリ全体に効く設定: 外観（SPEC 11.1）と、色として扱う範囲（5.3）
    static func applyGlobalSettings() {
        let s = AppModel.shared.settings
        // 値が変わったときだけ入れ直す（設定の保存のたびに、窓を描き直させない）
        let wanted: NSAppearance.Name? = switch s.appearance {
        case .system: nil
        case .light: .aqua
        case .dark: .darkAqua
        }
        if NSApp.appearance?.name != wanted { NSApp.appearance = wanted.flatMap(NSAppearance.init(named:)) }
        // macOS が出す文字（メニューの一部や検索欄のボタンなど）も、選んだ言語にそろえる（次に開いたときに効く）
        let languages: [String]? = switch s.language {
        case .system: nil
        case .ja: ["ja"]
        case .en: ["en"]
        }
        if UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?[DefaultsKey.appleLanguages] as? [String] != languages {
            if let languages { UserDefaults.standard.set(languages, forKey: DefaultsKey.appleLanguages) }
            else { UserDefaults.standard.removeObject(forKey: DefaultsKey.appleLanguages) }
        }
        let options = TextClassifier.ColorOptions(bareHex: s.bareHexColors, cssNames: s.cssColorNames)
        if TextClassifier.colorOptions != options {
            TextClassifier.colorOptions = options
            // 一覧の色見本を描き直す
            NotificationCenter.default.post(name: .historyChanged, object: nil)
        }
    }

    /// 起動中に、もう一度 ClipPeek を開いたとき（Dock のアイコンを押したときも）はパネルを出す
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        PanelController.shared.show()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppModel.shared.prepareForTermination()
    }

    private var signalSources: [DispatchSourceSignal] = []

    /// kill や pkill（scripts/build-app.sh の --install など）でも、保存してから終わる。
    /// シグナルでは applicationWillTerminate が呼ばれず、まとめ書きを待っている履歴と下書きが消えるため
    private func installTerminationSignals() {
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            // 既定の動き（すぐ終わる）を止める。SIG_IGN にすると、ここから起動する別のプロセスにも引き継がれるので、何もしない処理を入れる
            signal(sig) { _ in }
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .global(qos: .userInitiated))
            source.setEventHandler { @Sendable in
                // メインが固まっていて保存できないときも、終われるようにする
                DispatchQueue.global().asyncAfter(deadline: .now() + 4) { _exit(1) }
                DispatchQueue.main.async {
                    // 普通の終了の片付けの途中なら、そちらが保存して終わる
                    guard AppModel.shared.prepareForTermination() else { return }
                    CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
                    // NSApp.terminate は、確認の画面などを出している間は macOS が止めるので使わない
                    exit(0)
                }
            }
            source.resume()
            signalSources.append(source)
        }
    }

    private func registerShortcuts() {
        // 割り当ては設定で変えられる（SPEC 12.1）。スニペットのショートカットもあわせて登録する
        GlobalShortcutCenter.shared.start()
    }

    /// 初回起動（SPEC 4.5）: 何のために使うかを説明してから、許可を求める
    private func onboard() {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = L("ClipPeek へようこそ", "Welcome to ClipPeek")
        a.informativeText = L("""
        ClipPeek はメニューバーに常駐し、コピーした内容を履歴に残します。\(AppModel.shared.settings.shortcuts.shortcut(for: .panel)?.display ?? "⌃⌘V") でパネルを開き、選んで貼り付けます。

        次の 2 つの許可を使います。
        ・\(Permissions.accessibilityName): 選んだ項目を、元のアプリに自動で貼り付けるため（⌘V を送ります）。システム設定の「プライバシーとセキュリティ」にあります。
        ・クリップボードの読み取り: コピーした内容を履歴に記録するため。確認が出たら許可し、システム設定の「プライバシーとセキュリティ」で「常に許可」にしておくと、毎回の確認がなくなります。

        スクリーンショットなど、ほかのショートカットは設定で割り当てられます。\(AppModel.shared.settings.launchAtLogin ? "ログイン時に自動で起動します。これも設定でやめられます。" : "")

        履歴は暗号化して、この Mac の中にだけ保存します。
        """, """
        ClipPeek lives in the menu bar and keeps a history of what you copy. Press \(AppModel.shared.settings.shortcuts.shortcut(for: .panel)?.display ?? "⌃⌘V") to open the panel, then choose an item to paste.

        ClipPeek uses two permissions:
        • \(Permissions.accessibilityName): to paste the chosen item into the original app automatically (by sending ⌘V). You'll find it in Privacy & Security in System Settings.
        • Paste from Other Apps: to record what you copy in history. Allow it when asked, and set it to “Always allow” in Privacy & Security in System Settings so you aren't asked every time.

        You can assign other shortcuts, such as for screenshots, in Settings.\(AppModel.shared.settings.launchAtLogin ? " ClipPeek opens automatically when you log in; you can turn this off in Settings." : "")

        History is encrypted and stored only on this Mac.
        """)
        a.addButton(withTitle: L("「\(Permissions.accessibilityName)」の許可へ進む", "Continue to \(Permissions.accessibilityName)"))
        a.addButton(withTitle: L("あとで", "Later"))
        let r = a.runModal()
        if r == .alertFirstButtonReturn { AX.promptForTrust() }
        AppModel.shared.updateSettings { $0.didOnboard = true }
        if AppModel.shared.settings.launchAtLogin { LoginItem.set(true) }
        ClipboardMonitor.shared.start()
    }

    /// メニューバーを持たないアプリでも、設定画面などで ⌘C / ⌘V / ⌘W が使えるようにする
    private func installEditMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(ClosureMenuItem(title: L("パネルを開く", "Open Panel")) { PanelController.shared.show() })
        appMenu.addItem(ClosureMenuItem(title: L("エディタを開く", "Open Editor")) { EditorController.shared.openCurrentDraft() })
        appMenu.addItem(ClosureMenuItem(title: L("スクリーンショット（範囲）", "Screenshot (Selection)")) { ScreenshotController.shared.startRegion() })
        appMenu.addItem(ClosureMenuItem(title: L("スニペットを編集…", "Edit Snippets…")) { WindowManager.shared.showSnippets() })
        appMenu.addItem(ClosureMenuItem(title: L("設定…", "Settings…")) { WindowManager.shared.showSettings() })
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: L("ClipPeek を終了", "Quit ClipPeek"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)
        // ⌘W で手前のウインドウを閉じる。パネルとエディタは windowShouldClose で自分の閉じ方に回す
        let fileItem = NSMenuItem()
        let file = NSMenu(title: L("ファイル", "File"))
        file.addItem(withTitle: L("閉じる", "Close"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileItem.submenu = file
        main.addItem(fileItem)
        let editItem = NSMenuItem()
        let edit = NSMenu(title: L("編集", "Edit"))
        edit.addItem(withTitle: L("取り消す", "Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: L("やり直す", "Redo"), action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: L("カット", "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: L("コピー", "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: L("ペースト", "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: L("すべてを選択", "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        NSApp.mainMenu = main
    }
}

#if DEBUG
// 開発時の確認用: 注釈の描き方を PNG に書き出して終える（.build/debug/ClipPeek --annotation-selftest 出力先.png）
if let i = CommandLine.arguments.firstIndex(of: "--annotation-selftest"), CommandLine.arguments.count > i + 1 {
    exit(AnnotationSelfTest.run(output: CommandLine.arguments[i + 1]) ? 0 : 1)
}
// サブフォルダのまとめ表示を確かめる（.build/debug/ClipPeek --folder-selftest フォルダ）
if let i = CommandLine.arguments.firstIndex(of: "--folder-selftest"), CommandLine.arguments.count > i + 1 {
    let f = RegisteredFolder(name: "確認", path: CommandLine.arguments[i + 1], showDocuments: true, sort: .name, includeSubfolders: true)
    if case .ok(let entries) = FolderService.shared.listNow(f) {
        entries.forEach { print($0.searchName) }
        print("件数 \(entries.count)、上限で切った: \(FolderService.shared.truncated.contains(f.id))")
    }
    exit(0)
}
// 文字の読み取りと隠す候補を確かめる（.build/debug/ClipPeek --ocr-selftest 出力先.png [読み取る画像]）
if let i = CommandLine.arguments.firstIndex(of: "--ocr-selftest"), CommandLine.arguments.count > i + 1 {
    OCRSelfTest.run(output: CommandLine.arguments[i + 1], input: CommandLine.arguments.count > i + 2 ? CommandLine.arguments[i + 2] : nil)
    exit(0)
}
// 出力先などを付け忘れたときに、アプリとして起動して普段の履歴を開かないようにする
if let name = CommandLine.arguments.first(where: { $0.hasSuffix("-selftest") }) {
    print("\(name) の引数が足りないか、名前が違います（使い方は main.swift）")
    exit(2)
}
#endif

// 2 つ目の ClipPeek は動かさない（履歴を取り合って壊さないように）
guard SingleInstance.acquire() else {
    SingleInstance.showAlreadyRunning()
    exit(0)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    // Dock に出すかは、設定を読んでから決める（AppDelegate.applyDockIcon）
    app.setActivationPolicy(.accessory)
    // delegate は弱い参照なので、動いている間は持っておく
    withExtendedLifetime(delegate) { app.run() }
}
