import AppKit
import ClipPeekCore
import Carbon.HIToolbox
import SwiftUI

// MARK: - スニペットのショートカット（SPEC 7.2）


/// フォルダのショートカットはそのフォルダだけをパネルで開き、スニペットのショートカットはパネルを開かずに貼る
final class SnippetShortcutCenter {
    static let shared = SnippetShortcutCenter()
    private var registered: [UInt32] = []
    private var refreshWork: DispatchWorkItem?

    /// ClipPeek 自身の機能が使っているショートカット（ここには割り当てられない。割り当ては設定で変わる）
    static func builtInName(for k: KeyShortcut) -> String? {
        GlobalShortcutCenter.shared.name(for: k)
    }

    /// スニペットが変わったら登録し直す（続けて変わったときはまとめる）
    func scheduleRefresh() {
        refreshWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.refresh() }
        refreshWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    /// 順番に貼っている間は外したままにする（⌃⌘↓ などと重なると、どちらかの登録が黙って失敗するため）
    var suspended = false {
        didSet {
            guard suspended != oldValue else { return }
            if suspended { unregisterAll() } else { refresh() }
        }
    }

    /// すべて外す。ClipPeek の機能のショートカットを登録し直す前に呼ぶ
    /// （同じキーが残っていると、機能の側の登録が失敗し、その後スニペットの側も外されて、どちらも効かなくなるため）
    func unregisterAll() {
        registered.forEach(HotKeyCenter.shared.unregister)
        registered.removeAll()
    }

    func refresh() {
        unregisterAll()
        guard !suspended else { return }
        for (k, target) in AppModel.shared.snippets.assignedShortcuts() where k.isUsable && Self.builtInName(for: k) == nil {
            let combo = HotKeyCenter.Combo(keyCode: k.keyCode, modifiers: k.modifiers)
            if let id = HotKeyCenter.shared.register(combo, handler: { Self.fire(target) }) { registered.append(id) }
        }
    }

    private static func fire(_ target: SnippetLibrary.ShortcutTarget) {
        let lib = AppModel.shared.snippets
        switch target {
        case .folder(let id):
            let insert = EditorController.shared.window.isKeyWindow
            PanelController.shared.show(tab: .snippets, insertMode: insert, snippetFolder: id)
        case .snippet(let id):
            guard let s = lib.snippet(id: id) else { return }
            // エディタが手前にあるときは、エディタに入れる
            if EditorController.shared.window.isKeyWindow {
                SnippetExpander.expand([s], separator: "", from: EditorController.shared.window.frame) { content in
                    if let content { EditorController.shared.insertAtCursor(content.text) }
                }
                return
            }
            SnippetExpander.paste([s], target: FocusTracker.shared.currentExternalFrontmost())
        }
    }
}

/// ショートカットを記録する欄。押すと次に押したキーの組み合わせを記録する。Esc でやめ、Delete で外す
struct ShortcutRecorder: View {
    @Binding var shortcut: KeyShortcut?
    /// 使えないときは理由を返す
    var validate: (KeyShortcut) -> String?
    var label: String
    /// ⇧⌘ の組み合わせも受ける（どこからでも使えるショートカット。SPEC 12.1）
    var allowCommandShift = false

    @State private var recording = false
    @State private var monitor: Any?
    @State private var resignObserver: NSObjectProtocol?
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                // 行ごとにボタンの位置と幅がずれないよう、幅をそろえる
                Button {
                    recording ? stop() : start()
                } label: {
                    Text(recording ? L("キーを押してください…", "Press keys…") : (shortcut?.display ?? L("記録する", "Record Shortcut")))
                        .frame(minWidth: 140)
                }
                .accessibilityLabel(recording ? L("\(label)。キーを押してください。Esc でやめます", "\(label). Press keys. Esc to cancel")
                                    : L("\(label)、\(shortcut.map { "いまは \($0.display)" } ?? "未設定")", "\(label), \(shortcut.map { "currently \($0.display)" } ?? "not set")"))
                // 「外す」を出さないときも場所は取っておき、記録のボタンが行ごとに左右にずれないようにする
                let canClear = shortcut != nil && !recording
                Button(L("外す", "Clear")) { shortcut = nil; message = nil }
                    .accessibilityLabel(L("\(label)を外す", "Clear \(label)"))
                    .opacity(canClear ? 1 : 0)
                    .disabled(!canClear)
                    .accessibilityHidden(!canClear)
            }
            if let message {
                Text(message).font(.caption).foregroundStyle(.red)
            }
        }
        .onDisappear(perform: stop)
    }

    private func start() {
        message = nil
        // 記録するのは、この欄のある窓で押したキーだけ。窓から離れたら記録をやめる
        guard let window = NSApp.keyWindow else { return }
        recording = true
        HotKeyCenter.shared.suspend()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            guard e.window === window else { return e }
            handle(e)
            return nil
        }
        resignObserver = NotificationCenter.default.observeOnMain(NSWindow.didResignKeyNotification, object: window) { _ in
            stop()
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        if recording { HotKeyCenter.shared.resume() }
        recording = false
    }

    private func handle(_ e: NSEvent) {
        let flags = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if Int(e.keyCode) == kVK_Escape, flags.isEmpty { stop(); return }
        if (Int(e.keyCode) == kVK_Delete || Int(e.keyCode) == kVK_ForwardDelete), flags.isEmpty {
            // 先に記録を終えて、止めていたショートカットを戻してから外す（登録し直しが止めたままの状態で走らないように）
            stop()
            shortcut = nil
            return
        }
        let mods = KeyShortcut.modifiers(from: flags)
        let k = KeyShortcut(keyCode: UInt32(e.keyCode), modifiers: mods, keyLabel: Self.keyLabel(e))
        guard allowCommandShift ? k.isUsableGlobally : k.isUsable else {
            message = allowCommandShift
                ? L("⌃ か ⌥、または ⇧⌘ を含めてください（⌘ だけの組み合わせは、ほかのアプリの操作とぶつかります）", "Include ⌃ or ⌥, or ⇧⌘ (⌘-only combinations conflict with other apps’ commands)")
                : L("⌃ か ⌥ を含めてください（⌘ だけの組み合わせは、ほかのアプリの操作とぶつかります）", "Include ⌃ or ⌥ (⌘-only combinations conflict with other apps’ commands)")
            return
        }
        if let why = validate(k) {
            message = why
            stop()
            return
        }
        message = nil
        // 先に記録を終えてから割り当てる。止めたままで登録し直すと、登録できなかったことが分からないため
        stop()
        shortcut = k
    }

    static func keyLabel(_ e: NSEvent) -> String {
        let special: [Int: String] = [
            kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_LeftArrow: "←", kVK_RightArrow: "→",
            kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4",
            kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10",
            kVK_F11: "F11", kVK_F12: "F12", kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
        ]
        if let s = special[Int(e.keyCode)] { return s }
        // ⌥ で別の文字になるキーもあるので、修飾なしで打った文字を名前にする
        let s = e.charactersIgnoringModifiers ?? ""
        return s.isEmpty ? "#\(e.keyCode)" : s
    }
}
