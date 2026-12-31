import AppKit
import Carbon.HIToolbox
import ClipPeekCore

// MARK: - スニペットを貼れる形にする（穴埋めテンプレート・入れ子・自動で入る値。SPEC 7.3）

/// 展開したスニペットの中身
struct SnippetContent {
    var text: String
    var rtf: Data?
    var imagePNG: Data?
    /// 貼り付けた後に ← を送る回数（{{cursor}} の位置）
    var cursorOffsetFromEnd: Int?

    func write(to pb: NSPasteboard) {
        let p = NSPasteboardItem()
        if !text.isEmpty { p.setString(text, forType: .string) }
        if let rtf { p.setData(rtf, forType: .rtf) }
        if let imagePNG { ItemWriter.setImage(imagePNG, fileExtension: "png", on: p) }
        pb.writeObjects([p])
    }
}

enum SnippetExpander {
    /// 自動で入る値に使うもの（今の日時、クリップボード、ほかのスニペット）
    static func context() -> TemplateContext {
        let model = AppModel.shared
        let lib = model.snippets
        // 1 番目は、いまのクリップボードのテキスト（なければ空。前にコピーした別の文字を入れないように）。
        // 2 番目からは新しい順のテキストの履歴。履歴の先頭が今のクリップボードと同じなら、重ねて数えない
        let current = NSPasteboard.general.string(forType: .string) ?? ""
        var texts = model.history.items.filter { $0.kind == .text }.sorted { $0.createdAt > $1.createdAt }.compactMap(\.text)
        if texts.first != current || current.isEmpty { texts.insert(current, at: 0) }
        return TemplateContext(
            locale: Lang.locale,
            dateFormat: model.settings.snippetDateFormat,
            clipboardText: { n in texts.indices.contains(n - 1) ? texts[n - 1] : nil },
            snippet: { title in lib.snippet(titled: title).map { ($0.body, $0.raw) } }
        )
    }

    /// 展開する。入力欄があれば入力画面を出す。取りやめたら nil を返す。
    /// 複数のときは、入力欄をまとめて 1 回だけ尋ね、本文を区切りでつなぐ（書式・画像・カーソル位置は使わない）
    /// anchor は、パネルから開いたときのパネルの枠（入力画面をその画面に出す）
    static func expand(_ snippets: [Snippet], separator: String, from anchor: CGRect? = nil, completion: @escaping (SnippetContent?) -> Void) {
        expandEach(snippets, from: anchor) { contents in
            guard let contents, !contents.isEmpty else { return completion(nil) }
            completion(contents.count == 1 ? contents[0]
                       : SnippetContent(text: contents.map(\.text).joined(separator: separator), rtf: nil, imagePNG: nil, cursorOffsetFromEnd: nil))
        }
    }

    /// つながずに、1 つずつ展開する（順番に貼るとき）。入力欄は、まとめて 1 回だけ尋ねる。取りやめたら nil を返す
    static func expandEach(_ snippets: [Snippet], from anchor: CGRect? = nil, completion: @escaping ([SnippetContent]?) -> Void) {
        guard !snippets.isEmpty else { return completion([]) }
        let ctx = context()
        let prepared = snippets.map { SnippetTemplate.prepare(body: $0.body, raw: $0.raw, title: $0.title, context: ctx) }
        var fields: [TemplateField] = []
        for f in prepared.flatMap(\.fields) where !fields.contains(where: { $0.name == f.name }) { fields.append(f) }
        let finish = { (values: [String: String], sections: [String: Bool]) in
            let outputs = prepared.map { $0.render(text: values, sections: sections) }
            if let problem = outputs.flatMap(\.problems).first {
                HUD.shared.show(L("スニペットの書き方に問題があります: \(problem.ja)", "There's a problem with the snippet: \(problem.en)"), duration: 4)
            }
            completion(zip(snippets, outputs).map { s, out in
                SnippetContent(text: out.text, rtf: richText(s, edits: out.edits), imagePNG: s.imagePNG, cursorOffsetFromEnd: out.cursorOffsetFromEnd)
            })
        }
        if fields.isEmpty { return finish([:], [:]) }
        let title = snippets.count == 1 ? snippets[0].title : L("\(snippets.count) 件のスニペット", "\(snippets.count) snippets")
        SnippetFillForm.shared.show(title: title, fields: fields, from: anchor, onDone: finish, onCancel: { completion(nil) })
    }

    /// 書式付きのスニペットに、同じ置き換えを当てる（書式を残したまま値を埋める）
    private static func richText(_ s: Snippet, edits: [TemplateEdit]) -> Data? {
        guard let rtf = s.rtf, let attr = NSMutableAttributedString(rtf: rtf, documentAttributes: nil) else { return nil }
        // 本文と書式の文字が食い違っていたら、書式は使わない（違う場所を置き換えないように）
        guard attr.string == s.body else { return nil }
        for e in edits.reversed() { attr.replaceCharacters(in: e.range, with: e.replacement) }
        return attr.rtfData
    }

    /// 展開して、貼り付け先に貼る。貼った後は前のクリップボードに戻す（SPEC 5.7）。
    /// plain なら書式を外し、本文があれば画像も渡さない（画像だけのスニペットは、画像を貼る）
    static func paste(_ snippets: [Snippet], plain: Bool = false, target: NSRunningApplication?, from anchor: CGRect? = nil) {
        expand(snippets, separator: AppModel.shared.settings.separator.string, from: anchor) { content in
            guard var content else { return }
            if plain {
                content.rtf = nil
                if !content.text.isEmpty { content.imagePNG = nil }
            }
            let cursor = content.cursorOffsetFromEnd
            PasteService.shared.paste(target: target, after: .restorePrevious, then: {
                // {{cursor}} の位置へ ← で戻す。アプリによっては効かない（SPEC 7.3）
                if let cursor, cursor > 0 { AX.sendLeftArrows(cursor) }
            }) { content.write(to: $0) }
        }
    }

    /// 展開してクリップボードにコピーする
    static func copy(_ snippets: [Snippet], from anchor: CGRect? = nil) {
        expand(snippets, separator: AppModel.shared.settings.separator.string, from: anchor) { content in
            guard let content else { return }
            ClipboardMonitor.shared.writeOwn { pb in
                pb.clearContents()
                content.write(to: pb)
            }
            HUD.shared.show(snippets.count == 1 ? L("クリップボードにコピーしました", "Copied to the clipboard") : L("\(snippets.count) 件をつないでコピーしました", "Joined and copied \(snippets.count) snippets"), duration: 1.2)
        }
    }

    /// 入力欄を埋めずに、初期値と自動で入る値だけで展開する（ほかの項目と一緒にエディタに入れるなど、入力画面を出せないとき）
    static func expandWithoutForm(_ s: Snippet) -> String {
        SnippetTemplate.prepare(body: s.body, raw: s.raw, title: s.title, context: context()).render().text
    }
}

// MARK: - 穴埋めの入力画面（SPEC 7.3）

/// Tab / ⇧Tab で欄を移る。1 行の欄では Return でも次へ。⌘Return で貼り、Esc で取りやめる。
/// 日本語の変換中は、Return も Tab も Esc も変換の操作に使う
final class SnippetFillForm: NSObject, NSWindowDelegate {
    static let shared = SnippetFillForm()

    private var window: KeyPanel?
    private var fields: [TemplateField] = []
    private var controls: [NSView] = []
    private var onDone: (([String: String], [String: Bool]) -> Void)?
    private var onCancel: (() -> Void)?
    var isOpen: Bool { window != nil }
    /// 閉じたときに 1 回だけ呼ぶ（貼ったときも、取りやめたときも）
    var onClosed: (() -> Void)?

    func show(title: String, fields: [TemplateField], from anchor: CGRect? = nil, onDone: @escaping ([String: String], [String: Bool]) -> Void, onCancel: @escaping () -> Void) {
        // 前の画面が開いたままなら、取りやめてから開き直す
        if window != nil { cancel() }
        self.fields = fields
        self.onDone = onDone
        self.onCancel = onCancel
        let grid = NSGridView()
        grid.rowSpacing = 8
        grid.columnSpacing = 10
        controls = fields.map { f in
            switch f.kind {
            case .singleLine:
                let t = NSTextField(string: f.initialText)
                t.placeholderString = f.name
                t.widthAnchor.constraint(equalToConstant: 320).isActive = true
                t.setAccessibilityLabel(f.name)
                return t
            case .multiLine:
                let tv = NSTextView()
                tv.string = f.initialText
                tv.font = .systemFont(ofSize: 13)
                tv.isRichText = false
                tv.allowsUndo = true
                tv.setAccessibilityLabel(f.name)
                let sv = NSScrollView()
                sv.documentView = tv
                sv.hasVerticalScroller = true
                sv.borderType = .bezelBorder
                tv.autoresizingMask = [.width]
                tv.isVerticallyResizable = true
                sv.widthAnchor.constraint(equalToConstant: 320).isActive = true
                sv.heightAnchor.constraint(equalToConstant: 72).isActive = true
                return sv
            case .choice(let options):
                let p = NSPopUpButton()
                p.addItems(withTitles: options)
                if let i = options.firstIndex(of: f.initialText) { p.selectItem(at: i) }
                p.setAccessibilityLabel(f.name)
                return p
            case .section:
                let b = NSButton(checkboxWithTitle: L("入れる", "Include"), target: nil, action: nil)
                b.state = f.initiallyOn ? .on : .off
                b.setAccessibilityLabel(L("\(f.name)の段落を入れる", "Include the “\(f.name)” section"))
                return b
            }
        }
        for (f, c) in zip(fields, controls) {
            let label = NSTextField(labelWithString: f.kind == .section ? L("\(f.name)（段落）", "\(f.name) (section)") : f.name)
            label.alignment = .right
            let row = grid.addRow(with: [label, c])
            row.yPlacement = f.kind == .multiLine ? .top : .center
        }
        let paste = NSButton(title: L("貼り付け（⌘Return）", "Paste (⌘Return)"), target: self, action: #selector(done))
        paste.bezelStyle = .rounded
        let cancelButton = NSButton(title: L("やめる（Esc）", "Cancel (Esc)"), target: self, action: #selector(cancelTapped))
        cancelButton.bezelStyle = .rounded
        let note = NSTextField(labelWithString: L("Tab で次の欄へ（1 行の欄は Return でも）", "Tab moves to the next field (Return also works in single-line fields)"))
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        let buttons = NSStackView(views: [note, NSView(), cancelButton, paste])
        let stack = NSStackView(views: [grid, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 14, right: 16)
        buttons.widthAnchor.constraint(equalTo: grid.widthAnchor).isActive = true
        let size = stack.fittingSize
        let w = KeyPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.nonactivatingPanel, .titled, .closable],
                         backing: .buffered, defer: false)
        w.title = L("「\(title)」に入れる値", "Values for “\(title)”")
        w.contentView = stack
        WindowFrameBorder.install(on: w)
        w.level = .floating
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.keyHandler = { [weak self] e in self?.handleKey(e) ?? false }
        // 欄を上から順に Tab で回る
        let focusables = controls.map { ($0 as? NSScrollView)?.documentView ?? $0 }
        for (a, b) in zip(focusables, focusables.dropFirst() + focusables.prefix(1)) { a.nextKeyView = b }
        if let vf = NSScreen.visibleFrame(near: anchor) { w.setFrameOrigin(WindowPlacement.centered(w.frame.size, in: vf, lift: 80).origin) }
        window = w
        w.makeKeyAndOrderFront(nil)
        w.makeFirstResponder(focusables.first)
        NSAccessibility.post(element: w, notification: .announcementRequested, userInfo: [
            .announcement: L("\(fields.count) 個の欄があります。⌘Return で貼り付け、Esc でやめます。", "\(fields.count) \(fields.count == 1 ? "field" : "fields"). Press ⌘Return to paste, or Esc to cancel."),
            .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
    }

    /// 変換中でないときだけ呼ばれる（KeyPanel が変換中のキーを先に日本語入力へ渡す）
    private func handleKey(_ e: NSEvent) -> Bool {
        guard let w = window else { return false }
        let mods = e.modifierFlags.intersection([.command, .control, .option, .shift])
        let responder = w.firstResponder as? NSTextView
        switch Int(e.keyCode) {
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if mods == .command { done(); return true }
            // 1 行の欄（入力中は欄の編集部品が手前にいる）では、次の欄へ
            if mods.isEmpty, responder?.isFieldEditor == true { moveFocus(1); return true }
            return false
        case kVK_Tab:
            // 複数行の欄でも、Tab は次の欄へ（タブ文字は入れない）
            guard mods.isEmpty || mods == .shift else { return false }
            moveFocus(mods == .shift ? -1 : 1)
            return true
        case kVK_Escape:
            cancel()
            return true
        default:
            return false
        }
    }

    /// 次か前の欄へ移る。macOS の標準の Tab は、「キーボードナビゲーション」がオフ（既定）だと
    /// 選択肢とチェックボックスを飛ばすので、欄の順に自分で移す
    private func moveFocus(_ step: Int) {
        guard let w = window else { return }
        let views = controls.map { ($0 as? NSScrollView)?.documentView ?? $0 }
        guard !views.isEmpty else { return }
        // 1 行の欄に入力している間は、欄の代わりに編集部品がキーを受けている
        let current = (w.firstResponder as? NSTextView).flatMap { $0.isFieldEditor ? $0.delegate as? NSView : $0 } ?? w.firstResponder as? NSView
        let index = views.firstIndex { $0 === current } ?? (step > 0 ? -1 : 0)
        w.makeFirstResponder(views[(index + step + views.count) % views.count])
    }

    @objc private func done() {
        var values: [String: String] = [:]
        var sections: [String: Bool] = [:]
        for (f, c) in zip(fields, controls) {
            switch f.kind {
            case .singleLine: values[f.name] = (c as? NSTextField)?.stringValue ?? ""
            case .multiLine: values[f.name] = ((c as? NSScrollView)?.documentView as? NSTextView)?.string ?? ""
            case .choice: values[f.name] = (c as? NSPopUpButton)?.titleOfSelectedItem ?? f.initialText
            case .section: sections[f.name] = (c as? NSButton)?.state == .on
            }
        }
        let callback = onDone
        close(yieldingKey: true)
        callback?(values, sections)
    }

    @objc private func cancelTapped() { cancel() }

    private func cancel() {
        let callback = onCancel
        close()
        callback?()
    }

    /// yieldingKey: 貼るために閉じる。ClipPeek のほかの窓（固定ウィンドウなど）にキーを渡さない
    private func close(yieldingKey: Bool = false) {
        onDone = nil
        onCancel = nil
        if yieldingKey { window?.orderOutYieldingKey() } else { window?.orderOut(nil) }
        // キーの処理の途中で窓を解放しないよう、次の周回まで持っておく
        let w = window
        window = nil
        DispatchQueue.main.async { _ = w }
        let closed = onClosed
        onClosed = nil
        closed?()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        cancel()
        return false
    }
}
