import AppKit
import Carbon.HIToolbox

// MARK: - グローバルショートカット

/// Carbon のホットキー。入力監視の許可が要らない。
final class HotKeyCenter {
    static let shared = HotKeyCenter()
    private var handlers: [UInt32: () -> Void] = [:]
    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var combos: [UInt32: Combo] = [:]
    /// ショートカットを記録している間は、すべてのショートカットを止める（記録欄ごとに数える）
    private var suspendCount = 0
    private var suspended: Bool { suspendCount > 0 }
    private var nextID: UInt32 = 1
    private var installed = false

    struct Combo: Hashable {
        var keyCode: UInt32
        var modifiers: UInt32
    }

    @discardableResult
    func register(_ combo: Combo, handler: @escaping () -> Void) -> UInt32? {
        installIfNeeded()
        let id = nextID
        nextID += 1
        if !suspended {
            guard let ref = Self.registerCarbon(combo, id: id) else { return nil }
            refs[id] = ref
        }
        combos[id] = combo
        handlers[id] = handler
        return id
    }

    private static func registerCarbon(_ combo: Combo, id: UInt32) -> EventHotKeyRef? {
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: OSType(0x434C504B), id: id) // 'CLPK'
        let status = RegisterEventHotKey(combo.keyCode, combo.modifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else {
            NSLog("ClipPeek: ショートカットを登録できませんでした (\(status))")
            return nil
        }
        return ref
    }

    func unregister(_ id: UInt32) {
        if let ref = refs.removeValue(forKey: id) { UnregisterEventHotKey(ref) }
        handlers.removeValue(forKey: id)
        combos.removeValue(forKey: id)
    }

    /// すべてのショートカットを一時的に止める（キーを記録している間、押したキーが記録欄に届くように）。
    /// resume() と対で呼ぶ。2 つの記録欄が同時に記録していても、両方が終わるまで止めたままにする
    func suspend() {
        suspendCount += 1
        guard suspendCount == 1 else { return }
        refs.values.forEach { UnregisterEventHotKey($0) }
        refs.removeAll()
    }

    func resume() {
        guard suspendCount > 0 else { return }
        suspendCount -= 1
        guard suspendCount == 0 else { return }
        for (id, combo) in combos { refs[id] = Self.registerCarbon(combo, id: id) }
        // 止めている間に登録したものは、ここで初めて登録できたかが分かる。設定画面の知らせを直してもらう
        NotificationCenter.default.post(name: .hotKeysResumed, object: nil)
    }

    /// いま効いているか（登録できなかったもの、止めている間は false）
    func isActive(_ id: UInt32) -> Bool { refs[id] != nil }

    private func installIfNeeded() {
        guard !installed else { return }
        installed = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            var hkID = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &hkID)
            let id = hkID.id
            DispatchQueue.main.async {
                HotKeyCenter.shared.handlers[id]?()
            }
            return noErr
        }, 1, &spec, nil, nil)
    }
}
