import AppKit
import ClipPeekCore
import UniformTypeIdentifiers

// MARK: - 設定の書き出し・読み込み（SPEC 11 章）

enum SettingsFile {
    /// 書き出す。履歴やスニペットの中身は入れない（設定だけ）
    static func export(from window: NSWindow?) {
        let panel = NSSavePanel()
        panel.title = L("設定を書き出す", "Export Settings")
        panel.nameFieldStringValue = L("ClipPeek 設定.json", "ClipPeek Settings.json")
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        let save = { (resp: NSApplication.ModalResponse) in
            guard resp == .OK, let url = panel.url else { return }
            do {
                let data = try SettingsTransfer.export(AppModel.shared.settings)
                try data.write(to: url, options: .atomic)
                HUD.shared.show(L("設定を書き出しました", "Settings exported"))
            } catch {
                HUD.shared.show(L("書き出せませんでした（\(error.localizedDescription)）", "Couldn't export (\(error.localizedDescription))"), duration: 4)
            }
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: save) } else { save(panel.runModal()) }
    }

    private static func describe(_ c: SettingsTransfer.PrivacyChange) -> String {
        switch c {
        case .sensitivePatternsOff: return L("秘密の情報に見える形（API キーなど）も記録する", "Text that looks like secrets (API keys, etc.) will be recorded")
        case .concealedRecorded: return L("機密の印が付いたコピー（パスワードなど）も記録する", "Copies marked as confidential (passwords, etc.) will be recorded")
        case .transientRecorded: return L("一時的な内容の印が付いたコピーも記録する", "Copies marked as transient will be recorded")
        case .universalClipboardRecorded: return L("ほかのデバイスからのコピーも記録する", "Copies from other devices will be recorded")
        case .excludedAppsRemoved(let n): return L("除外アプリが \(n) 個外れる", "\(n) excluded \(n == 1 ? "app is" : "apps are") removed")
        case .customPatternsChanged: return L("自分で足した除外のパターンが変わる", "Your custom exclusion patterns change")
        case .clearedContentKept: return L("ほかのアプリが空にした内容を、履歴から消さない", "Content cleared by other apps stays in history")
        case .linkPreviewAutomatic: return L("URL のページ情報を自動で取りに行く", "Link previews are fetched automatically")
        case .snippetSyncFolder(let path):
            return path.map { L("スニペットを「\($0)」に暗号化せずに書き出して同期する", "Snippets will be synced unencrypted to “\($0)”") }
                ?? L("スニペットの同期をやめる", "Snippet sync is turned off")
        }
    }

    /// 読み込む。読み込む前に確かめる（いまの設定は置き換わる）
    static func `import`(from window: NSWindow?, apply: @escaping (AppSettings) -> Void) {
        let panel = NSOpenPanel()
        panel.title = L("設定を読み込む", "Import Settings")
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        let open = { (resp: NSApplication.ModalResponse) in
            guard resp == .OK, let url = panel.url else { return }
            let new: AppSettings
            do {
                let data = try Data(contentsOf: url)
                new = try SettingsTransfer.importing(data, keepingStateOf: AppModel.shared.settings)
            } catch SettingsTransfer.ImportError.newerVersion {
                HUD.shared.show(L("新しい ClipPeek で書き出した設定のため、読み込めません", "These settings were exported from a newer version of ClipPeek and can't be imported"), duration: 4)
                return
            } catch {
                HUD.shared.show(L("ClipPeek の設定ファイルとして読めませんでした", "Couldn't read this as a ClipPeek settings file"), duration: 4)
                return
            }
            let a = NSAlert()
            a.messageText = L("設定を読み込みますか？", "Import settings?")
            a.informativeText = L("いまの設定が「\(url.lastPathComponent)」の内容に置き換わります。履歴とスニペットはそのままです。", "Your current settings will be replaced with the contents of “\(url.lastPathComponent)”. History and snippets aren't affected.")
                + (new.folders.contains { !FileManager.default.fileExists(atPath: $0.path) }
                    ? L("\n\nこの Mac にないフォルダの登録も含まれています。読み込んだ後、設定の「フォルダタブ」で確かめてください。", "\n\nIt also includes folders that don't exist on this Mac. After importing, check them under Folder tabs in settings.") : "")
            // 記録や送り先がゆるくなる設定は、読み込む前に知らせる（知らないうちに機密の除外が外れたりしないように）
            let changes = SettingsTransfer.privacyChanges(from: AppModel.shared.settings, to: new).map(Self.describe)
            if !changes.isEmpty {
                a.informativeText += L("\n\n次のプライバシーの設定が変わります:\n", "\n\nThese privacy settings will change:\n")
                    + changes.map { "• " + $0 }.joined(separator: "\n")
            }
            a.addButton(withTitle: L("読み込む", "Import"))
            a.addButton(withTitle: L("キャンセル", "Cancel"))
            guard a.runModal() == .alertFirstButtonReturn else { return }
            apply(new)
            HUD.shared.show(L("設定を読み込みました", "Settings imported"))
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: open) } else { open(panel.runModal()) }
    }
}
