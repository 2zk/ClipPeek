import AppKit
import ClipPeekCore
import UniformTypeIdentifiers

// MARK: - 履歴とピン留めの書き出し・読み込み（SPEC 10 章）。Mac を買い替えたときに使う

enum HistoryFile {
    private static var fileType: UTType { UTType(filenameExtension: HistoryArchive.fileExtension) ?? .data }

    static func export(from window: NSWindow?) {
        let model = AppModel.shared
        guard !model.temporaryMode else {
            HUD.shared.show(L("一時履歴モードの間は書き出せません。モードを終えてからお試しください", "Can't export in temporary history mode. Turn it off and try again."), duration: 4)
            return
        }
        guard let password = askPassword(confirm: true, window: window) else { return }
        let panel = NSSavePanel()
        panel.title = L("履歴とピン留めを書き出す", "Export History and Pinned Items")
        let f = DateFormatter()
        // 暦の設定（和暦など）によらず、西暦の数字でファイル名を作る
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        // 拡張子は付けない。macOS の知らない種類なので、付けておいても保存の画面がもう 1 つ足してしまう
        panel.nameFieldStringValue = L("ClipPeek 履歴 \(f.string(from: Date()))", "ClipPeek History \(f.string(from: Date()))")
        panel.allowedContentTypes = [fileType]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // 確認の画面を出している間に、ショートカットで一時履歴モードに入っていたら、一時的な履歴を書き出さない
        guard !model.temporaryMode else {
            HUD.shared.show(L("一時履歴モードの間は書き出せません。モードを終えてからお試しください", "Can't export in temporary history mode. Turn it off and try again."), duration: 4)
            return
        }
        let items = model.history.items
        let store = model.store
        HUD.shared.show(L("書き出しています…", "Exporting…"), duration: 30)
        // 画像の読み込みと鍵の計算は重いので、裏で行う
        DispatchQueue.global(qos: .userInitiated).async {
            let result: Result<Int, Error> = Result {
                try HistoryArchive.write(items: items, to: url, password: password) { store?.readBlob(id: $0) }
            }
            DispatchQueue.main.async {
                switch result {
                case .success(let n): HUD.shared.show(L("\(n) 件を書き出しました。開くにはパスワードが要ります", "Exported \(n) items. The password is required to open the file."), duration: 4)
                case .failure(let e): HUD.shared.show(L("書き出せませんでした（\(reason(e))）", "Couldn't export (\(reason(e)))"), duration: 5)
                }
            }
        }
    }

    private static func reason(_ e: Error) -> String { (e as? HistoryArchive.ArchiveError)?.message.text ?? e.localizedDescription }

    static func `import`(from window: NSWindow?) {
        let model = AppModel.shared
        guard !model.temporaryMode else {
            HUD.shared.show(L("一時履歴モードの間は読み込めません。モードを終えてからお試しください", "Can't import in temporary history mode. Turn it off and try again."), duration: 4)
            return
        }
        let panel = NSOpenPanel()
        panel.title = L("履歴とピン留めを読み込む", "Import History and Pinned Items")
        panel.allowedContentTypes = [fileType]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url,
              let password = askPassword(confirm: false, window: window) else { return }
        HUD.shared.show(L("読み込んでいます…", "Importing…"), duration: 30)
        model.importHistory(from: url, password: password) { result in
            switch result {
            case .success(let counts):
                showImportResult(counts)
            case .failure(let e):
                HUD.shared.show(L("読み込めませんでした（\(reason(e))）", "Couldn't import (\(reason(e)))"), duration: 5)
            }
        }
    }

    private static func showImportResult(_ result: (added: Int, skipped: Int, pruned: Int)?) {
        guard let r = result else {
            HUD.shared.show(AppModel.shared.temporaryMode
                ? L("一時履歴モードの間は読み込めません。モードを終えてからお試しください", "Can't import in temporary history mode. Turn it off and try again.")
                : L("履歴を保存できない状態のため、読み込めませんでした", "Couldn't import because history can't be saved right now"), duration: 4)
            return
        }
        var parts = [L("\(r.added) 件を読み込みました", "Imported \(r.added) items")]
        if r.skipped > 0 { parts.append(L("同じ内容がすでにある \(r.skipped) 件は足していません", "Skipped \(r.skipped) items already in history")) }
        if r.pruned > 0 { parts.append(L("保存期間・件数の上限を超えた \(r.pruned) 件は残りません", "\(r.pruned) items over the retention or item limit won't be kept")) }
        HUD.shared.show(parts.joined(separator: L("。", ". ")), duration: 6)
    }

    /// パスワードを尋ねる。書き出すときは、確かめのためにもう一度入れてもらう
    private static func askPassword(confirm: Bool, window: NSWindow?) -> String? {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = confirm ? L("書き出すファイルのパスワード", "Password for the exported file") : L("ファイルのパスワード", "File password")
        a.informativeText = confirm
            ? L("読み込むときに要ります（\(HistoryArchive.minimumPasswordLength) 文字以上）。忘れると、どうやっても開けません。", "Required for importing (at least \(HistoryArchive.minimumPasswordLength) characters). If you forget it, the file can't be opened.")
            : L("書き出したときに決めたパスワードを入れてください。", "Enter the password you set when exporting.")
        let first = NSSecureTextField(frame: NSRect(x: 0, y: confirm ? 30 : 0, width: 260, height: 24))
        first.placeholderString = L("パスワード", "Password")
        let second = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        second.placeholderString = L("もう一度", "Verify")
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: confirm ? 54 : 24))
        box.addSubview(first)
        if confirm {
            box.addSubview(second)
            first.nextKeyView = second
        }
        a.accessoryView = box
        a.addButton(withTitle: confirm ? L("書き出す", "Export") : L("読み込む", "Import"))
        a.addButton(withTitle: L("キャンセル", "Cancel"))
        a.window.initialFirstResponder = first
        while true {
            guard a.runModal() == .alertFirstButtonReturn else { return nil }
            let pw = first.stringValue
            if confirm, pw.count < HistoryArchive.minimumPasswordLength {
                a.informativeText = L("\(HistoryArchive.minimumPasswordLength) 文字以上にしてください。", "Use at least \(HistoryArchive.minimumPasswordLength) characters.")
                continue
            }
            if confirm, pw != second.stringValue {
                a.informativeText = L("2 つのパスワードが違います。もう一度入れてください。", "The passwords don't match. Please enter them again.")
                second.stringValue = ""
                continue
            }
            if pw.isEmpty { continue }
            return pw
        }
    }
}
