import Foundation

/// パネルの足元に出すキーの案内 1 つ分（SPEC 4.2）
public struct KeyHint: Equatable, Sendable {
    /// キーの名前（「⇧Return」など）。読み上げにも使う
    public let name: String
    public let label: String

    public init(_ name: String, _ label: String) {
        self.name = name
        self.label = label
    }

    /// 足元に出す短い書き方（「⇧↩」など）
    public var symbol: String { KeySymbols.symbol(name) }
}

/// キーの名前を、macOS のメニューと同じ記号にする。
/// Space は記号（␣）だと伝わりにくく、macOS のメニューも文字で書くので、そのままにする
public enum KeySymbols {
    /// ↩ は、絵文字ではなく文字として描かせる指定（U+FE0E）を付ける
    private static let table = [("Return", "↩\u{FE0E}"), ("Delete", "⌫"), ("Esc", "⎋")]

    public static func symbol(_ name: String) -> String {
        table.reduce(name) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }

    /// 記号に名前を添える（「⇧↩ ⇧Return」）。記号にならないキーは名前だけ
    public static func symbolWithName(_ name: String) -> String {
        let s = symbol(name)
        return s == name ? name : "\(s)  \(name)"
    }
}

public enum KeyHintLayout {
    /// 幅 available に、先頭から丸ごと入る数。途中で切れるものは数えない
    public static func fittingCount(widths: [Double], spacing: Double, available: Double) -> Int {
        var used = 0.0
        for (i, w) in widths.enumerated() {
            used += w + (i == 0 ? 0 : spacing)
            if used > available { return i }
        }
        return widths.count
    }
}
