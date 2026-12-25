import Foundation

/// 読めない要素だけを飛ばして読む配列。1 件が壊れているだけで、残りまで読めなくなるのを防ぐ
public struct LossyArray<Element: Decodable>: Decodable {
    public var elements: [Element] = []
    /// 読めずに飛ばした数
    public var skipped = 0

    /// どんな値でも読めたことにして、次の要素へ進める
    private struct Ignored: Decodable { init(from decoder: Decoder) throws {} }

    public init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        while !c.isAtEnd {
            if let e = try? c.decode(Element.self) {
                elements.append(e)
            } else {
                _ = try c.decode(Ignored.self)
                skipped += 1
            }
        }
    }
}

extension KeyedDecodingContainer {
    /// 保存データの値を読む。古い保存データにない項目や、読めない値（選択肢が減ったときなど）は fallback にする
    func value<T: Decodable>(_ key: Key, or fallback: T) -> T {
        ((try? decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback
    }
}
