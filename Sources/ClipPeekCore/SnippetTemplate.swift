import Foundation

// 穴埋めテンプレート（SPEC 7.3）。
//
// 書き方:
// - `{{名前}}`、`{{名前=初期値}}`: 1 行の入力欄
// - `{{名前:複数行}}`、`{{名前:複数行=初期値}}`: 複数行の入力欄
// - `{{名前:選択=様|さん|御中}}`: 選択肢（初期値は最初の選択肢）
// - `{{#名前}}…{{/名前}}`: 段落の出し入れ（初めはオフ）。`{{#名前=オン}}` で初めからオン。入れ子にできる
// - `\{{`: `{{` をそのまま出す（\ は消える）
// - 自動で入る値: date、time、clipboard、cursor、uuid、snippet（大文字・小文字は区別しない）
//
// `}}` が同じ行にない `{{` と、`{{}}` や `{{ }}` は、ただの文字として扱う。

/// 入力画面に出す欄
public struct TemplateField: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case singleLine
        case multiLine
        case choice([String])
        /// 段落の出し入れ（チェックボックス）
        case section
    }

    public var name: String
    public var kind: Kind
    /// 欄の初期値（選択肢なら最初の選択肢。段落の出し入れでは使わない）
    public var initialText: String
    /// 段落の出し入れの初期値
    public var initiallyOn: Bool

    public init(name: String, kind: Kind, initialText: String = "", initiallyOn: Bool = false) {
        self.name = name
        self.kind = kind
        self.initialText = initialText
        self.initiallyOn = initiallyOn
    }
}

/// 自動で入る値のもと。試験では決まった値を渡す
public struct TemplateContext {
    public var now: Date
    public var calendar: Calendar
    public var locale: Locale
    /// {{date}} の書式（設定）
    public var dateFormat: String
    /// n 番目にコピーしたテキスト（1 がいまのクリップボード、2 が 1 つ前）
    public var clipboardText: (Int) -> String?
    /// 題からスニペットを探す（{{snippet:題}}）
    public var snippet: (String) -> (body: String, raw: Bool)?
    public var makeUUID: () -> String

    public static let defaultDateFormat = "yyyy-MM-dd"
    public static let defaultTimeFormat = "HH:mm"

    public init(now: Date = Date(),
                calendar: Calendar? = nil,
                locale: Locale = Locale(identifier: "ja_JP"),
                dateFormat: String = TemplateContext.defaultDateFormat,
                clipboardText: @escaping (Int) -> String? = { _ in nil },
                snippet: @escaping (String) -> (body: String, raw: Bool)? = { _ in nil },
                makeUUID: @escaping () -> String = { UUID().uuidString }) {
        self.now = now
        if let calendar {
            self.calendar = calendar
        } else {
            var c = Calendar(identifier: .gregorian)
            c.locale = locale
            c.timeZone = .current
            self.calendar = c
        }
        self.locale = locale
        self.dateFormat = dateFormat
        self.clipboardText = clipboardText
        self.snippet = snippet
        self.makeUUID = makeUUID
    }
}

/// 元の本文に対する置き換え 1 つ。range は元の本文での UTF-16 の範囲
public struct TemplateEdit: Equatable, Sendable {
    public var range: NSRange
    public var replacement: String

    public init(range: NSRange, replacement: String) {
        self.range = range
        self.replacement = replacement
    }
}

public struct TemplateOutput: Equatable, Sendable {
    /// 貼り付ける文字
    public var text: String
    /// 元の本文への置き換え（前から順に並び、重ならない）。後ろから順に当てると text になる
    public var edits: [TemplateEdit]
    /// 最初の {{cursor}} より後ろにある文字（書記素クラスタ）の数。貼り付け後に ← をこの回数送る。cursor がなければ nil
    public var cursorOffsetFromEnd: Int?
    public var problems: [Bilingual]

    public init(text: String, edits: [TemplateEdit], cursorOffsetFromEnd: Int?, problems: [Bilingual]) {
        self.text = text
        self.edits = edits
        self.cursorOffsetFromEnd = cursorOffsetFromEnd
        self.problems = problems
    }
}

/// 読み取り済みのテンプレート。fields を入力画面に出し、入力された値で render する
public struct PreparedTemplate {
    /// 入力画面に出す欄（本文で最初に出てきた順。入れ子のスニペットの欄も、その位置に入る）
    public var fields: [TemplateField]
    public var problems: [Bilingual]
    let units: [UInt16]
    let nodes: [TemplateNode]
    let context: TemplateContext

    /// values: 1 行・複数行・選択肢の値、sections: 段落の出し入れ。ない欄は初期値を使う
    public func render(text values: [String: String] = [:], sections: [String: Bool] = [:]) -> TemplateOutput {
        var byName: [String: TemplateField] = [:]
        for f in fields where byName[f.name] == nil { byName[f.name] = f }
        let r = TemplateRenderer(values: values, sections: sections, fields: byName, context: context)
        let (out, edits, cursor) = r.render(units: units, nodes: nodes)
        let text = String(decoding: out, as: UTF16.self)
        var offset: Int?
        if let cursor {
            // カーソル位置より後ろで始まる文字を数える（位置が文字の途中なら、その文字は数えない）
            var count = 0
            var u = 0
            for ch in text {
                if u >= cursor { count += 1 }
                u += ch.utf16.count
            }
            offset = count
        }
        return TemplateOutput(text: text, edits: edits, cursorOffsetFromEnd: offset, problems: problems)
    }
}

public enum SnippetTemplate {
    /// 入力欄の名前に使えない名前（自動で入る値）
    public static let reservedNames: Set<String> = ["date", "time", "clipboard", "cursor", "uuid", "snippet"]
    /// {{snippet:…}} を入れ子にできる深さ
    public static let maxNestingDepth = 5

    /// 本文を読み取る。raw なら何も読み取らず、本文をそのまま貼る。
    /// title を渡すと、そのスニペット自身を呼ぶ {{snippet:…}} を最初から循環として扱う
    public static func prepare(body: String, raw: Bool, title: String? = nil, context: TemplateContext = TemplateContext()) -> PreparedTemplate {
        let units = Array(body.utf16)
        if raw {
            let nodes: [TemplateNode] = units.isEmpty ? [] : [.literal(0..<units.count)]
            return PreparedTemplate(fields: [], problems: [], units: units, nodes: nodes, context: context)
        }
        let b = TemplateBuilder(context: context)
        let nodes = b.build(units: units, depth: 0, chain: title.map { [$0] } ?? [], prefix: Bilingual("", ""))
        return PreparedTemplate(fields: b.fields, problems: dedupe(b.problems), units: units, nodes: nodes, context: context)
    }

    /// 編集画面で知らせる問題（予約された名前の使用、閉じていない段落、読めない日付の指定など）。
    /// {{snippet:…}} の題があるかどうかは見ない
    public static func problems(in body: String) -> [Bilingual] {
        let b = TemplateBuilder(context: nil)
        _ = b.build(units: Array(body.utf16), depth: 0, chain: [], prefix: Bilingual("", ""))
        return dedupe(b.problems)
    }

    /// 入力欄か自動で入る値（{{…}}）が 1 つでもあるか。\{{ だけのときは false
    public static func usesFields(_ body: String) -> Bool {
        let b = TemplateBuilder(context: nil)
        _ = b.build(units: Array(body.utf16), depth: 0, chain: [], prefix: Bilingual("", ""))
        return b.sawToken
    }

    /// 本文をそのまま貼るために「入力欄を使わない」が要るか。\{{ は、貼るときに \ が外れるので、それだけでも要る
    public static func needsRaw(_ body: String) -> Bool { usesFields(body) || body.contains(#"\{{"#) }

    static func dedupe(_ list: [Bilingual]) -> [Bilingual] {
        var seen = Set<Bilingual>()
        return list.filter { seen.insert($0).inserted }
    }
}

// MARK: - 日付の計算

/// {{date:+1m 月初}} の「+1m 月初」の部分。空白で区切り、左から順に当てる
public struct DateExpression: Equatable, Sendable {
    public enum Step: Equatable, Sendable {
        case days(Int)
        case weeks(Int)
        case months(Int)
        case years(Int)
        /// その月の 1 日
        case startOfMonth
        /// その月の最後の日
        case endOfMonth
    }

    public enum ParseError: Error, Equatable {
        /// 読めない指定
        case unknown(String)
    }

    public var steps: [Step]

    public init(steps: [Step] = []) {
        self.steps = steps
    }

    /// 「+3d」「-2w」「+1m」「+1y」（d/w/m/y の代わりに 日/週/か月/年 も可）と「月初」「月末」（month-start、month-end）を読む
    public init(_ text: String) throws {
        var steps: [Step] = []
        for part in text.split(whereSeparator: { $0.isWhitespace }) {
            let p = String(part)
            if let s = Self.step(p) { steps.append(s) } else { throw ParseError.unknown(p) }
        }
        self.steps = steps
    }

    private static let units: [(String, @Sendable (Int) -> Step)] = [
        ("か月", { .months($0) }), ("ヶ月", { .months($0) }), ("カ月", { .months($0) }), ("ヵ月", { .months($0) }),
        ("d", { .days($0) }), ("日", { .days($0) }), ("w", { .weeks($0) }), ("週", { .weeks($0) }),
        ("m", { .months($0) }), ("月", { .months($0) }), ("y", { .years($0) }), ("年", { .years($0) }),
    ]

    private static func step(_ p: String) -> Step? {
        if ["月初", "month-start"].contains(p.lowercased()) { return .startOfMonth }
        if ["月末", "month-end"].contains(p.lowercased()) { return .endOfMonth }
        var rest = Substring(p)
        var sign = 1
        if rest.first == "+" { rest = rest.dropFirst() } else if rest.first == "-" || rest.first == "−" { sign = -1; rest = rest.dropFirst() }
        let digits = rest.prefix(while: { $0.isASCII && $0.isNumber })
        guard !digits.isEmpty, digits.count <= 6, let n = Int(digits) else { return nil }
        let unit = rest.dropFirst(digits.count).lowercased()
        guard let make = units.first(where: { $0.0 == unit })?.1 else { return nil }
        return make(sign * n)
    }

    /// date に当てる。時刻はそのまま。月や年を足して日がなくなるときは、その月の最後の日にする（1 月 31 日 + 1 か月 = 2 月末）
    public func apply(to date: Date, calendar: Calendar) -> Date {
        var d = date
        for s in steps {
            switch s {
            case .days(let n): d = calendar.date(byAdding: .day, value: n, to: d) ?? d
            case .weeks(let n): d = calendar.date(byAdding: .day, value: 7 * n, to: d) ?? d
            case .months(let n): d = calendar.date(byAdding: .month, value: n, to: d) ?? d
            case .years(let n): d = calendar.date(byAdding: .year, value: n, to: d) ?? d
            case .startOfMonth: d = Self.setDay(1, of: d, calendar: calendar)
            case .endOfMonth:
                let last = calendar.range(of: .day, in: .month, for: d)?.count ?? 1
                d = Self.setDay(last, of: d, calendar: calendar)
            }
        }
        return d
    }

    private static func setDay(_ day: Int, of date: Date, calendar: Calendar) -> Date {
        var c = calendar.dateComponents([.era, .year, .month, .day, .hour, .minute, .second, .nanosecond], from: date)
        c.day = day
        return calendar.date(from: c) ?? date
    }
}
