import AppKit
import ClipPeekCore
import SwiftUI

// MARK: - スニペット編集（SPEC 7.1）

final class SnippetEditorModel: ObservableObject {
    /// 編集用の写し。持ち主は AppModel で、直したらすぐ戻し、ほかで変わったら取り込み直す
    @Published var library: SnippetLibrary {
        didSet {
            guard !adopting else { return }
            AppModel.shared.snippets = library
        }
    }
    /// AppModel の内容を取り込んでいる間（同じ内容を書き戻さないように）
    private var adopting = false
    /// 選んでいるフォルダかスニペット。スニペットを選んだら、入っているフォルダを開いて見えるようにする
    @Published var selection: UUID? {
        didSet { reveal() }
    }
    /// ツリーの開閉。窓を閉じても、ClipPeek を終えるまでは覚えておく
    @Published private(set) var outline = SnippetOutline()
    let bodyController = SnippetBodyController()

    init() {
        library = AppModel.shared.snippets
        // 開いてすぐ矢印キーで動けるよう、先頭のフォルダを選んでおく
        selection = library.folders.first?.id
        // 同期やパネルからの登録で変わったら、取り込み直す
        // （窓を閉じていてもこの写しは残るので、取り込まないと、次に直したときに登録したものを消してしまう）
        NotificationCenter.default.observeOnMain(.snippetsChanged) { [weak self] _ in
            guard let self, self.library != AppModel.shared.snippets else { return }
            self.adopting = true
            self.library = AppModel.shared.snippets
            self.adopting = false
        }
    }

    private func reveal() {
        var o = outline
        o.reveal(selection, in: library)
        if o != outline { outline = o }
    }

    /// フォルダの開閉（▸ のクリックと → ←）
    func expansion(of folder: UUID) -> Binding<Bool> {
        Binding(get: { self.outline.expanded.contains(folder) },
                set: { on in
                    self.outlineBeforeToggle = self.outline
                    DispatchQueue.main.async { self.outlineBeforeToggle = nil }
                    let next = self.outline.setExpanded(on, folder: folder, selection: self.selection, in: self.library)
                    if next != self.selection { self.selection = next }
                })
    }

    /// いまの操作の中で開閉する前のツリー（selectByPress で戻すため。操作が終わったら捨てる）
    private var outlineBeforeToggle: SnippetOutline?

    /// VoiceOver などの「押す」（AXPress）でフォルダを選ぶ。
    /// DisclosureGroup は「押す」を開閉に使い、その動きは外せない（同じ操作の中で、開閉の後にこれが呼ばれる）。
    /// 開閉を元に戻し、クリックと同じく選ぶだけにする
    func selectByPress(_ folder: UUID) {
        if let before = outlineBeforeToggle { outline = before }
        outlineBeforeToggle = nil
        selection = folder
    }

    var selectedFolder: SnippetFolder? { library.folders.first { $0.id == selection } }
    var selectedSnippet: Snippet? { selection.flatMap { library.snippet(id: $0) } }

    /// 画面の欄と、id で指したスニペットをつなぐ。編集の途中で消えたときは、読むと最後に見た値、書いても何もしない
    func binding<T>(_ snippet: Snippet, _ key: WritableKeyPath<Snippet, T>) -> Binding<T> {
        Binding(get: { (self.library.snippet(id: snippet.id) ?? snippet)[keyPath: key] },
                set: { value in self.updateSnippet(snippet.id) { $0[keyPath: key] = value } })
    }

    func binding<T>(_ folder: SnippetFolder, _ key: WritableKeyPath<SnippetFolder, T>) -> Binding<T> {
        Binding(get: { (self.library.folders.first { $0.id == folder.id } ?? folder)[keyPath: key] },
                set: { value in
                    var lib = self.library
                    if lib.updateFolder(folder.id, { $0[keyPath: key] = value }) { self.library = lib }
                })
    }

    @discardableResult
    func updateSnippet(_ id: UUID, _ change: (inout Snippet) -> Void) -> Bool {
        var lib = library
        guard lib.updateSnippet(id, change) else { return false }
        library = lib
        return true
    }

    /// 別のスニペットの題（入れ子に使う）
    func otherTitles(except id: UUID) -> [String] {
        library.folders.flatMap(\.snippets).filter { $0.id != id && !$0.title.isEmpty }.map(\.title)
    }

    /// 画像のスニペット: 画像を選ぶ・クリップボードから入れる（SPEC 7.1）
    func chooseImage(for id: UUID) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url) else { return }
        setImage(data, for: id)
    }

    func pasteImage(for id: UUID) {
        let pb = NSPasteboard.general
        guard let data = pb.data(forType: .png) ?? pb.data(forType: .tiff) else {
            HUD.shared.show(L("クリップボードに画像がありません", "No image on the clipboard"))
            return
        }
        setImage(data, for: id)
    }

    private func setImage(_ data: Data, for id: UUID) {
        // スニペットは 1 つのファイルにまとめて保存するので、大きな画像は入れない
        guard let rep = NSBitmapImageRep(data: data), let png = rep.representation(using: .png, properties: [:]) else {
            HUD.shared.show(L("画像として読めませんでした", "Couldn't read it as an image"))
            return
        }
        guard png.count <= Snippet.maxImageBytes else {
            HUD.shared.show(L("画像が大きすぎます（PNG で 5MB まで）", "The image is too large (up to 5 MB as PNG)"), duration: 3)
            return
        }
        updateSnippet(id) { $0.imagePNG = png }
    }

    /// 書式付きにする・やめる。やめるときは書式を外す
    func setRich(_ on: Bool, for id: UUID) {
        updateSnippet(id) { s in
            s.rtf = on ? NSAttributedString(string: s.body, attributes: [.font: NSFont.systemFont(ofSize: 13)]).rtfData : nil
        }
    }

    func addFolder() {
        let f = SnippetFolder(title: L("新しいフォルダ", "New Folder"))
        library.folders.append(f)
        selection = f.id
    }

    func addSnippet() {
        if library.folders.isEmpty { library.folders.append(SnippetFolder(title: L("スニペット", "Snippets"))) }
        var fi = library.folders.count - 1
        if let sel = selection {
            let folder = library.folderID(containing: sel) ?? sel
            if let i = library.folders.firstIndex(where: { $0.id == folder }) { fi = i }
        }
        let s = Snippet(title: L("新しいスニペット", "New Snippet"), body: "")
        library.folders[fi].snippets.append(s)
        selection = s.id
    }

    /// スニペットをファイルに書き出す（SPEC 7 章）
    func exportFile() {
        let panel = NSSavePanel()
        panel.title = L("スニペットを書き出す", "Export Snippets")
        panel.nameFieldStringValue = L("ClipPeek スニペット.json", "ClipPeek Snippets.json")
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        let lib = library
        let save = { (resp: NSApplication.ModalResponse) in
            guard resp == .OK, let url = panel.url else { return }
            do {
                try SnippetTransfer.export(lib).write(to: url, options: .atomic)
                HUD.shared.show(L("スニペットを書き出しました（ショートカットは含みません）", "Exported snippets (shortcuts not included)"), duration: 2)
            } catch {
                HUD.shared.show(L("書き出せませんでした（\(error.localizedDescription)）", "Couldn't export (\(error.localizedDescription))"), duration: 4)
            }
        }
        if let w = NSApp.keyWindow { panel.beginSheetModal(for: w, completionHandler: save) } else { save(panel.runModal()) }
    }

    /// ファイルから読み込んで、いまのスニペットに足す（ClipPeek の JSON と Clipy の XML）
    func importFile() {
        let panel = NSOpenPanel()
        panel.title = L("スニペットを読み込む", "Import Snippets")
        panel.allowedContentTypes = [.json, .xml]
        panel.allowsMultipleSelection = false
        let open = { [weak self] (resp: NSApplication.ModalResponse) in
            guard let self, resp == .OK, let url = panel.url else { return }
            do {
                let folders = try SnippetTransfer.importing(Data(contentsOf: url))
                var lib = self.library
                let added = SnippetTransfer.merge(folders, into: &lib)
                self.library = lib
                HUD.shared.show(added == 0 ? L("新しいスニペットはありませんでした（同じものがすでにあります）", "No new snippets (they already exist)") : L("\(added) 件のスニペットを読み込みました", "Imported \(added) \(added == 1 ? "snippet" : "snippets")"), duration: 2)
            } catch SnippetTransfer.ImportError.newerVersion {
                HUD.shared.show(L("新しい ClipPeek で書き出したファイルのため、読み込めません", "Can't import a file exported by a newer version of ClipPeek"), duration: 4)
            } catch SnippetTransfer.ImportError.empty {
                HUD.shared.show(L("スニペットが入っていませんでした", "The file contains no snippets"), duration: 3)
            } catch {
                HUD.shared.show(L("スニペットのファイル（ClipPeek の JSON か Clipy の XML）として読めませんでした", "Couldn't read it as a snippet file (ClipPeek JSON or Clipy XML)"), duration: 4)
            }
        }
        if let w = NSApp.keyWindow { panel.beginSheetModal(for: w, completionHandler: open) } else { open(panel.runModal()) }
    }

    func deleteSelected() {
        guard let sel = selection else { return }
        library.folders.removeAll { $0.id == sel }
        for i in library.folders.indices { library.folders[i].snippets.removeAll { $0.id == sel } }
        selection = nil
    }

    func move(_ delta: Int) {
        guard let sel = selection else { return }
        library.move(sel, by: delta)
        // 隣のフォルダに移ったときも、見失わないように開く
        reveal()
    }

    /// フォルダをドラッグして並べ替える
    func moveFolders(from: IndexSet, to: Int) {
        library.folders.move(fromOffsets: from, toOffset: to)
    }

    /// 同じフォルダの中でドラッグして並べ替える
    func moveWithin(_ folderID: UUID, from: IndexSet, to: Int) {
        guard let fi = library.folders.firstIndex(where: { $0.id == folderID }) else { return }
        library.folders[fi].snippets.move(fromOffsets: from, toOffset: to)
    }

    func moveSnippet(_ id: UUID, toFolder folderID: UUID) {
        library.moveSnippet(id, toFolder: folderID)
        selection = id
    }

    /// ほかで使っているショートカットなら、その理由を返す
    func conflict(_ k: KeyShortcut, owner: UUID) -> String? {
        if let name = SnippetShortcutCenter.builtInName(for: k) { return L("\(k.display) は「\(name)」に使っています", "\(k.display) is used for “\(name)”") }
        if let other = library.owner(of: k, except: owner)?.localizedName { return L("\(k.display) は\(other)に割り当て済みです", "\(k.display) is already assigned to \(other)") }
        return nil
    }
}

struct SnippetEditorView: View {
    @ObservedObject var model: SnippetEditorModel
    @FocusState private var listFocused: Bool

    // ボタンの文字を「…」で省略しないよう、どれも fixedSize にする
    @ViewBuilder private var arrangeButtons: some View {
        Button("↑") { model.move(-1) }.fixedSize()
        Button("↓") { model.move(1) }.fixedSize()
        Button(L("削除", "Delete")) { model.deleteSelected() }.disabled(model.selection == nil).fixedSize()
    }

    @ViewBuilder private var fileButtons: some View {
        Button(L("読み込む…", "Import…")) { model.importFile() }.fixedSize()
            .help(L("ClipPeek で書き出したファイルか、Clipy の XML から読み込んで足します", "Adds snippets from a file exported by ClipPeek or a Clipy XML file"))
        Button(L("書き出す…", "Export…")) { model.exportFile() }.fixedSize()
            .help(L("すべてのスニペットをファイルに書き出します（ショートカットは含みません）", "Exports all snippets to a file (shortcuts not included)"))
    }

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                List(selection: $model.selection) {
                    ForEach(model.library.folders) { folder in
                        // ↑↓ で移り、→ で開き、← でたたむ（中のスニペットからは、フォルダに戻る）。キーの動きは macOS のツリーのまま
                        DisclosureGroup(isExpanded: model.expansion(of: folder.id)) {
                            ForEach(folder.snippets) { s in
                                HStack {
                                    Text(s.title).foregroundStyle(s.enabled && folder.enabled ? .primary : .secondary)
                                    Spacer()
                                    if let k = s.shortcut { Text(k.display).font(.caption).foregroundStyle(.secondary) }
                                }
                                .tag(s.id)
                                .contextMenu {
                                    Menu(L("フォルダへ移す", "Move to Folder")) {
                                        ForEach(model.library.folders.filter { $0.id != folder.id }) { other in
                                            Button(other.title) { model.moveSnippet(s.id, toFolder: other.id) }
                                        }
                                    }
                                }
                            }
                            // ドラッグで並べ替える（SPEC 7.1）。ほかのフォルダへは右クリックか ↑↓ で移す
                            .onMove { from, to in model.moveWithin(folder.id, from: from, to: to) }
                        } label: {
                            HStack {
                                Label(folder.title, systemImage: "folder").foregroundStyle(folder.enabled ? .primary : .secondary)
                                Spacer()
                                if let k = folder.shortcut { Text(k.display).font(.caption).foregroundStyle(.secondary) }
                            }
                            .tag(folder.id)
                            // VoiceOver などの「押す」でも、クリックと同じく選ぶ
                            .accessibilityAction { model.selectByPress(folder.id) }
                        }
                    }
                    .onMove { from, to in model.moveFolders(from: from, to: to) }
                }
                .focused($listFocused)
                .onAppear { listFocused = true }
                // 段の間も空ける（余白がないと、上下のボタンがくっついて見える）
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Button(L("フォルダを追加", "Add Folder")) { model.addFolder() }.fixedSize()
                        Button(L("スニペットを追加", "Add Snippet")) { model.addSnippet() }.fixedSize()
                    }
                    // 欄が狭いときは 2 段に分ける
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            arrangeButtons
                            Spacer(minLength: 8)
                            fileButtons
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            HStack { arrangeButtons }
                            HStack { fileButtons }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
            }
            .frame(minWidth: 260)

            Group {
                if let folder = model.selectedFolder {
                    Form {
                        TextField(L("フォルダ名", "Folder name"), text: model.binding(folder, \.title))
                        Toggle(L("有効（パネルに出す）", "Enabled (show in panel)"), isOn: model.binding(folder, \.enabled))
                        LabeledContent(L("このフォルダだけを開くショートカット", "Shortcut to open only this folder")) {
                            ShortcutRecorder(shortcut: model.binding(folder, \.shortcut),
                                             validate: { model.conflict($0, owner: folder.id) },
                                             label: L("このフォルダだけを開くショートカット", "Shortcut to open only this folder"))
                                // 選び直したら記録欄を作り直す（記録中の状態や断りを、別の項目に持ち越さない）
                                .id(folder.id)
                        }
                    }
                    .padding()
                } else if let snippet = model.selectedSnippet {
                    VStack(alignment: .leading) {
                        TextField(L("タイトル", "Title"), text: model.binding(snippet, \.title))
                        Toggle(L("有効（パネルに出す）", "Enabled (show in panel)"), isOn: model.binding(snippet, \.enabled))
                        LabeledContent(L("パネルを開かずに貼るショートカット", "Shortcut to paste without the panel")) {
                            ShortcutRecorder(shortcut: model.binding(snippet, \.shortcut),
                                             validate: { model.conflict($0, owner: snippet.id) },
                                             label: L("パネルを開かずに貼るショートカット", "Shortcut to paste without the panel"))
                                .id(snippet.id)
                        }
                        HStack {
                            Toggle(L("入力欄を使わない（本文をそのまま貼る）", "Don't use fields (paste the body as is)"), isOn: model.binding(snippet, \.raw))
                            InfoButton(L("入力欄を使わない", "Don't use fields"),
                                       info: L("本文の {{ }} は、ふだんは貼るときに入力欄や日付などに置き換わります。オンにすると、置き換えずにそのまま貼ります。\n\n{{ }} を含むコード（GitHub Actions の ${{ }} など）を登録するときに使います。",
                                               "Normally, {{ }} in the body is replaced with fields, dates, and so on when you paste. When this is on, it's pasted as is.\n\nUse this for code that contains {{ }} (such as ${{ }} in GitHub Actions)."))
                            Spacer()
                            SnippetInsertMenu(controller: model.bodyController, otherTitles: model.otherTitles(except: snippet.id))
                                .disabled(snippet.raw)
                        }
                        HStack {
                            Toggle(L("書式付き（太字や色などを残して貼る）", "Rich text (keep bold, colors, etc. when pasting)"), isOn: Binding(get: { snippet.rtf != nil },
                                                                         set: { model.setRich($0, for: snippet.id) }))
                            InfoButton(L("書式付き", "Rich text"),
                                       info: L("オンにしてから、書式付きのテキストを本文に貼り付けると、その書式のまま貼れるスニペットになります。\n\nオフにすると、本文の書式を外します。",
                                               "Turn this on, then paste rich text into the body to make a snippet that keeps that formatting.\n\nTurning it off removes formatting from the body."))
                        }
                        SnippetBodyEditor(snippet: model.binding(snippet, \.self), controller: model.bodyController)
                            .frame(minHeight: 120)
                        if !snippet.raw {
                            let problems = SnippetTemplate.problems(in: snippet.body)
                            if !problems.isEmpty {
                                Text(problems.map(\.text).joined(separator: "\n")).font(.caption).foregroundStyle(.red)
                            }
                        }
                        HStack(alignment: .center) {
                            if let png = snippet.imagePNG, let img = NSImage(data: png) {
                                Image(nsImage: img).resizable().scaledToFit().frame(maxWidth: 80, maxHeight: 48)
                                    .accessibilityLabel(L("スニペットの画像", "Snippet image"))
                                Button(L("画像を外す", "Remove")) { model.updateSnippet(snippet.id) { $0.imagePNG = nil } }
                            } else {
                                Text(L("画像", "Image")).foregroundStyle(.secondary)
                            }
                            InfoButton(L("画像", "Image"),
                                       info: L("ロゴなどの画像を、本文と一緒にクリップボードに入れて貼ります。文字と画像のどちらが入るかは、貼り付け先のアプリによります。画像だけを貼りたいときは、本文を空にしてください。\n\n複数のスニペットをまとめて貼るときは、画像は入りません。",
                                               "The image, such as a logo, is put on the clipboard along with the body when you paste. Whether the text or the image is inserted depends on the app you paste into. To paste only the image, leave the body empty.\n\nImages are left out when you paste multiple snippets together."))
                            Spacer()
                            Button(L("画像を選ぶ…", "Choose…")) { model.chooseImage(for: snippet.id) }
                            Button(L("クリップボードの画像", "Paste")) { model.pasteImage(for: snippet.id) }
                                .help(L("クリップボードの画像を使います", "Use the image on the clipboard"))
                        }
                        .font(.callout)
                    }
                    .padding()
                } else {
                    Text(L("左の一覧からフォルダかスニペットを選んでください", "Select a folder or snippet from the list on the left")).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        // 窓いっぱいに広げる（中身の高さに合わせて縮めない）
        .frame(minWidth: 620, maxWidth: .infinity, minHeight: 360, maxHeight: .infinity)
    }
}
