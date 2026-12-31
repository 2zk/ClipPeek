#if DEBUG
import Foundation

/// 試験（swift test）の中で動いているか。試験が、普段の履歴・鍵・クリップボードに届かないようにするためだけに使う。
/// 配布版と ClipPeek Dev（どちらも release で組み立てる）には入らない
nonisolated enum TestRun {
    static let isActive = NSClassFromString("XCTestCase") != nil

    /// 試験の中で使うデータの置き場所。普段の履歴の場所の代わりに返す
    static let dataDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("ClipPeekTests-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)

    /// 試験から使ってはいけない入口に置く。届いたら、試験全体をその場で止める
    static func forbid(_ what: String) {
        precondition(!isActive, "試験から \(what) は使えません（一時フォルダと専用のクリップボードを渡してください）")
    }
}
#endif
