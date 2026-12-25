import AppKit

// アプリ側の状態は、メインスレッドだけで触る（Package.swift の defaultIsolation）。
// macOS の古い API は「メインで呼ぶ」と約束していても型に出ないので、ここでまとめて橋渡しする。
// assumeIsolated はメイン以外で呼ばれると落ちる。どのスレッドで呼ばれるか決まっていない完了の知らせ
// （通信、サムネイルの生成、ゴミ箱、通知の許可など）には使わず、DispatchQueue.main.async で戻すこと

extension NotificationCenter {
    /// 知らせをメインスレッドで受ける
    @discardableResult
    func observeOnMain(_ name: Notification.Name, object: Any? = nil, _ body: @escaping @MainActor (Notification) -> Void) -> NSObjectProtocol {
        addObserver(forName: name, object: object, queue: .main) { note in
            nonisolated(unsafe) let note = note
            MainActor.assumeIsolated { body(note) }
        }
    }
}

extension Timer {
    /// メインスレッドで動くタイマーを始める（メニューを開いている間なども動く）
    @discardableResult
    static func onMain(every interval: TimeInterval, tolerance: TimeInterval = 0, _ body: @escaping @MainActor () -> Void) -> Timer {
        let t = Timer(timeInterval: interval, repeats: true) { _ in MainActor.assumeIsolated { body() } }
        t.tolerance = tolerance
        RunLoop.main.add(t, forMode: .common)
        return t
    }

    /// date に 1 回だけ、メインスレッドで動くタイマーを始める
    @discardableResult
    static func onMain(at date: Date, _ body: @escaping @MainActor () -> Void) -> Timer {
        let t = Timer(fire: date, interval: 0, repeats: false) { _ in MainActor.assumeIsolated { body() } }
        RunLoop.main.add(t, forMode: .common)
        return t
    }
}
