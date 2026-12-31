import CryptoKit
import Foundation

extension Data {
    /// PNG の先頭の印で始まるか
    public var isPNG: Bool { starts(with: [0x89, 0x50, 0x4E, 0x47]) }
}

/// 書式付きテキストの中身。履歴の項目とは別の暗号化ファイルに置く
public struct RichContent: Codable, Equatable, Sendable {
    public var rtf: Data?
    public var html: String?
    public init(rtf: Data?, html: String?) {
        self.rtf = rtf
        self.html = html
    }

    /// 履歴に残す書式の大きさの上限（バイト。SPEC 5.4）
    public static let maxBytes = 5_000_000

    /// 上限を超えたものを除いた書式。残せるものがなければ nil
    public static func recordable(rtf: Data?, html: String?) -> RichContent? {
        let rtf = rtf.flatMap { $0.count > maxBytes ? nil : $0 }
        let html = html.flatMap { $0.utf8.count > maxBytes ? nil : $0 }
        return rtf == nil && html == nil ? nil : RichContent(rtf: rtf, html: html)
    }
}

/// 履歴の項目の種類。タブはこの種類をもとに絞り込んで見せる「見方」（SPEC 5.1）。
public enum ClipKind: String, Codable, CaseIterable, Sendable {
    case text
    case image
    case file
}

/// Finder でコピーしたファイルへの参照（SPEC 5.10）。
public struct FileRef: Codable, Hashable, Sendable {
    /// コピーしたときのパス。あとから変わらない。
    public var originalPath: String
    /// 今のパス。移動や名前の変更を追って更新する。コピーしたときと同じなら nil。
    public var currentPath: String?
    /// 移動を追うためのブックマーク。
    public var bookmark: Data?

    public init(originalPath: String, currentPath: String? = nil, bookmark: Data? = nil) {
        self.originalPath = originalPath
        self.currentPath = currentPath
        self.bookmark = bookmark
    }

    public var effectivePath: String { currentPath ?? originalPath }
    public var fileName: String { (effectivePath as NSString).lastPathComponent }

    public static let imageExtensions: Set<String> = [
        "jpg", "jpeg", "png", "gif", "heic", "webp", "tif", "tiff", "bmp",
    ]

    public var isImageFile: Bool { FileRef.isImage(path: originalPath) }

    /// 名前の拡張子から見て、画像のファイルか。ディスクには触れない
    /// （URL(fileURLWithPath:) はフォルダかどうかを確かめに行くので、つながらないディスクで待たないよう文字のまま調べる）
    public static func isImage(path: String) -> Bool {
        imageExtensions.contains((path as NSString).pathExtension.lowercased())
    }
}

public struct ClipItem: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var kind: ClipKind
    public var createdAt: Date
    public var lastUsedAt: Date
    public var sourceBundleID: String?
    public var sourceAppName: String?

    public var pinned: Bool
    public var pinOrder: Int
    /// ピン留めした項目に付ける名前（SPEC 5.5）。
    public var name: String?

    // テキスト
    public var text: String?
    /// URL のページの題（取得したときだけ。SPEC 5.3）
    public var pageTitle: String?
    /// 書式（RTF・HTML。RichContent）を入れた暗号化ファイル。大きいことがあるので、本文と分けて置く
    public var richBlobID: UUID?

    // 画像（中身は暗号化した別ファイルに置く）
    public var imageBlobID: UUID?
    public var imageWidth: Int?
    public var imageHeight: Int?
    public var imageBytes: Int?
    /// ClipPeek で撮ったままを保存したファイル（注釈を付けた画像は、この隣に別のファイルとして保存する。SPEC 9.2）
    public var screenshotPath: String?
    /// 注釈を直すために残す、編集前の画像（画像タブには出さない。SPEC 9.2）
    public var originalImageBlobID: UUID?
    /// 書き込んだ注釈（AnnotationDocument の JSON を暗号化したもの）
    public var annotationBlobID: UUID?
    /// 編集して新しく入れた項目の、元の画像（ファイルのパスか、元の項目の id）。同じ画像を直したときは、この項目を更新する
    public var editedFrom: String?
    /// 「見た目の大きさでコピー」で縮めた画像の、縮める前の画像のハッシュ。元の画像を塗りつぶしたら、こちらも作り直す（SPEC 9.2）
    public var shrunkFrom: String?
    /// 注釈を確定した（これ以降は「それ以外の画像」として扱い、元を変えない。SPEC 9.2）
    public var annotationsFinalized: Bool?
    /// 画像に写っている文字（読み取った後だけ。nil はまだ読んでいない、空は文字がなかった。SPEC 5.6）
    public var ocrText: String?

    // ファイル
    public var files: [FileRef]?

    /// 重複の判定に使う、内容のハッシュ。
    public var contentHash: String

    public init(
        id: UUID = UUID(),
        kind: ClipKind,
        createdAt: Date = Date(),
        sourceBundleID: String? = nil,
        sourceAppName: String? = nil,
        text: String? = nil,
        imageBlobID: UUID? = nil,
        imageWidth: Int? = nil,
        imageHeight: Int? = nil,
        imageBytes: Int? = nil,
        files: [FileRef]? = nil,
        contentHash: String
    ) {
        self.id = id
        self.kind = kind
        self.createdAt = createdAt
        self.lastUsedAt = createdAt
        self.sourceBundleID = sourceBundleID
        self.sourceAppName = sourceAppName
        self.pinned = false
        self.pinOrder = 0
        self.name = nil
        self.text = text
        self.imageBlobID = imageBlobID
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.imageBytes = imageBytes
        self.files = files
        self.contentHash = contentHash
    }

    /// すべて画像ファイルのファイル項目か。画像タブにも出す（SPEC 5.1）。
    public var isAllImageFiles: Bool {
        guard kind == .file, let files, !files.isEmpty else { return false }
        return files.allSatisfy(\.isImageFile)
    }

    public var hasRichText: Bool { richBlobID != nil }

    /// この項目が使っている暗号化ファイル（画像・書式）
    public var blobIDs: [UUID] { [imageBlobID, richBlobID, originalImageBlobID, annotationBlobID].compactMap { $0 } }

    /// 注釈を直せる（編集前の画像と注釈を持っている）
    public var hasEditableAnnotations: Bool { originalImageBlobID != nil && annotationBlobID != nil }

    // MARK: - よく使う作り方

    /// テキストの項目（ClipPeek 自身がコピーした文字など）
    public static func text(_ text: String, sourceBundleID: String?, sourceAppName: String?) -> ClipItem {
        ClipItem(kind: .text, sourceBundleID: sourceBundleID, sourceAppName: sourceAppName, text: text, contentHash: textHash(text))
    }

    /// PNG の画像の項目。大きさとバイト数も入れる
    public static func image(png: Data, width: Int, height: Int, sourceBundleID: String?, sourceAppName: String?) -> ClipItem {
        ClipItem(kind: .image, sourceBundleID: sourceBundleID, sourceAppName: sourceAppName,
                 imageWidth: width, imageHeight: height, imageBytes: png.count, contentHash: imageHash(png))
    }

    /// ファイルの項目。重複は、パスの並びで判定する
    public static func files(paths: [String], sourceBundleID: String?, sourceAppName: String?) -> ClipItem {
        ClipItem(kind: .file, sourceBundleID: sourceBundleID, sourceAppName: sourceAppName,
                 files: paths.map { FileRef(originalPath: $0) }, contentHash: filesHash(paths))
    }

    // ClipPeek 自身が入れた項目の出所名。保存済みの履歴と照らすので、表示の言語によらず変えない（表示するときに訳す）

    /// スクリーンショット。ClipPeek で撮った画像の目印にも使う
    public static let screenshotSourceName = "スクリーンショット"
    /// パネルなどからのコピー
    public static let ownSourceName = "ClipPeek"
    /// エディタからのコピー
    public static let editorSourceName = "ClipPeek エディタ"
    /// 注釈エディタで直した画像
    public static let editedSourceName = "ClipPeek（編集）"
    /// 形式を変えた画像
    public static let convertedSourceName = "ClipPeek（変換）"
    /// 画像から読み取った文字
    public static let textRecognitionSourceName = "ClipPeek（文字の読み取り）"
    /// スポイトで取った色
    public static let colorPickerSourceName = "ClipPeek（スポイト）"

    /// スクリーンショットとして記録した項目か（ClipPeek で撮ったものと、macOS のスクリーンショットを取り込んだもの）
    public var isScreenshot: Bool { kind == .image && sourceAppName == Self.screenshotSourceName }

    // MARK: - 内容のハッシュ（重複の判定に使う。種類ごとに頭を付けて、別の種類とぶつからないようにする）

    public static func textHash(_ text: String) -> String { "t:" + sha256Hex(Data(text.utf8)) }
    public static func filesHash(_ paths: [String]) -> String { "f:" + sha256Hex(Data(paths.joined(separator: "\n").utf8)) }
    public static func imageHash(_ png: Data) -> String { "i:" + sha256Hex(png) }

    public static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// 検索の対象にする文字列。
    public var searchableText: String {
        var parts: [String] = []
        if let name { parts.append(name) }
        if let text { parts.append(text) }
        if let pageTitle { parts.append(pageTitle) }
        if let ocrText, !ocrText.isEmpty { parts.append(ocrText) }
        if let files {
            for f in files {
                parts.append(f.originalPath)
                if let c = f.currentPath { parts.append(c) }
            }
        }
        return parts.joined(separator: "\n")
    }
}

public enum HistoryTab: String, CaseIterable, Codable, Sendable {
    case text, image, file

    public func contains(_ item: ClipItem) -> Bool {
        switch self {
        case .text: return item.kind == .text
        case .image: return item.kind == .image || item.isAllImageFiles
        case .file: return item.kind == .file
        }
    }

    /// 削除を取り消したときに見せるタブ。消したときのタブを優先し、なければ、出ているタブから選ぶ。
    /// どのタブも隠しているときは、隠しているタブを返す（そのことを知らせるため）
    public static func toShow(_ item: ClipItem, deletedFrom: HistoryTab?, isVisible: (HistoryTab) -> Bool) -> HistoryTab? {
        let tabs = allCases.filter { $0.contains(item) }
        if let deletedFrom, tabs.contains(deletedFrom), isVisible(deletedFrom) { return deletedFrom }
        return tabs.first(where: isVisible) ?? tabs.first
    }
}

public enum HistorySortOrder: String, Codable, CaseIterable, Sendable {
    /// 最後に使った順（既定）
    case lastUsed
    /// コピーした順
    case copied
}

/// 履歴の件数の上限と保存期間（日）。種類（テキスト・画像・ファイル）ごとに独立して数える（SPEC 5.4）。nil は無制限。
/// 画像ファイルをコピーした項目は、画像タブにも出るが、ファイルとして数える
public struct HistoryLimits: Equatable, Sendable {
    public var maxTextCount: Int?
    public var textMaxAgeDays: Int?
    public var maxImageCount: Int?
    public var imageMaxAgeDays: Int?
    public var maxFileCount: Int?
    public var fileMaxAgeDays: Int?

    public init(maxTextCount: Int? = 1000, textMaxAgeDays: Int? = 30, maxImageCount: Int? = 200, imageMaxAgeDays: Int? = 30,
                maxFileCount: Int? = 1000, fileMaxAgeDays: Int? = 30) {
        self.maxTextCount = maxTextCount
        self.textMaxAgeDays = textMaxAgeDays
        self.maxImageCount = maxImageCount
        self.imageMaxAgeDays = imageMaxAgeDays
        self.maxFileCount = maxFileCount
        self.fileMaxAgeDays = fileMaxAgeDays
    }

    public static let unlimited = HistoryLimits(maxTextCount: nil, textMaxAgeDays: nil, maxImageCount: nil, imageMaxAgeDays: nil,
                                                maxFileCount: nil, fileMaxAgeDays: nil)

    public func maxCount(for kind: ClipKind) -> Int? {
        switch kind {
        case .text: return maxTextCount
        case .image: return maxImageCount
        case .file: return maxFileCount
        }
    }

    public func maxAgeDays(for kind: ClipKind) -> Int? {
        switch kind {
        case .text: return textMaxAgeDays
        case .image: return imageMaxAgeDays
        case .file: return fileMaxAgeDays
        }
    }
}

extension HistoryLimits: Codable {
    private enum CodingKeys: String, CodingKey {
        case maxTextCount, textMaxAgeDays, maxImageCount, imageMaxAgeDays, maxFileCount, fileMaxAgeDays
        /// 0.9.0 の、すべての種類を合わせた件数と、全体の保存期間。読むだけで、書かない
        /// （0.9.0 に戻したときは「無制限」と読まれるので、履歴は消えない）
        case maxCount, maxAgeDays
    }

    /// 読めない値があっても、その値だけを既定に戻す。全体を失敗させると「無制限」まで既定に戻り、履歴が消えるため
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let base = HistoryLimits()
        /// キーがないか null なら無制限
        func read(_ key: CodingKeys, or fallback: Int?) -> Int? {
            do { return try c.decodeIfPresent(Int.self, forKey: key) } catch { return fallback }
        }
        let maxImage = read(.maxImageCount, or: base.maxImageCount)
        let imageDays = read(.imageMaxAgeDays, or: base.imageMaxAgeDays)
        let isCurrent = [CodingKeys.maxTextCount, .textMaxAgeDays, .maxFileCount, .fileMaxAgeDays].contains(where: c.contains)
        guard isCurrent else {
            // 0.9.0 の設定: 合計の件数を、テキストとファイルの両方に当てる（どの種類も合計より多くはないので、移した直後に消える項目はない）。
            // 画像には全体の保存期間も効いていたので、短いほうを引き継ぐ
            let total = read(.maxCount, or: base.maxTextCount), days = read(.maxAgeDays, or: base.textMaxAgeDays)
            self.init(maxTextCount: total, textMaxAgeDays: days,
                      maxImageCount: maxImage, imageMaxAgeDays: [days, imageDays].compactMap { $0 }.min(),
                      maxFileCount: total, fileMaxAgeDays: days)
            return
        }
        self.init(maxTextCount: read(.maxTextCount, or: base.maxTextCount), textMaxAgeDays: read(.textMaxAgeDays, or: base.textMaxAgeDays),
                  maxImageCount: maxImage, imageMaxAgeDays: imageDays,
                  maxFileCount: read(.maxFileCount, or: base.maxFileCount), fileMaxAgeDays: read(.fileMaxAgeDays, or: base.fileMaxAgeDays))
    }

    /// 無制限（nil）も null として書く。キーごと省くと、0.9.0 の設定と見分けられないため
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(maxTextCount, forKey: .maxTextCount)
        try c.encode(textMaxAgeDays, forKey: .textMaxAgeDays)
        try c.encode(maxImageCount, forKey: .maxImageCount)
        try c.encode(imageMaxAgeDays, forKey: .imageMaxAgeDays)
        try c.encode(maxFileCount, forKey: .maxFileCount)
        try c.encode(fileMaxAgeDays, forKey: .fileMaxAgeDays)
    }
}
