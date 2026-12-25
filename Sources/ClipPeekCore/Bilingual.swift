import Foundation

/// 日本語と英語を対で持つ文。どちらを出すかは、表示する側が表示言語で決める（SPEC 13.1）
public struct Bilingual: Hashable, Sendable {
    public var ja: String
    public var en: String

    public init(_ ja: String, _ en: String) {
        self.ja = ja
        self.en = en
    }

    public static func + (a: Bilingual, b: Bilingual) -> Bilingual { Bilingual(a.ja + b.ja, a.en + b.en) }
}
