import AppKit
import ClipPeekCore
import os
import UniformTypeIdentifiers

/// 履歴の画像を Quick Look に見せるための、一時的なファイル（SPEC 6.4、10 章）。
/// 履歴は暗号化して保存しているので、暗号化していない写しは見せている間だけ置き、選び直したときと閉じたときに消す
final class QuickLookTemp {
    static let shared = QuickLookTemp()

    struct Copy: Sendable {
        let blob: UUID
        let name: String
    }

    /// 置き場所。普段の ClipPeek と ClipPeek Dev が互いの写しを消さないよう、識別子で分ける
    nonisolated private static let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(Bundle.main.bundleIdentifier ?? "ClipPeek").QuickLook", isDirectory: true)

    /// 復号・書き込み・削除は、頼んだ順に 1 つずつ裏で行う
    private let queue = DispatchQueue(label: "ClipPeek.quickLookTemp", qos: .userInitiated)
    /// 最後に頼んだものの番号。これより古いものは、途中でやめて結果を捨てる
    private let latest = OSAllocatedUnfairLock(initialState: 0)
    /// 写しをすべて消す前に、見せている Quick Look を閉じる
    var onRemoveAll: (() -> Void)?

    private func nextRequest() -> Int {
        latest.withLock { $0 += 1; return $0 }
    }

    /// 写しを用意し、できたら ready を呼ぶ（メインスレッド。読めなかったものは入れない）。
    /// 前の写しは、ready で新しいものに切り替えてから消す。用意している間に次を頼むか片付けたら、ready は呼ばない
    func prepare(_ copies: [Copy], read: @escaping @Sendable (UUID) -> Data?, ready: @escaping @MainActor ([UUID: URL]) -> Void) {
        let request = nextRequest()
        let latest = latest, queue = queue
        queue.async {
            var urls: [UUID: URL] = [:]
            for c in copies {
                guard latest.withLock({ $0 }) == request else { return }
                urls[c.blob] = Self.write(c, read: read)
            }
            let made = urls
            DispatchQueue.main.async {
                guard latest.withLock({ $0 }) == request else { return }
                ready(made)
                queue.async { Self.removeCopies(except: Set(made.keys)) }
            }
        }
    }

    /// 見せるのをやめた。用意の途中のものも含めて、裏で消す
    func clear() {
        _ = nextRequest()
        queue.async { Self.removeCopies(except: []) }
    }

    /// Quick Look を閉じ、写しをすべて消し終えるまで待つ（起動・終了、一時履歴モードの出入り、履歴をすべて消したとき）
    func removeAll() {
        let close = onRemoveAll
        onRemoveAll = nil
        close?()
        _ = nextRequest()
        queue.sync { Self.removeCopies(except: []) }
    }

    nonisolated private static func write(_ c: Copy, read: (UUID) -> Data?) -> URL? {
        let fm = FileManager.default
        let dir = directory.appendingPathComponent(c.blob.uuidString, isDirectory: true)
        // 続けて見せるものは、書き直さずに使う
        if let existing = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil))?.first { return existing }
        guard let data = read(c.blob) else { return nil }
        let type = CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceGetType($0) as String? }.flatMap { UTType($0) }
        let url = dir.appendingPathComponent("\(c.name).\(type?.preferredFilenameExtension ?? "png")")
        do {
            // 本人だけが読めるようにする
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch { return nil }
        guard fm.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            try? fm.removeItem(at: dir)
            return nil
        }
        return url
    }

    nonisolated private static func removeCopies(except keep: Set<UUID>) {
        let fm = FileManager.default
        guard !keep.isEmpty else {
            try? fm.removeItem(at: directory)
            return
        }
        let names = Set(keep.map(\.uuidString))
        for name in (try? fm.contentsOfDirectory(atPath: directory.path)) ?? [] where !names.contains(name) {
            try? fm.removeItem(at: directory.appendingPathComponent(name))
        }
    }
}

/// 暗号化していない一時ファイル（変換した画像と、Quick Look の写し）
enum TemporaryFiles {
    static func removeAll() {
        ImageConverter.removeTemporaryFiles()
        QuickLookTemp.shared.removeAll()
    }
}
