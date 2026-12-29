import Foundation

// MARK: - 裏で変換している画像（変換の間に、消す・空にされる・次のコピーが来ることがある）

/// 変換を終えた画像を履歴に入れてよいかを決める。変換そのものはアプリ側で行う
public struct PendingCaptures: Sendable {
    public struct Capture: Equatable, Sendable {
        public let id: UUID
        /// コピーしたときの、クリップボードの変化の番号
        public let changeCount: Int
        public let copiedAt: Date
    }

    private var captures: [Capture] = []
    private var cancelled = Set<UUID>()
    /// クリップボードにまだある画像
    private var currentID: UUID?

    public init() {}

    /// 変換を始める
    public mutating func begin(changeCount: Int, at date: Date = Date()) -> UUID {
        let c = Capture(id: UUID(), changeCount: changeCount, copiedAt: date)
        captures.append(c)
        currentID = c.id
        return c.id
    }

    /// クリップボードが別の内容に変わった
    public mutating func clipboardMovedOn() { currentID = nil }

    /// ほかのアプリがクリップボードを空にした。removes（消された内容を履歴からも消す設定）なら、その画像は記録しない
    public mutating func clipboardCleared(removes: Bool) {
        if removes, let currentID { cancelled.insert(currentID) }
        currentID = nil
    }

    /// 履歴を消した。消した後に現れないよう、変換中のものは記録しない
    public mutating func cancelAll() { cancelled.formUnion(captures.map(\.id)) }

    /// この番号のクリップボードの内容が、変換中の画像か（まだ履歴にないので、履歴からは分からない）
    public func isCurrent(changeCount: Int) -> Bool {
        captures.contains { $0.id == currentID && $0.changeCount == changeCount }
    }

    /// 変換を終えた。記録してよければ、その画像と、まだクリップボードにあるかを返す。1 つにつき 1 回だけ返す
    public mutating func finish(_ id: UUID) -> (capture: Capture, onClipboard: Bool)? {
        guard let i = captures.firstIndex(where: { $0.id == id }) else { return nil }
        let c = captures.remove(at: i)
        let onClipboard = currentID == id
        // 終わったものは覚えておかない（後で空にされたときの扱いは、履歴の側の見張りが受け持つ）
        if onClipboard { currentID = nil }
        guard cancelled.remove(id) == nil else { return nil }
        return (c, onClipboard)
    }
}

// MARK: - コピーされた内容のどれを記録するか（SPEC 5.1、11.2）

/// クリップボードの型と文字だけで決まる条件。クリップボードを読むのと、条件を調べる順番はアプリ側で行う
public enum CaptureRules {
    // クリップボードの型（NSPasteboard.PasteboardType の値と同じ）
    public static let pngType = "public.png"
    public static let tiffType = "public.tiff"
    public static let urlType = "public.url"
    public static let pdfType = "com.adobe.pdf"
    public static let fileURLType = "public.file-url"

    /// ClipPeek 自身が出した文字（エディタから貼った文、読み取った文字、変換してコピーした文など）を
    /// 履歴に記録しない理由。普通のコピーと同じく、一時停止・大きさの上限・秘密に見える形に従う。記録してよければ nil。
    /// 「次の 1 回だけ記録しない」も止める側に数えるが、使い切りはしない（利用者の次のコピーのために残す）
    public static func ownTextSkipReason(_ text: String, pause: PauseState, now: Date = Date(), maxLength: Int,
                                         excludeSensitive: Bool, extraPatterns: [String]) -> PrivacyFilter.Reason? {
        if pause.isActive(at: now) { return .paused }
        return textSkipReason(text, maxLength: maxLength, excludeSensitive: excludeSensitive, extraPatterns: extraPatterns)
    }

    /// 文字の中身から、履歴に記録しない理由（大きさの上限と、秘密に見える形）。
    /// ほかのアプリでのコピーと ClipPeek 自身が出した文字で、同じ条件を使う
    public static func textSkipReason(_ text: String, maxLength: Int, excludeSensitive: Bool, extraPatterns: [String]) -> PrivacyFilter.Reason? {
        if text.count > maxLength { return .tooLarge }
        if excludeSensitive, PrivacyFilter.looksSensitive(text, extraPatterns: extraPatterns) { return .pattern }
        return nil
    }

    /// 画像として読む型。PNG があればそれを使う
    public static func imageType(_ types: Set<String>) -> String? {
        [pngType, tiffType].first { types.contains($0) }
    }

    private static func trimmed(_ string: String?) -> String {
        string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private static func isURL(_ string: String?) -> Bool {
        TextClassifier.parseURL(trimmed(string)) != nil
    }

    /// 文字より画像を記録するか。画像があり、文字が空か URL だけのとき（ブラウザで画像をコピーしたときなど）
    public static func prefersImage(types: Set<String>, string: String?) -> Bool {
        imageType(types) != nil && (trimmed(string).isEmpty || isURL(string))
    }

    /// 「URL を記録する」がオフのときに記録しない、URL だけのコピーか。
    /// 画像も入っていて画像を記録する設定なら、画像のほうを記録するので、ここでは止めない
    public static func isSkippedURL(types: Set<String>, string: String?, recordURL: Bool, recordImages: Bool) -> Bool {
        guard !recordURL, imageType(types) == nil || !recordImages else { return false }
        return isURL(string) || (trimmed(string).isEmpty && types.contains(urlType))
    }

    /// 「ファイルを記録」がオフのときに記録しない、ファイルのコピーか。
    /// ファイルのコピーには、ファイル名が文字としても入っている。文字として記録すると、記録しないはずのファイルの名前が残る。
    /// 画像のほうを記録するコピー（画像の中身があり、文字がないか URL だけ）は止めない
    public static func isSkippedFile(types: Set<String>, string: String?, recordFiles: Bool, recordImages: Bool) -> Bool {
        guard !recordFiles, types.contains(fileURLType) else { return false }
        return !(recordImages && prefersImage(types: types, string: string))
    }

    /// 記録する文字。「プレーンテキスト」がオフでも「URL」がオンなら、URL だけのコピーは記録する（SPEC 5.1）。
    /// url: 文字がなく、URL の型だけがあるコピーのときの URL
    public static func recordedText(string: String?, url: String?, recordPlainText: Bool, recordURL: Bool) -> String? {
        if trimmed(string).isEmpty, recordURL, let url, isURL(url) { return url }
        if recordPlainText { return string }
        return recordURL && isURL(string) ? string : nil
    }

    /// 書式も一緒にコピーされたか
    public static func hasFormatting(types: Set<String>) -> Bool {
        !types.isDisjoint(with: ["public.rtf", "com.apple.flat-rtfd", "public.html"])
    }

    /// 文字も画像もない PDF だけのコピーか（プレビューなどで範囲をコピーしたもの）
    public static func isPDFOnly(types: Set<String>, string: String?) -> Bool {
        imageType(types) == nil && trimmed(string).isEmpty && types.contains(pdfType)
    }
}
