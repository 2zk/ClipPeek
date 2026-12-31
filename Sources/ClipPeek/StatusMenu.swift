import AppKit
import ClipPeekCore

/// メニューバーのアイコンとメニュー（SPEC 4.1）。パネルの「…」メニュー（⌘J）にも同じ項目を出す。
final class StatusMenu: NSObject {
    static let shared = StatusMenu()
    private var item: NSStatusItem?
    private var flashWork: DispatchWorkItem?

    func install() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = Self.currentImage
        item.button?.setAccessibilityLabel("ClipPeek")
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        self.item = item
        NotificationCenter.default.addObserver(self, selector: #selector(statusChanged(_:)), name: .statusChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: .settingsChanged, object: nil)
        settingsChanged()
    }

    private func icon(_ name: String) -> NSImage? {
        let img = NSImage(systemSymbolName: name, accessibilityDescription: "ClipPeek")
        img?.isTemplate = true
        return img
    }

    @objc private func settingsChanged() {
        item?.isVisible = AppModel.shared.settings.showMenuBarIcon
        item?.button?.image = Self.currentImage
        item?.button?.setAccessibilityLabel(AppModel.shared.temporaryMode ? L("ClipPeek（一時履歴モード）", "ClipPeek (Temporary History Mode)") : "ClipPeek")
    }

    @objc private func statusChanged(_ note: Notification) {
        item?.button?.image = Self.currentImage
        // 記録しなかったときは、アイコンで短く知らせる
        if let reason = note.object as? PrivacyFilter.Reason, reason != .paused {
            flashWork?.cancel()
            item?.button?.image = icon("exclamationmark.circle")
            item?.button?.toolTip = L("記録しませんでした: \(reason.rawValue)", "Not recorded: \(T(reason.rawValue))")
            let work = DispatchWorkItem { [weak self] in
                self?.item?.button?.image = Self.currentImage
                self?.item?.button?.toolTip = nil
            }
            flashWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
        }
    }

    /// いまの状態のアイコン。アプリのアイコンと同じ「C のクリップ」で、
    /// 一時履歴モードと記録の一時停止は瞳の形を変えて見分けられるようにする（SPEC 10 章）
    static var currentImage: NSImage {
        let model = AppModel.shared
        let state: MenuBarIcon.State = model.temporaryMode ? .temporary : model.pause.isActive ? .paused : .normal
        return MenuBarIcon.image(state, accessibilityDescription: "ClipPeek")
    }

    static func buildMenu(forPanel: Bool) -> NSMenu {
        let menu = NSMenu()
        rebuild(menu, forPanel: forPanel)
        return menu
    }

    static func rebuild(_ menu: NSMenu, forPanel: Bool) {
        menu.removeAllItems()
        let model = AppModel.shared
        if let label = model.pause.label {
            let info = NSMenuItem(title: label, action: nil, keyEquivalent: "")
            info.isEnabled = false
            menu.addItem(info)
            menu.addItem(.separator())
        }
        if let version = Updater.shared.pendingVersion {
            menu.addItem(ClosureMenuItem(title: L("ClipPeek \(version) にアップデート…", "Update to ClipPeek \(version)…")) { Updater.shared.check() })
            menu.addItem(.separator())
        }
        if !forPanel {
            menu.addItem(ClosureMenuItem(title: L("パネルを開く", "Open Panel"), shortcut: .panel) { PanelController.shared.show() })
            menu.addItem(ClosureMenuItem(title: L("エディタを開く", "Open Editor"), shortcut: .editor) { EditorController.shared.toggle() })
        }
        let peek = ClosureMenuItem(title: L("フォルダ常時表示", "Always-Visible Folder"), shortcut: .folderPeek) { FolderPeekController.shared.toggle() }
        peek.state = FolderPeekController.shared.wanted ? .on : .off
        menu.addItem(peek)
        menu.addItem(ClosureMenuItem(title: L("スニペットを編集…", "Edit Snippets…")) {
            WindowManager.shared.showSnippets(from: forPanel ? PanelController.shared.window.frame : nil)
        })
        menu.addItem(.separator())
        let later = { (action: @escaping @MainActor () -> Void) in Self.afterMenuCloses(forPanel: forPanel, action) }
        menu.addItem(ClosureMenuItem(title: L("スクリーンショット（範囲）", "Screenshot (Selection)"), shortcut: .screenshotRegion, handler: later { ScreenshotController.shared.startRegion() }))
        menu.addItem(ClosureMenuItem(title: L("画面の文字を読み取る", "Capture Text from Screen"), shortcut: .screenText, handler: later { ScreenshotController.shared.startTextRecognition() }))
        menu.addItem(ClosureMenuItem(title: L("画面の色を取る（スポイト）", "Pick Color from Screen (Eyedropper)"), shortcut: .colorPick, handler: later { ColorPicker.start() }))
        let more = NSMenuItem(title: L("スクリーンショット（そのほか）", "More Screenshots"), action: nil, keyEquivalent: "")
        more.submenu = screenshotMenu(forPanel: forPanel)
        menu.addItem(more)
        menu.addItem(.separator())

        let clear = NSMenuItem(title: L("履歴を消す", "Clear History"), action: nil, keyEquivalent: "")
        clear.submenu = clearMenu()
        menu.addItem(clear)

        let temp = ClosureMenuItem(title: L("一時履歴モード", "Temporary History Mode"), shortcut: .temporaryMode) {
            model.toggleTemporaryMode()
        }
        temp.state = model.temporaryMode ? .on : .off
        menu.addItem(temp)

        let pause = NSMenuItem(title: L("記録の一時停止", "Pause Recording"), action: nil, keyEquivalent: "")
        let pm = NSMenu()
        pm.addItem(ClosureMenuItem(title: L("次の 1 回だけ", "Next Copy Only")) { model.pause = .once })
        pm.addItem(ClosureMenuItem(title: L("5 分", "5 Minutes")) { model.pause = .until(Date().addingTimeInterval(300)) })
        pm.addItem(ClosureMenuItem(title: L("1 時間", "1 Hour")) { model.pause = .until(Date().addingTimeInterval(3600)) })
        pm.addItem(ClosureMenuItem(title: L("再開するまで", "Until Resumed")) { model.pause = .indefinite })
        if model.pause.isActive {
            pm.addItem(.separator())
            pm.addItem(ClosureMenuItem(title: L("再開する", "Resume")) { model.pause = .none })
        }
        pause.submenu = pm
        menu.addItem(pause)
        menu.addItem(.separator())
        menu.addItem(forPanel
            ? ClosureMenuItem(title: L("設定…", "Settings…"), keyEquivalent: ",") { WindowManager.shared.showSettings(from: PanelController.shared.window.frame) }
            : ClosureMenuItem(title: L("設定…", "Settings…"), shortcut: .settings) { WindowManager.shared.showSettings() })
        if !forPanel {
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem(title: L("ClipPeek を終了", "Quit ClipPeek")) { NSApp.terminate(nil) })
        }
    }

    /// メニューを閉じてから撮る（メニューが写り込まないように）。パネルの「…」メニューからは、パネルも閉じてから撮る
    private static func afterMenuCloses(forPanel: Bool, _ action: @escaping @MainActor () -> Void) -> @MainActor () -> Void {
        {
            if forPanel { PanelController.shared.closeForCapture() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { action() }
        }
    }

    /// ウィンドウ・画面全体・数秒後・前回の範囲（SPEC 8.1）。メニューを閉じてから撮る
    static func screenshotMenu(forPanel: Bool) -> NSMenu {
        let m = NSMenu()
        let later = { (action: @escaping @MainActor () -> Void) in afterMenuCloses(forPanel: forPanel, action) }
        m.addItem(ClosureMenuItem(title: L("ウィンドウ", "Window"), shortcut: .screenshotWindow, handler: later { ScreenshotController.shared.startWindow() }))
        if NSScreen.screens.count > 1 {
            // ディスプレイが複数あるときは、どの画面を撮るかを選べる（SPEC 8.1）
            let whole = NSMenuItem(title: L("画面全体", "Entire Screen") + GlobalShortcutCenter.hint(.screenshotFull), action: nil, keyEquivalent: "")
            let sub = NSMenu()
            sub.addItem(ClosureMenuItem(title: L("ポインタのある画面", "Screen with Pointer"), handler: later { ScreenshotController.shared.captureFullScreen() }))
            sub.addItem(.separator())
            for screen in NSScreen.screens {
                let id = ScreenshotController.displayID(of: screen)
                sub.addItem(ClosureMenuItem(title: screen.localizedName, handler: later { ScreenshotController.shared.captureFullScreen(display: id) }))
            }
            whole.submenu = sub
            m.addItem(whole)
        } else {
            m.addItem(ClosureMenuItem(title: L("画面全体", "Entire Screen"), shortcut: .screenshotFull, handler: later { ScreenshotController.shared.captureFullScreen() }))
        }
        m.addItem(ClosureMenuItem(title: L("前回の範囲で撮り直す", "Capture Previous Area Again"), shortcut: .screenshotRetake, handler: later { ScreenshotController.shared.retakeLastRegion() }))
        m.addItem(.separator())
        for s in ScreenshotSettings.delayChoices {
            m.addItem(ClosureMenuItem(title: L("\(s) 秒後に撮る（範囲）", "Capture Selection in \(s) Seconds"), handler: later { ScreenshotController.shared.startDelayed(seconds: s) }))
        }
        return m
    }

    static func clearMenu() -> NSMenu {
        let m = NSMenu()
        let model = AppModel.shared
        m.addItem(ClosureMenuItem(title: L("直近 5 分", "Last 5 Minutes")) { model.clearRecent(.last(300)) })
        m.addItem(ClosureMenuItem(title: L("直近 15 分", "Last 15 Minutes")) { model.clearRecent(.last(900)) })
        m.addItem(ClosureMenuItem(title: L("直近 1 時間", "Last Hour")) { model.clearRecent(.last(3600)) })
        m.addItem(ClosureMenuItem(title: L("今日", "Today")) { model.clearRecent(.today) })
        m.addItem(.separator())
        m.addItem(ClosureMenuItem(title: L("すべて…", "All…")) {
            // 読めなかったデータも消すときは、中に以前のスニペットがあるかもしれないので、確認をオフにしていても聞く
            let clearsUnreadable = model.clearsUnreadable
            if model.settings.confirmClearAll || clearsUnreadable {
                let a = NSAlert()
                a.messageText = L("履歴をすべて消しますか？", "Clear all history?")
                a.informativeText = L("ピン留めした項目、スニペット、エディタの下書きは残ります。消した履歴は戻せません。", "Pinned items, snippets, and editor drafts are kept. Cleared history can’t be restored.")
                if clearsUnreadable {
                    a.informativeText += "\n\n" + L("読めずに別の場所へ残していたデータも消します。以前のスニペットや下書きが入っていることがあります。", "Data that couldn’t be read and was set aside will also be deleted. It may include earlier snippets and drafts.")
                }
                a.addButton(withTitle: L("すべて消す", "Clear All"))
                a.addButton(withTitle: L("キャンセル", "Cancel"))
                a.buttons.first?.hasDestructiveAction = true
                NSApp.activate(ignoringOtherApps: true)
                guard a.runModal() == .alertFirstButtonReturn else { return }
            }
            model.clearRecent(.all, includingUnreadable: clearsUnreadable)
        })
        return m
    }
}

extension StatusMenu: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        StatusMenu.rebuild(menu, forPanel: false)
    }
}
