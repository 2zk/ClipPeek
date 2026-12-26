import Foundation

/// 履歴数の上限や保存期間の欄の読み書き（SPEC 11.2）。空欄と 0 以下は無制限（nil）
public enum LimitFormat {
    public static func text(_ value: Int?) -> String { value.map(String.init) ?? "" }

    /// 打った文字を読む。数として読めなければ current のまま
    /// （打ち間違いで無制限になったり、上限が変わったりしないように）
    public static func value(from text: String, current: Int?) -> Int? {
        // 全角の数字と桁区切りも読む
        let s = text.precomposedStringWithCompatibilityMapping
            .replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return nil }
        guard let n = Int(s) else { return current }
        return n > 0 ? n : nil
    }
}
