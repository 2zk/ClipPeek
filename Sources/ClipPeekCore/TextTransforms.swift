import Foundation

/// 貼る前の手直し（SPEC 5.8）と、エディタの改行の扱い（4.6）。
public enum LineEnding: String, Codable, CaseIterable, Sendable {
    case lf = "LF"
    case crlf = "CRLF"

    public var string: String { self == .lf ? "\n" : "\r\n" }
}

public enum TextTransform: String, CaseIterable, Sendable {
    case trim = "前後の空白・空行を削る"
    case joinLines = "改行を取り除く"
    case newlinesToSpaces = "改行を半角スペースに置き換える"
    case uppercase = "大文字にする"
    case lowercase = "小文字にする"
    case toHalfwidth = "全角英数を半角にする"
    case toFullwidth = "半角を全角にする"
    case jsonPretty = "JSON を整形する"
    case jsonCompact = "JSON を 1 行に圧縮する"
    case base64Encode = "Base64 エンコード"
    case base64Decode = "Base64 デコード"
    case urlEncode = "URL エンコード"
    case urlDecode = "URL デコード"
    case collapseBlankLines = "連続する空行を 1 行にまとめる"
    case toLF = "改行コードを LF にそろえる"
    case toCRLF = "改行コードを CRLF にそろえる"

    /// エディタの中でも使えるか。エディタは改行を LF で持ち、貼るときに設定の改行コードにするので、改行コードの変換は出さない
    public var availableInEditor: Bool { self != .toLF && self != .toCRLF }

    public func apply(_ s: String) -> String? {
        switch self {
        case .trim: return s.trimmingCharacters(in: .whitespacesAndNewlines)
        case .joinLines: return TextTransforms.joinLines(s)
        case .newlinesToSpaces:
            return TextTransforms.normalizeLineEndings(s, to: .lf).replacingOccurrences(of: "\n", with: " ")
        case .uppercase: return s.uppercased()
        case .lowercase: return s.lowercased()
        case .toHalfwidth: return TextTransforms.alphanumericsToHalfwidth(s)
        case .toFullwidth: return s.applyingTransform(.fullwidthToHalfwidth, reverse: true)
        case .jsonPretty, .jsonCompact:
            guard let data = s.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return nil }
            let opts: JSONSerialization.WritingOptions = self == .jsonPretty
                ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed]
                : [.withoutEscapingSlashes, .fragmentsAllowed]
            return (try? JSONSerialization.data(withJSONObject: obj, options: opts)).flatMap { String(data: $0, encoding: .utf8) }
        case .base64Encode: return Data(s.utf8).base64EncodedString()
        case .base64Decode:
            let cleaned = s.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let d = Data(base64Encoded: cleaned, options: .ignoreUnknownCharacters) else { return nil }
            return String(data: d, encoding: .utf8)
        case .urlEncode: return s.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=?+")))
        case .urlDecode: return s.removingPercentEncoding
        case .collapseBlankLines: return TextTransforms.collapseBlankLines(s)
        case .toLF: return TextTransforms.normalizeLineEndings(s, to: .lf)
        case .toCRLF: return TextTransforms.normalizeLineEndings(s, to: .crlf)
        }
    }
}

public enum TextTransforms {
    /// 全角の英数字・記号・空白・￥を半角にする。カタカナと、「。」「、」「ー」などの日本語の記号は変えない（SPEC 5.8）。
    /// macOS の変換（fullwidthToHalfwidth）は、これらも半角カナにしてしまう
    static func alphanumericsToHalfwidth(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        for u in s.unicodeScalars {
            switch u.value {
            case 0xFF01...0xFF5E: out.append(Unicode.Scalar(u.value - 0xFEE0) ?? u)
            case 0x3000: out.append(" ")
            case 0xFFE5: out.append("\u{A5}")
            default: out.append(u)
            }
        }
        return String(out)
    }

    public static func detectLineEnding(_ s: String) -> (ending: LineEnding, mixed: Bool) {
        let crlf = s.components(separatedBy: "\r\n").count - 1
        let lfTotal = s.utf8.filter { $0 == 10 }.count
        let bareLF = lfTotal - crlf
        let bareCR = s.utf8.filter { $0 == 13 }.count - crlf
        let kinds = [crlf > 0, bareLF > 0, bareCR > 0].filter { $0 }.count
        return (crlf > bareLF ? .crlf : .lf, kinds > 1)
    }

    public static func normalizeLineEndings(_ s: String, to ending: LineEnding) -> String {
        let lf = s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        return ending == .lf ? lf : lf.replacingOccurrences(of: "\n", with: "\r\n")
    }

    /// 改行を取り除く。日本語の行は空白を入れずにつなぎ、英語の行は空白を 1 つ入れてつなぐ（SPEC 5.8、8.4）。
    public static func joinLines(_ s: String) -> String {
        let lines = normalizeLineEndings(s, to: .lf).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var out = ""
        for l in lines {
            if out.isEmpty { out = l; continue }
            if let last = out.last, let first = l.first, isCJK(last) || isCJK(first) {
                out += l
            } else {
                out += " " + l
            }
        }
        return out
    }

    static func isCJK(_ c: Character) -> Bool {
        guard let u = c.unicodeScalars.first?.value else { return false }
        return (0x3000...0x30FF).contains(u) || (0x3400...0x9FFF).contains(u) || (0xFF00...0xFFEF).contains(u) || (0xF900...0xFAFF).contains(u)
    }

    public static func collapseBlankLines(_ s: String) -> String {
        let ending = detectLineEnding(s).ending
        let lines = normalizeLineEndings(s, to: .lf).components(separatedBy: "\n")
        var out: [String] = []
        for l in lines {
            let blank = l.trimmingCharacters(in: .whitespaces).isEmpty
            if blank, let last = out.last, last.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            out.append(blank ? "" : l)
        }
        return normalizeLineEndings(out.joined(separator: "\n"), to: ending)
    }

    /// 末尾の空行と行末の空白を取り除く
    public static func trimTrailing(_ s: String) -> String {
        let ending = detectLineEnding(s).ending
        var lines = normalizeLineEndings(s, to: .lf).components(separatedBy: "\n").map { line -> String in
            var l = Substring(line)
            while let last = l.last, last == " " || last == "\t" || last == "\u{3000}" { l = l.dropLast() }
            return String(l)
        }
        while let last = lines.last, last.isEmpty { lines.removeLast() }
        return normalizeLineEndings(lines.joined(separator: "\n"), to: ending)
    }

    /// 文字数と行数
    public static func counts(_ s: String) -> (chars: Int, lines: Int) {
        let lf = normalizeLineEndings(s, to: .lf)
        let chars = lf.filter { $0 != "\n" }.count
        let lines = lf.isEmpty ? 0 : lf.components(separatedBy: "\n").count
        return (chars, lines)
    }
}
