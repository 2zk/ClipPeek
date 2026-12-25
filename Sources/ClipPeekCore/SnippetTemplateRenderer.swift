import Foundation

// MARK: - 中身（書き出し）

struct TemplateRenderer {
    let values: [String: String]
    let sections: [String: Bool]
    let fields: [String: TemplateField]
    let context: TemplateContext

    private struct State {
        var out: [UInt16] = []
        var edits: [TemplateEdit] = []
        /// out での最初の {{cursor}} の位置（UTF-16）
        var cursor: Int?
        /// out の最後がそのまま写した本文なら、その本文での終わりの位置
        var literalEnd: Int?
        /// 最後の置き換えの終わり（本文での位置）
        var consumed = 0
    }

    func render(units: [UInt16], nodes: [TemplateNode]) -> (out: [UInt16], edits: [TemplateEdit], cursor: Int?) {
        var s = State()
        walk(nodes, units: units, state: &s)
        return (s.out, s.edits, s.cursor)
    }

    private func edit(_ r: Range<Int>, _ text: String, _ s: inout State) {
        s.edits.append(TemplateEdit(range: NSRange(location: r.lowerBound, length: r.count), replacement: text))
        s.consumed = r.upperBound
        s.out.append(contentsOf: text.utf16)
        s.literalEnd = nil
    }

    private func walk(_ nodes: [TemplateNode], units: [UInt16], state s: inout State) {
        for node in nodes {
            switch node {
            case .literal(let r):
                // 直前の段落を消したときに、頭の改行をいっしょに消していることがある
                let lo = max(r.lowerBound, s.consumed)
                guard lo < r.upperBound else { break }
                s.out.append(contentsOf: units[lo..<r.upperBound])
                s.literalEnd = r.upperBound
            case .escape(let p):
                edit(p..<(p + 1), "", &s)
                s.out.append(contentsOf: units[(p + 1)..<(p + 3)])
                s.literalEnd = p + 3
            case .field(let r, let name):
                edit(r, values[name] ?? fields[name]?.initialText ?? "", &s)
            case .auto(let r, let a):
                edit(r, autoValue(a), &s)
            case .cursor(let r):
                edit(r, "", &s)
                if s.cursor == nil { s.cursor = s.out.count }
            case .snippet(let r, let nested):
                switch nested {
                case .nothing:
                    edit(r, "", &s)
                case .raw(let body):
                    edit(r, body, &s)
                case .template(let nu, let nn):
                    let (out, _, cursor) = render(units: nu, nodes: nn)
                    let base = s.out.count
                    edit(r, String(decoding: out, as: UTF16.self), &s)
                    if s.cursor == nil, let cursor { s.cursor = base + cursor }
                }
            case .section(let open, let close, let name, let children):
                if sections[name] ?? fields[name]?.initiallyOn ?? false {
                    removeLine(open, units: units, &s)
                    walk(children, units: units, state: &s)
                    removeLine(close, units: units, &s)
                } else {
                    removeLine(open.lowerBound..<close.upperBound, units: units, &s)
                }
            }
        }
    }

    /// 段落の出し入れの {{#…}}・{{/…}}（オフなら段落全体）を消す。
    /// 消した結果が空の行になるとき、つまり
    ///   (1) 出力でその直前が文頭か改行で、
    ///   (2) 本文でその直後が改行か文末
    /// のときは、改行も 1 つ消す。消すのは、本文をそのまま写した改行が範囲のすぐ前にあればその改行、
    /// なければ直後の改行（文末なら何も消さない）。改行は \n と \r\n。
    /// 例: 「前\n{{#a}}…{{/a}}\n後」をオフ →「前\n後」、「前\n{{#a}}…{{/a}}」をオフ →「前」、
    ///     「前\n{{#a}}\n中\n{{/a}}\n後」をオン →「前\n中\n後」
    private func removeLine(_ r: Range<Int>, units: [UInt16], _ s: inout State) {
        var start = r.lowerBound
        var end = r.upperBound
        let beforeIsBreak = s.out.isEmpty || s.out.last == Ch.lf
        var afterBreak = 0
        if end < units.count, units[end] == Ch.lf {
            afterBreak = 1
        } else if end + 1 < units.count, units[end] == Ch.cr, units[end + 1] == Ch.lf {
            afterBreak = 2
        }
        if beforeIsBreak, afterBreak > 0 || end == units.count {
            if s.literalEnd == start, start >= 1, units[start - 1] == Ch.lf, start - 1 >= s.consumed, s.out.last == Ch.lf {
                var n = 1
                if start >= 2, units[start - 2] == Ch.cr, start - 2 >= s.consumed, s.out.count >= 2, s.out[s.out.count - 2] == Ch.cr { n = 2 }
                start -= n
                s.out.removeLast(n)
                if let c = s.cursor, c > s.out.count { s.cursor = s.out.count }
            } else {
                end += afterBreak
            }
        }
        edit(start..<end, "", &s)
    }

    private func autoValue(_ a: AutoValue) -> String {
        switch a {
        case .date(let expr, let pattern):
            let d = expr.apply(to: context.now, calendar: context.calendar)
            return format(d, pattern ?? context.dateFormat)
        case .time(let pattern):
            return format(context.now, pattern ?? TemplateContext.defaultTimeFormat)
        case .clipboard(let n):
            return context.clipboardText(n) ?? ""
        case .uuid:
            return context.makeUUID()
        }
    }

    private func format(_ date: Date, _ pattern: String) -> String {
        let f = DateFormatter()
        f.locale = context.locale
        f.calendar = context.calendar
        f.timeZone = context.calendar.timeZone
        f.dateFormat = pattern
        return f.string(from: date)
    }
}
