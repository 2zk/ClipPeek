import AppKit
import ClipPeekCore

extension PanelController {
    // MARK: - 固定ウィンドウ（SPEC 4.3）

    @objc func toggleFixed() {
        fixed.toggle()
        fixButton.state = fixed ? .on : .off
        fixButton.toolTip = fixed ? L("固定をやめる（⌘L）", "Stop keeping the panel open (⌘L)") : L("固定ウィンドウにする（⌘L）", "Keep the panel open as a window (⌘L)")
        window.becomesKeyOnlyIfNeeded = false
        window.collectionBehavior = fixed ? [.canJoinAllSpaces, .fullScreenAuxiliary] : [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        // 固定に切り替えたときのタブ（SPEC 4.3。既定は「そのまま」）
        if fixed, model.settings.fixedTab == .lastFolder, let key = model.settings.lastFolderTab,
           let t = PanelTab(key: key), PanelTab.all.contains(t), t != tab {
            select(tab: t)
        }
        noteFixedActivity()
        updateFooter()
    }

    /// 固定中に操作したことを覚える。設定の秒数だけ操作がなければ隠す（SPEC 4.3。既定はオフ）
    func noteFixedActivity() {
        autoHideWork?.cancel()
        let seconds = model.settings.fixedAutoHideSeconds
        guard fixed, seconds > 0 else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.fixed else { return }
            // 保存パネルなどを出すために一時的に隠している間は、戻ってから数え直す
            guard self.window.isVisible else {
                if NSApp.modalWindow != nil { self.noteFixedActivity() }
                return
            }
            // ポインタが乗っている間、シートやメニュー、ドラッグの最中は隠さない
            if NSMouseInRect(NSEvent.mouseLocation, self.window.frame, false) || self.window.attachedSheet != nil
                || NSEvent.pressedMouseButtons != 0 || NSApp.modalWindow != nil {
                return self.noteFixedActivity()
            }
            self.hideWhileFixed()
        }
        autoHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + TimeInterval(seconds), execute: work)
    }

    /// 撮影の前に閉じる（固定中でも、写り込まないように一度隠す）
    func closeForCapture() {
        if fixed {
            hideWhileFixed(for: .capture)
        } else {
            close()
        }
    }

    /// 固定のまま一時的に隠す（Quick Look は閉じ、位置を覚える）
    func hideWhileFixed(for reason: FixedHiding = .idle) {
        guard window.isVisible else {
            // 貼った直後でまだ隠れている間に撮り始めたら、撮り終えるまで出さない（写り込まないように）
            if reason == .capture, fixedHiding == .paste { fixedHiding = .capture }
            return
        }
        closeQuickLook()
        saveFrame()
        fixedHiding = reason
        footer.hidePopover()
        window.orderOut(nil)
    }

    /// 撮影を終えたら、撮影のために隠した固定パネルを戻す
    @objc func captureSessionEnded() {
        // 自動で隠したときは戻さない（撮影のために隠したときだけ）
        guard fixed, fixedHiding == .capture, !window.isVisible else { return }
        fixedHiding = nil
        window.orderFrontRegardless()
        noteFixedActivity()
    }
}
