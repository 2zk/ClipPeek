import Foundation

/// 「貼った後に消す」で消してよい項目
public enum PasteAndDelete {
    /// items のうち、実際に貼った（入れた）ものの id。
    /// まとめて貼るときとエディタに入れるときは、画像が入らないので残す。
    /// unconfirmed: 元のファイルがあるか分からないまま貼ったもの。実際には貼れていないかもしれないので残す
    public static func pastedIDs(_ items: [ClipItem], intoEditor: Bool = false, unconfirmed: Set<UUID> = []) -> [UUID] {
        items.filter { ($0.kind != .image || (items.count == 1 && !intoEditor)) && !unconfirmed.contains($0.id) }.map(\.id)
    }
}

/// 複数の項目を、文字につないで貼る・コピーするとき（SPEC 5.7）
public enum JoinedItems {
    /// つなげる項目の数。画像は文字にできないので除く。0 なら、つなぐものがない
    public static func count(_ kinds: [ClipKind]) -> Int { kinds.filter { $0 != .image }.count }

    /// つながずに、ファイルのまま一度に渡すか。選んだものがすべてファイルで、書式なし（パス）で貼るのではないとき
    public static func asFiles(_ kinds: [ClipKind], plain: Bool) -> Bool {
        !plain && kinds.count > 1 && kinds.allSatisfy { $0 == .file }
    }
}

/// エディタの貼り付け先のウィンドウ名が、表示していた名前から変わったか（SPEC 4.6）
public enum WindowTitleCheck {
    /// confirming: 名前が変わったことを知らせた後の、2 回目の ⌘Return か。
    /// 題に回る記号（⠋ や ✳）を出すターミナルなどでは、知らせるたびにまた変わり、いつまでも貼れない。
    /// そのため 2 回目だけは、記号と空白の違いを無視する。文字や数字が違えば、別の画面とみてまた知らせる
    public static func changed(from shown: String?, to now: String?, confirming: Bool) -> Bool {
        guard confirming else { return shown != now }
        return core(shown) != core(now)
    }

    private static func core(_ title: String?) -> String? {
        title.map { String(String.UnicodeScalarView($0.unicodeScalars.filter { !CharacterSet.symbols.contains($0) && !CharacterSet.whitespaces.contains($0) })) }
    }
}

// MARK: - 修飾キーの割り当て（SPEC 5.7）

/// ⇧Return・⌥Return に割り当てる動き
public enum ReturnAction: String, Codable, CaseIterable, Sendable {
    case plain = "書式なしで貼る"
    case sequence = "順番に貼る"
    case pasteAndDelete = "貼った後に履歴から消す"
    case none = "割り当てない"

    /// 実際のファイル（フォルダタブ）に効くか。履歴の項目ではないので、「貼った後に履歴から消す」は貼るだけになる
    public var appliesToFolderFiles: Bool { self != .pasteAndDelete && self != .none }
}

/// 「常に書式なしで貼る」で、Return と「書式なしで貼る」のキーを入れ替えるか
public enum PlainTextSwap {
    /// 入れ替えるのは、テキストを 1 件だけ貼るとき。まとめて貼るときは、もともと書式なしでつなぐ
    public static func applies(alwaysPlain: Bool, kinds: [ClipKind]) -> Bool {
        alwaysPlain && kinds == [.text]
    }
}

// MARK: - 順番に貼る（SPEC 5.7）

/// 順番に貼るときの進み具合。next は次に貼る位置
public struct PasteSequence: Equatable, Sendable {
    public let count: Int
    public private(set) var next = 0
    /// 最後に何かを貼った時刻（10 分貼らなければ終える）
    public private(set) var lastActivity: Date

    public static let idleLimit: TimeInterval = 10 * 60

    public init(count: Int, now: Date = Date()) {
        self.count = count
        lastActivity = now
    }

    public var isFinished: Bool { next >= count }

    /// 進み具合の表示（「2 / 5」）。いま貼ったもの（最後に貼った位置）を数える
    public var progress: String { "\(min(next, count)) / \(count)" }

    /// 次を貼る。貼る位置を返す（もうなければ nil）
    public mutating func advance(now: Date = Date()) -> Int? {
        guard next < count else { return nil }
        defer { next += 1 }
        lastActivity = now
        return next
    }

    /// 1 つ戻る: 直前に貼ったものの 1 つ前を、もう一度貼る
    public mutating func back(now: Date = Date()) -> Int? {
        guard count > 0 else { return nil }
        next = max(0, next - 2)
        return advance(now: now)
    }

    /// 1 つ飛ばす（貼らずに次へ）
    public mutating func skip(now: Date = Date()) {
        if next < count { next += 1 }
        lastActivity = now
    }

    public func isIdle(now: Date = Date()) -> Bool { now.timeIntervalSince(lastActivity) >= Self.idleLimit }
}

// MARK: - カラーコードの形式（SPEC 5.8）

public enum ColorFormat: String, Codable, CaseIterable, Sendable {
    case hex = "HEX"
    case rgb = "RGB"
    case hsl = "HSL"

    public func string(_ c: RGBA) -> String {
        func pct(_ v: Double) -> String {
            let r = (v * 100).rounded() / 100
            return r == r.rounded() ? String(Int(r)) : String(format: "%.2f", r).replacingOccurrences(of: #"0+$"#, with: "", options: .regularExpression)
        }
        switch self {
        case .hex:
            if c.a < 1 { return c.hex + String(format: "%02X", Int((c.a * 255).rounded())) }
            return c.hex
        case .rgb:
            let r = Int((c.r * 255).rounded()), g = Int((c.g * 255).rounded()), b = Int((c.b * 255).rounded())
            return c.a < 1 ? "rgba(\(r), \(g), \(b), \(pct(c.a)))" : "rgb(\(r), \(g), \(b))"
        case .hsl:
            let (h, s, l) = Self.hsl(c)
            return c.a < 1 ? "hsla(\(h), \(s)%, \(l)%, \(pct(c.a)))" : "hsl(\(h), \(s)%, \(l)%)"
        }
    }

    static func hsl(_ c: RGBA) -> (Int, Int, Int) {
        let mx = max(c.r, c.g, c.b), mn = min(c.r, c.g, c.b)
        let l = (mx + mn) / 2
        let d = mx - mn
        guard d > 0 else { return (0, 0, Int((l * 100).rounded())) }
        let s = l > 0.5 ? d / (2 - mx - mn) : d / (mx + mn)
        var h: Double
        switch mx {
        case c.r: h = (c.g - c.b) / d + (c.g < c.b ? 6 : 0)
        case c.g: h = (c.b - c.r) / d + 2
        default: h = (c.r - c.g) / d + 4
        }
        h *= 60
        return (Int(h.rounded()) % 360, Int((s * 100).rounded()), Int((l * 100).rounded()))
    }
}
