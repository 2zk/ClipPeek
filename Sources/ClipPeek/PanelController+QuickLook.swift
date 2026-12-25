import AppKit
import Carbon.HIToolbox
import ClipPeekCore
import QuickLookUI

extension PanelController {
    // MARK: - Quick Look（SPEC 6.4）

    var quickLookVisible: Bool {
        QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible
    }

    func toggleQuickLook() {
        if quickLookVisible { closeQuickLook() } else { showQuickLook() }
    }

    func showQuickLook() {
        let urls = selectedFiles.map(\.url)
        guard !urls.isEmpty, let ql = QLPreviewPanel.shared() else { return }
        quickLook.urls = urls
        quickLook.onKey = { [weak self] e in self?.handleKey(e) ?? false }
        window.onQuickLookEnded = { [weak self] in self?.quickLookEnded() }
        watchOutsideClicks()
        window.quickLookSource = quickLook
        // ClipPeek は手前のアプリにならないので、隠れないようにし、パネルより前に出す
        ql.hidesOnDeactivate = false
        ql.level = NSWindow.Level(rawValue: window.level.rawValue + 1)
        ql.updateController()
        // キー入力はパネルが受け持ち、Quick Look は見せるだけにする。
        // ClipPeek は手前のアプリにならないので、Quick Look の窓がキーを取ると、キーは貼り付け先のアプリ（エディタなど）に戻ってしまう。
        // パネルは手前のアプリを変えずにキーを受けられるので、↑↓←→・Space・Esc はパネルの操作になり、Quick Look の中身は選択に合わせて変わる
        watchQuickLookKeys()
        ql.orderFront(nil)
        ql.reloadData()
        keepKeyInPanel()
        // Quick Look は中身を読み込むときに見た目を決め直すので、色は読み込んだ後に付ける（FloatPeek と同じ順）
        applyQuickLookFrameColor(ql)
        watchQuickLookFrame(ql)
        keepQuickLookBesidePanel()
        // 開く動きの後に Quick Look が大きさを決め直すことがあるので、少し後にも確かめる
        DispatchQueue.main.async { [weak self] in self?.keepQuickLookBesidePanel() }
    }

    /// パネルがキーを失ったのは、Quick Look の窓がキーを取ったためか。
    /// キー操作で Quick Look を開いたとき（マウスを押していない）と、Quick Look の窓の中をクリックしたときに限る。
    /// ほかのアプリをクリックしたときは取り返さない（そのアプリで打つ文字がパネルに入らないように）
    var quickLookTookKey: Bool {
        guard NSEvent.pressedMouseButtons != 0 else { return true }
        return NSMouseInRect(NSEvent.mouseLocation, QLPreviewPanel.shared().frame, false)
    }

    /// Quick Look の窓がキーを取ったら、パネルに取り返す（Quick Look の閉じるボタンなどを押した後も、パネルのキーが効くように）
    func keepKeyInPanel() {
        guard window.isVisible, !window.isKeyWindow else { return }
        window.makeKey()
    }

    /// Finder と同じく、Quick Look を見ながら矢印キーで選び直せるようにする（SPEC 6.4）。
    /// ふだんはパネルがキーを受けるので、ここで受けるのは、ClipPeek が手前のアプリのとき（Dock から開いたときなど）に
    /// Quick Look の窓へ届いたキーだけ。その矢印キーを、Quick Look が使う前にパネルの操作に回す。
    /// ほかのキー（⌘C、Delete、Return など）は Quick Look に先に渡し、Quick Look が使わなければ QuickLookSource.onKey でパネルに回る
    func watchQuickLookKeys() {
        guard quickLookKeyMonitor == nil else { return }
        quickLookKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, self.quickLookVisible, let ql = e.window as? QLPreviewPanel else { return e }
            guard Self.takesBeforeQuickLook(e, in: ql, itemCount: self.quickLook.urls.count) else { return e }
            return self.handleKey(e) ? nil : e
        }
    }

    /// Quick Look より先にパネルで受けるキーか。修飾なしか ⇧ だけの矢印キーに限る。
    /// Quick Look の中で文字を選んだり書き込んだりしているときと、複数のファイルを開いているときの ←→（Quick Look の中で順に見る）は渡す
    static func takesBeforeQuickLook(_ e: NSEvent, in ql: QLPreviewPanel, itemCount: Int) -> Bool {
        let mods = e.modifierFlags.intersection([.command, .control, .option, .shift])
        guard mods.isEmpty || mods == .shift else { return false }
        let code = Int(e.keyCode)
        let horizontal = [kVK_LeftArrow, kVK_RightArrow].contains(code)
        guard horizontal || [kVK_UpArrow, kVK_DownArrow].contains(code) else { return false }
        if horizontal, itemCount > 1 { return false }
        if ql.firstResponder is NSText || (ql.firstResponder as? NSTextInputClient)?.hasMarkedText() == true { return false }
        return true
    }

    func stopWatchingQuickLookKeys() {
        if let m = quickLookKeyMonitor { NSEvent.removeMonitor(m) }
        quickLookKeyMonitor = nil
    }

    /// Quick Look とパネルの窓の位置・大きさの変化を見張る
    func watchQuickLookFrame(_ ql: QLPreviewPanel) {
        guard quickLookFrameObservers.isEmpty else { return }
        let center = NotificationCenter.default
        let names = [NSWindow.didResizeNotification, NSWindow.didMoveNotification]
        // Quick Look 自身が大きさを変えた（画像を切り替えたときなど）。
        // 利用者がドラッグで動かしたり広げたりしている間は、その操作を優先して直さない
        quickLookFrameObservers = names.map { name in
            center.observeOnMain(name, object: ql) { [weak self] _ in
                guard !ql.inLiveResize, NSEvent.pressedMouseButtons == 0 else { return }
                self?.keepQuickLookBesidePanel()
            }
        }
        // パネルを動かした・大きくした（大きなプレビューなど）ときも、重なれば Quick Look をずらす
        quickLookFrameObservers += names.map { name in
            center.observeOnMain(name, object: window) { [weak self] _ in
                self?.keepQuickLookBesidePanel()
            }
        }
        // Quick Look の窓がキーを取ったら（クリックしたときなど）、パネルに取り返す
        quickLookFrameObservers.append(center.observeOnMain(NSWindow.didBecomeKeyNotification, object: ql) { [weak self] _ in
            DispatchQueue.main.async { [weak self] in self?.keepKeyInPanel() }
        })
    }

    func stopWatchingQuickLookFrame() {
        quickLookFrameObservers.forEach(NotificationCenter.default.removeObserver)
        quickLookFrameObservers = []
    }

    /// Quick Look の窓がパネルに重なっていたら、画面の空いている側（左右、足りなければ上下）へずらす。
    /// 入りきらないときは、縦横の比を保ったまま縮める。どこにも置けないときはそのままにする
    func keepQuickLookBesidePanel() {
        guard quickLookVisible, let ql = QLPreviewPanel.shared(), ql.styleMask.contains(.fullScreen) == false else { return }
        let panel = window.frame
        guard ql.frame.intersects(panel), let screen = window.screen ?? NSScreen.main else { return }
        guard let frame = QuickLookPlacement.frame(for: ql.frame.size, beside: panel, in: screen.visibleFrame) else { return }
        guard frame != ql.frame else { return }
        ql.setFrame(frame, display: true, animate: false)
    }

    /// 枠の色（SPEC 6.4）。FloatPeek と同じく、窓の背景に色を付けてタイトルバーを透かし、画像の周りを色の枠にする。
    /// Quick Look の窓はアプリで 1 つを使い回すので、初めて色を付ける前の見た目を覚えておき、色を付けないときはそれに戻す。
    /// 一度も色を付けていなければ触らない
    func applyQuickLookFrameColor(_ ql: QLPreviewPanel) {
        let s = model.settings
        if s.quickLookFrameColored {
            if quickLookOriginalLook == nil {
                quickLookOriginalLook = (ql.titlebarAppearsTransparent, ql.backgroundColor)
            }
            ql.titlebarAppearsTransparent = true
            ql.backgroundColor = NSColor(rgba: s.quickLookFrameColor)
        } else if let original = quickLookOriginalLook {
            ql.titlebarAppearsTransparent = original.titlebarTransparent
            ql.backgroundColor = original.background
        }
    }

    /// Quick Look に出している複数のファイルの中で、前後のものを見る（端まで行ったら反対の端へ）
    func stepQuickLook(_ delta: Int) {
        let ql = QLPreviewPanel.shared()!
        let count = quickLook.urls.count
        guard count > 1 else { return }
        ql.currentPreviewItemIndex = ((ql.currentPreviewItemIndex + delta) % count + count) % count
    }

    func watchOutsideClicks() {
        guard outsideClickMonitor == nil else { return }
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.quickLookVisible, !self.suppressClose else { return }
                // ほかのアプリに移った。固定中は Quick Look だけ閉じる
                if self.fixed { self.closeQuickLook() } else { self.close() }
            }
        }
    }

    func stopWatchingOutsideClicks() {
        if let m = outsideClickMonitor { NSEvent.removeMonitor(m) }
        outsideClickMonitor = nil
    }

    /// Quick Look が閉じた。自分の閉じるボタンや検索中の Space で閉じたときも、キー入力をパネルに戻す
    func quickLookEnded() {
        stopWatchingOutsideClicks()
        stopWatchingQuickLookKeys()
        stopWatchingQuickLookFrame()
        window.quickLookSource = nil
        window.onQuickLookEnded = nil
        DispatchQueue.main.async { [weak self] in self?.keepKeyInPanel() }
    }

    /// 選び直したときに Quick Look の中身を合わせる
    func refreshQuickLook() {
        guard quickLookVisible else { return }
        let urls = selectedFiles.map(\.url)
        guard !urls.isEmpty else { closeQuickLook(); return }
        guard urls != quickLook.urls else { return }
        quickLook.urls = urls
        let ql = QLPreviewPanel.shared()!
        ql.reloadData()
        applyQuickLookFrameColor(ql)
    }

    func closeQuickLook() {
        if quickLookVisible { QLPreviewPanel.shared().orderOut(nil) }
        // 閉じた後の後始末（パネルにキーを戻すなど）は quickLookEnded で行う。呼ばれなかったときのためにここでも外す
        stopWatchingOutsideClicks()
        stopWatchingQuickLookKeys()
        stopWatchingQuickLookFrame()
        window.quickLookSource = nil
    }

    func toggleLargePreview() {
        largePreview.toggle()
        previewHeight.constant = largePreview ? max(260, window.frame.height * 0.6) : 170
    }
}
