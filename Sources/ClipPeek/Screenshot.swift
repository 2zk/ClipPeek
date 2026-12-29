import AppKit
import ClipPeekCore
import ScreenCaptureKit

// MARK: - 撮影（SPEC 8.1）

/// 範囲・ウィンドウ・画面全体を撮る。範囲とウィンドウは、先に全部の画面を撮っておき、止まった画面の上で選ぶ。
final class ScreenshotController {
    static let shared = ScreenshotController()

    struct Shot {
        let screen: NSScreen
        let image: CGImage
        /// 画像の px ÷ 画面のポイント（Retina は 2）
        let scale: CGFloat
        let displayID: CGDirectDisplayID
    }

    /// 撮れるウィンドウ。frame は左下原点の画面座標
    struct WindowTarget {
        let window: SCWindow
        let frame: CGRect
        let title: String
    }

    enum Mode { case region, window }
    /// 撮った画像をどうするか。text は写っている文字を読み取ってコピーする（SPEC 8.4）
    enum Purpose { case capture, text }
    enum CaptureError: Error { case noDisplay, timeout }

    private var overlays: [SelectionWindow] = []
    /// 許可の案内から範囲の確定・取り消しまでの間 true。連打で二重に始めないため
    private var busy = false {
        // 撮影を終えた（撮った・やめた）ことを知らせる。撮影のために隠した固定パネルを戻すため
        didSet { if oldValue, !busy { NotificationCenter.default.post(name: .captureSessionEnded, object: nil) } }
    }
    /// 撮影を始めたときに手前にあったアプリ（ファイル名の {{app}}）
    private var frontAppName: String?
    private(set) var mode: Mode = .region
    private(set) var purpose: Purpose = .capture
    /// 手前から順に並べた、撮れるウィンドウ
    private(set) var windowTargets: [WindowTarget] = []
    private var countdown: CountdownWindow?

    private static let captureTimeout: TimeInterval = 5

    func startRegion() { start(.region) }
    func startWindow() { start(.window) }
    /// 範囲を選んで、写っている文字をコピーする（SPEC 8.4）
    func startTextRecognition() { start(.region, purpose: .text) }

    private func start(_ startMode: Mode, purpose: Purpose = .capture) {
        guard !busy else { return }
        busy = true
        guard ensurePermission() else { busy = false; return }
        frontAppName = FocusTracker.shared.currentExternalFrontmost()?.localizedName
        mode = startMode
        self.purpose = purpose
        Task { @MainActor in
            do {
                let (shots, content) = try await Self.captureWithTimeout()
                guard !shots.isEmpty else { throw CaptureError.noDisplay }
                self.windowTargets = Self.windowTargets(content)
                self.showOverlays(shots)
            } catch {
                self.busy = false
                self.reportFailure(error)
            }
        }
    }

    private func reportFailure(_ error: Error) {
        NSLog("ClipPeek: 撮影に失敗 \(error)")
        let message = (error as? CaptureError) == .timeout
            ? L("画面を撮れませんでした（応答がありません）。もう一度お試しください", "Couldn't capture the screen (no response). Please try again.")
            : L("画面を撮れませんでした。「\(Permissions.screenCaptureName)」で ClipPeek を許可してください。許可した直後は、ClipPeek を開き直すと撮れるようになります", "Couldn't capture the screen. Allow ClipPeek in “\(Permissions.screenCaptureName)”. After allowing it, relaunch ClipPeek to capture.")
        HUD.shared.show(message, actionTitle: L("システム設定を開く", "Open System Settings"), duration: 6) { Permissions.openScreenCaptureSettings() }
    }

    // MARK: 画面全体・前回の範囲・数秒後

    /// 画面全体を撮る。画面を指定しなければ、ポインタのある画面（SPEC 8.1）
    func captureFullScreen(display: CGDirectDisplayID? = nil) {
        guard !busy else { return }
        busy = true
        guard ensurePermission() else { busy = false; return }
        let appName = FocusTracker.shared.currentExternalFrontmost()?.localizedName
        let mouse = NSEvent.mouseLocation
        Task { @MainActor in
            defer { self.busy = false }
            do {
                let (shots, _) = try await Self.captureWithTimeout()
                let chosen = display.flatMap { id in shots.first { Self.displayID(of: $0.screen) == id } }
                guard let shot = chosen ?? shots.first(where: { NSMouseInRect(mouse, $0.screen.frame, false) }) ?? shots.first else { throw CaptureError.noDisplay }
                ScreenshotOutput.deliver(shot.image, scale: shot.scale, screen: shot.screen, appName: appName)
            } catch {
                self.reportFailure(error)
            }
        }
    }

    static func displayID(of screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    /// 前回と同じ範囲をすぐに撮る。ディスプレイの構成が変わっていたら、普通の範囲選択にする
    func retakeLastRegion() {
        guard !busy else { return }
        guard let data = UserDefaults.standard.data(forKey: DefaultsKey.lastScreenshotRegion),
              let last = try? JSONDecoder().decode(LastRegion.self, from: data) else {
            HUD.shared.show(L("前回の範囲がありません。範囲を選んで撮ります", "No previous area. Select an area to capture."))
            return startRegion()
        }
        busy = true
        guard ensurePermission() else { busy = false; return }
        let appName = FocusTracker.shared.currentExternalFrontmost()?.localizedName
        Task { @MainActor in
            do {
                let (shots, _) = try await Self.captureWithTimeout()
                guard let shot = shots.first(where: { last.matches(displayID: $0.displayID, screenFrame: $0.screen.frame) }) else {
                    self.busy = false
                    HUD.shared.show(L("画面の構成が変わったので、範囲を選び直してください", "The display arrangement changed. Please select the area again."))
                    return self.startRegion()
                }
                self.busy = false
                let px = SelectionGeometry.pixelRect(for: last.rect, viewHeight: shot.screen.frame.height, scale: shot.scale,
                                                     imageSize: CGSize(width: shot.image.width, height: shot.image.height))
                guard let cropped = shot.image.cropping(to: px) else { return }
                ScreenshotOutput.deliver(cropped, scale: shot.scale, screen: shot.screen, appName: appName)
            } catch {
                self.busy = false
                self.reportFailure(error)
            }
        }
    }

    /// 数秒後に範囲を選ぶ。その間にメニューを開いておける
    func startDelayed(seconds: Int) {
        guard !busy, countdown == nil else { return }
        countdown = CountdownWindow(seconds: seconds) { [weak self] finished in
            self?.countdown = nil
            if finished { self?.startRegion() } else { NotificationCenter.default.post(name: .captureSessionEnded, object: nil) }
        }
    }

    // MARK: 許可と撮影

    /// 初めてのときは、何に使うかを説明してから許可を求める（SPEC 13.1）。
    /// macOS は、起動中に許可されても開き直すまで「未許可」と答えることがあるので、
    /// 一度求めた後は撮影を試し、撮れなかったときに案内する。
    private func ensurePermission() -> Bool {
        if CGPreflightScreenCaptureAccess() || UserDefaults.standard.bool(forKey: DefaultsKey.didRequestScreenCapture) { return true }
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = L("スクリーンショットには「\(Permissions.screenCaptureName)」の許可が必要です", "Screenshots require “\(Permissions.screenCaptureName)” permission")
        a.informativeText = L("""
        画面を撮るために、macOS の「\(Permissions.screenCaptureName)」の許可を使います。撮った画像は、この Mac の中でだけ扱います。

        許可したあと、ClipPeek を開き直すように求められることがあります。開き直してから、もう一度撮ってください。
        """, """
        ClipPeek uses the macOS “\(Permissions.screenCaptureName)” permission to capture the screen. Captured images stay on this Mac.

        After you allow it, you may be asked to relaunch ClipPeek. Relaunch it, then capture again.
        """)
        a.addButton(withTitle: L("許可へ進む", "Continue"))
        a.addButton(withTitle: L("キャンセル", "Cancel"))
        guard a.runModal() == .alertFirstButtonReturn else { return false }
        UserDefaults.standard.set(true, forKey: DefaultsKey.didRequestScreenCapture)
        // macOS の確認が出る。すでに許可されていれば true が返り、そのまま撮る
        return CGRequestScreenCaptureAccess()
    }

    /// ScreenCaptureKit が返ってこないときに、撮影中のまま止まらないよう時間を区切る
    @MainActor
    private static func captureWithTimeout() async throws -> ([Shot], SCShareableContent) {
        try await timed { try await captureScreens() }
    }

    @MainActor
    static func timed<T>(_ op: @escaping @MainActor () async throws -> T) async throws -> T {
        let once = OnceFlag()
        return try await withCheckedThrowingContinuation { cont in
            Task { @MainActor in
                do {
                    let result = try await op()
                    if !once.done { once.done = true; cont.resume(returning: result) }
                } catch {
                    if !once.done { once.done = true; cont.resume(throwing: error) }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + captureTimeout) {
                if !once.done { once.done = true; cont.resume(throwing: CaptureError.timeout) }
            }
        }
    }

    /// 画面ごとに撮る。ClipPeek 自身のウィンドウ（パネル、サムネイルなど）は写さない
    @MainActor
    static func captureScreens() async throws -> ([Shot], SCShareableContent) {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let me = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        var shots: [Shot] = []
        for screen in NSScreen.screens {
            guard let id = displayID(of: screen),
                  let display = content.displays.first(where: { $0.displayID == id }) else { continue }
            let filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])
            let config = SCStreamConfiguration()
            let scale = CGFloat(filter.pointPixelScale)
            config.width = Int((screen.frame.width * scale).rounded())
            config.height = Int((screen.frame.height * scale).rounded())
            config.showsCursor = false
            config.captureResolution = .best
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            shots.append(Shot(screen: screen, image: image, scale: CGFloat(image.width) / screen.frame.width, displayID: id))
        }
        return (shots, content)
    }

    /// 撮れるウィンドウを、手前のものから順に並べる（重なっているときは手前のものを選ぶため）
    private static func windowTargets(_ content: SCShareableContent) -> [WindowTarget] {
        let myPID = ProcessInfo.processInfo.processIdentifier
        let byID = Dictionary(content.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { a, _ in a })
        let order = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? [])
            .compactMap { $0[kCGWindowNumber as String] as? CGWindowID }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return order.compactMap { id -> WindowTarget? in
            guard let w = byID[id], w.windowLayer == 0, w.isOnScreen,
                  w.owningApplication?.processID != myPID, w.frame.width >= 40, w.frame.height >= 40 else { return nil }
            let app = w.owningApplication?.applicationName ?? ""
            let title = [app, w.title ?? ""].filter { !$0.isEmpty }.joined(separator: " — ")
            return WindowTarget(window: w, frame: SelectionGeometry.cocoaRect(fromGlobal: w.frame, primaryHeight: primaryHeight), title: title)
        }
    }

    // MARK: 選ぶ画面

    private var screenObserver: NSObjectProtocol?

    private func showOverlays(_ shots: [Shot]) {
        overlays = shots.map { SelectionWindow(shot: $0, controller: self) }
        // 選んでいる間に画面をつないだり外したりしたら、止まった画面がずれたまま残らないよう、やめる
        screenObserver = NotificationCenter.default.observeOnMain(NSApplication.didChangeScreenParametersNotification) { [weak self] _ in
            guard let self, !self.overlays.isEmpty else { return }
            self.cancel()
            HUD.shared.show(L("画面の構成が変わったため、スクリーンショットをやめました", "The screenshot was canceled because the display arrangement changed"))
        }
        let mouse = NSEvent.mouseLocation
        for w in overlays { w.orderFrontRegardless() }
        // Esc を受けるため、ポインタのある画面を操作中のウインドウにする（ClipPeek は手前のアプリにしない）
        if let key = overlays.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? overlays.first {
            key.makeKey()
            key.makeFirstResponder(key.selectionView)
            announce(key)
        }
        overlays.forEach { $0.selectionView.modeChanged() }
        NSCursor.crosshair.set()
    }

    private func announce(_ window: NSWindow) {
        let what = purpose == .text ? Bilingual("文字を読み取る", "read text from") : Bilingual("撮る", "capture")
        let text = mode == .window
            ? L("\(what.ja)ウィンドウをクリックしてください。Space で範囲選択に、Esc でやめます。", "Click the window to \(what.en). Press Space to select an area, or Esc to cancel.")
            : L("\(what.ja)範囲をドラッグで選んでください。矢印キーで 1px ずつ動かせます。Space でウィンドウに、Esc でやめます。", "Drag to select the area to \(what.en). Use the arrow keys to move it 1 px at a time. Press Space to choose a window, or Esc to cancel.")
        NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [
            .announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }

    /// 範囲選択とウィンドウの撮影を切り替える（Space）
    func toggleMode() {
        mode = mode == .region ? .window : .region
        overlays.forEach { $0.selectionView.modeChanged() }
        if let key = overlays.first(where: \.isKeyWindow) { announce(key) }
    }

    /// ポイントしているウィンドウ（手前のもの）
    func windowTarget(at screenPoint: CGPoint) -> WindowTarget? {
        windowTargets.first { $0.frame.contains(screenPoint) }
    }

    /// ほかの画面で範囲を選び始めたら、この画面の選択は消す
    func selectionBegan(in view: SelectionView) {
        for w in overlays where w.selectionView !== view { w.selectionView.clearSelection() }
    }

    /// 範囲選択のウインドウがキーを失った。ほかのアプリに移ったときは Esc が届かなくなるので、やめる。
    /// 別の画面の範囲選択ウインドウに移っただけなら続ける
    func overlayResignedKey() {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.overlays.isEmpty, !self.overlays.contains(where: \.isKeyWindow) else { return }
            self.cancel()
        }
    }

    func cancel() {
        closeOverlays()
        busy = false
    }

    func finish(_ view: SelectionView, selection: CGRect) {
        let shot = view.shot
        let px = view.pixelRect(for: selection)
        let appName = frontAppName
        closeOverlays()
        busy = false
        // 「前回の範囲で撮り直す」の範囲。文字を読み取った範囲は、撮ったものではないので覚えない
        if purpose == .capture, let data = try? JSONEncoder().encode(LastRegion(displayID: shot.displayID, screenFrame: shot.screen.frame, rect: selection)) {
            UserDefaults.standard.set(data, forKey: DefaultsKey.lastScreenshotRegion)
        }
        guard let cropped = shot.image.cropping(to: px) else { return }
        if purpose == .text { return Self.readText(cropped) }
        // 止まった画面を先に消してから、画像の書き出しをする
        DispatchQueue.main.async {
            ScreenshotOutput.deliver(cropped, scale: shot.scale, screen: shot.screen, appName: appName)
        }
    }

    /// ウィンドウを撮る。影は設定に従い、⌥ を押していたら逆にする（SPEC 8.1）
    func finishWindow(_ target: WindowTarget, invertShadow: Bool) {
        let appName = frontAppName
        closeOverlays()
        let shadow = AppModel.shared.settings.screenshot.windowShadow != invertShadow
        let screen = NSScreen.screens.first { $0.frame.contains(CGPoint(x: target.frame.midX, y: target.frame.midY)) } ?? NSScreen.main
        Task { @MainActor in
            defer { self.busy = false }
            do {
                let filter = SCContentFilter(desktopIndependentWindow: target.window)
                let config = SCStreamConfiguration()
                let scale = CGFloat(filter.pointPixelScale)
                config.ignoreShadowsSingleWindow = !shadow
                config.width = Int((filter.contentRect.width * scale).rounded())
                config.height = Int((filter.contentRect.height * scale).rounded())
                config.showsCursor = false
                config.captureResolution = .best
                config.shouldBeOpaque = false
                let image = try await Self.timed { try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) }
                if self.purpose == .text { return Self.readText(image) }
                guard let screen else { return }
                ScreenshotOutput.deliver(image, scale: scale, screen: screen, appName: appName ?? target.window.owningApplication?.applicationName)
            } catch {
                // 範囲選択の前に許可は確かめてあるので、ここで撮れないのは、ウィンドウが閉じたか応答がないとき
                NSLog("ClipPeek: ウィンドウの撮影に失敗 \(error)")
                HUD.shared.show(L("ウィンドウを撮れませんでした（閉じられたか、応答がありません）。もう一度お試しください", "Couldn't capture the window (it was closed or isn't responding). Please try again."), duration: 4)
            }
        }
    }

    /// 選んだ範囲の文字を読み取ってコピーする。読み取った文字は、テキストタブの履歴にも残る
    private static func readText(_ image: CGImage) {
        HUD.shared.show(L("文字を読み取っています…", "Reading text…"), duration: 10)
        TextRecognizer.readAsync(image) { TextCopy.copy($0, source: L("画面", "the screen")) }
    }

    private func closeOverlays() {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        let closing = overlays
        overlays.removeAll()
        closing.forEach { $0.orderOut(nil) }
        NSCursor.arrow.set()
        // マウスやキーの処理の途中でウインドウを解放しないよう、次の周回まで持っておく
        DispatchQueue.main.async { _ = closing }
    }
}

/// 一度だけ結果を返すための印
private final class OnceFlag { var done = false }
