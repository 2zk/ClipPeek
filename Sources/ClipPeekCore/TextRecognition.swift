import CoreGraphics
import Foundation

// MARK: - 画像の文字の読み取り（SPEC 8.4、5.6、9.1）

/// 文字読み取りの優先言語（SPEC 11.4）。日本語と英語はどれでも読み、混ざっていても判定する
public enum OCRLanguage: String, Codable, CaseIterable, Sendable {
    case auto = "自動"
    case japanese = "日本語を優先"
    case english = "英語を優先"

    /// Vision に渡す言語の並び（先にあるものを優先する）
    public var recognitionLanguages: [String] {
        switch self {
        case .auto, .japanese: return ["ja-JP", "en-US"]
        case .english: return ["en-US", "ja-JP"]
        }
    }

    /// 言語を自動で判定させるか
    public var detectsLanguage: Bool { self == .auto }
}

/// 読み取った文字の改行の扱い（SPEC 8.4、11.4）
public enum OCRLineBreaks: String, Codable, CaseIterable, Sendable {
    case keep = "見た目どおりに残す"
    case join = "取り除く"
}

/// 読み取った 1 行。rect は左下原点（Vision の正規化座標でも、px でもよい。並べ方は同じ）
public struct RecognizedLine: Equatable, Sendable {
    public var text: String
    public var rect: CGRect
    public init(text: String, rect: CGRect) {
        self.text = text
        self.rect = rect
    }
}

/// 読み取った行を、画像の見た目どおりの順に並べて 1 つのテキストにする
public enum OCRLayout {
    /// 上から下へ、同じ高さに並ぶものは左から右へつなぐ（間は空白 1 つ）。
    /// 行の間が 1 行ぶん以上空いているところは、段落の切れ目として空行を入れる
    public static func arrange(_ lines: [RecognizedLine]) -> String {
        let items = lines.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !items.isEmpty else { return "" }
        // 上にあるものから順に（左下原点なので y が大きいほうが上）
        let sorted = items.sorted { $0.rect.midY > $1.rect.midY }
        var rows: [[RecognizedLine]] = []
        for l in sorted {
            if var row = rows.last, let ref = row.first {
                // 縦の中心が、低いほうの行の高さの半分以内なら同じ行
                let tolerance = min(ref.rect.height, l.rect.height) * 0.5
                let rowMid = row.map(\.rect.midY).reduce(0, +) / CGFloat(row.count)
                if abs(rowMid - l.rect.midY) <= tolerance {
                    row.append(l)
                    rows[rows.count - 1] = row
                    continue
                }
            }
            rows.append([l])
        }
        let heights = items.map(\.rect.height).sorted()
        let typical = heights[heights.count / 2]
        var out: [String] = []
        var previousBottom: CGFloat?
        for row in rows {
            let ordered = row.sorted { $0.rect.minX < $1.rect.minX }
            let top = ordered.map(\.rect.maxY).max() ?? 0
            if let previousBottom, previousBottom - top > typical { out.append("") }
            out.append(ordered.map { $0.text.trimmingCharacters(in: .whitespaces) }.joined(separator: " "))
            previousBottom = ordered.map(\.rect.minY).min()
        }
        return out.joined(separator: "\n")
    }

    /// 設定の改行の扱いを当てる
    public static func apply(_ text: String, lineBreaks: OCRLineBreaks) -> String {
        lineBreaks == .join ? TextTransforms.joinLines(text) : text
    }
}

// MARK: - 隠す候補を探す（SPEC 9.1）

/// 画像に写った文字の中から、隠したほうがよさそうなもの（メールアドレス、電話番号、URL など）を探す
public enum RedactionDetector {
    public enum Kind: String, CaseIterable, Sendable {
        case email = "メールアドレス"
        case url = "URL"
        case phone = "電話番号"
        case card = "カード番号"
        case ipAddress = "IP アドレス"
        case postalCode = "郵便番号"
    }

    public struct Match: Equatable, Sendable {
        public var range: Range<String.Index>
        public var kind: Kind
        public var text: String
    }

    // 先にあるものほど優先する（メールアドレスの中のドメインを URL として二重に拾わないように）
    private static let patterns: [(Kind, String)] = [
        (.email, #"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#),
        (.url, #"(?:https?://|www\.)[^\s　<>"'「」]+|(?<![@\w.\-])(?:[A-Za-z0-9\-]+\.)+(?:com|net|org|jp|io|dev|co|info|biz|app|me)(?:/[^\s　<>"'「」]*)?(?![\w\-])"#),
        (.card, #"(?<!\d)(?:\d[ \-]?){12,18}\d(?!\d)"#),
        (.ipAddress, #"(?<![\d.])(?:(?:25[0-5]|2[0-4]\d|1?\d?\d)\.){3}(?:25[0-5]|2[0-4]\d|1?\d?\d)(?![\d.])"#),
        (.phone, #"(?<![\d\-])(?:\+\d{1,3}[ \-]?)?(?:\(0?\d{1,4}\)|0?\d{1,4})[ \-]?\d{1,4}[ \-]\d{3,4}(?![\d\-])|(?<!\d)0[5789]0\d{8}(?!\d)|(?<!\d)0\d{9}(?!\d)"#),
        (.postalCode, #"(?:〒\s?)?(?<![\d\-])\d{3}-\d{4}(?![\d\-])"#),
    ]

    public static func matches(in text: String) -> [Match] {
        var found: [Match] = []
        // 候補にしないが、ほかの種類でも拾わない範囲（検査数字の合わない長い数字の一部を、電話番号として拾わないように）
        var blocked: [Range<String.Index>] = []
        let ns = text as NSString
        for (kind, pattern) in patterns {
            guard let re = try? NSRegularExpression(pattern: pattern) else { continue }
            for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                guard let r = Range(m.range, in: text) else { continue }
                if found.contains(where: { $0.range.overlaps(r) }) || blocked.contains(where: { $0.overlaps(r) }) { continue }
                let s = String(text[r])
                if kind == .card, !luhn(s) { blocked.append(r); continue }
                // 数字が少なすぎる電話番号（「1-2 3」など）は拾わない
                if kind == .phone, s.filter(\.isNumber).count < 9 { continue }
                found.append(Match(range: r, kind: kind, text: s))
            }
        }
        return found.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    static func luhn(_ s: String) -> Bool {
        let digits = s.compactMap(\.wholeNumberValue)
        guard (13...19).contains(digits.count) else { return false }
        var sum = 0
        for (i, d) in digits.reversed().enumerated() {
            if i % 2 == 1 {
                let x = d * 2
                sum += x > 9 ? x - 9 : x
            } else {
                sum += d
            }
        }
        return sum % 10 == 0
    }
}
