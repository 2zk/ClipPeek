import AppKit
import ClipPeekCore
import UniformTypeIdentifiers

enum PasteMode {
    case normal
    /// 書式を外す（ファイル項目はパス）
    case plain
    /// 画像として貼る（画像ファイル）
    case imageOnly
}

final class PasteService {
    static let shared: PasteService = {
        #if DEBUG
        TestRun.forbid("PasteService.shared")
        #endif
        return PasteService()
    }()
    private var model: AppModel { .shared }

    /// 貼り付けの流れ（書く、⌘V を送る、戻す）は ClipPeekCore の PasteFlow が受け持つ
    let flow: PasteFlow = {
        let flow = PasteFlow(clipboard: ClipboardMonitor.shared.watch, environment: SystemPasteEnvironment()) {
            let s = AppModel.shared.settings
            return PasteOptions(autoPaste: s.autoPaste, restoreDelay: s.restoreDelay)
        }
        flow.onNotice = { notice in
            switch notice {
            case .noPermission:
                HUD.shared.show(L("クリップボードに入れました。⌘V で貼ってください（「\(Permissions.accessibilityName)」の許可がないため、自動では貼れません）", "Copied to the clipboard. Press ⌘V to paste (can’t paste automatically without “\(Permissions.accessibilityName)” permission)"), duration: 4)
            case .targetNotInFront:
                HUD.shared.show(L("貼り付け先を手前に出せなかったため、クリップボードに入れました。⌘V で貼ってください", "Couldn’t bring the target app to the front, so it was copied to the clipboard. Press ⌘V to paste"), duration: 4)
            case .clipboardChanged:
                HUD.shared.show(L("貼る前にクリップボードの内容が変わったため、貼り付けませんでした", "Nothing was pasted because the clipboard changed first"), duration: 3)
            }
        }
        return flow
    }()

    /// 書き込み、⌘V を送り、少し待ってからクリップボードを整える（PasteFlow.paste）
    func paste(target: NSRunningApplication?, after: PasteFlow.After, then: (@MainActor () -> Void)? = nil, delivered: (() -> Void)? = nil,
               write: @escaping (NSPasteboard) -> Void) {
        flow.paste(target: target.map(RunningAppDestination.init), after: after, then: then, delivered: delivered, write: write)
    }

    // MARK: - 履歴の項目

    /// onPasted: 貼った項目の id（貼れなかったものは含めない）
    func pasteHistoryItems(_ items: [ClipItem], mode: PasteMode, target: NSRunningApplication?, onPasted: (([UUID]) -> Void)? = nil) {
        guard !items.isEmpty else { return }
        var unconfirmed = Set(items.filter { ($0.files ?? []).contains { FileProbe.shared.exists($0.effectivePath) == nil } }.map(\.id))
        // すべてファイルなら、1 件だけ貼るときと同じくファイルのまま渡す（1 つも残っていなければ、下でパスを貼る）
        if JoinedItems.asFiles(items.map(\.kind), plain: mode == .plain) {
            let files = ItemWriter.existingFiles(items)
            if !files.isEmpty {
                let missing = items.filter { !($0.files ?? []).contains(where: model.fileExists) }
                unconfirmed.formUnion(missing.map(\.id))
                if files.count < Set(items.flatMap { ($0.files ?? []).map(\.effectivePath) }).count {
                    HUD.shared.show(L("見つからないファイルは除いて貼りました", "Pasted without the files that couldn’t be found"))
                }
                let done = unconfirmed
                paste(target: target, after: .restorePrevious, delivered: { onPasted?(PasteAndDelete.pastedIDs(items, unconfirmed: done)) }) {
                    ItemWriter.writeFiles(files, to: $0)
                }
                return
            }
        }
        let notPasted = unconfirmed
        let delivered = { onPasted?(PasteAndDelete.pastedIDs(items, unconfirmed: notPasted)) ?? () }
        if items.count > 1 {
            let joined = joinedText(items)
            guard JoinedItems.count(items.map(\.kind)) > 0, !joined.isEmpty else {
                HUD.shared.show(L("画像はまとめて貼れません。1 つずつ貼ってください", "Images can’t be pasted together. Paste them one at a time"))
                return
            }
            if items.contains(where: { $0.kind == .image }) {
                HUD.shared.show(L("画像は除いて、テキストとファイルのパスをまとめて貼りました", "Pasted the text and file paths together, leaving out images"))
            }
            paste(target: target, after: .restorePrevious, delivered: delivered) { $0.setString(joined, forType: .string) }
            return
        }
        let item = items[0]
        if item.kind == .image, AppModel.shared.imageData(for: item) == nil {
            HUD.shared.show(L("画像を読み込めなかったため、貼り付けませんでした", "Couldn’t load the image, so nothing was pasted"))
            return
        }
        var mode = mode
        // 「常に書式なしで貼る」は Return と ⇧Return を入れ替える（テキスト項目だけ）
        if PlainTextSwap.applies(alwaysPlain: model.settings.alwaysPlainText, kinds: [item.kind]) {
            mode = mode == .normal ? .plain : (mode == .plain ? .normal : mode)
        }
        let converted = mode != .normal && !(item.kind == .text && !item.hasRichText && mode == .plain)
        model.history.markUsed(item.id)
        if converted {
            paste(target: target, after: .put({ ItemWriter.write(item, mode: .normal, to: $0) }), delivered: delivered) {
                ItemWriter.write(item, mode: mode, to: $0)
            }
        } else {
            paste(target: target, after: .keep, delivered: delivered) { ItemWriter.write(item, mode: mode, to: $0) }
        }
        model.historyDidChange()
    }

    /// ⌘C: 貼り付けずにクリップボードへ戻す。普通のコピーと同じく履歴の先頭に移す。
    /// コピーした数を返す。コピーできるものがなければ、クリップボードを変えずに 0 を返す
    @discardableResult
    func copyHistoryItems(_ items: [ClipItem], mode: PasteMode = .normal) -> Int {
        let count = items.count == 1 ? 1 : JoinedItems.count(items.map(\.kind))
        guard count > 0 else { return 0 }
        if items.count == 1 {
            let item = items[0]
            if item.kind == .image, model.imageData(for: item) == nil { return 0 }
            let change = ClipboardMonitor.shared.writeOwn { pb in
                pb.clearContents()
                ItemWriter.write(item, mode: mode, to: pb)
            }
            if mode == .normal {
                model.history.touch(item.id)
            } else if case .plain = mode, item.kind == .file {
                // パスのコピーは、テキストの履歴として記録する
                let s = ItemWriter.pathText(item)
                model.recordOwnText(s, changeCount: change)
            }
        } else {
            let files = JoinedItems.asFiles(items.map(\.kind), plain: mode == .plain) ? ItemWriter.existingFiles(items) : []
            let joined = files.isEmpty ? joinedText(items) : ""
            let change = ClipboardMonitor.shared.writeOwn { pb in
                pb.clearContents()
                if files.isEmpty { pb.setString(joined, forType: .string) } else { ItemWriter.writeFiles(files, to: pb) }
            }
            // クリップボードに残すコピーなので、つないだものも普通のコピーと同じく記録する（SPEC 5.7）
            if files.isEmpty {
                model.recordOwnText(joined, changeCount: change)
            } else {
                FileWriter.record(files.map(\.effectivePath), changeCount: change)
            }
        }
        model.historyDidChange()
        return count
    }

    /// 選んだ項目をつないだテキスト（画像は入れない）
    func joinedText(_ items: [ClipItem]) -> String {
        items.compactMap { item -> String? in
            switch item.kind {
            case .text: return item.text
            case .file: return ItemWriter.pathText(item)
            case .image: return nil
            }
        }.joined(separator: model.settings.separator.string)
    }

    // MARK: - テキスト（スニペットなど）

    func pasteText(_ text: String, target: NSRunningApplication?) {
        paste(target: target, after: .restorePrevious) { $0.setString(text, forType: .string) }
    }

    /// パネルを開かずに、いまのクリップボードを書式なしで貼る（SPEC 5.7）
    func pastePlainFromClipboard() {
        // ClipPeek の窓で文字を入れているときは、⌘V と同じくその窓に貼る（貼り付け先を決めると、キーを手放してしまう）
        let target = NSApp.keyWindow == nil ? NSWorkspace.shared.frontmostApplication : nil
        // スニペットなどを貼った直後なら、元の内容に戻ってから読む（貼るために一時的に入れた内容を貼らないように）
        flow.whenIdle { [self] in pastePlainFromClipboard(target: target) }
    }

    private func pastePlainFromClipboard(target: NSRunningApplication?) {
        let pb = NSPasteboard.general
        var text: String?
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            text = ItemWriter.formatPaths(urls.map(\.path))
        } else if let s = pb.string(forType: .string) {
            text = s
        } else if let rtf = pb.data(forType: .rtf) {
            text = RichText.plainText(rtf: rtf, html: nil)
        }
        guard let text else {
            HUD.shared.show(L("クリップボードに、貼れるテキストがありません", "There’s no text on the clipboard to paste"))
            return
        }
        guard model.settings.autoPaste else {
            HUD.shared.show(L("「選んだ後に自動で貼り付ける」がオフのため、書式なしで貼れません", "Can’t paste as plain text because “Paste automatically after selecting” is off"))
            return
        }
        guard PasteboardSnapshot.take() != nil else {
            HUD.shared.show(L("クリップボードの内容が大きすぎるため、書式なしで貼れません", "Can’t paste as plain text because the clipboard content is too large"))
            return
        }
        paste(target: target, after: .restorePrevious) {
            $0.setString(text, forType: .string)
        }
    }
}

/// 貼り付けに使う、macOS の時計とキー入力
final class SystemPasteEnvironment: PasteEnvironment {
    var now: Date { Date() }
    func after(_ delay: TimeInterval, _ body: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: body)
    }
    var canSendKeys: Bool { AX.isTrusted }
    var modifiersHeld: Bool {
        let flags = CGEventSource.flagsState(.combinedSessionState)
        return flags.contains(.maskControl) || flags.contains(.maskAlternate) || flags.contains(.maskShift)
    }
    var ownWindowHasKey: Bool { NSApp.keyWindow != nil }
    func yieldKey() { (NSApp.keyWindow as? KeyPanel)?.giveKeyBack() }
    func sendCommandV() { AX.sendCommandV() }
}

/// 動いているアプリを貼り付け先にする
struct RunningAppDestination: PasteDestination {
    let app: NSRunningApplication
    var isFrontmost: Bool { NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier }
    var isTerminated: Bool { app.isTerminated }
    func activate() { app.activate() }
}

/// 履歴の項目をクリップボードに書く
enum ItemWriter {
    static func pathText(_ item: ClipItem) -> String {
        formatPaths((item.files ?? []).map(\.effectivePath))
    }

    /// コピー・貼り付けするパスを、設定の書式（フルパス・~ で省略・引用符）にして 1 行に 1 つ並べる（SPEC 5.10）
    static func formatPaths(_ paths: [String]) -> String {
        let f = AppModel.shared.settings.pathFormat
        return paths.map { f.apply($0) }.joined(separator: "\n")
    }

    /// 複数のファイル項目の、今あるファイル（同じファイルは 1 度だけ）。まだ確かめていないものは、あるものとして含める
    static func existingFiles(_ items: [ClipItem]) -> [FileRef] {
        var seen = Set<String>()
        return items.flatMap { $0.files ?? [] }.filter { AppModel.shared.fileExists($0) && seen.insert($0.effectivePath).inserted }
    }

    static func writeFiles(_ files: [FileRef], to pb: NSPasteboard) {
        FileWriter.write(files.map { URL(fileURLWithPath: $0.effectivePath) }, to: pb)
    }

    static func write(_ item: ClipItem, mode: PasteMode, to pb: NSPasteboard) {
        switch item.kind {
        case .text:
            let text = item.text ?? ""
            if mode == .normal, item.hasRichText, let rich = AppModel.shared.richContent(for: item) {
                let p = NSPasteboardItem()
                p.setString(text, forType: .string)
                if let rtf = rich.rtf { p.setData(rtf, forType: .rtf) }
                if let html = rich.html { p.setString(html, forType: .html) }
                pb.writeObjects([p])
            } else {
                pb.setString(text, forType: .string)
            }
        case .image:
            if let data = AppModel.shared.imageData(for: item) { writeImage(data, to: pb) }
        case .file:
            let files = item.files ?? []
            // 外付けなどでまだ確かめていないものは、あるものとして渡す（ここで待つと、応答しないディスクで固まる）
            let existing = files.filter(AppModel.shared.fileExists)
            // 複数の画像ファイルは、すべての画像を渡す（1 つ目しか受け取らないアプリもある）
            if mode == .imageOnly, files.count > 1 {
                let images = existing.filter { FileProbe.shared.exists($0.effectivePath) == true }.map { URL(fileURLWithPath: $0.effectivePath) }
                if FileWriter.writeImages(images, to: pb) { return }
            }
            if mode == .imageOnly, let data = AppModel.shared.imageData(for: item) {
                writeImage(data, to: pb)
                return
            }
            // 元のファイルが消えていても、保存しておいた画像があれば画像として貼る（SPEC 5.10）
            if mode != .plain, existing.isEmpty, item.imageBlobID != nil, let data = AppModel.shared.imageData(for: item) {
                writeImage(data, to: pb)
                return
            }
            if mode == .plain || existing.isEmpty {
                pb.setString(pathText(item), forType: .string)
                return
            }
            var pItems: [NSPasteboardItem] = []
            for f in existing {
                let p = NSPasteboardItem()
                p.setString(URL(fileURLWithPath: f.effectivePath).absoluteString, forType: .fileURL)
                p.setString(f.fileName, forType: .string)
                // 画像ファイルは、画像しか受け付けないアプリでも貼れるよう、画像の中身も一緒に渡す
                if existing.count == 1, f.isImageFile, let data = AppModel.shared.imageData(for: item) {
                    setImage(data, fileExtension: (f.effectivePath as NSString).pathExtension, on: p)
                }
                pItems.append(p)
            }
            pb.writeObjects(pItems)
        }
    }

    static func writeImage(_ data: Data, to pb: NSPasteboard) {
        let p = NSPasteboardItem()
        setImage(data, fileExtension: "png", on: p)
        pb.writeObjects([p])
    }

    /// 画像を元の形式のまま渡す。TIFF（古いアプリ向け）は、小さい画像だけ作る
    /// （大きな JPEG などを TIFF にすると、何百 MB にもなり、貼るたびに止まるため）
    /// withTIFF: ドラッグでは付けない（選んだ数だけ一度に作ることになり、始めるときに止まるため）
    static func setImage(_ data: Data, fileExtension ext: String, on p: NSPasteboardItem, withTIFF: Bool = true) {
        if data.isPNG {
            p.setData(data, forType: .png)
        } else if let type = ImageCodec.typeIdentifier(of: data).flatMap({ UTType($0) }) ?? UTType(filenameExtension: ext), type.conforms(to: .image) {
            // 形式を変えてコピーした画像は、PNG でないまま履歴にある。拡張子より、実際の中身の形式を優先する
            p.setData(data, forType: NSPasteboard.PasteboardType(type.identifier))
        }
        if withTIFF, data.count <= 4 * 1024 * 1024, let tiff = NSImage(data: data)?.tiffRepresentation {
            p.setData(tiff, forType: .tiff)
        }
    }

    /// 複数のファイルの項目をドラッグするとき、dragWriter で渡した 1 つ目のほかのファイル。
    /// 1 行からは 1 つしか渡せないので、ドラッグが始まってから足す
    static func addRemainingFiles(of items: [ClipItem], to pb: NSPasteboard) {
        let rest = items.filter { $0.kind == .file }
            .flatMap { ($0.files ?? []).filter(AppModel.shared.fileExists).dropFirst() }
            .map { URL(fileURLWithPath: $0.effectivePath) as NSURL }
        if !rest.isEmpty { pb.writeObjects(rest) }
    }

    /// ドラッグ用
    static func dragWriter(_ item: ClipItem) -> NSPasteboardWriting? {
        switch item.kind {
        case .text:
            return (item.text ?? "") as NSString
        case .image:
            guard let data = AppModel.shared.imageData(for: item) else { return nil }
            let p = NSPasteboardItem()
            setImage(data, fileExtension: "png", on: p, withTIFF: false)
            return p
        case .file:
            guard let f = item.files?.first(where: AppModel.shared.fileExists) else {
                if item.imageBlobID != nil, let data = AppModel.shared.imageData(for: item) {
                    let p = NSPasteboardItem()
                    setImage(data, fileExtension: ((item.files?.first?.effectivePath ?? "") as NSString).pathExtension, on: p)
                    return p
                }
                return pathText(item) as NSString
            }
            return URL(fileURLWithPath: f.effectivePath) as NSURL
        }
    }
}

extension NSAttributedString {
    /// 全体を RTF にする
    var rtfData: Data? { rtf(from: NSRange(location: 0, length: length), documentAttributes: [:]) }
}
