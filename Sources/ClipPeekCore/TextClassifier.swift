import Foundation

/// テキスト項目の種類の判定（SPEC 5.1、5.3）。
public enum TextKind: Equatable, Sendable {
    case plain
    case url(URL)
    case color(RGBA)
}

public struct RGBA: Equatable, Sendable {
    public var r: Double, g: Double, b: Double, a: Double
    public init(r: Double, g: Double, b: Double, a: Double = 1) {
        self.r = r; self.g = g; self.b = b; self.a = a
    }

    public var hex: String {
        let ri = Int((r * 255).rounded()), gi = Int((g * 255).rounded()), bi = Int((b * 255).rounded())
        return String(format: "#%02X%02X%02X", ri, gi, bi)
    }
}

public enum TextClassifier {
    /// 色として扱う範囲（SPEC 5.3、11.2）。設定が変わったときにアプリが入れ替える
    public struct ColorOptions: Equatable, Sendable {
        /// # なしのコード（6 桁・8 桁）も色として扱う
        public var bareHex: Bool
        /// CSS のカラーネーム（red、tomato など）も色として扱う
        public var cssNames: Bool
        public init(bareHex: Bool = false, cssNames: Bool = false) {
            self.bareHex = bareHex
            self.cssNames = cssNames
        }
    }

    nonisolated(unsafe) public static var colorOptions = ColorOptions()

    public static func classify(_ text: String, allowBareHex: Bool? = nil, cssNames: Bool? = nil) -> TextKind {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t.count < 2048, !t.contains("\n") else { return .plain }
        if let c = parseColor(t, allowBareHex: allowBareHex ?? colorOptions.bareHex) { return .color(c) }
        if cssNames ?? colorOptions.cssNames, let c = CSSColorNames.table[t.lowercased()] { return .color(c) }
        if let u = parseURL(t) { return .url(u) }
        return .plain
    }

    public static func parseURL(_ t: String) -> URL? {
        guard !t.contains(" "), let url = URL(string: t), let scheme = url.scheme?.lowercased() else { return nil }
        guard ["http", "https", "ftp"].contains(scheme), url.host != nil else { return nil }
        return url
    }

    public static func parseColor(_ t: String, allowBareHex: Bool = false) -> RGBA? {
        var s = t.lowercased()
        if s.hasPrefix("#") {
            s.removeFirst()
            return parseHex(s)
        }
        if allowBareHex, let c = parseHex(s), [6, 8].contains(s.count) { return c }
        if let c = parseFunction(s) { return c }
        return nil
    }

    private static func parseHex(_ s: String) -> RGBA? {
        // isHexDigit は全角の「ｆ」「１」も通すが、Int(_, radix: 16) は読めない。ASCII に限る（全角で落ちないように）
        guard [3, 4, 6, 8].contains(s.count), s.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        var chars = Array(s)
        if chars.count <= 4 { chars = chars.flatMap { [$0, $0] } }
        func byte(_ i: Int) -> Double { Double(Int(String(chars[i * 2...i * 2 + 1]), radix: 16)!) / 255 }
        return RGBA(r: byte(0), g: byte(1), b: byte(2), a: chars.count == 8 ? byte(3) : 1)
    }

    private static func parseFunction(_ s: String) -> RGBA? {
        let pattern = #"^(rgba?|hsla?)\(\s*([-\d.]+%?)\s*[, ]\s*([-\d.]+%?)\s*[, ]\s*([-\d.]+%?)\s*(?:[,/]\s*([\d.]+%?)\s*)?\)$"#
        guard let re = Markdown.regex(pattern),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        func group(_ i: Int) -> String? {
            guard let r = Range(m.range(at: i), in: s) else { return nil }
            return String(s[r])
        }
        func num(_ v: String, scale: Double) -> Double? {
            if v.hasSuffix("%") { return Double(v.dropLast()).map { $0 / 100 } }
            return Double(v).map { $0 / scale }
        }
        guard let fn = group(1), let a1 = group(2), let a2 = group(3), let a3 = group(4) else { return nil }
        let alpha = group(5).flatMap { num($0, scale: 1) } ?? 1
        if fn.hasPrefix("rgb") {
            guard let r = num(a1, scale: 255), let g = num(a2, scale: 255), let b = num(a3, scale: 255),
                  (0...1).contains(r), (0...1).contains(g), (0...1).contains(b) else { return nil }
            return RGBA(r: r, g: g, b: b, a: alpha)
        } else {
            guard let h = Double(a1.replacingOccurrences(of: "deg", with: "")),
                  let sat = num(a2, scale: 100), let l = num(a3, scale: 100) else { return nil }
            return hslToRGB(h: h, s: sat, l: l, a: alpha)
        }
    }

    static func hslToRGB(h: Double, s: Double, l: Double, a: Double) -> RGBA {
        let c = (1 - abs(2 * l - 1)) * s
        let hp = (h.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) / 60
        let x = c * (1 - abs(hp.truncatingRemainder(dividingBy: 2) - 1))
        var (r, g, b) = (0.0, 0.0, 0.0)
        switch hp {
        case 0..<1: (r, g, b) = (c, x, 0)
        case 1..<2: (r, g, b) = (x, c, 0)
        case 2..<3: (r, g, b) = (0, c, x)
        case 3..<4: (r, g, b) = (0, x, c)
        case 4..<5: (r, g, b) = (x, 0, c)
        default: (r, g, b) = (c, 0, x)
        }
        let m = l - c / 2
        return RGBA(r: r + m, g: g + m, b: b + m, a: a)
    }

    /// 一覧に出す 1 行目の抜粋
    public static func excerpt(_ text: String, limit: Int = 100) -> String {
        let firstLine = text.split(whereSeparator: \.isNewline).first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
        let t = firstLine.trimmingCharacters(in: .whitespaces)
        let limit = max(1, limit)
        if t.count > limit { return String(t.prefix(limit)) + "…" }
        return String(t)
    }

    /// URL をドメインとパスで表す（SPEC 5.1）
    public static func displayURL(_ url: URL) -> String {
        var s = url.host ?? ""
        if s.hasPrefix("www.") { s.removeFirst(4) }
        let path = url.path
        if !path.isEmpty, path != "/" { s += path }
        return s
    }
}

/// CSS のカラーネーム（SPEC 5.3。CSS Color Module Level 4 の名前付きの色）
public enum CSSColorNames {
    public static let table: [String: RGBA] = {
        let hex: [String: String] = [
            "aliceblue": "f0f8ff", "antiquewhite": "faebd7", "aqua": "00ffff", "aquamarine": "7fffd4", "azure": "f0ffff",
            "beige": "f5f5dc", "bisque": "ffe4c4", "black": "000000", "blanchedalmond": "ffebcd", "blue": "0000ff",
            "blueviolet": "8a2be2", "brown": "a52a2a", "burlywood": "deb887", "cadetblue": "5f9ea0", "chartreuse": "7fff00",
            "chocolate": "d2691e", "coral": "ff7f50", "cornflowerblue": "6495ed", "cornsilk": "fff8dc", "crimson": "dc143c",
            "cyan": "00ffff", "darkblue": "00008b", "darkcyan": "008b8b", "darkgoldenrod": "b8860b", "darkgray": "a9a9a9",
            "darkgreen": "006400", "darkgrey": "a9a9a9", "darkkhaki": "bdb76b", "darkmagenta": "8b008b", "darkolivegreen": "556b2f",
            "darkorange": "ff8c00", "darkorchid": "9932cc", "darkred": "8b0000", "darksalmon": "e9967a", "darkseagreen": "8fbc8f",
            "darkslateblue": "483d8b", "darkslategray": "2f4f4f", "darkslategrey": "2f4f4f", "darkturquoise": "00ced1", "darkviolet": "9400d3",
            "deeppink": "ff1493", "deepskyblue": "00bfff", "dimgray": "696969", "dimgrey": "696969", "dodgerblue": "1e90ff",
            "firebrick": "b22222", "floralwhite": "fffaf0", "forestgreen": "228b22", "fuchsia": "ff00ff", "gainsboro": "dcdcdc",
            "ghostwhite": "f8f8ff", "gold": "ffd700", "goldenrod": "daa520", "gray": "808080", "green": "008000",
            "greenyellow": "adff2f", "grey": "808080", "honeydew": "f0fff0", "hotpink": "ff69b4", "indianred": "cd5c5c",
            "indigo": "4b0082", "ivory": "fffff0", "khaki": "f0e68c", "lavender": "e6e6fa", "lavenderblush": "fff0f5",
            "lawngreen": "7cfc00", "lemonchiffon": "fffacd", "lightblue": "add8e6", "lightcoral": "f08080", "lightcyan": "e0ffff",
            "lightgoldenrodyellow": "fafad2", "lightgray": "d3d3d3", "lightgreen": "90ee90", "lightgrey": "d3d3d3", "lightpink": "ffb6c1",
            "lightsalmon": "ffa07a", "lightseagreen": "20b2aa", "lightskyblue": "87cefa", "lightslategray": "778899", "lightslategrey": "778899",
            "lightsteelblue": "b0c4de", "lightyellow": "ffffe0", "lime": "00ff00", "limegreen": "32cd32", "linen": "faf0e6",
            "magenta": "ff00ff", "maroon": "800000", "mediumaquamarine": "66cdaa", "mediumblue": "0000cd", "mediumorchid": "ba55d3",
            "mediumpurple": "9370db", "mediumseagreen": "3cb371", "mediumslateblue": "7b68ee", "mediumspringgreen": "00fa9a", "mediumturquoise": "48d1cc",
            "mediumvioletred": "c71585", "midnightblue": "191970", "mintcream": "f5fffa", "mistyrose": "ffe4e1", "moccasin": "ffe4b5",
            "navajowhite": "ffdead", "navy": "000080", "oldlace": "fdf5e6", "olive": "808000", "olivedrab": "6b8e23",
            "orange": "ffa500", "orangered": "ff4500", "orchid": "da70d6", "palegoldenrod": "eee8aa", "palegreen": "98fb98",
            "paleturquoise": "afeeee", "palevioletred": "db7093", "papayawhip": "ffefd5", "peachpuff": "ffdab9", "peru": "cd853f",
            "pink": "ffc0cb", "plum": "dda0dd", "powderblue": "b0e0e6", "purple": "800080", "rebeccapurple": "663399",
            "red": "ff0000", "rosybrown": "bc8f8f", "royalblue": "4169e1", "saddlebrown": "8b4513", "salmon": "fa8072",
            "sandybrown": "f4a460", "seagreen": "2e8b57", "seashell": "fff5ee", "sienna": "a0522d", "silver": "c0c0c0",
            "skyblue": "87ceeb", "slateblue": "6a5acd", "slategray": "708090", "slategrey": "708090", "snow": "fffafa",
            "springgreen": "00ff7f", "steelblue": "4682b4", "tan": "d2b48c", "teal": "008080", "thistle": "d8bfd8",
            "tomato": "ff6347", "turquoise": "40e0d0", "violet": "ee82ee", "wheat": "f5deb3", "white": "ffffff",
            "whitesmoke": "f5f5f5", "yellow": "ffff00", "yellowgreen": "9acd32",
        ]
        return hex.compactMapValues { TextClassifier.parseColor("#" + $0) }
    }()
}

