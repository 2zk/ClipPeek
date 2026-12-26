import AppKit
import ClipPeekCore
import SwiftUI

// MARK: - 設定

final class SettingsViewModel: ObservableObject {
    @Published var s: AppSettings {
        didSet {
            var new = s
            // 定期的に消す設定を変えたら、変えた時点を起点にする（入れ直した直後に古い起点で消さないため）
            if oldValue.periodicClear != new.periodicClear {
                new.lastPeriodicClear = new.periodicClear == .off ? nil : Date()
                s = new // didSet の中の代入では didSet は呼ばれない
            }
            AppModel.shared.updateSettings { $0 = new }
            if oldValue.launchAtLogin != new.launchAtLogin { LoginItem.set(new.launchAtLogin) }
        }
    }
    @Published var axTrusted = AX.isTrusted
    @Published var pasteboard = Permissions.pasteboardBehavior
    @Published var screenCapture = Permissions.screenCaptureAllowed
    /// 通知の許可の状態（SPEC 13.1）
    @Published var notifications = L("確かめています…", "Checking…")

    /// 初めに 1 回だけ入れる。片付け（deinit）からも読む
    nonisolated(unsafe) private var observer: NSObjectProtocol?

    init() {
        s = AppModel.shared.settings
        // パネル側で変わった設定（前回のタブ、ゴミ箱の確認など）を取り込み、古い写しで上書きしない
        observer = NotificationCenter.default.observeOnMain(.settingsChanged) { [weak self] _ in
            self?.reloadSettings()
        }
    }

    deinit { observer.map(NotificationCenter.default.removeObserver) }

    func refreshPermissions() {
        axTrusted = AX.isTrusted
        pasteboard = Permissions.pasteboardBehavior
        screenCapture = Permissions.screenCaptureAllowed
        Permissions.notificationStatus { [weak self] in self?.notifications = $0 }
    }

    func reloadSettings() {
        let current = AppModel.shared.settings
        if current != s { s = current }
    }

    struct TabEntry: Identifiable {
        let key: String
        let title: String
        var id: String { key }
    }

    /// 設定画面に出すタブの並び（非表示のタブも含む）。編集中の設定から作る
    var tabEntries: [TabEntry] {
        let available = TabLayout.builtinKeys + s.folders.map { PanelTab.folder($0.id).key }
        let names = ["text": L("テキスト", "Text"), "image": L("画像", "Images"), "file": L("ファイル", "Files"), "snippets": L("スニペット", "Snippets")]
        return TabLayout.ordered(available: available, order: s.tabOrder).map { key in
            let folderName = s.folders.first { PanelTab.folder($0.id).key == key }.map { L("\($0.name)（フォルダ）", "\($0.name) (folder)") }
            return TabEntry(key: key, title: names[key] ?? folderName ?? key)
        }
    }

    func moveTab(_ key: String, by delta: Int) {
        let keys = tabEntries.map(\.key)
        guard let i = keys.firstIndex(of: key) else { return }
        s.tabOrder = TabLayout.move(keys, index: i, by: delta)
    }

    func isTabVisible(_ key: String) -> Bool { !s.hiddenTabs.contains(key) }

    func setTab(_ key: String, visible: Bool) {
        if visible {
            s.hiddenTabs.removeAll { $0 == key }
        } else {
            // すべてのタブを隠すことはできない
            let shown = tabEntries.filter { isTabVisible($0.key) }
            guard shown.count > 1, !s.hiddenTabs.contains(key) else { return }
            s.hiddenTabs.append(key)
        }
    }
}

struct SettingsView: View {
    @ObservedObject var model: SettingsViewModel
    /// 同期の状態が変わったら描き直す
    @State private var syncTick = 0

    /// 保存した色（RGBA）を ColorPicker で選べるようにする。枠に使うので不透明にする
    private func frameColor(_ kp: WritableKeyPath<AppSettings, RGBA>) -> Binding<Color> {
        Binding(get: {
            let c = model.s[keyPath: kp]
            return Color(.sRGB, red: c.r, green: c.g, blue: c.b, opacity: 1)
        }, set: { color in
            guard let c = NSColor(color).usingColorSpace(.sRGB) else { return }
            model.s[keyPath: kp] = WindowFrameColor.normalized(RGBA(r: c.redComponent, g: c.greenComponent, b: c.blueComponent))
        })
    }

    /// 枠の色の設定（オン・オフと色、既定の色に戻すボタン）
    @ViewBuilder private func frameColorRow(_ title: String, on: WritableKeyPath<AppSettings, Bool>, color: WritableKeyPath<AppSettings, RGBA>) -> some View {
        Toggle(title, isOn: Binding(get: { model.s[keyPath: on] }, set: { model.s[keyPath: on] = $0 }))
        if model.s[keyPath: on] {
            LabeledContent(L("枠の色", "Frame color")) {
                HStack {
                    SwiftUI.ColorPicker("", selection: frameColor(color), supportsOpacity: false)
                        .labelsHidden()
                        .accessibilityLabel(L("\(title)の色", "\(title) color"))
                    Button(L("既定の色に戻す", "Reset to default")) { model.s[keyPath: color] = WindowFrameColor.defaultColor }
                        .disabled(model.s[keyPath: color] == WindowFrameColor.defaultColor)
                }
            }
        }
    }

    /// 表示するペイン（設定の窓の上のツールバーで切り替える）
    let pane: SettingsPane

    var body: some View {
        Form {
            switch pane {
            case .general:
                generalSection
                permissionsSection
                TerminalCommandSection(command: .shared)
                updatesSection
                exportSection
            case .panel:
                panelSection
                tabsSection
            case .history:
                historySection
            case .privacy:
                privacySection
            case .editor:
                editorSection
                snippetSyncSection
            case .folders:
                foldersSection
            case .screenshots:
                screenshotsSection
            case .shortcuts:
                shortcutsSection
            }
        }
        .formStyle(.grouped)
        .onAppear { model.refreshPermissions(); model.reloadSettings() }
    }

    @ViewBuilder private var permissionsSection: some View {
            Section(L("許可", "Permissions")) {
                PermissionRow(Permissions.accessibilityName, purpose: L("自動で貼り付けるのに使います", "Used to paste automatically"), open: { Permissions.openAccessibilitySettings() }) {
                    StatusBadge(ok: model.axTrusted, text: model.axTrusted ? L("許可済み", "Allowed") : L("未許可", "Not allowed"))
                }
                PermissionRow(L("クリップボードの読み取り", "Paste from Other Apps"), purpose: L("履歴を記録するのに使います", "Used to record history"), open: { Permissions.openPasteboardSettings() }) {
                    Text(model.pasteboard)
                }
                PermissionRow(Permissions.screenCaptureName, purpose: L("スクリーンショットに使います", "Used for screenshots"), open: { Permissions.openScreenCaptureSettings() }) {
                    StatusBadge(ok: model.screenCapture, text: model.screenCapture ? L("許可済み", "Allowed") : L("未許可", "Not allowed"))
                }
                PermissionRow(L("通知", "Notifications"), purpose: L("アイコンを隠しているときの知らせに使います", "Used for alerts while the menu bar icon is hidden"), open: { Permissions.openNotificationSettings() }) {
                    Text(model.notifications)
                }
                LabeledContent {
                    VStack(alignment: .trailing, spacing: 2) {
                        // ここで読みに行くと macOS の確認が出ることがあるので、パネルで最後に読んだときの結果を出す
                        let blocked = model.s.folders.filter { FolderService.shared.accessStatus($0.id) == false }
                        StatusBadge(ok: blocked.isEmpty, text: blocked.isEmpty ? L("読めなかった登録フォルダはありません", "All registered folders could be read") : L("読めないフォルダ: ", "Unreadable folders: ") + blocked.map(\.name).joined(separator: L("、", ", ")))
                        Button(L("システム設定を開く", "Open System Settings")) { Permissions.openFilesAndFoldersSettings() }
                    }
                } label: {
                    Text(L("フォルダへのアクセス", "Folder access"))
                    Text(L("フォルダタブ、スクリーンショットの保存先、ファイル項目の画像に使います", "Used for folder tabs, the screenshot folder, and images of file items"))
                }
                Note(L("履歴を確認なしで記録するには、クリップボードの読み取りを「常に許可」にしてください。", "To record history without being asked, set Paste from Other Apps to “Always allow”."))
                if !model.screenCapture {
                    Note(L("「\(Permissions.screenCaptureName)」は、初めて撮るときに案内します。許可した直後は、ClipPeek を開き直すと反映されます。", "You'll be guided to \(Permissions.screenCaptureName) the first time you take a screenshot. After allowing it, relaunch ClipPeek for the change to take effect."))
                }
                Button(L("状態を確かめ直す", "Check again")) { model.refreshPermissions() }
            }
    }

    @ViewBuilder private var generalSection: some View {
            Section(L("一般", "General")) {
                Toggle(L("ログイン時に起動", "Open at login"), isOn: $model.s.launchAtLogin)
                Picker(L("表示言語", "Language"), selection: $model.s.language) {
                    ForEach(AppSettings.Language.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                if Lang.needsRelaunch(for: model.s.language) {
                    HStack {
                        Note("ClipPeek を開き直すと反映されます / Relaunch ClipPeek to apply", color: .orange)
                        Spacer()
                        Button("開き直す / Relaunch") { AppRelauncher.relaunch() }
                    }
                }
                ChoicePicker(L("外観", "Appearance"), selection: $model.s.appearance)
                Toggle(L("メニューバーにアイコンを表示", "Show icon in menu bar"), isOn: $model.s.showMenuBarIcon)
                if !model.s.showMenuBarIcon {
                    Note(L("アイコンで知らせていたこと（記録しなかったことなど）は、macOS の通知と、パネルの上部の表示で知らせます。設定はパネルの「…」メニュー（⌘J）から開けます。", "Notices normally shown by the icon (such as skipped items) appear as macOS notifications and at the top of the panel. You can open settings from the panel's “…” menu (⌘J)."))
                }
                Toggle(isOn: $model.s.showDockIcon) {
                    Text(L("Dock にアイコンを表示", "Show icon in Dock"))
                    Text(L("⌘Tab の一覧にも出ます。Dock のアイコンを押すとパネルが開きます", "Also shows ClipPeek in the ⌘Tab switcher. Click the Dock icon to open the panel"))
                }
                LabeledContent(L("「次回から確認しない」を選んだ確認", "Confirmations set to “Don't ask again”")) {
                    Button(L("すべて元に戻す", "Reset all")) {
                        model.s.confirmTrash = true
                        model.s.confirmClearAll = true
                        HUD.shared.show(L("確認をすべて出すように戻しました", "All confirmations will be shown again"))
                    }
                }
            }
    }

    /// ⇧Return / ⌥Return の選択肢の名前。入れ替えがオンのときは、「書式なしで貼る」を割り当てたキーは書式付きで貼るので、その名前にする（SPEC 5.7）
    private func returnActionLabel(_ action: ReturnAction) -> String {
        if action == .plain, model.s.alwaysPlainText { return L("書式付きで貼る", "Paste with formatting") }
        return T(action.rawValue)
    }

    @ViewBuilder private var panelSection: some View {
            Section(L("パネル", "Panel")) {
                Picker(L("パネルを開く位置", "Panel position"), selection: $model.s.panelPosition) {
                    Text(L("マウスカーソルの位置", "At mouse pointer")).tag(AppSettings.PanelPosition.mouse)
                    Text(L("画面中央", "Center of screen")).tag(AppSettings.PanelPosition.center)
                    Text(L("前回の位置", "Last position")).tag(AppSettings.PanelPosition.last)
                }
                Picker(L("パネルを開いたときのタブ", "Tab when opening the panel"), selection: $model.s.panelStartTab) {
                    Text(L("前回のタブ", "Last tab")).tag(AppSettings.PanelStartTab.last)
                    Text(L("常にテキストタブ", "Always Text tab")).tag(AppSettings.PanelStartTab.text)
                }
                Toggle(L("選んだ後に自動で貼り付ける", "Paste automatically after selecting"), isOn: $model.s.autoPaste)
                Toggle(L("Return で書式なし、⇧Return で書式付きで貼る", "Paste plain text with Return, rich text with ⇧Return"), isOn: $model.s.alwaysPlainText)
                Note(L("オンにすると、Return と、下で「書式付きで貼る」になるキーの役割が入れ替わります。変わるのはテキストの項目だけです。", "When on, Return and the key shown below as “Paste with formatting” swap roles. Only text items are affected."))
                ChoicePicker("⇧Return", selection: $model.s.shiftReturn, label: returnActionLabel)
                ChoicePicker("⌥Return", selection: $model.s.optionReturn, label: returnActionLabel)
                Stepper(L("貼った後にクリップボードを戻すまで: \(String(format: "%.1f", model.s.restoreDelay)) 秒", "Restore clipboard after: \(String(format: "%.1f", model.s.restoreDelay)) sec"), value: $model.s.restoreDelay, in: 0.2...3, step: 0.1)
                ChoicePicker(L("まとめて貼るときの区切り", "Separator when pasting multiple items"), selection: $model.s.separator)
                ChoicePicker(L("パネルの文字の大きさ", "Panel text size"), selection: $model.s.panelTextSize)
            }
            Section(L("固定ウィンドウ", "Keep Open")) {
                ChoicePicker(L("固定に切り替えたときのタブ", "Tab when switching to Keep Open"), selection: $model.s.fixedTab)
                Picker(L("操作しないと自動で隠す", "Hide automatically when idle"), selection: $model.s.fixedAutoHideSeconds) {
                    Text(L("オフ", "Off")).tag(0)
                    ForEach([10, 30, 60, 300], id: \.self) { Text($0 < 60 ? L("\($0) 秒", "\($0) sec") : L("\($0 / 60) 分", "\($0 / 60) min")).tag($0) }
                }
            }
    }

    @ViewBuilder private var editorSection: some View {
            Section(L("エディタ", "Editor")) {
                ChoicePicker(L("エディタの文字の大きさ", "Editor text size"), selection: $model.s.editorTextSize)
                LabeledContent(L("下書きの控え", "Keep drafts")) {
                    HStack {
                        Text(L("書きかけ", "Unfinished"))
                        TextField("", value: $model.s.draftUnfinishedLimit, format: .number).frame(width: 44)
                            .accessibilityLabel(L("書きかけの下書きの件数", "Number of unfinished drafts"))
                        Text(L("件・貼った後", "· pasted"))
                        TextField("", value: $model.s.draftPastedLimit, format: .number).frame(width: 44)
                            .accessibilityLabel(L("貼った後の下書きの件数", "Number of pasted drafts"))
                        Text(L("件・", "for"))
                        TextField("", value: $model.s.draftPastedDays, format: .number).frame(width: 44)
                            .accessibilityLabel(L("貼った後の下書きを残す日数", "Days to keep pasted drafts"))
                        Text(L("日", "days"))
                    }
                }
                Toggle(L("エディタから貼った文章を履歴に記録する", "Record text pasted from the editor in history"), isOn: $model.s.recordEditorOutput)
                Picker(L("インデントの幅", "Indent width"), selection: $model.s.editorIndent) {
                    Text(L("スペース 2 つ", "2 spaces")).tag("  ")
                    Text(L("スペース 4 つ", "4 spaces")).tag("    ")
                    Text(L("タブ", "Tab")).tag("\t")
                }
                Toggle(L("Markdown の見た目を表示する", "Show Markdown styling"), isOn: $model.s.editorMarkdownStyling)
                TextField(L("スニペットの日付（{{date}}）の書式", "Snippet date format ({{date}})"), text: $model.s.snippetDateFormat)
                Note(L("例: yyyy-MM-dd → 2026-12-17、yyyy年M月d日 → 2026年12月17日。{{date|M/d}} のように、スニペットごとに変えることもできます。", "Examples: yyyy-MM-dd → 2026-12-17, MMM d, yyyy → Dec 17, 2026. You can also set it per snippet, like {{date|M/d}}."))
            }
    }

    @ViewBuilder private var snippetSyncSection: some View {
            Section(L("スニペットの同期", "Snippet sync")) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(L("同期するフォルダ", "Sync folder"))
                        Spacer()
                        if model.s.snippetSyncFolder != nil {
                            Button(L("今すぐ同期", "Sync now")) { SnippetSyncService.shared.syncNow() }
                            Button(L("同期をやめる", "Stop syncing")) { model.s.snippetSyncFolder = nil }
                        }
                        Button(model.s.snippetSyncFolder == nil ? L("フォルダを選ぶ…", "Choose folder…") : L("フォルダを変える…", "Change folder…")) { chooseSyncFolder() }
                    }
                    if let f = model.s.snippetSyncFolder {
                        Text(L("フォルダ: \((f as NSString).abbreviatingWithTildeInPath)", "Folder: \((f as NSString).abbreviatingWithTildeInPath)")).font(.caption)
                        let svc = SnippetSyncService.shared
                        if let e = svc.lastError {
                            Note(e, color: .red)
                        } else if let d = svc.lastSync {
                            Note(L("最後に同期: \(d.localized(date: .omitted, time: .shortened))", "Last synced: \(d.localized(date: .omitted, time: .shortened))"))
                        }
                    }
                    Note(L("iCloud Drive や Dropbox など、Mac の間で同期されるフォルダを選びます。そこに「\(SnippetSync.fileName)」を置いて、ほかの Mac と同じスニペットを使います。同期するのはスニペットだけで、履歴・ピン留め・ショートカットは同期しません。このファイルは暗号化しないので、パスワードなどはスニペットに入れないでください。", "Choose a folder that syncs between your Macs, such as iCloud Drive or Dropbox. ClipPeek keeps “\(SnippetSync.fileName)” there so your other Macs use the same snippets. Only snippets are synced, not history, pinned items, or shortcuts. This file isn't encrypted, so don't put passwords or similar in snippets."))
                }
                .id(syncTick)
                .onReceive(NotificationCenter.default.publisher(for: .snippetSyncStatusChanged)) { _ in syncTick += 1 }
            }
    }

    /// 件数の上限や保存期間の 1 行。空欄は無制限
    private func limitRow(_ title: String, _ kp: WritableKeyPath<HistoryLimits, Int?>) -> some View {
        LabeledContent(title) {
            LimitField(value: $model.s.limits[dynamicMember: kp]).frame(width: 80)
                .accessibilityLabel(title)
        }
    }

    /// 履歴の設定。どの種類に効くかが分かるよう、共通・テキスト・画像・ファイルに分ける（SPEC 11.2）
    @ViewBuilder private var historySection: some View {
            Section(L("共通", "All types")) {
                Picker(L("並び順", "Sort order"), selection: $model.s.sortOrder) {
                    Text(L("最後に使った順", "Last used")).tag(HistorySortOrder.lastUsed)
                    Text(L("コピーした順", "Date copied")).tag(HistorySortOrder.copied)
                }
                Toggle(L("重複も別項目として残す", "Keep duplicates as separate items"), isOn: $model.s.keepDuplicates)
                Toggle(L("終了時に履歴を消す（ピン留めは残す）", "Clear history on quit (keeps pinned items)"), isOn: $model.s.clearOnQuit)
                ChoicePicker(L("定期的に履歴を消す（ピン留めは残す）", "Clear history periodically (keeps pinned items)"), selection: $model.s.periodicClear)
                Toggle(L("履歴をすべて消すときに確認する", "Confirm before clearing all history"), isOn: $model.s.confirmClearAll)
                Note(L("履歴数の上限と保存期間は、下で種類ごとに決めます。超えたものは古い順に消えます。空欄にすると無制限になります。ピン留めした項目は数えず、消しません。変えた数は、Return を押すか、ほかの欄に移ると反映されます。", "Set the maximum number of items and how long to keep them for each type below. The oldest items over a limit are removed. Leave a field empty for no limit. Pinned items aren't counted or removed. Changes take effect when you press Return or move to another field."))
            }
            Section(L("テキスト", "Text")) {
                LabeledContent(L("記録する形式", "Record")) {
                    HStack {
                        Toggle(L("テキスト", "Text"), isOn: $model.s.recordPlainText)
                        Toggle("RTF", isOn: $model.s.recordRTF)
                        Toggle("HTML", isOn: $model.s.recordHTML)
                        Toggle("URL", isOn: $model.s.recordURL)
                    }
                }
                limitRow(L("テキスト履歴数の上限", "Max text items"), \.maxTextCount)
                limitRow(L("テキストの保存期間（日）", "Keep text for (days)"), \.textMaxAgeDays)
                LabeledContent(L("1 件の大きさの上限（文字）", "Per-item size limit (characters)")) {
                    TextField("", value: $model.s.maxTextLength, format: .number).labelsHidden().frame(width: 90)
                        .accessibilityLabel(L("テキスト 1 件の大きさの上限（文字）", "Text per-item size limit (characters)"))
                }
                LabeledContent(L("一覧に出す文字数", "Characters in list")) {
                    TextField("", value: $model.s.listExcerptLength, format: .number).labelsHidden().frame(width: 60)
                        .accessibilityLabel(L("一覧に出す文字数", "Characters in list"))
                }
                Toggle(L("カラーコードに色見本を添える", "Show swatches next to color codes"), isOn: $model.s.colorSwatches)
                Toggle(L("# なしのカラーコード（FF9500 など）も色として扱う", "Treat color codes without # (like FF9500) as colors"), isOn: $model.s.bareHexColors)
                Toggle(L("CSS のカラーネーム（tomato など）も色として扱う", "Treat CSS color names (like tomato) as colors"), isOn: $model.s.cssColorNames)
                ChoicePicker(L("URL のページ情報の取得", "Fetch page info for URLs"), selection: $model.s.linkPreview)
                Note(L("ページ情報（題・アイコン・説明）を取るときだけ、そのページにアクセスします。自動の設定でも、ログイン・招待・確認などのリンクや、社内・手元のアドレスには、押したときだけアクセスします。", "ClipPeek accesses a page only to fetch its info (title, icon, and description). Even when set to automatic, sign-in, invitation, and verification links, and internal or local addresses, are accessed only when you click."))
            }
            Section(L("画像", "Images")) {
                LabeledContent(L("記録する形式", "Record")) {
                    HStack {
                        Toggle(L("画像", "Images"), isOn: $model.s.recordImages)
                        Toggle(L("PDF（画像として）", "PDF (as image)"), isOn: $model.s.recordPDF)
                    }
                }
                limitRow(L("画像履歴数の上限", "Max image items"), \.maxImageCount)
                limitRow(L("画像の保存期間（日）", "Keep images for (days)"), \.imageMaxAgeDays)
                LabeledContent(L("1 件の大きさの上限（MB）", "Per-item size limit (MB)")) {
                    TextField("", value: Binding(get: { model.s.maxImageBytes / 1_048_576 },
                                                 set: { model.s.maxImageBytes = min(max(1, $0), 500) * 1_048_576 }), format: .number).labelsHidden().frame(width: 60)
                        .accessibilityLabel(L("画像 1 件の大きさの上限（MB）", "Image per-item size limit (MB)"))
                }
                Toggle(L("macOS 標準のスクリーンショット（ファイルに保存したもの）を画像タブに記録する", "Record macOS screenshots (saved as files) in the Images tab"), isOn: $model.s.recordSystemScreenshots)
                Note(L("保存先（\(SystemScreenshotWatcher.systemFolder)）に新しくできたスクリーンショットを記録します。初めてオンにしたとき、そのフォルダを読む許可を求められることがあります。", "Records new screenshots saved to \(SystemScreenshotWatcher.systemFolder). When you first turn this on, you may be asked for permission to read that folder."))
            }
            Section(L("ファイル", "Files")) {
                Toggle(L("Finder でコピーしたファイルを記録する", "Record files copied in Finder"), isOn: $model.s.recordFiles)
                limitRow(L("ファイル履歴数の上限", "Max file items"), \.maxFileCount)
                limitRow(L("ファイルの保存期間（日）", "Keep files for (days)"), \.fileMaxAgeDays)
                Note(L("Finder でコピーした画像ファイルは画像タブにも出ますが、ファイルとして数えます。履歴から消えても、元のファイルは消えません。", "Image files copied in Finder also appear in the Images tab, but they count as files. Removing an item from history doesn't delete the original file."))
                Toggle(L("Finder でコピーした画像ファイルの中身も保存する", "Also save the contents of image files copied in Finder"), isOn: $model.s.saveImageFileContents)
                Note(L("元のファイルを消したり移したりしても、パネルで画像を見たり貼ったりできます。", "You can still view and paste the image from the panel even if the original file is moved or deleted."))
                ChoicePicker(L("コピー・貼り付けするパスの書式", "Path format for copying and pasting"), selection: $model.s.pathFormat)
            }
    }

    @ViewBuilder private var privacySection: some View {
            Section(L("プライバシー", "Privacy")) {
                Toggle(L("機密の印が付いた内容を記録しない", "Don't record content marked as confidential"), isOn: $model.s.skipConcealed)
                Toggle(L("一時的な内容の印が付いたものを記録しない", "Don't record content marked as transient"), isOn: $model.s.skipTransient)
                Toggle(L("ほかの Apple デバイスでコピーした内容を記録する", "Record content copied on other Apple devices"), isOn: $model.s.recordUniversalClipboard)
                Toggle(L("秘密鍵・API キー・カード番号の形のものを記録しない", "Don't record content that looks like private keys, API keys, or card numbers"), isOn: $model.s.excludeSensitivePatterns)
                Toggle(L("↑ で記録しなかったときに知らせる", "Notify when the above skips content"), isOn: $model.s.notifyPatternExclusion)
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("自分で足す除外のパターン（正規表現。1 行に 1 つ。# で始まる行はメモ）", "Custom exclusion patterns (regular expressions, one per line; lines starting with # are comments)"))
                    TextEditor(text: $model.s.customSensitivePatterns)
                        .font(.system(.body, design: .monospaced))
                        .frame(height: 64)
                        .accessibilityLabel(L("自分で足す除外のパターン", "Custom exclusion patterns"))
                    let bad = PrivacyFilter.invalidPatterns(PrivacyFilter.parsePatterns(model.s.customSensitivePatterns))
                    if bad.isEmpty {
                        Note(L("コピーした内容の全体がこの形のときに記録しません。例: EMP-[0-9]{6}", "Copied content isn't recorded when all of it matches a pattern. Example: EMP-[0-9]{6}"))
                    } else {
                        Note(L("正規表現として読めない行があります（使いません）: ", "Some lines aren't valid regular expressions (ignored): ") + bad.joined(separator: L("、", ", ")), color: .red)
                    }
                }
                .disabled(!model.s.excludeSensitivePatterns)
                Toggle(L("一時履歴モードの間、スニペットとフォルダタブも隠す", "Also hide snippets and folder tabs in temporary history mode"), isOn: $model.s.temporaryModeHidesSnippetsAndFolders)
                Note(L("一時履歴モードは、画面共有やプレゼンのときに使います。普段の履歴・ピン留め・エディタの下書きを隠し、モードを終えるとその間の履歴を消します。メニューバーや、パネルの「…」メニュー（⌘J）で切り替えます。", "Use temporary history mode when sharing your screen or presenting. It hides your usual history, pinned items, and editor drafts, and deletes history from that period when you turn it off. Switch it from the menu bar or the panel's “…” menu (⌘J)."))
                HStack {
                    Text(L("履歴とピン留め", "History and pinned items"))
                    Spacer()
                    Button(L("書き出す…", "Export…")) { HistoryFile.export(from: NSApp.keyWindow) }
                    Button(L("読み込む…", "Import…")) { HistoryFile.import(from: NSApp.keyWindow) }
                }
                Note(L("Mac を買い替えたときに使います。パスワードを付けて書き出し、パスワードがないと開けません。注釈を直すために残している編集前の画像は含めません。", "Use this when moving to a new Mac. The export is protected with a password and can't be opened without it. Original images kept for re-editing annotations aren't included."))
                Toggle(L("パスワード管理アプリなどがクリップボードを空にしたら、その内容を履歴からも消す", "Remove from history when a password manager or other app clears the clipboard"), isOn: $model.s.removeClearedContent)
                Note(L("コピーしてから 2 分以内に、ほかのアプリがクリップボードを空にしたときだけ消します。", "Only when another app clears the clipboard within 2 minutes of copying."))
                UnreadableDataRow()
                VStack(alignment: .leading) {
                    Text(L("除外アプリ（ここでコピーした内容は記録しない）", "Excluded apps (content copied in these apps isn't recorded)"))
                    ForEach(model.s.excludedBundleIDs, id: \.self) { id in
                        HStack {
                            Text(appName(id)).frame(maxWidth: .infinity, alignment: .leading)
                            Button(L("外す", "Remove")) { model.s.excludedBundleIDs.removeAll { $0 == id } }
                        }
                    }
                    Button(L("アプリを追加…", "Add app…")) { addExcludedApp() }
                }
            }
    }

    @ViewBuilder private var foldersSection: some View {
            Section(L("フォルダタブ", "Folder tabs")) {
                ForEach(model.s.folders) { f in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            TextField(L("表示名", "Display name"), text: folderBinding(f.id, \.name, "")).frame(width: 150)
                            Note((f.path as NSString).abbreviatingWithTildeInPath)
                                .lineLimit(1).truncationMode(.middle)
                                .help(f.path)
                            Spacer()
                            Button(L("外す", "Remove")) { model.s.folders.removeAll { $0.id == f.id } }
                        }
                        HStack {
                            Picker(L("並び順", "Sort order"), selection: folderBinding(f.id, \.sort, .added)) {
                                ForEach(RegisteredFolder.Sort.allCases, id: \.self) { Text(T($0.rawValue)).tag($0) }
                            }
                            .frame(width: 200)
                            Picker(L("見え方", "View"), selection: folderBinding(f.id, \.viewMode, .grid)) {
                                ForEach(RegisteredFolder.ViewMode.allCases, id: \.self) { Text(T($0.rawValue)).tag($0) }
                            }
                            .frame(width: 170)
                        }
                        HStack {
                            Toggle(L("文書（txt、md、docx など）も表示する", "Also show documents (txt, md, docx, etc.)"), isOn: folderBinding(f.id, \.showDocuments, false))
                                .disabled(f.extensions != nil)
                            Spacer()
                            ExtensionPicker(folder: f) { new in
                                if let i = model.s.folders.firstIndex(where: { $0.id == f.id }) { model.s.folders[i].extensions = new }
                            }
                        }
                        Toggle(L("サブフォルダの中身もまとめて表示する（\(RegisteredFolder.subfolderDepth) 階層・\(RegisteredFolder.subfolderLimit) 件まで）", "Include subfolder contents (up to \(RegisteredFolder.subfolderDepth) levels, \(RegisteredFolder.subfolderLimit) items)"),
                               isOn: folderBinding(f.id, \.includeSubfolders, false))
                    }
                }
                Button(L("フォルダを追加…", "Add folder…")) { addFolders() }
                ChoicePicker(L("サムネイルの大きさ", "Thumbnail size"), selection: $model.s.folderThumbnailSize)
                Toggle(L("ファイルをゴミ箱に入れる前に確認する", "Confirm before moving files to the Trash"), isOn: $model.s.confirmTrash)
                Note(L("""
                ファイルの削除: パネルのフォルダタブでファイルを選び、Delete か ⌘Delete を押すか、右クリックして「ゴミ箱に入れる」を選びます。フォルダの中の実際のファイルが macOS のゴミ箱に移り、直後なら ⌘Z で戻せます。
                複数選ぶには、⌘クリック、⇧クリック、⌘A（すべて）を使います。
                検索欄に文字があるときは、⇧⌘Delete を使います。Delete だけのときは、上の設定にかかわらず毎回確認します。
                """, """
                To delete files: select them in a folder tab in the panel, then press Delete or ⌘Delete, or right-click and choose “Move to Trash”. The actual files in the folder move to the macOS Trash. You can put them back right away with ⌘Z.
                To select more than one, use ⌘-click, ⇧-click, or ⌘A (all).
                When there is text in the search field, use ⇧⌘Delete. Pressing Delete on its own always asks first, regardless of the setting above.
                """))
                ChoicePicker(L("フォルダタブで画像をダブルクリックしたとき", "Double-clicking an image in a folder tab"), selection: $model.s.folderImageDoubleClick)
                frameColorRow(L("Quick Look（Space）の窓の枠に色を付ける", "Color the Quick Look (Space) window frame"), on: \.quickLookFrameColored, color: \.quickLookFrameColor)
                Note(L("フォルダタブのほか、画像とファイルの履歴を Space で見るときにも使います。", "Also used when you preview image and file history with Space."))
                Note(L("登録したフォルダは、パネルに表示名のタブとして並びます（並び順は「タブ」で変えられます）。外してもフォルダの中身は変わりません。固定（⌘L）したパネルに Finder からフォルダをドラッグしても登録できます。", "Registered folders appear in the panel as tabs with their display names (change the order under Tabs). Removing a folder doesn't change its contents. You can also add a folder by dragging it from Finder onto the panel while it’s kept open (⌘L)."))
            }
    }

    @ViewBuilder private var tabsSection: some View {
            Section(L("タブ", "Tabs")) {
                let entries = model.tabEntries
                ForEach(Array(entries.enumerated()), id: \.element.key) { i, e in
                    let visible = model.isTabVisible(e.key)
                    HStack {
                        Text(visible ? e.title : L("\(e.title)（非表示）", "\(e.title) (hidden)")).foregroundStyle(visible ? .primary : .secondary)
                        Spacer()
                        Button { model.moveTab(e.key, by: -1) } label: { Image(systemName: "chevron.up") }
                            .help(L("前へ", "Move up")).disabled(i == 0)
                            .accessibilityLabel(L("\(e.title)を前へ", "Move \(e.title) up"))
                        Button { model.moveTab(e.key, by: 1) } label: { Image(systemName: "chevron.down") }
                            .help(L("後ろへ", "Move down")).disabled(i == entries.count - 1)
                            .accessibilityLabel(L("\(e.title)を後ろへ", "Move \(e.title) down"))
                        // 行の中にほかのボタンと並べたスイッチは、VoiceOver などの「押す」操作で切り替わらないことがあるので、ボタンにする
                        Button(visible ? L("隠す", "Hide") : L("表示する", "Show")) { model.setTab(e.key, visible: !visible) }
                            .frame(minWidth: 64)
                            // すべてのタブは隠せない。最後の 1 つは押せないようにする
                            .disabled(visible && entries.filter { model.isTabVisible($0.key) }.count <= 1)
                            .accessibilityLabel(visible ? L("\(e.title)をパネルで隠す", "Hide \(e.title) in the panel") : L("\(e.title)をパネルに表示する", "Show \(e.title) in the panel"))
                    }
                }
                Note(L("パネルに出すタブと、その並び順です。⌃1〜⌃9 はこの順（表示しているタブだけ）に割り当てます。", "Tabs shown in the panel and their order. ⌃1–⌃9 are assigned in this order (visible tabs only)."))
            }
    }

    @ViewBuilder private var screenshotsSection: some View {
            Section(L("スクリーンショット", "Screenshots")) {
                LabeledContent(L("保存先フォルダ", "Save to")) {
                    HStack {
                        Text(model.s.screenshot.folder).lineLimit(1).truncationMode(.middle).help(model.s.screenshot.folderPath)
                        Button(L("変更…", "Change…")) { chooseScreenshotFolder() }
                    }
                }
                Button(L("macOS のスクリーンショットと同じ場所にする", "Use the same location as macOS screenshots")) { useSystemScreenshotFolder() }
                    .help(L("macOS の ⇧⌘4 などで保存される場所（\(SystemScreenshotWatcher.systemFolder)）", "Where macOS saves screenshots taken with ⇧⌘4 and similar (\(SystemScreenshotWatcher.systemFolder))"))
                ChoicePicker(L("保存形式", "Format"), selection: $model.s.screenshot.format)
                TextField(L("ファイル名の書式", "File name format"), text: $model.s.screenshot.fileNameFormat)
                Note(L("{{date}} 日付、{{time}} 時刻、{{seq}} 連番、{{app}} 撮ったときに手前にあったアプリ。同じ名前があるときは番号を付けます。", "{{date}} date, {{time}} time, {{seq}} sequence number, {{app}} frontmost app at capture. A number is added if the name already exists."))
                Toggle(L("クリップボードに入れる", "Copy to clipboard"), isOn: $model.s.screenshot.copyToClipboard)
                Toggle(L("フォルダに保存する", "Save to folder"), isOn: $model.s.screenshot.saveToFolder)
                Toggle(L("履歴に残す", "Add to history"), isOn: $model.s.screenshot.addToHistory)
                ChoicePicker(L("撮影後の動き", "After capture"), selection: $model.s.screenshot.afterCapture)
                Stepper(L("サムネイルが消えるまで: \(Int(model.s.screenshot.thumbnailSeconds)) 秒", "Show thumbnail for: \(Int(model.s.screenshot.thumbnailSeconds)) sec"),
                        value: $model.s.screenshot.thumbnailSeconds, in: 2...30, step: 1)
                Toggle(L("シャッター音を鳴らす", "Play shutter sound"), isOn: $model.s.screenshot.shutterSound)
                Toggle(L("撮影したときに画面を光らせる", "Flash screen on capture"), isOn: $model.s.screenshot.flashScreen)
                Toggle(L("ウィンドウを撮るときに影を付ける（⌥ を押しながらクリックすると逆になる）", "Include shadow when capturing windows (hold ⌥ while clicking to invert)"), isOn: $model.s.screenshot.windowShadow)
                Toggle(L("範囲を選んだ後、Return で撮る（それまで矢印キーで 1px ずつ微調整できる）", "Press Return to capture after selecting an area (fine-tune by 1 px with arrow keys until then)"), isOn: $model.s.screenshot.confirmSelection)
                Note(L("オフのときも、ドラッグしている間は矢印キーで位置を、⇧ と矢印キーで大きさを 1px ずつ変えられます。範囲選択中に Space を押すと、ウィンドウの撮影に切り替わります。", "Even when off, while dragging you can move the area with the arrow keys and resize it with ⇧ and the arrow keys, 1 px at a time. Press Space while selecting to switch to window capture."))
                Picker(L("数秒後に撮るときの秒数", "Delay for timed capture"), selection: $model.s.screenshot.delaySeconds) {
                    ForEach(ScreenshotSettings.delayChoices, id: \.self) { Text(L("\($0) 秒", "\($0) sec")).tag($0) }
                }
                ChoicePicker(L("画像の大きさ（Retina）", "Image size (Retina)"), selection: $model.s.screenshot.resolution)
                Note(L("「2 倍のまま」は細かい文字までくっきり残ります。画像には 144dpi の情報を付けるので、対応するアプリでは見た目の大きさで表示されます。", "“Keep 2x” keeps small text sharp. Images are tagged as 144 dpi, so apps that support it show them at their on-screen size."))
                ChoicePicker(L("文字読み取りの優先言語", "Text recognition language"), selection: $model.s.screenshot.ocrLanguage)
                ChoicePicker(L("文字読み取りの改行", "Line breaks in recognized text"), selection: $model.s.screenshot.ocrLineBreaks)
                Note(L("画面の文字の読み取り、画像の「文字をコピー」、画像タブの文字検索に使います。日本語と英語は、どの設定でも読み、混ざっていても判定します。読み取りは Mac の中だけで行います。", "Used for capturing text from the screen, “Copy Text” on images, and text search in the Images tab. Japanese and English are recognized with any setting, even when mixed. Recognition happens only on your Mac."))
                ChoicePicker(L("画面の色を取るときの形式", "Color picker format"), selection: $model.s.screenshot.colorPickFormat)
                frameColorRow(L("注釈エディタの窓の枠に色を付ける", "Color the annotation editor window frame"), on: \.annotationFrameColored, color: \.annotationFrameColor)
            }
    }

    @ViewBuilder private var updatesSection: some View { UpdatesSection(s: $model.s, updater: .shared) }

    @ViewBuilder private var exportSection: some View {
            Section(L("設定の書き出し・読み込み", "Export and import settings")) {
                HStack {
                    Button(L("書き出す…", "Export…")) { SettingsFile.export(from: NSApp.keyWindow) }
                    Button(L("読み込む…", "Import…")) { SettingsFile.import(from: NSApp.keyWindow) { model.s = $0 } }
                }
                Note(L("Mac を移るときに使います。設定だけを書き出し、履歴・スニペット・ウインドウの位置は含めません。", "Use this when moving to another Mac. Only settings are exported; history, snippets, and window positions aren't included."))
            }
    }

    @ViewBuilder private var shortcutsSection: some View {
            Section(L("ショートカット（どこからでも使えるもの）", "Global shortcuts")) {
                ForEach(GlobalAction.allCases, id: \.self) { action in
                    GlobalShortcutRow(model: model, action: action)
                }
                Note(L("「順番に貼る」の間だけ使う ⌃⌘↓（次）・⌃⌘↑（戻る）・⌃⌘Esc（終える）は変えられません。スニペットのフォルダやスニペットごとのショートカットは、「スニペットを編集」で割り当てます。", "⌃⌘↓ (next), ⌃⌘↑ (back), and ⌃⌘Esc (finish), used only during “Paste in sequence”, can't be changed. Assign shortcuts to snippet folders and individual snippets in “Edit Snippets”."))
                VStack(alignment: .leading, spacing: 4) {
                    Note(L("macOS 標準の ⇧⌘4 を ClipPeek の範囲選択に置き換えるには: システム設定の「キーボード」→「キーボードショートカット…」→「スクリーンショット」で、「選択部分のピクチャをファイルとして保存」のチェックを外してから、ここで ⇧⌘4 を割り当てます。", "To replace the macOS ⇧⌘4 with ClipPeek's area capture: in System Settings, go to Keyboard → Keyboard Shortcuts… → Screenshots, deselect “Save picture of selected area as a file”, then assign ⇧⌘4 here."))
                    Button(L("キーボードショートカットの設定を開く", "Open Keyboard Shortcuts settings")) { Permissions.openKeyboardShortcutSettings() }
                }
            }
    }

    /// フォルダを選ぶ窓を出す。やめたときは空
    private static func chooseFolders(prompt: String, message: String? = nil, startingAt path: String? = nil,
                                      multiple: Bool = false, canCreate: Bool = true) -> [URL] {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = canCreate
        p.allowsMultipleSelection = multiple
        p.prompt = prompt
        if let message { p.message = message }
        if let path { p.directoryURL = URL(fileURLWithPath: path) }
        return p.runModal() == .OK ? p.urls : []
    }

    /// スニペットの同期に使うフォルダを選ぶ（SPEC 7.4）
    private func chooseSyncFolder() {
        guard let url = Self.chooseFolders(prompt: L("このフォルダで同期", "Use for Sync"),
                                           message: L("Mac の間で同期されるフォルダ（iCloud Drive、Dropbox など）を選んでください", "Choose a folder that syncs between your Macs (iCloud Drive, Dropbox, etc.)")).first else { return }
        model.s.snippetSyncFolder = url.path
    }

    private func appName(_ id: String) -> String {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            return FileManager.default.displayName(atPath: url.path) + L("（\(id)）", " (\(id))")
        }
        return id
    }

    /// どこからでも使えるショートカットの 1 行（SPEC 12.1）。重なりは知らせるが、割り当ては止めない
    private struct GlobalShortcutRow: View {
        @ObservedObject var model: SettingsViewModel
        let action: GlobalAction
        @State private var registeredTick = 0

        var body: some View {
            // 登録し直した結果（登録できなかったか）を出し直すために読む
            let _ = registeredTick
            let current = model.s.shortcuts.shortcut(for: action)
            LabeledContent {
                VStack(alignment: .trailing, spacing: 2) {
                    HStack {
                        ShortcutRecorder(shortcut: Binding(get: { model.s.shortcuts.shortcut(for: action) },
                                                           set: { model.s.shortcuts.set($0, for: action) }),
                                         validate: { k in
                                             model.s.shortcuts.action(using: k, except: action).map { L("\(k.display) は「\($0.title)」に使っています", "\(k.display) is used for “\($0.localizedTitle)”") }
                                         },
                                         label: action.localizedTitle, allowCommandShift: true)
                        // 既定のままでも場所は取っておき、行ごとにボタンの位置がずれないようにする
                        let canReset = current != action.defaultShortcut
                        Button { model.s.shortcuts.reset(action) } label: { Image(systemName: "arrow.uturn.backward") }
                            .accessibilityLabel(L("既定に戻す", "Reset to default"))
                            .help(action.defaultShortcut.map { L("既定は \($0.display)", "Default: \($0.display)") } ?? L("既定は未設定", "No default"))
                            .opacity(canReset ? 1 : 0)
                            .disabled(!canReset)
                            .accessibilityHidden(!canReset)
                    }
                    if let k = current, let note = GlobalShortcutCenter.conflictNote(k, for: action) {
                        Note(note, color: .orange)
                    } else if current != nil, GlobalShortcutCenter.shared.failed.contains(action) {
                        Note(L("登録できませんでした。ほかのアプリが同じキーを使っている可能性があります", "Couldn't register. Another app may be using the same keys."), color: .orange)
                    }
                }
            } label: {
                Text(action.localizedTitle)
            }
            .onReceive(NotificationCenter.default.publisher(for: .globalShortcutsRegistered)) { _ in registeredTick += 1 }
        }
    }

    /// 表示する拡張子を 1 つずつ選ぶ（SPEC 6.2）
    private struct ExtensionPicker: View {
        let folder: RegisteredFolder
        let set: (Set<String>?) -> Void
        @State private var open = false

        var body: some View {
            Button(folder.extensions == nil ? L("拡張子を選ぶ…", "Choose extensions…") : L("拡張子: \(folder.extensions!.count) 種類…", "Extensions: \(folder.extensions!.count)…")) { open = true }
                .popover(isPresented: $open) {
                    VStack(alignment: .leading, spacing: 8) {
                        group(L("画像・PDF", "Images & PDF"), RegisteredFolder.imageExtensions)
                        group(L("文書", "Documents"), RegisteredFolder.documentExtensions)
                        HStack {
                            Button(L("分類ごとの既定に戻す", "Reset to category defaults")) { set(nil) }.disabled(folder.extensions == nil)
                            Spacer()
                            Button(L("閉じる", "Close")) { open = false }.keyboardShortcut(.defaultAction)
                        }
                    }
                    .padding(14)
                    .frame(width: 360)
                }
        }

        private func group(_ title: String, _ exts: Set<String>) -> some View {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 4), alignment: .leading) {
                    ForEach(exts.sorted(), id: \.self) { ext in
                        Toggle(ext, isOn: Binding(
                            get: { folder.shownExtensions.contains(ext) },
                            set: { on in
                                var s = folder.shownExtensions
                                if on { s.insert(ext) } else { s.remove(ext) }
                                set(s)
                            }))
                    }
                }
            }
        }
    }

    /// 行を外した直後に古い位置を読まないよう、id で引く
    private func folderBinding<T>(_ id: UUID, _ kp: WritableKeyPath<RegisteredFolder, T>, _ fallback: T) -> Binding<T> {
        Binding(get: { model.s.folders.first { $0.id == id }?[keyPath: kp] ?? fallback },
                set: { v in
                    if let i = model.s.folders.firstIndex(where: { $0.id == id }) { model.s.folders[i][keyPath: kp] = v }
                })
    }

    private func addFolders() {
        let urls = Self.chooseFolders(prompt: L("登録", "Add"), multiple: true, canCreate: false)
        // s は代入するたびに保存されるので、まとめて変える。すべて登録済みなら代入しない
        var s = model.s
        for url in urls { s.registerFolder(path: url.path, name: FileManager.default.displayName(atPath: url.path)) }
        if s != model.s { model.s = s }
    }

    private func useSystemScreenshotFolder() {
        setScreenshotFolder((SystemScreenshotWatcher.systemFolder as NSString).expandingTildeInPath)
    }

    /// 保存先を変える。保存先はフォルダタブにも出す（SPEC 8.3）
    private func setScreenshotFolder(_ path: String) {
        var s = model.s
        s.screenshot.folder = (path as NSString).abbreviatingWithTildeInPath
        s.registerFolder(path: path, name: FileManager.default.displayName(atPath: path))
        model.s = s
    }

    /// 保存先を選ぶ
    private func chooseScreenshotFolder() {
        guard let url = Self.chooseFolders(prompt: L("選ぶ", "Choose"), startingAt: model.s.screenshot.folderPath).first else { return }
        setScreenshotFolder(url.path)
    }

    private func addExcludedApp() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.application]
        p.directoryURL = URL(fileURLWithPath: "/Applications")
        p.allowsMultipleSelection = true
        guard p.runModal() == .OK else { return }
        for url in p.urls {
            if let id = Bundle(url: url)?.bundleIdentifier, !model.s.excludedBundleIDs.contains(id) {
                model.s.excludedBundleIDs.append(id)
            }
        }
    }
}

// MARK: - 設定のペイン

/// 設定の窓のペイン。macOS の設定の窓と同じく、ツールバーで切り替える
enum SettingsPane: String, CaseIterable {
    case general, panel, history, privacy, editor, folders, screenshots, shortcuts

    var title: String {
        switch self {
        case .general: return L("一般", "General")
        case .panel: return L("パネル", "Panel")
        case .history: return L("履歴", "History")
        case .privacy: return L("プライバシー", "Privacy")
        case .editor: return L("エディタ", "Editor")
        case .folders: return L("フォルダ", "Folders")
        case .screenshots: return L("スクリーンショット", "Screenshots")
        case .shortcuts: return L("ショートカット", "Shortcuts")
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .panel: return "list.bullet.rectangle"
        case .history: return "clock.arrow.circlepath"
        case .privacy: return "hand.raised"
        case .editor: return "square.and.pencil"
        case .folders: return "folder"
        case .screenshots: return "camera.viewfinder"
        case .shortcuts: return "command"
        }
    }
}

/// アップデートの設定（SPEC 11.7）
private struct UpdatesSection: View {
    @Binding var s: AppSettings
    @ObservedObject var updater: Updater

    var body: some View {
        Section(L("アップデート", "Updates")) {
            LabeledContent(L("いまの版", "Current version"), value: Updater.versionLabel)
            if updater.isAvailable {
                Toggle(L("自動で確かめる", "Check automatically"), isOn: $s.autoCheckUpdates)
                ChoicePicker(L("確かめる間隔", "Check frequency"), selection: $s.updateFrequency)
                    .disabled(!s.autoCheckUpdates)
                HStack {
                    Button(updater.pendingVersion.map { L("\($0) の内容を見る…", "View \($0)…") } ?? L("今すぐ確かめる…", "Check Now…")) { updater.check() }
                        .disabled(!updater.canCheck)
                    Spacer()
                    if let last = updater.lastCheck {
                        Note(L("前回: \(last.localized(date: .abbreviated, time: .shortened))", "Last checked: \(last.localized(date: .abbreviated, time: .shortened))"))
                    }
                }
                Note(L("GitHub に新しい版があるかだけを確かめます。履歴などのデータは送りません。入れるのは、内容を見て承認したときだけです。", "Only checks GitHub for a new version. History and other data are never sent. Updates are installed only after you approve them."))
            } else {
                Note(L("この ClipPeek は手元で組み立てたものなので、アップデートを確かめません。", "This copy of ClipPeek was built locally, so it doesn’t check for updates."))
            }
        }
    }
}

/// 読めずに別の場所へ残したデータの量と、消すボタン。残っているときだけ出す（増えるのは起動時だけ）
private struct UnreadableDataRow: View {
    @State private var bytes = AppModel.shared.unreadableSize

    var body: some View {
        if let bytes {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(L("読めなかったデータ", "Unreadable data"))
                    Spacer()
                    Text(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)).foregroundStyle(.secondary)
                    Button(L("消す…", "Delete…")) { confirmRemoval() }
                }
                Note(L("壊れていたり、別の鍵で書かれていたりして読めず、別の場所に残した履歴・スニペット・下書きです。「履歴を消す」の「すべて…」でも消えます。", "History, snippets, and drafts that were damaged or encrypted with a different key, so they were set aside. Clearing all history also deletes them."))
            }
            .onReceive(NotificationCenter.default.publisher(for: .statusChanged)) { _ in self.bytes = AppModel.shared.unreadableSize }
        }
    }

    private func confirmRemoval() {
        let a = NSAlert()
        a.messageText = L("読めなかったデータを消しますか？", "Delete unreadable data?")
        a.informativeText = L("以前の履歴、スニペット、下書きが入っていることがあります。消すと戻せません。今使っている履歴やスニペットは残ります。", "It may include earlier history, snippets, and drafts. This can’t be undone. The history and snippets you’re using now are kept.")
        a.addButton(withTitle: L("消す", "Delete"))
        a.addButton(withTitle: L("キャンセル", "Cancel"))
        a.buttons.first?.hasDestructiveAction = true
        guard a.runModal() == .alertFirstButtonReturn else { return }
        do {
            try AppModel.shared.removeUnreadable()
            HUD.shared.show(L("読めなかったデータを消しました", "Deleted unreadable data"))
        } catch {
            HUD.shared.show(L("読めなかったデータを消せませんでした（\(error.localizedDescription)）", "Couldn’t delete unreadable data (\(error.localizedDescription))"), duration: 6)
        }
    }
}

/// 設定の項目に添える注記（小さな文字）
struct Note: View {
    let text: String
    var color: Color = .secondary
    init(_ text: String, color: Color = .secondary) {
        self.text = text
        self.color = color
    }
    var body: some View { Text(text).font(.caption).foregroundStyle(color) }
}

/// Core の列挙型の選択肢をそのまま並べる Picker。表示名は日本語の名前を、表示の言語に合わせて訳す
struct ChoicePicker<Value: CaseIterable & Hashable & RawRepresentable>: View where Value.RawValue == String, Value.AllCases: RandomAccessCollection {
    let title: String
    @Binding var selection: Value
    /// 選択肢の表示名。ほかの設定によって名前を変えるとき（入れ替え中の「書式付きで貼る」など）に渡す
    let label: (Value) -> String
    init(_ title: String, selection: Binding<Value>, label: @escaping (Value) -> String = { T($0.rawValue) }) {
        self.title = title
        _selection = selection
        self.label = label
    }
    var body: some View {
        Picker(title, selection: $selection) {
            ForEach(Value.allCases, id: \.self) { Text(label($0)).tag($0) }
        }
    }
}

/// 許可の 1 行: 名前と用途、今の状態、システム設定を開くボタン
struct PermissionRow<Status: View>: View {
    let title: String
    let purpose: String
    let open: () -> Void
    @ViewBuilder let status: Status
    init(_ title: String, purpose: String, open: @escaping () -> Void, @ViewBuilder status: () -> Status) {
        self.title = title
        self.purpose = purpose
        self.open = open
        self.status = status()
    }
    var body: some View {
        LabeledContent {
            HStack {
                status
                Button(L("システム設定を開く", "Open System Settings"), action: open)
            }
        } label: {
            Text(title)
            Text(purpose)
        }
    }
}

/// 許可などの状態。色だけに頼らず、記号でも分かるようにする
struct StatusBadge: View {
    let ok: Bool
    let text: String

    var body: some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(ok ? .green : .orange)
        }
    }
}

/// 件数の上限や保存期間の欄。入力の途中（「500」と打つときの「5」）で履歴を消さないよう、
/// 打っている文字はここに持ち、Return を押すか欄を離れたときに反映する。
/// （TextField の value:format: は、読める数になるたびに反映するので使えない）
private struct LimitField: View {
    @Binding var value: Int?
    @State private var text = ""
    /// 最後に設定と合わせた文字。text と同じなら、利用者は何も打っていない
    @State private var synced = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $text, prompt: Text(L("無制限", "Unlimited"))).labelsHidden()
            .focused($focused)
            .onAppear { sync(value) }
            // 設定の読み込みなど、ほかから変わったとき。打っている途中の文字は消さない
            .onChange(of: value) { _, new in if text == synced { sync(new) } }
            .onChange(of: focused) { _, now in if !now { commit() } }
            .onSubmit(commit)
            .onDisappear(perform: commit)
            // 窓を閉じるときは、欄を離れた知らせが届かない
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { n in
                if n.object is SettingsWindow { commit() }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in commit() }
    }

    private func sync(_ value: Int?) {
        text = LimitFormat.text(value)
        synced = text
    }

    /// 打った値を反映する。読めなければ元の値に戻す
    private func commit() {
        // 打っていない欄は書かない（隠れたペインの古い文字で、読み込んだ設定などを上書きしないように）
        guard text != synced else { return }
        let new = LimitFormat.value(from: text, current: value)
        if new != value { value = new }
        // 大きすぎる数は設定の側で範囲に収まるので、入れた後の値を見せる
        sync(value)
    }
}
