import Foundation

// 穴埋めテンプレート（SPEC 7.3）の本文を読み取る。書き方は SnippetTemplate.swift の頭を参照

// MARK: - 中身（読み取り）

/// 本文を読み取った結果。範囲は本文の UTF-16 の位置
indirect enum TemplateNode {
    case literal(Range<Int>)
    /// \{{ の \ の位置。\ を消して {{ を出す
    case escape(Int)
    case field(Range<Int>, String)
    case auto(Range<Int>, AutoValue)
    case cursor(Range<Int>)
    case snippet(Range<Int>, NestedSnippet)
    case section(open: Range<Int>, close: Range<Int>, name: String, children: [TemplateNode])
}

enum AutoValue {
    case date(DateExpression, format: String?)
    case time(format: String?)
    case clipboard(Int)
    case uuid
}

enum NestedSnippet {
    /// 入れられない（見つからない、循環、深すぎる）
    case nothing
    case raw(String)
    case template(units: [UInt16], nodes: [TemplateNode])
}

/// 読み取りと書き出しで使う文字（UTF-16）
enum Ch {
    static let lbrace: UInt16 = 0x7B
    static let rbrace: UInt16 = 0x7D
    static let backslash: UInt16 = 0x5C
    static let lf: UInt16 = 0x0A
    static let cr: UInt16 = 0x0D
}

final class TemplateBuilder {
    /// nil なら {{snippet:…}} を探さない（編集画面での確認用）
    let context: TemplateContext?
    var fields: [TemplateField] = []
    var problems: [Bilingual] = []
    var sawToken = false
    private var index: [String: Int] = [:]

    init(context: TemplateContext?) {
        self.context = context
    }

    private enum Flat {
        case text(Range<Int>)
        case escape(Int)
        case token(Range<Int>, String)
    }

    private enum Leaf {
        case field(String, TemplateField.Kind, String)
        case auto(AutoValue)
        case cursor
        case snippet(String)
    }

    private enum Piece {
        case text(Range<Int>)
        case escape(Int)
        case open(Range<Int>, String, Bool)
        case close(Range<Int>, String)
        case leaf(Range<Int>, Leaf)
    }

    func build(units: [UInt16], depth: Int, chain: [String], prefix: Bilingual) -> [TemplateNode] {
        var pieces = scan(units).map { classify($0, prefix: prefix) }
        let pairs = match(&pieces, prefix: prefix)
        return tree(pieces, 0..<pieces.count, pairs: pairs, depth: depth, chain: chain, prefix: prefix)
    }

    // 1. {{…}} と \{{ を切り出す
    private func scan(_ u: [UInt16]) -> [Flat] {
        var out: [Flat] = []
        let n = u.count
        var i = 0
        var textStart = 0
        func flush(_ end: Int) { if end > textStart { out.append(.text(textStart..<end)) } }
        while i < n {
            if u[i] == Ch.backslash, i + 2 < n, u[i + 1] == Ch.lbrace, u[i + 2] == Ch.lbrace {
                flush(i)
                out.append(.escape(i))
                i += 3
                textStart = i
                continue
            }
            // {{{ なら最初の { はただの文字
            if u[i] == Ch.lbrace, i + 1 < n, u[i + 1] == Ch.lbrace, !(i + 2 < n && u[i + 2] == Ch.lbrace) {
                var j = i + 2
                var close = -1
                while j + 1 < n {
                    if u[j] == Ch.lf || u[j] == Ch.cr { break }
                    if u[j] == Ch.lbrace, u[j + 1] == Ch.lbrace { break }
                    if u[j] == Ch.rbrace, u[j + 1] == Ch.rbrace { close = j; break }
                    j += 1
                }
                if close > i + 2 {
                    let content = String(decoding: u[(i + 2)..<close], as: UTF16.self)
                    if !content.allSatisfy(\.isWhitespace) {
                        flush(i)
                        out.append(.token(i..<(close + 2), content))
                        i = close + 2
                        textStart = i
                        continue
                    }
                }
            }
            i += 1
        }
        flush(n)
        return out
    }

    private func reservedProblem(_ name: String) -> Bilingual {
        Bilingual("\(name) は自動で入る値の名前なので、入力欄の名前には使えません", "\(name) is reserved for an automatic value and can’t be used as a field name")
    }

    private func isReserved(_ name: String) -> Bool {
        SnippetTemplate.reservedNames.contains(name.lowercased())
    }

    // 2. それぞれの {{…}} の意味を決める。読めないものはただの文字にする
    private func classify(_ f: Flat, prefix: Bilingual) -> Piece {
        switch f {
        case .text(let r): return .text(r)
        case .escape(let p): return .escape(p)
        case .token(let r, let content):
            let raw = "{{\(content)}}"
            func bad(_ message: Bilingual) -> Piece {
                problems.append(prefix + message)
                return .text(r)
            }
            let t = content.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("#") {
                let body = t.dropFirst()
                let (namePart, value) = split(String(body), at: "=")
                let name = namePart.trimmingCharacters(in: .whitespaces)
                if name.isEmpty { return bad(Bilingual("名前のない段落の出し入れ \(raw) があります", "The optional section \(raw) has no name")) }
                if isReserved(name) { return bad(reservedProblem(name)) }
                var on = false
                if let v = value?.trimmingCharacters(in: .whitespaces), !v.isEmpty {
                    switch v.lowercased() {
                    case "オン", "on": on = true
                    case "オフ", "off": on = false
                    default: problems.append(prefix + Bilingual("\(raw) の初期値は「オン」か「オフ」にしてください", "The default for \(raw) must be “on” or “off”"))
                    }
                }
                return .open(r, name, on)
            }
            if t.hasPrefix("/") {
                let name = t.dropFirst().trimmingCharacters(in: .whitespaces)
                if name.isEmpty { return bad(Bilingual("名前のない \(raw) があります", "\(raw) has no name")) }
                if isReserved(name) { return bad(reservedProblem(name)) }
                return .close(r, name)
            }
            // 名前は : = | のどれかが出てくるまで
            let delims: Set<Character> = [":", "=", "|"]
            let headEnd = content.firstIndex(where: { delims.contains($0) }) ?? content.endIndex
            let head = content[..<headEnd].trimmingCharacters(in: .whitespaces)
            let delim: Character? = headEnd < content.endIndex ? content[headEnd] : nil
            let rest = headEnd < content.endIndex ? String(content[content.index(after: headEnd)...]) : ""
            if isReserved(head) {
                return classifyAuto(head, lower: head.lowercased(), delim: delim, rest: rest, raw: raw, range: r, bad: bad)
            }
            // 入力欄。名前は : か = まで
            let fieldEnd = content.firstIndex(where: { $0 == ":" || $0 == "=" }) ?? content.endIndex
            let name = content[..<fieldEnd].trimmingCharacters(in: .whitespaces)
            if name.isEmpty { return bad(Bilingual("名前のない入力欄 \(raw) があります", "The field \(raw) has no name")) }
            if fieldEnd == content.endIndex { return .leaf(r, .field(name, .singleLine, "")) }
            let after = String(content[content.index(after: fieldEnd)...])
            if content[fieldEnd] == "=" { return .leaf(r, .field(name, .singleLine, after)) }
            let (specPart, value) = split(after, at: "=")
            let spec = specPart.trimmingCharacters(in: .whitespaces)
            switch spec.lowercased() {
            case "複数行", "multiline":
                return .leaf(r, .field(name, .multiLine, value ?? ""))
            case "1行", "一行", "１行", "single":
                return .leaf(r, .field(name, .singleLine, value ?? ""))
            case "選択", "choice":
                let options = (value ?? "").split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                if options.isEmpty { return bad(Bilingual("\(raw) に選択肢がありません。{{\(name):選択=様|さん}} のように書いてください", "\(raw) has no choices. Write it like {{\(name):choice=Mr.|Ms.}}")) }
                return .leaf(r, .field(name, .choice(options), options[0]))
            default:
                return bad(Bilingual("入力欄の種類「\(spec)」は使えません（使えるのは「複数行」と「選択」）: \(raw)", "“\(spec)” isn’t a field type (use “multiline” or “choice”): \(raw)"))
            }
        }
    }

    private func classifyAuto(_ head: String, lower: String, delim: Character?, rest: String, raw: String,
                              range r: Range<Int>, bad: (Bilingual) -> Piece) -> Piece {
        let restTrim = rest.trimmingCharacters(in: .whitespaces)
        if delim == "=" { return bad(reservedProblem(head)) }
        if delim == ":" {
            // 入力欄の種類を書いている。スニペットの題は「選択肢の説明」や「Single sign-on」のこともあるので、種類の言葉だけのときに限る。
            // 英語の言葉は、それだけで題になりやすいので、スニペットでは見ない
            let spec = split(rest, at: "=").0.trimmingCharacters(in: .whitespaces).lowercased()
            let types = ["複数行", "選択", "1行"] + (lower == "snippet" ? [] : ["multiline", "choice", "single"])
            if types.contains(spec) { return bad(reservedProblem(head)) }
        }
        let unreadable = Bilingual("\(raw) は読めません", "\(raw) isn’t valid")
        switch lower {
        case "date":
            var mods = ""
            var format: String?
            if delim == "|" {
                format = rest
            } else if delim == ":" {
                let (m, f) = split(rest, at: "|")
                mods = m
                format = f
            }
            if format?.isEmpty == true { format = nil }
            do {
                return .leaf(r, .auto(.date(try DateExpression(mods), format: format)))
            } catch DateExpression.ParseError.unknown(let part) {
                return bad(Bilingual("日付の指定「\(part)」は読めません（使えるのは +3d、-2w、+1m、+1y、月初、月末）: \(raw)",
                                     "The date offset “\(part)” isn’t valid (use +3d, -2w, +1m, +1y, month-start, or month-end): \(raw)"))
            } catch {
                return bad(unreadable)
            }
        case "time":
            if delim == nil { return .leaf(r, .auto(.time(format: nil))) }
            if delim == "|" { return .leaf(r, .auto(.time(format: rest.isEmpty ? nil : rest))) }
            return bad(unreadable)
        case "clipboard":
            if delim == nil { return .leaf(r, .auto(.clipboard(1))) }
            if delim == ":", let n = Int(restTrim), n >= 1 { return .leaf(r, .auto(.clipboard(n))) }
            return bad(Bilingual("\(raw) の番号は 1 以上の数にしてください", "The number in \(raw) must be 1 or more"))
        case "cursor":
            return delim == nil ? .leaf(r, .cursor) : bad(unreadable)
        case "uuid":
            return delim == nil ? .leaf(r, .auto(.uuid)) : bad(unreadable)
        default: // snippet
            if delim == ":", !restTrim.isEmpty { return .leaf(r, .snippet(restTrim)) }
            return bad(Bilingual("\(raw) は {{snippet:題}} の形で、スニペットの題を書いてください", "Write \(raw) as {{snippet:title}} with a snippet’s title"))
        }
    }

    private func split(_ s: String, at c: Character) -> (String, String?) {
        guard let i = s.firstIndex(of: c) else { return (s, nil) }
        return (String(s[..<i]), String(s[s.index(after: i)...]))
    }

    // 3. {{#名前}} と {{/名前}} を組にする。組にならないものはただの文字にする
    private func match(_ pieces: inout [Piece], prefix: Bilingual) -> [Int: Int] {
        var pairs: [Int: Int] = [:]
        var stack: [(Int, String)] = []
        func unclosed(_ i: Int, _ name: String) {
            if case .open(let r, _, _) = pieces[i] { pieces[i] = .text(r) }
            problems.append(prefix + Bilingual("{{#\(name)}} を閉じる {{/\(name)}} がありません", "{{#\(name)}} isn’t closed with {{/\(name)}}"))
        }
        for i in pieces.indices {
            switch pieces[i] {
            case .open(_, let name, _):
                stack.append((i, name))
            case .close(let r, let name):
                if let k = stack.lastIndex(where: { $0.1 == name }) {
                    for (j, n) in stack[(k + 1)...] { unclosed(j, n) }
                    pairs[stack[k].0] = i
                    stack.removeSubrange(k...)
                } else {
                    pieces[i] = .text(r)
                    problems.append(prefix + Bilingual("{{/\(name)}} に対応する {{#\(name)}} がありません", "{{/\(name)}} has no matching {{#\(name)}}"))
                }
            default:
                break
            }
        }
        for (j, n) in stack { unclosed(j, n) }
        return pairs
    }

    /// 欄を登録する。段落の出し入れと入力欄で同じ名前を使っていれば false
    private func register(_ field: TemplateField, prefix: Bilingual) -> Bool {
        if let i = index[field.name] {
            let wasSection = fields[i].kind == .section
            if wasSection != (field.kind == .section) {
                problems.append(prefix + Bilingual("「\(field.name)」が、入力欄と段落の出し入れの両方に使われています", "“\(field.name)” is used for both a field and an optional section"))
                return false
            }
            return true
        }
        index[field.name] = fields.count
        fields.append(field)
        return true
    }

    // 4. 木にする。欄は本文に出てきた順に登録する
    private func tree(_ pieces: [Piece], _ range: Range<Int>, pairs: [Int: Int], depth: Int, chain: [String], prefix: Bilingual) -> [TemplateNode] {
        var out: [TemplateNode] = []
        var i = range.lowerBound
        while i < range.upperBound {
            switch pieces[i] {
            case .text(let r):
                out.append(.literal(r))
            case .escape(let p):
                out.append(.escape(p))
            case .close(let r, _):
                out.append(.literal(r)) // 組は match で作ってあるので、ここには来ない
            case .open(let r, let name, let on):
                guard let j = pairs[i], case .close(let cr, _) = pieces[j] else {
                    out.append(.literal(r))
                    break
                }
                sawToken = true
                if register(TemplateField(name: name, kind: .section, initiallyOn: on), prefix: prefix) {
                    let children = tree(pieces, (i + 1)..<j, pairs: pairs, depth: depth, chain: chain, prefix: prefix)
                    out.append(.section(open: r, close: cr, name: name, children: children))
                } else {
                    out.append(.literal(r))
                    out.append(contentsOf: tree(pieces, (i + 1)..<j, pairs: pairs, depth: depth, chain: chain, prefix: prefix))
                    out.append(.literal(cr))
                }
                i = j
            case .leaf(let r, let leaf):
                sawToken = true
                switch leaf {
                case .field(let name, let kind, let initial):
                    if register(TemplateField(name: name, kind: kind, initialText: initial), prefix: prefix) {
                        out.append(.field(r, name))
                    } else {
                        out.append(.literal(r))
                    }
                case .auto(let a):
                    out.append(.auto(r, a))
                case .cursor:
                    out.append(.cursor(r))
                case .snippet(let title):
                    out.append(.snippet(r, nested(title, depth: depth, chain: chain, prefix: prefix)))
                }
            }
            i += 1
        }
        return out
    }

    private func nested(_ title: String, depth: Int, chain: [String], prefix: Bilingual) -> NestedSnippet {
        guard let context else { return .nothing }
        if chain.contains(title) {
            problems.append(prefix + Bilingual("スニペット「\(title)」を入れると堂々めぐりになるため、入れられません", "The snippet “\(title)” can’t be inserted because it would include itself"))
            return .nothing
        }
        if depth + 1 > SnippetTemplate.maxNestingDepth {
            problems.append(prefix + Bilingual("{{snippet:\(title)}} は入れ子が深すぎるため入れられません（\(SnippetTemplate.maxNestingDepth) 段まで）",
                                                "{{snippet:\(title)}} is nested too deeply (up to \(SnippetTemplate.maxNestingDepth) levels)"))
            return .nothing
        }
        guard let found = context.snippet(title) else {
            problems.append(prefix + Bilingual("スニペット「\(title)」が見つかりません", "The snippet “\(title)” wasn’t found"))
            return .nothing
        }
        if found.raw { return .raw(found.body) }
        let units = Array(found.body.utf16)
        let nodes = build(units: units, depth: depth + 1, chain: chain + [title], prefix: Bilingual("スニペット「\(title)」: ", "Snippet “\(title)”: "))
        return .template(units: units, nodes: nodes)
    }
}
