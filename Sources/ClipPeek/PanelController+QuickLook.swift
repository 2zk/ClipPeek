import AppKit
import Carbon.HIToolbox
import ClipPeekCore
import QuickLookUI

extension PanelController {
    // MARK: - Quick Look（SPEC 6.4）

    /// パネルが出した Quick Look が見えているか（小窓が出したものは含めない）
    var quickLookVisible: Bool { QuickLookOwnership.isVisible(for: self) }

    /// Quick Look を見せているか、見せる用意をしている
    var quickLookWanted: Bool { quickLookVisible || (quickLookContents != nil && !quickLookPresented) }

    /// 選んだ行を、Quick Look で見せるか、パネルの中のプレビューで見せるか
    func quickLookSelection(_ rows: [PanelRow]) -> QuickLookSelection {
        QuickLookSelection(rows: rows.map { row in
            switch row {
            case .file(let f): return .folderFile(path: f.url.path)
            case .item(let i): return .item(i)
            case .snippet, .snippetFolder: return .other
            }
        }, exists: FileProbe.shared.exists)
    }

    /// 選んだものを Quick Look で見せる。見せている間に呼ぶと、中身を選び直したものに替える。
    /// 履歴の画像は暗号化してあるので、裏で写しを作ってから見せる（それまでは前のものを見せておく）
    func showQuickLook() {
        // 閉じた知らせが来ないまま閉じていたら、片付けてから始める
        if quickLookPresented, !quickLookVisible { endQuickLookSession() }
        let contents: [QuickLookContent]
        switch quickLookSelection(selectedRows) {
        case .panel, .unavailable:
            closeQuickLook()
            return
        case .checking:
            // 分かったら一覧が読み直され、refreshQuickLook からもう一度ここに来る
            contents = []
            if !quickLookVisible, quickLookWaitingRows == nil {
                quickLookWaitingRows = selectedRows.map(\.id)
                HUD.shared.show(L("ファイルを確かめています…", "Checking the file…"))
            }
        case .ready(let c):
            contents = c
            quickLookWaitingRows = nil
        }
        guard contents != quickLookContents else { return }
        quickLookContents = contents
        guard !contents.isEmpty else { return }
        QuickLookTemp.shared.onRemoveAll = { [weak self] in self?.closeQuickLook() }
        let copies = contents.compactMap { c -> QuickLookTemp.Copy? in
            guard case .copy(let blob, let name) = c else { return nil }
            return .init(blob: blob, name: ScreenshotNaming.shortened(ScreenshotNaming.sanitize(name ?? L("画像", "Image"))))
        }
        guard !copies.isEmpty else {
            // 実際のファイルだけなら、待たずに見せる
            presentQuickLook(contents.compactMap { if case .file(let path) = $0 { URL(fileURLWithPath: path) } else { nil } })
            QuickLookTemp.shared.clear()
            return
        }
        QuickLookTemp.shared.prepare(copies, read: model.blobReader) { [weak self] made in
            guard let self, self.quickLookContents == contents else { return }
            let urls = contents.compactMap { c -> URL? in
                switch c {
                case .file(let path): return URL(fileURLWithPath: path)
                case .copy(let blob, _): return made[blob]
                }
            }
            guard !urls.isEmpty else {
                self.closeQuickLook()
                HUD.shared.show(L("画像を読み込めませんでした", "Couldn’t load the image"))
                return
            }
            self.presentQuickLook(urls)
        }
    }

    private func presentQuickLook(_ urls: [URL]) {
        guard !urls.isEmpty, window.isVisible, let ql = QLPreviewPanel.shared() else { closeQuickLook(); return }
        guard !quickLookVisible else {
            guard urls != quickLook.urls else { return }
            quickLook.urls = urls
            ql.reloadData()
            QuickLookOwnership.applyFrameColor(ql)
            return
        }
        quickLook.urls = urls
        quickLookPresented = true
        let session = quickLookSession
        quickLook.onKey = { [weak self] e in self?.handleKey(e) ?? false }
        window.onQuickLookEnded = { [weak self] in self?.quickLookEnded(session: session) }
        watchOutsideClicks()
        window.quickLookSource = quickLook
        // ClipPeek は手前のアプリにならないので、隠れないようにし、パネルより前に出す
        ql.hidesOnDeactivate = false
        ql.level = NSWindow.Level(rawValue: window.level.rawValue + 1)
        QuickLookOwnership.owner = self
        ql.updateController()
        // キー入力はパネルが受け持ち、Quick Look は見せるだけにする。
        // ClipPeek は手前のアプリにならないので、Quick Look の窓がキーを取ると、キーは貼り付け先のアプリ（エディタなど）に戻ってしまう。
        // パネルは手前のアプリを変えずにキーを受けられるので、↑↓←→・Space・Esc はパネルの操作になり、Quick Look の中身は選択に合わせて変わる
        watchQuickLookKeys()
        ql.orderFront(nil)
        ql.reloadData()
        keepKeyInPanel()
        // Quick Look は中身を読み込むときに見た目を決め直すので、色は読み込んだ後に付ける（FloatPeek と同じ順）
        QuickLookOwnership.applyFrameColor(ql)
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

    /// パネルに確認の画面を付けている
    private var showsSheet: Bool { suppressClose || window.attachedSheet != nil }

    /// Quick Look の窓がキーを取ったら、パネルに取り返す（Quick Look の閉じるボタンなどを押した後も、パネルのキーが効くように）
    func keepKeyInPanel() {
        guard window.isVisible, !window.isKeyWindow else { return }
        // パネルに付けた確認の画面（ゴミ箱に入れるときなど）には、キーを渡しておく
        guard !showsSheet else { return }
        // ClipPeek のほかの窓（⌘E で開いた注釈エディタなど）に移ったときは、キーを取り返さず、その窓を隠さないよう Quick Look を閉じる。
        // 固定していなければ、ほかの窓に移ったときと同じくパネルも閉じる
        if let key = NSApp.keyWindow, !(key is QLPreviewPanel) {
            if fixed { closeQuickLook() } else { close() }
            return
        }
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

    func keepQuickLookBesidePanel() {
        if quickLookVisible { QuickLookOwnership.keep(beside: window) }
    }

    func watchOutsideClicks() {
        guard outsideClickMonitor == nil else { return }
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            let location = NSEvent.mouseLocation
            DispatchQueue.main.async {
                guard let self, self.quickLookVisible, !self.suppressClose else { return }
                // Quick Look の中身は macOS の別のプロセスが描くので、その中のクリックもここに届く。閉じずに、キーだけパネルに戻す
                if NSMouseInRect(location, QLPreviewPanel.shared().frame, false) { self.keepKeyInPanel(); return }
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
    func quickLookEnded(session: Int) {
        // ClipPeek のほかの窓（注釈エディタなど）に移ったときは、窓が残っていても中身を差し替えられないので閉じる
        // （パネルに確認の画面を付けている間は、答えた後に見続けられるよう閉じない）
        if session == quickLookSession, !(quickLookVisible && showsSheet) { closeQuickLook() }
        DispatchQueue.main.async { [weak self] in self?.keepKeyInPanel() }
    }

    /// 見張りと、見せるために作った写しを片付ける
    private func endQuickLookSession() {
        quickLookSession += 1
        quickLookContents = nil
        quickLookWaitingRows = nil
        quickLookPresented = false
        stopWatchingOutsideClicks()
        stopWatchingQuickLookKeys()
        stopWatchingQuickLookFrame()
        window.quickLookSource = nil
        if QuickLookOwnership.owner === self { QuickLookOwnership.owner = nil }
        QuickLookTemp.shared.clear()
    }

    /// 選び直したときに Quick Look の中身を合わせる（文字など、Quick Look で見せないものを選んだら閉じる）
    func refreshQuickLook() {
        // 閉じた知らせが来ないまま閉じていたら、写しを残さないよう片付ける
        if quickLookPresented, !quickLookVisible { endQuickLookSession() }
        guard quickLookWanted else { return }
        // 確かめている間に選び直したら、後で突然開かないよう、待つのをやめる
        if let waiting = quickLookWaitingRows, waiting != selectedRows.map(\.id) { closeQuickLook(); return }
        showQuickLook()
    }

    /// Quick Look を閉じる。見せる用意をしている途中なら、それもやめる
    func closeQuickLook() {
        guard quickLookVisible || quickLookContents != nil else { return }
        if quickLookVisible { QLPreviewPanel.shared().orderOut(nil) }
        // 閉じた後にパネルへキーを戻すのは quickLookEnded で行う。呼ばれなかったときのために、片付けはここでも行う
        endQuickLookSession()
    }

    func toggleLargePreview() {
        largePreview.toggle()
        previewHeight.constant = largePreview ? max(260, window.frame.height * 0.6) : 170
    }
}
