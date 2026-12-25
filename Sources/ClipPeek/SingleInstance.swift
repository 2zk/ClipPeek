import AppKit
import Darwin

/// 同じ利用者の ClipPeek を 1 つだけ動かす。
/// 2 つ動くと history.enc を交互に上書きし、相手が書いたばかりの画像を「どこからも使われていない」として消してしまう。
/// データのフォルダのロックファイルを flock で押さえる（.build の実行ファイルとインストールした .app の組み合わせでも効く）。
/// ロックはプロセスが終わると OS が外すので、落ちたときも残らない
enum SingleInstance {
    /// 押さえているロックファイル（プロセスが終わるまで閉じない）
    private static var lockFD: Int32 = -1

    /// ロックを取れたら true。前の ClipPeek が終わる途中（開き直す・入れ替える）のこともあるので、少し待つ
    static func acquire(waiting: TimeInterval = 5) -> Bool {
        let dir = AppPaths.dataDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appendingPathComponent("ClipPeek.lock").path
        let fd = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        // ロックファイルを作れないときは、起動は止めない（ロックのせいで使えなくなるほうが困る）
        guard fd >= 0 else { return true }
        let deadline = Date().addingTimeInterval(waiting)
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            // ロックに対応しないファイルシステムなど、ほかが持っている以外の失敗では止めない
            guard errno == EWOULDBLOCK else { break }
            guard Date() < deadline else {
                close(fd)
                return false
            }
            usleep(100_000)
        }
        lockFD = fd
        return true
    }

    /// すでに動いていることを知らせる。
    /// 文言は L() を使わずにシステムの言語で選ぶ（L() は AppModel を作り、2 つ目のプロセスが履歴に触れてしまうため）
    static func showAlreadyRunning() {
        let english = !(Locale.preferredLanguages.first ?? "ja").hasPrefix("ja")
        func L(_ ja: String, _ en: String) -> String { english ? en : ja }
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = L("ClipPeek はすでに起動しています", "ClipPeek is already running")
        a.informativeText = L("メニューバーのアイコンか、パネルのショートカットから使えます。2 つ同時に動かすと履歴を壊すため、こちらは終了します。",
                              "Use it from the menu bar icon or the panel shortcut. Running two copies at once can damage your history, so this one will quit.")
        a.addButton(withTitle: "OK")
        a.runModal()
    }
}
