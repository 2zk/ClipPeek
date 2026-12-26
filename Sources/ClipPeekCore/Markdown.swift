import Foundation

/// 記法の決まり。貼り付ける形への変換（Markdown）とエディタの見た目（MarkdownStyler）で、同じものを使う
public enum MarkdownPattern {
    /// ** は語の途中でも使える（日本語の文中の強調のため）。前後が空白のもの（2 ** 3）は強調にしない
    public static let boldAsterisk = #"\*\*(?!\s)(.+?)(?<!\s)\*\*"#
    /// _ は語の途中では使わない。ファイル名（__init__.py、a_b_c.txt）を崩さないよう、閉じた後に「.語」が続くものも除く
    public static let boldUnderscore = #"(?<![_\w])__(?![\s_])(.+?)(?<![\s_])__(?![_\w]|\.\w)"#
    public static let strike = #"~~(.+?)~~"#
    public static let italicAsterisk = #"(?<![\*\w])\*(?![\s*])(.+?)(?<![\s*])\*(?![\*\w])"#
    public static let italicUnderscore = #"(?<![_\w])_(?![\s_])(.+?)(?<![\s_])_(?![_\w]|\.\w)"#
    public static let codeSpan = #"`([^`]+)`"#
    public static let link = #"\[([^\]]+)\]\(([^)\s]+)\)"#
    public static let url = #"https?://[^\s<>"]+"#
    /// 見出しの記号（# と後ろの空白）。全角の空白では見出しにしない
    public static let headingMarker = #"^(#{1,6})[ \t]+"#
}

/// エディタの Markdown を、貼り付け形式（SPEC 4.6）に変換する。
public enum Markdown {
    // MARK: - 行の解析

    /// コードブロックの区切り（```）の行か
    public static func isFenceLine(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespaces).hasPrefix("```")
    }

    public enum Block: Equatable {
        case blank
        case paragraph(String)
        case heading(level: Int, text: String)
        /// indent はスペースに換算した幅
        case listItem(indent: Int, ordered: Int?, checkbox: Bool?, text: String)
        case quote(String)
        case code(String)
        case fence
    }

    static let listRegex = try! NSRegularExpression(pattern: #"^([ \t]*)(?:([-*+])[ \t]+|(・)[ \t]*|(\d{1,9})([.)])[ \t]+)(?:\[([ xX])\][ \t]+)?(.*)$"#)
    /// 末尾の # は、前に空白があるときだけ閉じの記号として外す（「# C#」の # は残す）
    static let headingRegex = try! NSRegularExpression(pattern: MarkdownPattern.headingMarker + #"(.*?)(?:[ \t]+#+)?[ \t]*$"#)

    public static func indentWidth(_ s: Substring, tabWidth: Int = 4) -> Int {
        var w = 0
        for c in s {
            if c == " " { w += 1 } else if c == "\t" { w += tabWidth } else { break }
        }
        return w
    }

    public static func parse(_ text: String) -> [Block] {
        var blocks: [Block] = []
        var inCode = false
        for rawLine in text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            if isFenceLine(line) {
                inCode.toggle()
                blocks.append(.fence)
                continue
            }
            if inCode { blocks.append(.code(line)); continue }
            if line.trimmingCharacters(in: .whitespaces).isEmpty { blocks.append(.blank); continue }
            let ns = line as NSString
            let range = NSRange(location: 0, length: ns.length)
            if let m = headingRegex.firstMatch(in: line, range: range) {
                blocks.append(.heading(level: m.range(at: 1).length, text: ns.substring(with: m.range(at: 2))))
                continue
            }
            if let m = listRegex.firstMatch(in: line, range: range) {
                let indent = indentWidth(Substring(ns.substring(with: m.range(at: 1))))
                var ordered: Int? = nil
                if m.range(at: 4).location != NSNotFound { ordered = Int(ns.substring(with: m.range(at: 4))) }
                var checkbox: Bool? = nil
                if m.range(at: 6).location != NSNotFound { checkbox = ns.substring(with: m.range(at: 6)) != " " }
                blocks.append(.listItem(indent: indent, ordered: ordered, checkbox: checkbox, text: ns.substring(with: m.range(at: 7))))
                continue
            }
            let trimmed = line.drop(while: { $0 == " " })
            if trimmed.hasPrefix(">") {
                var rest = trimmed.dropFirst()
                if rest.hasPrefix(" ") { rest = rest.dropFirst() }
                blocks.append(.quote(String(rest)))
                continue
            }
            blocks.append(.paragraph(line))
        }
        return blocks
    }

    // MARK: - インライン

    /// インラインの書式を HTML にする。text は未エスケープの文字列。
    public static func inlineHTML(_ text: String) -> String {
        inline(text, html: true)
    }

    /// インラインの記号を取り除く
    public static func inlinePlain(_ text: String) -> String {
        inline(text, html: false)
    }

    /// コードスパン・リンク・URL の範囲（UTF-16）と、そこを同じ長さの目印で伏せた文。
    /// エディタの見た目で、変換（inline）と同じく、これらの中の _ や * を強調と取り違えないために使う
    public static func inlineSpans(_ line: String) -> (code: [NSRange], links: [NSRange], masked: String) {
        let s = NSMutableString(string: line)
        func take(_ pattern: String) -> [NSRange] {
            let found = regex(pattern)?.matches(in: s as String, range: NSRange(location: 0, length: s.length)).map(\.range) ?? []
            for r in found { s.replaceCharacters(in: r, with: String(repeating: mark, count: r.length)) }
            return found
        }
        let code = take(MarkdownPattern.codeSpan)
        let links = take(MarkdownPattern.link) + take(MarkdownPattern.url)
        return (code, links, s as String)
    }

    /// 退避した部分の目印（本文に紛れ込んだものは先に取り除く）
    private static let mark = "\u{1}"

    private static func inline(_ text: String, html: Bool) -> String {
        var saved: [String] = []
        func stash(_ rendered: String) -> String {
            saved.append(rendered)
            return "\(mark)\(saved.count - 1)\(mark)"
        }
        var s = text.replacingOccurrences(of: mark, with: "")
        // コードスパン・リンク・URL は、強調の記号（_ や *）を含んでいても崩さないよう、先に退避する
        s = replace(s, MarkdownPattern.codeSpan) { g in
            stash(html ? "<code style=\"font-family:Menlo,monospace\">\(escapeHTML(g[1]))</code>" : g[1])
        }
        s = replace(s, MarkdownPattern.link) { g in
            if html { return stash("<a href=\"\(escapeHTML(g[2]))\">\(escapeHTML(g[1]))</a>") }
            return stash(g[1] == g[2] ? g[2] : "\(g[1]) (\(g[2]))")
        }
        s = replace(s, MarkdownPattern.url) { g in stash(html ? escapeHTML(g[0]) : g[0]) }
        if html { s = escapeHTML(s) }
        func wrap(_ tag: String) -> ([String]) -> String {
            { g in html ? "<\(tag)>\(g[1])</\(tag)>" : g[1] }
        }
        s = replace(s, MarkdownPattern.boldAsterisk, wrap("b"))
        s = replace(s, MarkdownPattern.boldUnderscore, wrap("b"))
        s = replace(s, MarkdownPattern.strike, wrap("s"))
        s = replace(s, MarkdownPattern.italicAsterisk, wrap("i"))
        s = replace(s, MarkdownPattern.italicUnderscore, wrap("i"))
        s = replace(s, "\u{1}(\\d+)\u{1}") { g in
            Int(g[1]).flatMap { saved.indices.contains($0) ? saved[$0] : nil } ?? ""
        }
        return s
    }

    public static func escapeHTML(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// 一度作った正規表現は使い回す（エディタでは 1 文字ごとに呼ばれるため）
    /// NSCache はどのスレッドから使ってもよい
    nonisolated(unsafe) private static let regexCache = NSCache<NSString, NSRegularExpression>()

    public static func regex(_ pattern: String) -> NSRegularExpression? {
        if let re = regexCache.object(forKey: pattern as NSString) { return re }
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        regexCache.setObject(re, forKey: pattern as NSString)
        return re
    }

    static func replace(_ s: String, _ pattern: String, _ transform: ([String]) -> String) -> String {
        guard let re = regex(pattern) else { return s }
        let ns = s as NSString
        var result = ""
        var last = 0
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            result += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            var groups: [String] = []
            for i in 0..<m.numberOfRanges {
                let r = m.range(at: i)
                groups.append(r.location == NSNotFound ? "" : ns.substring(with: r))
            }
            result += transform(groups)
            last = m.range.location + m.range.length
        }
        result += ns.substring(from: last)
        return result
    }

    // MARK: - 書式付き（HTML）

    /// 書式付きで貼るための HTML。段落に余白を付けず、1 行を 1 つの div にして、
    /// メールソフトで空行が二重に見えないようにする（SPEC 4.6「改行の扱い」）。
    public static func toHTML(_ text: String) -> String {
        let blocks = parse(text)
        var out = ""
        var listStack: [(indent: Int, ordered: Bool)] = []
        var openLI = false
        var inPre = false
        var quoteLines: [String] = []

        func closeLists(toIndent indent: Int?) {
            while let top = listStack.last, indent == nil || top.indent > indent! {
                if openLI { out += "</li>"; openLI = false }
                out += top.ordered ? "</ol>" : "</ul>"
                listStack.removeLast()
                if !listStack.isEmpty { openLI = true }
            }
        }
        func flushQuote() {
            guard !quoteLines.isEmpty else { return }
            out += "<blockquote style=\"margin:0 0 0 0.8em;padding-left:0.8em;border-left:3px solid #ccc;color:#555\">"
            out += quoteLines.map { $0.isEmpty ? "<div><br></div>" : "<div>\(inlineHTML($0))</div>" }.joined()
            out += "</blockquote>"
            quoteLines = []
        }

        for block in blocks {
            if case .quote = block {} else { flushQuote() }
            if case .listItem = block {} else { closeLists(toIndent: nil) }
            switch block {
            case .fence:
                if inPre { out += "</pre>"; inPre = false } else { out += "<pre style=\"margin:0;font-family:Menlo,monospace\">"; inPre = true }
            case .code(let line):
                out += escapeHTML(line) + "\n"
            case .blank:
                out += "<div><br></div>"
            case .paragraph(let line):
                out += "<div>\(inlineHTML(line))</div>"
            case .heading(let level, let t):
                let size = [1: "1.6em", 2: "1.35em", 3: "1.15em"][level] ?? "1em"
                out += "<div style=\"font-size:\(size);font-weight:bold\">\(inlineHTML(t))</div>"
            case .quote(let t):
                quoteLines.append(t)
            case .listItem(let indent, let ordered, let checkbox, let t):
                let isOrdered = ordered != nil
                if let top = listStack.last, indent > top.indent {
                    // 入れ子のリストを開く（li は開いたまま）
                    out += isOrdered ? "<ol style=\"margin:0\">" : "<ul style=\"margin:0\">"
                    listStack.append((indent, isOrdered))
                    openLI = false
                } else {
                    closeLists(toIndent: indent)
                    if let top = listStack.last, top.indent == indent, top.ordered != isOrdered {
                        if openLI { out += "</li>"; openLI = false }
                        out += top.ordered ? "</ol>" : "</ul>"
                        listStack.removeLast()
                    }
                    if listStack.last?.indent != indent {
                        out += isOrdered
                            ? "<ol style=\"margin:0;padding-left:1.5em\" start=\"\(ordered ?? 1)\">"
                            : "<ul style=\"margin:0;padding-left:1.5em\">"
                        listStack.append((indent, isOrdered))
                    }
                    if openLI { out += "</li>" }
                }
                var content = inlineHTML(t)
                if let checked = checkbox { content = (checked ? "☑ " : "☐ ") + content }
                out += "<li>\(content)"
                openLI = true
            }
        }
        flushQuote()
        closeLists(toIndent: nil)
        if inPre { out += "</pre>" }
        return "<meta charset=\"utf-8\"><div style=\"font-family:-apple-system,Helvetica,sans-serif\">\(out)</div>"
    }

    // MARK: - 記号を外したテキスト

    /// 記号を外したプレーンテキスト（SPEC 4.6）。箇条書きは「・」、番号付きは「1.」のまま、
    /// チェックボックスは「☐ / ☑」にし、入れ子はインデントで残す。
    public static func toPlain(_ text: String) -> String {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let blocks = parse(text)
        var out: [String] = []
        for (i, block) in blocks.enumerated() {
            switch block {
            case .fence: continue
            case .code: out.append(lines[i])
            case .blank: out.append("")
            case .paragraph(let l): out.append(inlinePlain(l))
            case .heading(_, let t): out.append(inlinePlain(t))
            case .quote(let t): out.append(inlinePlain(t))
            case .listItem(_, let ordered, let checkbox, let t):
                // 行頭の空白は、書いたとおりに残す
                let lead = String(lines[i].prefix { $0 == " " || $0 == "\t" })
                var marker: String
                if let checked = checkbox { marker = checked ? "☑ " : "☐ " }
                else if let n = ordered { marker = "\(n). " }
                else { marker = "・" }
                if checkbox != nil, ordered != nil { marker = "\(ordered!). " + marker }
                out.append(lead + marker + inlinePlain(t))
            }
        }
        return out.joined(separator: "\n")
    }
}
