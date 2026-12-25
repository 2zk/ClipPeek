import Foundation

// MARK: - 検索（SPEC 5.6）

/// 検索のために文字をそろえる。大文字・小文字、全角・半角、かな・カナ、欧文のアクセント記号の違いをなくす。
/// 濁点・半濁点は区別する（「が」と「か」は別の文字）
enum SearchText {
    static func fold(_ s: String) -> [UInt8] {
        var s = s
        // 英数字だけなら、小文字にするだけで足りる（コマンドや URL など。下の処理よりずっと速い）
        let ascii: [UInt8]? = s.withUTF8 { bytes in
            guard bytes.allSatisfy({ $0 < 0x80 }) else { return nil }
            return bytes.map { $0 >= 0x41 && $0 <= 0x5A ? $0 + 0x20 : $0 }
        }
        if let ascii { return ascii }
        var folded = s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        // 半角カナの濁点は、全角にそろえても独立した記号のまま残るので、前の文字と合わさる形にする
        if folded.unicodeScalars.contains(where: { $0 == "\u{FF9E}" || $0 == "\u{FF9F}" }) {
            folded = folded.replacingOccurrences(of: "\u{FF9E}", with: "\u{3099}").replacingOccurrences(of: "\u{FF9F}", with: "\u{309A}")
        }
        // Finder で付けた名前などの、濁点が分かれた形を 1 文字にまとめる
        folded = folded.precomposedStringWithCanonicalMapping
        var out: [UInt8] = []
        out.reserveCapacity(folded.utf8.count)
        for scalar in folded.unicodeScalars {
            // カタカナ（ァ〜ヶ、ヽヾ）をひらがなにする
            let v = scalar.value
            // 絵文字の見た目を選ぶだけの印は、付いていてもいなくても同じ文字として扱う
            if v == 0xFE0E || v == 0xFE0F { continue }
            let isKatakana = (0x30A1...0x30F6).contains(v) || (0x30FD...0x30FE).contains(v)
            out.append(contentsOf: UTF8.encode(isKatakana ? Unicode.Scalar(v - 0x60)! : scalar)!)
        }
        return out
    }
}

/// 検索語。空白で区切った語を、すべて含むものに当たる。語がなければ、すべてに当たる。
/// 多くの文字列と比べるときは、1 つ作って使い回す
public struct SearchQuery: Sendable {
    private let words: [[UInt8]]

    public init(_ query: String) {
        words = query.split(whereSeparator: \.isWhitespace).map { SearchText.fold(String($0)) }
    }

    public func matches(_ text: String) -> Bool { words.isEmpty || matches(folded: SearchText.fold(text)) }

    /// folded: SearchText.fold でそろえたもの
    func matches(folded: [UInt8]) -> Bool {
        words.allSatisfy { word in
            // アクセント記号だけの語など、そろえると何も残らないものは、どれにも当てない
            guard !word.isEmpty else { return false }
            return folded.withUnsafeBytes { text in
                word.withUnsafeBytes { memmem(text.baseAddress!, text.count, $0.baseAddress!, $0.count) != nil }
            }
        }
    }
}

/// 履歴の項目を検索用にそろえたもの。そろえるのは検索の 100 倍ほど重いので、1 文字打つたびにやり直さないよう覚えておく。
/// メモリの中にだけ持ち、保存しない
struct SearchIndex {
    /// そろえたときの項目も持ち、検索の対象が変わっていたら使わない（更新し忘れて古い内容に当たることがないように）
    struct Entry: Sendable {
        let item: ClipItem
        let folded: [UInt8]

        init(_ item: ClipItem) {
            self.item = item
            folded = SearchText.fold(item.searchableText)
        }

        func isCurrent(for other: ClipItem) -> Bool {
            // 変わっていない文字列は同じ領域を指しているので、長くてもすぐ比べ終わる
            item.text == other.text && item.name == other.name && item.pageTitle == other.pageTitle
                && item.ocrText == other.ocrText && item.files == other.files
        }
    }

    private var entries: [UUID: Entry] = [:]
    var count: Int { entries.count }

    func has(_ item: ClipItem) -> Bool { entries[item.id]?.isCurrent(for: item) ?? false }

    /// 検索用にそろえた文字。まだなければ、ここでそろえて覚える
    mutating func folded(_ item: ClipItem) -> [UInt8] {
        if let e = entries[item.id], e.isCurrent(for: item) { return e.folded }
        let e = Entry(item)
        entries[item.id] = e
        return e.folded
    }

    mutating func insert(_ entry: Entry) { entries[entry.item.id] = entry }
    mutating func remove(_ id: UUID) { entries[id] = nil }

    /// なくなった項目のものを捨てる（消した内容をメモリに残さない）
    mutating func keepOnly(_ items: [ClipItem]) {
        guard !entries.isEmpty else { return }
        let ids = Set(items.map(\.id))
        entries = entries.filter { ids.contains($0.key) }
    }
}

/// 裏で検索の用意をした結果。HistoryStore.addPrepared に渡す
public struct PreparedSearch: Sendable {
    let entries: [SearchIndex.Entry]

    public init(_ items: [ClipItem]) { entries = items.map(SearchIndex.Entry.init) }
}
