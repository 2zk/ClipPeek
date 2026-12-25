import AppKit
import Carbon.HIToolbox
import ClipPeekCore

// MARK: - 本文の入力欄

final class MarkdownTextView: NSTextView {
    weak var controller: EditorController?

    private var unit: String { AppModel.shared.settings.editorIndent }

    /// 取り消しできる形で本文を置き換える。変換中の文字があれば先に確定する
    @discardableResult
    func replaceText(in range: NSRange, with replacement: String) -> Bool {
        if hasMarkedText() { unmarkText() }
        guard shouldChangeText(in: range, replacementString: replacement) else { return false }
        textStorage?.replaceCharacters(in: range, with: replacement)
        didChangeText()
        return true
    }

    /// 貼り付け・ドロップで入る文字の改行を LF にそろえる（行の処理はすべて LF を前提にしているため）
    override func insertText(_ string: Any, replacementRange: NSRange) {
        if let s = string as? String, s.contains("\r") {
            return super.insertText(TextTransforms.normalizeLineEndings(s, to: .lf), replacementRange: replacementRange)
        }
        if let a = string as? NSAttributedString, a.string.contains("\r") {
            return super.insertText(TextTransforms.normalizeLineEndings(a.string, to: .lf), replacementRange: replacementRange)
        }
        super.insertText(string, replacementRange: replacementRange)
    }

    /// Return: 改行する。箇条書きの中なら次の行にも記号を付ける（変換中は日本語入力が受け取るので、ここには来ない）
    override func insertNewline(_ sender: Any?) {
        guard !hasMarkedText() else { return super.insertNewline(sender) }
        let ns = string as NSString
        let sel = selectedRange()
        if EditorLogic.isInsideCodeBlock(ns, location: sel.location) { return super.insertNewline(sender) }
        let lineRange = ns.lineRange(for: NSRange(location: sel.location, length: 0))
        let before = ns.substring(with: NSRange(location: lineRange.location, length: sel.location - lineRange.location))
        var afterEnd = lineRange.location + lineRange.length
        if afterEnd > lineRange.location, afterEnd <= ns.length, ns.character(at: afterEnd - 1) == 10 { afterEnd -= 1 }
        let after = sel.location + sel.length <= afterEnd ? ns.substring(with: NSRange(location: sel.location + sel.length, length: afterEnd - sel.location - sel.length)) : ""
        switch EditorLogic.newlineAction(lineBeforeCursor: before, lineAfterCursor: after) {
        case .plain:
            super.insertNewline(sender)
        case .continueWith(let prefix):
            insertText("\n" + prefix, replacementRange: sel)
        case .endList(let len):
            insertText("", replacementRange: NSRange(location: lineRange.location, length: min(len, sel.location - lineRange.location)))
        }
    }

    override func insertTab(_ sender: Any?) {
        guard !hasMarkedText() else { return super.insertTab(sender) }
        let ns = string as NSString
        if EditorLogic.isInsideCodeBlock(ns, location: selectedRange().location) {
            insertText("\t", replacementRange: selectedRange())
            return
        }
        shift(outdent: false)
    }

    override func insertBacktab(_ sender: Any?) {
        guard !hasMarkedText() else { return super.insertBacktab(sender) }
        shift(outdent: true)
    }

    private func shift(outdent: Bool) {
        let r = EditorLogic.shiftLines(string as NSString, selection: selectedRange(), unit: unit, outdent: outdent)
        guard replaceText(in: r.range, with: r.replacement) else { return }
        setSelectedRange(r.newSelection)
    }

    /// Esc: 閉じる（下書きは残る）。変換中の Esc は日本語入力が受け取る。
    override func cancelOperation(_ sender: Any?) {
        guard !hasMarkedText() else { return super.cancelOperation(sender) }
        controller?.close()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, !hasMarkedText() else { return super.performKeyEquivalent(with: event) }
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let code = Int(event.keyCode)
        switch (code, mods) {
        case (kVK_Return, [.command]), (kVK_ANSI_KeypadEnter, [.command]):
            controller?.commit(.paste(AppModel.shared.settings.editorPasteFormat)); return true
        case (kVK_Return, [.command, .option]):
            controller?.commit(.paste(.rich)); return true
        case (kVK_Return, [.command, .shift]):
            controller?.commit(.copy); return true
        case (kVK_ANSI_B, [.command]): wrap("**"); return true
        case (kVK_ANSI_I, [.command]): wrap("*"); return true
        case (kVK_ANSI_K, [.command]): insertLink(); return true
        case (kVK_ANSI_P, [.command, .shift]):
            controller?.togglePreview(); return true
        case (kVK_ANSI_F, [.command, .option]):
            let item = NSMenuItem()
            item.tag = Int(NSTextFinder.Action.showReplaceInterface.rawValue)
            performTextFinderAction(item); return true
        case (kVK_ANSI_F, [.command]):
            let item = NSMenuItem()
            item.tag = Int(NSTextFinder.Action.showFindInterface.rawValue)
            performTextFinderAction(item); return true
        case (kVK_ANSI_G, [.command]), (kVK_ANSI_G, [.command, .shift]):
            let item = NSMenuItem()
            item.tag = Int((mods.contains(.shift) ? NSTextFinder.Action.previousMatch : .nextMatch).rawValue)
            performTextFinderAction(item); return true
        // メニューバーを持たないアプリなので、編集のキーはここで受ける
        case (kVK_ANSI_Z, [.command]): undoManager?.undo(); return true
        case (kVK_ANSI_Z, [.command, .shift]): undoManager?.redo(); return true
        case (kVK_ANSI_X, [.command]): cut(nil); return true
        case (kVK_ANSI_C, [.command]): copy(nil); return true
        case (kVK_ANSI_V, [.command]): pasteAsPlainText(nil); return true
        case (kVK_ANSI_A, [.command]): selectAll(nil); return true
        case (kVK_ANSI_W, [.command]): controller?.close(); return true
        default:
            return super.performKeyEquivalent(with: event)
        }
    }

    private func wrap(_ mark: String) {
        let sel = selectedRange()
        let ns = string as NSString
        let selected = ns.substring(with: sel)
        insertText(mark + selected + mark, replacementRange: sel)
        if sel.length == 0 {
            setSelectedRange(NSRange(location: sel.location + (mark as NSString).length, length: 0))
        }
    }

    private func insertLink() {
        let sel = selectedRange()
        let selected = (string as NSString).substring(with: sel)
        var url = ""
        if let s = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
           TextClassifier.parseURL(s) != nil {
            url = s
        }
        let text = "[\(selected)](\(url))"
        insertText(text, replacementRange: sel)
        // URL がなければ ( ) の中に、文字がなければ [ ] の中にカーソルを置く
        if selected.isEmpty {
            setSelectedRange(NSRange(location: sel.location + 1, length: 0))
        } else if url.isEmpty {
            setSelectedRange(NSRange(location: sel.location + (text as NSString).length - 1, length: 0))
        }
    }

    /// チェックボックスの [ ] をクリックすると、チェックを付けたり外したりする
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let idx = characterIndexForInsertion(at: point)
        let ns = string as NSString
        if idx <= ns.length, ns.length > 0 {
            let lineRange = ns.lineRange(for: NSRange(location: min(idx, ns.length - 1), length: 0))
            let line = ns.substring(with: lineRange)
            if !hasMarkedText(), let box = EditorLogic.checkboxRange(line: line) {
                let boxStart = lineRange.location + box.location
                if idx >= boxStart, idx <= boxStart + box.length, let toggled = EditorLogic.toggleCheckbox(line: line) {
                    replaceText(in: lineRange, with: toggled)
                    return
                }
            }
        }
        super.mouseDown(with: event)
    }
}

/// 記号は残したまま、見出しや太字を見た目でも示す（SPEC 4.6「Markdown 記法」）
enum MarkdownStyler {
    /// 本文の文字の大きさ（設定の「エディタの文字の大きさ」）
    static var baseSize: CGFloat = 14
    static var baseFont: NSFont { .systemFont(ofSize: baseSize) }
    static var monoFont: NSFont { .monospacedSystemFont(ofSize: baseSize - 1, weight: .regular) }

    /// 見た目を付ける。edited を渡すと、その範囲を含む行だけを付け直す（1 文字ごとに全文を付け直すと、長い文で入力が遅れるため）。
    /// ただし ``` の区切りは下のすべての行の見た目を変えるので、付け直す行に区切りがあるときと、
    /// 区切りの数が前回（fenceCount）から変わったときは全文を付け直す。fenceCount は呼び出し側が持ち回る
    static func apply(to storage: NSTextStorage, edited: NSRange? = nil, fenceCount: inout Int?) {
        let text = storage.string
        let ns = text as NSString
        let lines = text.components(separatedBy: "\n")
        let isFence = lines.map(Markdown.isFenceLine)
        let fences = isFence.filter { $0 }.count
        var target = NSRange(location: 0, length: ns.length)
        if let edited, fenceCount == fences {
            // 編集の直後の 1 文字も含める（改行を入れて行を分けたとき、後ろ半分の行も付け直すため）
            let start = min(edited.location, ns.length)
            let r = ns.lineRange(for: NSRange(location: start, length: min(edited.length + 1, ns.length - start)))
            if !ns.substring(with: r).contains("```") { target = r }
        }
        fenceCount = fences
        let all = target.location == 0 && target.length == ns.length
        storage.beginEditing()
        storage.setAttributes([.font: baseFont, .foregroundColor: NSColor.labelColor], range: target)
        var inCode = false
        var location = 0
        for (index, line) in lines.enumerated() {
            let len = (line as NSString).length
            let range = NSRange(location: location, length: len)
            defer { location += len + 1 }
            if !all {
                if location >= NSMaxRange(target), len > 0 || location > NSMaxRange(target) { break }
                // 付け直さない行は、区切りの内側かどうかだけを数える
                if NSMaxRange(range) < target.location {
                    if isFence[index] { inCode.toggle() }
                    continue
                }
            }
            if isFence[index] {
                inCode.toggle()
                storage.addAttributes([.font: monoFont, .foregroundColor: NSColor.secondaryLabelColor], range: range)
                continue
            }
            if inCode {
                storage.addAttribute(.font, value: monoFont, range: range)
                continue
            }
            if let m = line.range(of: #"^#{1,6}\s"#, options: .regularExpression) {
                let level = line[m].filter { $0 == "#" }.count
                let size: CGFloat = baseSize + ([1: 8, 2: 4, 3: 2][level] ?? 1)
                storage.addAttribute(.font, value: NSFont.boldSystemFont(ofSize: size), range: range)
                storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: NSRange(location: location, length: line.distance(from: line.startIndex, to: m.upperBound)))
                continue
            }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            // 区切り線（---、***、___）
            if trimmed.count >= 3, line.range(of: #"^\s{0,3}([-*_])(\s*\1){2,}\s*$"#, options: .regularExpression) != nil {
                storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: range)
                continue
            }
            // 表の行（| で始まる行）は、列が見やすいよう等幅にする（整形はしない）
            if trimmed.hasPrefix("|") {
                storage.addAttribute(.font, value: monoFont, range: range)
            }
            if let p = EditorLogic.parsePrefix(line) {
                let markerLen = (p.indent as NSString).length + (p.marker as NSString).length
                storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: NSRange(location: location, length: markerLen))
                if p.quote {
                    storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: range)
                }
                // チェックを付けた項目は、済んだことが分かるよう薄くして線を引く
                if p.checkbox, p.marker.lowercased().contains("[x]") {
                    let contentRange = NSRange(location: location + markerLen, length: max(0, len - markerLen))
                    storage.addAttributes([.foregroundColor: NSColor.secondaryLabelColor,
                                           .strikethroughStyle: NSUnderlineStyle.single.rawValue], range: contentRange)
                }
            }
            inline(storage, line: line, offset: location)
        }
        storage.endEditing()
    }

    private static func inline(_ storage: NSTextStorage, line: String, offset: Int) {
        let ns = line as NSString
        func each(_ pattern: String, _ body: (NSRange) -> Void) {
            guard let re = Markdown.regex(pattern) else { return }
            for m in re.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
                body(NSRange(location: m.range.location + offset, length: m.range.length))
            }
        }
        // 書式付きにするときと同じ決まりで見せる（Markdown.inline と同じ記法）
        each(MarkdownPattern.boldAsterisk) { r in
            storage.applyFontTraits(.boldFontMask, range: r)
        }
        each(MarkdownPattern.boldUnderscore) { r in
            storage.applyFontTraits(.boldFontMask, range: r)
        }
        each(MarkdownPattern.italicAsterisk) { r in
            storage.applyFontTraits(.italicFontMask, range: r)
        }
        each(MarkdownPattern.italicUnderscore) { r in
            storage.applyFontTraits(.italicFontMask, range: r)
        }
        each(#"https?://[^\s<>"]+"#) { r in
            storage.addAttribute(.foregroundColor, value: NSColor.linkColor, range: r)
        }
        each(MarkdownPattern.strike) { r in
            storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: r)
        }
        each(#"`[^`]+`"#) { r in
            storage.addAttributes([.font: monoFont, .backgroundColor: NSColor.quaternaryLabelColor], range: r)
        }
        each(#"\[[^\]]+\]\([^)\s]*\)"#) { r in
            storage.addAttribute(.foregroundColor, value: NSColor.linkColor, range: r)
        }
    }
}
