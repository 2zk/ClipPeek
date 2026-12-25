import AppKit
import ClipPeekCore
import SwiftUI

// MARK: - スニペットの本文の編集欄（SPEC 7.1、7.3）

/// 本文の欄に、カーソルの位置で文字を入れるための窓口（「入力欄を挿入」メニューから使う）
final class SnippetBodyController {
    weak var textView: NSTextView?

    /// token を入れ、placeholder の部分を選んだ状態にする（すぐに名前を打ち替えられるように）
    func insert(_ token: String, select placeholder: String? = nil) {
        guard let tv = textView else { return }
        tv.window?.makeFirstResponder(tv)
        let at = tv.selectedRange()
        tv.insertText(token, replacementRange: at)
        if let placeholder, let r = token.range(of: placeholder) {
            let start = at.location + token.utf16.distance(from: token.utf16.startIndex, to: r.lowerBound.samePosition(in: token.utf16)!)
            tv.setSelectedRange(NSRange(location: start, length: placeholder.utf16.count))
        }
    }
}

/// 書式なし・書式付きの両方を編集できる本文の欄。書式付きのときは、本文（文字）と RTF を一緒に更新する
struct SnippetBodyEditor: NSViewRepresentable {
    @Binding var snippet: Snippet
    let controller: SnippetBodyController

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let sv = NSTextView.scrollableTextView()
        sv.borderType = .bezelBorder
        let tv = sv.documentView as! NSTextView
        tv.delegate = context.coordinator
        tv.allowsUndo = true
        // 画像は本文に入れない（画像は別の欄で持つ）
        tv.importsGraphics = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.textContainerInset = NSSize(width: 4, height: 6)
        tv.setAccessibilityLabel(L("スニペットの本文", "Snippet body"))
        controller.textView = tv
        context.coordinator.load(into: tv)
        return sv
    }

    func updateNSView(_ sv: NSScrollView, context: Context) {
        context.coordinator.parent = self
        controller.textView = sv.documentView as? NSTextView
        guard let tv = sv.documentView as? NSTextView else { return }
        // 別のスニペットを選んだとき、書式の有無を切り替えたときは読み込み直す
        if context.coordinator.loadedID != snippet.id || tv.isRichText != (snippet.rtf != nil) || tv.string != snippet.body {
            context.coordinator.load(into: tv)
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: SnippetBodyEditor
        var loadedID: UUID?

        init(_ parent: SnippetBodyEditor) { self.parent = parent }

        func load(into tv: NSTextView) {
            let s = parent.snippet
            loadedID = s.id
            tv.isRichText = s.rtf != nil
            let font = NSFont.systemFont(ofSize: 13)
            let plain: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.textColor]
            if let rtf = s.rtf, let attr = NSAttributedString(rtf: rtf, documentAttributes: nil), attr.string == s.body {
                tv.textStorage?.setAttributedString(attr)
                // 空の本文では入力の書式が前のスニペットのまま残るため、書式なしに戻す
                if attr.length == 0 { tv.typingAttributes = plain }
            } else {
                tv.textStorage?.setAttributedString(NSAttributedString(string: s.body, attributes: plain))
                // 前に開いた書式付きスニペットの入力の書式（背景色など）を引き継がないようにする
                tv.typingAttributes = plain
            }
            tv.typingAttributes[.font] = tv.typingAttributes[.font] ?? font
            // 前の中身に対する取り消しを残さない（⌘Z が、入れ替えた後の文字の違う場所や範囲の外に当たるため）
            tv.undoManager?.removeAllActions()
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            var s = parent.snippet
            s.body = tv.string
            if tv.isRichText {
                s.rtf = tv.rtf(from: NSRange(location: 0, length: (tv.string as NSString).length))
            }
            parent.snippet = s
        }
    }
}

/// 「入力欄を挿入」メニュー（書き方を覚えなくて済むように。SPEC 7.3）
struct SnippetInsertMenu: View {
    let controller: SnippetBodyController
    let otherTitles: [String]

    var body: some View {
        Menu(L("入力欄を挿入", "Insert Field")) {
            Section(L("入力欄（貼る前に入力画面で尋ねる）", "Input fields (asked before pasting)")) {
                Button(L("1 行", "Single line")) { controller.insert(L("{{名前}}", "{{name}}"), select: L("名前", "name")) }
                Button(L("1 行（初期値付き）", "Single line (with default)")) { controller.insert(L("{{名前=初期値}}", "{{name=default}}"), select: L("名前", "name")) }
                Button(L("複数行", "Multiple lines")) { controller.insert(L("{{名前:複数行}}", "{{name:multiline}}"), select: L("名前", "name")) }
                Button(L("選択肢", "Choices")) { controller.insert(L("{{敬称:選択=様|さん|御中}}", "{{title:choice=Mr.|Ms.|Dr.}}"), select: L("敬称", "title")) }
                Button(L("段落の出し入れ", "Optional section")) { controller.insert(L("{{#名前}}チェックしたときだけ入る文{{/名前}}", "{{#name}}Text included only when checked{{/name}}"),
                                                                                           select: L("チェックしたときだけ入る文", "Text included only when checked")) }
            }
            Section(L("自動で入る値", "Automatic values")) {
                Button(L("今日の日付", "Today's date")) { controller.insert("{{date}}") }
                Button(L("3 日後の日付", "Date in 3 days")) { controller.insert("{{date:+3d}}") }
                Button(L("来月 1 日", "First day of next month")) { controller.insert(L("{{date:+1m 月初}}", "{{date:+1m month-start}}")) }
                Button(L("今月末", "End of this month")) { controller.insert(L("{{date:月末}}", "{{date:month-end}}")) }
                Button(L("現在時刻", "Current time")) { controller.insert("{{time}}") }
                Button(L("いまのクリップボード", "Current clipboard")) { controller.insert("{{clipboard}}") }
                Button(L("1 つ前にコピーしたテキスト", "Previously copied text")) { controller.insert("{{clipboard:2}}") }
                Button(L("貼った後のカーソル位置", "Cursor position after pasting")) { controller.insert("{{cursor}}") }
                Button("UUID") { controller.insert("{{uuid}}") }
            }
            if !otherTitles.isEmpty {
                Menu(L("別のスニペットの本文", "Another snippet's body")) {
                    ForEach(otherTitles, id: \.self) { t in
                        Button(t) { controller.insert("{{snippet:\(t)}}") }
                    }
                }
            }
        }
        .fixedSize()
    }
}
