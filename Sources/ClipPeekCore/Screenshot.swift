import CoreGraphics
import Foundation

/// スクリーンショットの設定（SPEC 11.4）
public struct ScreenshotSettings: Codable, Equatable, Sendable {
    public enum Format: String, Codable, CaseIterable, Sendable {
        case png = "PNG"
        case jpeg = "JPEG"

        public var fileExtension: String { self == .png ? "png" : "jpg" }
    }

    /// 撮影後の動き
    public enum AfterCapture: String, Codable, CaseIterable, Sendable {
        case thumbnail = "サムネイルを出す"
        case editor = "注釈エディタを開く"
        case nothing = "何もしない"
    }

    /// コピー・保存する画像の大きさ（Retina）
    public enum Resolution: String, Codable, CaseIterable, Sendable {
        case native = "2 倍のまま"
        case points = "見た目の大きさに縮める"
    }

    public static let defaultFolder = "~/Pictures/ClipPeek"
    public static let defaultFileNameFormat = "Screenshot {{date}} {{time}}"

    /// 保存先フォルダ。`~` を含んでよい。
    public var folder = ScreenshotSettings.defaultFolder
    public var format: Format = .png
    public var fileNameFormat = ScreenshotSettings.defaultFileNameFormat
    public var copyToClipboard = true
    public var saveToFolder = true
    public var addToHistory = true
    public var afterCapture: AfterCapture = .thumbnail
    /// サムネイルが消えるまでの秒数
    public var thumbnailSeconds: Double = 5
    public var shutterSound = true
    /// 撮影したときに画面を光らせる
    public var flashScreen = false
    public var resolution: Resolution = .native
    /// ウィンドウを撮るときに影を付ける（既定はなし。⌥ を押しながらクリックすると逆にする）
    public var windowShadow = false
    /// 数秒後に撮るときの秒数
    public var delaySeconds = 3
    /// 範囲を選んだ後、Return で撮る（それまで矢印キーで微調整できる）
    public var confirmSelection = false
    /// 文字読み取りの優先言語と改行の扱い（SPEC 8.4）
    public var ocrLanguage: OCRLanguage = .auto
    public var ocrLineBreaks: OCRLineBreaks = .keep
    /// 画面の色を取るときの形式（SPEC 8.5）
    public var colorPickFormat: ColorFormat = .hex

    public static let delayChoices = [3, 5, 10]

    public init() {}

    public var folderPath: String { (folder as NSString).expandingTildeInPath }

    // 新しい項目を足しても古い保存データを読めるように、足りない項目は既定値にする
    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        folder = c.value(.folder, or: folder)
        format = c.value(.format, or: format)
        fileNameFormat = c.value(.fileNameFormat, or: fileNameFormat)
        copyToClipboard = c.value(.copyToClipboard, or: copyToClipboard)
        saveToFolder = c.value(.saveToFolder, or: saveToFolder)
        addToHistory = c.value(.addToHistory, or: addToHistory)
        afterCapture = c.value(.afterCapture, or: afterCapture)
        thumbnailSeconds = c.value(.thumbnailSeconds, or: thumbnailSeconds)
        shutterSound = c.value(.shutterSound, or: shutterSound)
        flashScreen = c.value(.flashScreen, or: flashScreen)
        resolution = c.value(.resolution, or: resolution)
        windowShadow = c.value(.windowShadow, or: windowShadow)
        delaySeconds = c.value(.delaySeconds, or: delaySeconds)
        confirmSelection = c.value(.confirmSelection, or: confirmSelection)
        ocrLanguage = c.value(.ocrLanguage, or: ocrLanguage)
        ocrLineBreaks = c.value(.ocrLineBreaks, or: ocrLineBreaks)
        colorPickFormat = c.value(.colorPickFormat, or: colorPickFormat)
        if !Self.delayChoices.contains(delaySeconds) { delaySeconds = 3 }
    }
}

/// 保存するファイルの名前（SPEC 8.3）
public enum ScreenshotNaming {
    /// 書式の `{{date}}` `{{time}}` `{{seq}}` `{{app}}` を埋める。拡張子は付けない。
    public static func baseName(format: String, date: Date, sequence: Int, appName: String?, timeZone: TimeZone = .current) -> String {
        func fmt(_ pattern: String) -> String {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = timeZone
            f.dateFormat = pattern
            return f.string(from: date)
        }
        var s = format.isEmpty ? ScreenshotSettings.defaultFileNameFormat : format
        s = s.replacingOccurrences(of: "{{date}}", with: fmt("yyyy-MM-dd"))
        s = s.replacingOccurrences(of: "{{time}}", with: fmt("HH.mm.ss"))
        s = s.replacingOccurrences(of: "{{seq}}", with: String(format: "%03d", sequence))
        s = s.replacingOccurrences(of: "{{app}}", with: appName ?? "")
        return sanitize(s)
    }

    /// ファイル名に使えない文字を置き換え、前後の空白と先頭の「.」を取り除く
    public static func sanitize(_ name: String) -> String {
        var s = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: ".")
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasPrefix(".") { s.removeFirst() }
        return s.isEmpty ? "Screenshot" : s
    }

    /// ファイル名に使える長さ（255 バイト）に収まるよう、番号や拡張子の分を残して末尾を切る
    public static func shortened(_ name: String, maxBytes: Int = 200) -> String {
        var s = name
        while s.utf8.count > maxBytes { s.removeLast() }
        return s
    }

    /// 同じ名前のファイルがあるときは、上書きせずに末尾へ番号を付ける（「名前 2.png」）
    public static func uniqueFileName(base: String, ext: String, exists: (String) -> Bool) -> String {
        let first = "\(base).\(ext)"
        if !exists(first) { return first }
        var n = 2
        while exists("\(base) \(n).\(ext)") { n += 1 }
        return "\(base) \(n).\(ext)"
    }
}

/// 範囲選択の計算（SPEC 8.1）
public enum SelectionGeometry {
    /// ドラッグの始点と終点から、画面の内側に収めた長方形を作る（座標は左下が原点のポイント）
    public static func rect(from a: CGPoint, to b: CGPoint, bounds: CGRect) -> CGRect {
        let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        return r.intersection(bounds).isNull ? .zero : r.intersection(bounds)
    }

    /// 選んだ範囲（左下原点のポイント）を、画像の px の範囲（左上原点）に直す
    public static func pixelRect(for selection: CGRect, viewHeight: CGFloat, scale: CGFloat, imageSize: CGSize) -> CGRect {
        let x = (selection.minX * scale).rounded()
        let y = ((viewHeight - selection.maxY) * scale).rounded()
        let maxX = (selection.maxX * scale).rounded()
        let maxY = ((viewHeight - selection.minY) * scale).rounded()
        let r = CGRect(x: x, y: y, width: maxX - x, height: maxY - y)
        return r.intersection(CGRect(origin: .zero, size: imageSize)).integral
    }

    /// 角に出す大きさの表示。「できあがる画像の px」（実際に切り抜く範囲）と「見た目の大きさ」。
    /// 数字だけを返し、「見た目」などの言葉は表示する側で言語に合わせて付ける
    public static func sizeLabel(pixelSize: CGSize, scale: CGFloat) -> (pixels: String, points: String?) {
        let pixels = "\(Int(pixelSize.width)) × \(Int(pixelSize.height))"
        guard scale != 1, scale > 0 else { return (pixels, nil) }
        let w = Int((pixelSize.width / scale).rounded()), h = Int((pixelSize.height / scale).rounded())
        return (pixels, "\(w) × \(h)")
    }

    /// 矢印キーの微調整（SPEC 8.1）を当てる。move で位置を、grow で大きさを変える（左上の角は動かさない）。
    /// 画面の内側に収め、幅と高さは step（1px）より小さくしない
    public static func adjusted(_ r: CGRect, move: CGVector, grow: CGSize, bounds: CGRect, step: CGFloat) -> CGRect {
        guard r.width > 0, r.height > 0 else { return r }
        let w = min(bounds.width, max(step, r.width + grow.width))
        let h = min(bounds.height, max(step, r.height + grow.height))
        // 左上（左下原点では minX と maxY）を固定して大きさを変える
        var out = CGRect(x: r.minX + move.dx, y: r.maxY - h + move.dy, width: w, height: h)
        out.origin.x = min(max(bounds.minX, out.minX), bounds.maxX - w)
        out.origin.y = min(max(bounds.minY, out.minY), bounds.maxY - h)
        return out
    }

    /// 拡大鏡に映す、画像の px の範囲（左上原点）。center を中心に、一辺 2*radius+1 px。画像の端では内側にずらす
    public static func magnifierSource(center: CGPoint, radius: Int, imageSize: CGSize) -> CGRect {
        let side = CGFloat(radius * 2 + 1)
        var x = (center.x.rounded(.down)) - CGFloat(radius)
        var y = (center.y.rounded(.down)) - CGFloat(radius)
        x = min(max(0, x), max(0, imageSize.width - side))
        y = min(max(0, y), max(0, imageSize.height - side))
        return CGRect(x: x, y: y, width: min(side, imageSize.width), height: min(side, imageSize.height))
    }

    /// ウィンドウの位置（左上原点の全体座標。ScreenCaptureKit・CGWindowList の形）を、左下原点の画面座標に直す
    public static func cocoaRect(fromGlobal r: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }

    /// 切り抜いて画像にできる範囲か（どちらの辺も 1px 以上）
    public static func isCroppable(_ pixelRect: CGRect) -> Bool {
        pixelRect.width >= 1 && pixelRect.height >= 1
    }

    /// 小さすぎる範囲は撮らない（クリックだけで撮ってしまわないように）
    public static func isUsable(_ selection: CGRect) -> Bool {
        selection.width >= 3 && selection.height >= 3
    }
}

/// 前回の範囲（SPEC 8.1「前回の範囲で撮り直す」）。ディスプレイと、その画面の中の範囲（左下原点のポイント）
public struct LastRegion: Codable, Equatable, Sendable {
    public var displayID: UInt32
    public var screenFrame: CGRect
    public var rect: CGRect

    public init(displayID: UInt32, screenFrame: CGRect, rect: CGRect) {
        self.displayID = displayID
        self.screenFrame = screenFrame
        self.rect = rect
    }

    /// ディスプレイの構成が同じなら、そのまま撮り直せる
    public func matches(displayID id: UInt32, screenFrame frame: CGRect) -> Bool {
        id == displayID && frame == screenFrame
    }
}

/// 画像の大きさの倍率（SPEC 8.3「見た目の大きさでコピー」）。dpi 144 なら 2
public enum ImageScale {
    public static func scale(dpi: Double?) -> Double {
        guard let dpi, dpi.isFinite, dpi > 72 else { return 1 }
        return (dpi / 72 * 4).rounded() / 4
    }
}
