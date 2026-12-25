import Foundation

/// エディタの Markdown 記法の動き（SPEC 4.6）。NSString の範囲で扱う。
public enum EditorLogic {
    public struct ListPrefix: Equatable {
        /// 行頭の空白
        public var indent: String
        /// 記号（「- 」「1. 」「- [ ] 」「> 」「・」など、後ろの空白を含む）
        public var marker: String
        /// 記号の後ろの中身
        public var content: String
        public var ordered: (number: Int, delimiter: String)?
        public var checkbox: Bool
        public var quote: Bool

        public static func == (a: ListPrefix, b: ListPrefix) -> Bool {
            a.indent == b.indent && a.marker == b.marker && a.content == b.content
        }
    }

    static let prefixRegex = try! NSRegularExpression(pattern: #"^([ \t]*)(?:(([-*+])[ \t]+(\[[ xX]\][ \t]+)?)|((・)[ \t]*)|((\d{1,9})([.)])[ \t]+(\[[ xX]\][ \t]+)?)|(>[ \t]?))(.*)$"#)

    public static func parsePrefix(_ line: String) -> ListPrefix? {
        let ns = line as NSString
        guard let m = prefixRegex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return nil }
        func g(_ i: Int) -> String? {
            let r = m.range(at: i)
            return r.location == NSNotFound ? nil : ns.substring(with: r)
        }
        let indent = g(1) ?? ""
        let content = g(12) ?? ""
        if let bullet = g(2) {
            return ListPrefix(indent: indent, marker: bullet, content: content, ordered: nil, checkbox: g(4) != nil, quote: false)
        }
        if let dot = g(5) {
            return ListPrefix(indent: indent, marker: dot, content: content, ordered: nil, checkbox: false, quote: false)
        }
        if let ord = g(7), let n = Int(g(8) ?? "") {
            return ListPrefix(indent: indent, marker: ord, content: content, ordered: (n, g(9) ?? "."), checkbox: g(10) != nil, quote: false)
        }
        if let q = g(11) {
            return ListPrefix(indent: indent, marker: q, content: content, ordered: nil, checkbox: false, quote: true)
        }
        return nil
    }

    public enum NewlineAction: Equatable {
        /// 普通の改行
        case plain
        /// 改行して、次の行の頭にこれを入れる
        case continueWith(String)
        /// 中身が空の項目なので、記号を消して箇条書きを終える（改行はしない）
        case endList(markerLength: Int)
    }

    /// カーソルのある行（カーソルより前の部分）から、Return の動きを決める。
    public static func newlineAction(lineBeforeCursor line: String, lineAfterCursor after: String = "") -> NewlineAction {
        guard let p = parsePrefix(line) else { return .plain }
        if p.content.trimmingCharacters(in: .whitespaces).isEmpty && after.trimmingCharacters(in: .whitespaces).isEmpty {
            return .endList(markerLength: (p.indent + p.marker).utf16.count)
        }
        var next = p.marker
        if let o = p.ordered {
            next = "\(o.number + 1)\(o.delimiter) " + (p.checkbox ? "[ ] " : "")
        } else if p.checkbox {
            let bullet = p.marker.first.map(String.init) ?? "-"
            next = "\(bullet) [ ] "
        }
        return .continueWith(p.indent + next)
    }

    /// カーソルの位置がコードブロック（```）の中か
    public static func isInsideCodeBlock(_ text: NSString, location: Int) -> Bool {
        let before = text.substring(to: min(location, text.length))
        var inside = false
        let lines = before.components(separatedBy: "\n")
        for l in lines.dropLast() where Markdown.isFenceLine(l) {
            inside.toggle()
        }
        return inside
    }

    /// 選択範囲にかかる行の範囲
    public static func lineRange(_ text: NSString, for selection: NSRange) -> NSRange {
        var sel = selection
        // 行末の改行までを選んでいるときは、次の行を含めない
        if sel.length > 0, sel.location + sel.length <= text.length,
           text.character(at: sel.location + sel.length - 1) == 10 {
            sel.length -= 1
        }
        return text.lineRange(for: sel)
    }

    /// 行をまとめてインデントする / 戻す。置き換える範囲と文字列、新しい選択範囲を返す。
    public static func shiftLines(_ text: NSString, selection: NSRange, unit: String, outdent: Bool) -> (range: NSRange, replacement: String, newSelection: NSRange) {
        let range = lineRange(text, for: selection)
        let block = text.substring(with: range)
        var lines = block.components(separatedBy: "\n")
        let trailingNewline = block.hasSuffix("\n")
        if trailingNewline { lines.removeLast() }
        var deltaFirst = 0
        var deltaTotal = 0
        for (i, l) in lines.enumerated() {
            var d = 0
            if outdent {
                if l.hasPrefix("\t") {
                    lines[i] = String(l.dropFirst()); d = -1
                } else {
                    let spaces = l.prefix(while: { $0 == " " }).count
                    let remove = min(spaces, max(unit == "\t" ? 4 : unit.count, 1))
                    lines[i] = String(l.dropFirst(remove)); d = -remove
                }
            } else {
                if !l.isEmpty || lines.count == 1 {
                    lines[i] = unit + l; d = unit.utf16.count
                }
            }
            if i == 0 { deltaFirst = d }
            deltaTotal += d
        }
        var replacement = lines.joined(separator: "\n")
        if trailingNewline { replacement += "\n" }
        let newLoc = max(range.location, selection.location + deltaFirst)
        let newLen = max(0, selection.length + deltaTotal - deltaFirst)
        return (range, replacement, NSRange(location: newLoc, length: selection.length == 0 ? 0 : newLen))
    }

    /// 番号付きリストの番号を振り直す。同じインデントで続く項目を、先頭の番号から 1 ずつ増やす。
    /// 置き換えが必要な範囲（番号の部分）と新しい番号を、後ろから並べて返す。
    public static func renumberEdits(_ text: NSString) -> [(range: NSRange, number: String)] {
        var edits: [(NSRange, String)] = []
        // indent ごとの「次に来るべき番号」
        var expected: [Int: Int] = [:]
        var location = 0
        var inCode = false
        let full = text as String
        for line in full.components(separatedBy: "\n") {
            let len = (line as NSString).length
            defer { location += len + 1 }
            if Markdown.isFenceLine(line) { inCode.toggle(); expected = [:]; continue }
            if inCode { continue }
            guard let p = parsePrefix(line), let o = p.ordered else {
                if let p = parsePrefix(line), !p.quote {
                    // 番号なしの項目: それより深い番号の流れは切る
                    let w = Markdown.indentWidth(Substring(p.indent))
                    expected = expected.filter { $0.key < w }
                    continue
                }
                if line.trimmingCharacters(in: .whitespaces).isEmpty || !(line.first == " " || line.first == "\t") {
                    expected = [:]
                }
                continue
            }
            let w = Markdown.indentWidth(Substring(p.indent))
            expected = expected.filter { $0.key <= w }
            if let exp = expected[w] {
                if o.number != exp {
                    let numStart = location + (p.indent as NSString).length
                    // 書いてある桁数で置き換える（「007.」のように 0 で始まる番号もそのまま範囲に入れる）
                    let numLen = p.marker.prefix { $0.isASCII && $0.isNumber }.count
                    edits.append((NSRange(location: numStart, length: numLen), String(exp)))
                }
                expected[w] = exp + 1
            } else {
                expected[w] = o.number + 1
            }
        }
        return edits.reversed()
    }

    /// 行頭のチェックボックス（[ ]・[x]）の位置。本文の中にある [ ] は対象にしない
    public static func checkboxRange(line: String) -> NSRange? {
        guard let p = parsePrefix(line), p.checkbox else { return nil }
        let marker = p.marker as NSString
        let r = marker.range(of: "[")
        guard r.location != NSNotFound else { return nil }
        return NSRange(location: (p.indent as NSString).length + r.location, length: 3)
    }

    /// 行頭のチェックボックスを切り替える
    public static func toggleCheckbox(line: String) -> String? {
        guard let r = checkboxRange(line: line) else { return nil }
        let ns = line as NSString
        let box = ns.substring(with: r)
        return ns.replacingCharacters(in: r, with: box == "[ ]" ? "[x]" : "[ ]")
    }

    /// 編集した範囲を、まだ書式を付け直していない範囲に足す（編集の後ろにあった範囲は、増減した文字数だけずらす）
    /// - Parameters:
    ///   - edited: 編集した後の範囲
    ///   - delta: 増減した文字数
    public static func mergedStyleRange(pending: NSRange?, edited: NSRange, delta: Int) -> NSRange {
        guard var p = pending else { return edited }
        if edited.location <= p.location {
            p.location = max(0, p.location + delta)
        } else if edited.location <= NSMaxRange(p) {
            p.length = max(0, p.length + delta)
        }
        return NSUnionRange(p, edited)
    }
}
