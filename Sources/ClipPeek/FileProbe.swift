import AppKit
import ClipPeekCore
import UniformTypeIdentifiers

/// ファイルがあるかを、パネルを止めずに確かめる。
/// 外したネットワーク上のディスクなどは、確かめるだけで何十秒も戻ってこないことがある。
/// 起動ディスク以外の上のファイルは裏で確かめて覚えておき、分かったら一覧を描き直す。それ以外はその場で確かめる
final class FileProbe {
    static let shared = FileProbe()

    private struct Known {
        var exists: Bool
        var at: Date
    }

    private var known: [String: Known] = [:]
    private var running = Set<String>()
    private var notifyWork: DispatchWorkItem?
    /// 応答しないディスクがあっても、待つスレッドを増やしすぎない
    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 4
        q.qualityOfService = .userInitiated
        return q
    }()
    private static let lifetime: TimeInterval = 10
    private static let maxKnown = 500

    private var mounts: (paths: [String], at: Date)?

    /// 確かめるだけで長く待たされうるか
    private func mayBlock(_ path: String) -> Bool {
        if mounts == nil || Date().timeIntervalSince(mounts!.at) > 2 { mounts = (Self.mountedPaths(), Date()) }
        return VolumePaths.mayBlock(path, mounts: mounts!.paths)
    }

    /// いまマウントしている場所。MNT_NOWAIT なので、応答しないディスクがあっても待たされない
    private static func mountedPaths() -> [String] {
        var list: UnsafeMutablePointer<statfs>?
        let count = getmntinfo(&list, MNT_NOWAIT)
        guard count > 0, let list else { return ["/"] }
        return (0..<Int(count)).map { i in
            withUnsafeBytes(of: list[i].f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        }
    }

    /// あるか。まだ分からなければ nil を返し、裏で確かめる
    func exists(_ path: String) -> Bool? {
        guard mayBlock(path) else { return FileManager.default.fileExists(atPath: path) }
        let k = known[path]
        if k == nil || Date().timeIntervalSince(k!.at) > Self.lifetime { probe(path) }
        return k?.exists
    }

    /// ファイルのアイコン。すぐに読めると分かっていないものは、種類のアイコンにする
    func icon(_ path: String) -> NSImage {
        if exists(path) == true || !mayBlock(path) { return NSWorkspace.shared.icon(forFile: path) }
        return NSWorkspace.shared.icon(for: UTType(filenameExtension: (path as NSString).pathExtension) ?? .data)
    }

    private func probe(_ path: String) {
        guard running.insert(path).inserted else { return }
        queue.addOperation { [weak self] in
            let exists = FileManager.default.fileExists(atPath: path)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.running.remove(path)
                let changed = self.known[path]?.exists != exists
                if self.known.count >= Self.maxKnown, let oldest = self.known.min(by: { $0.value.at < $1.value.at })?.key {
                    self.known.removeValue(forKey: oldest)
                }
                self.known[path] = Known(exists: exists, at: Date())
                if changed { self.notify() }
            }
        }
    }

    /// 続けて分かったものは、まとめて 1 回で描き直す
    private func notify() {
        guard notifyWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.notifyWork = nil
            NotificationCenter.default.post(name: .historyChanged, object: nil)
        }
        notifyWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: work)
    }
}
