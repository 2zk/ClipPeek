import AppKit
import ClipPeekCore
import ImageIO

// MARK: - 画像のリサイズ・形式変換（SPEC 5.8）

enum ImageConverter {
    /// この Mac で書き出せる形式（WebP などは macOS の版によって書けないことがある）
    static var availableFormats: [ImageOutputFormat] {
        let writable = Set((CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? [])
        return ImageOutputFormat.allCases.filter { writable.contains($0.typeIdentifier) }
    }

    struct Output {
        let data: Data
        let size: CGSize
        let format: ImageOutputFormat
    }

    static func convert(_ data: Data, spec: ResizeSpec, format: ImageOutputFormat, quality: Double) -> Output? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let original = CGSize(width: image.width, height: image.height)
        guard spec.isAcceptable(for: original) else { return nil }
        let target = spec.target(for: original)
        let resized: CGImage
        // JPEG は透明を持てないので、大きさが同じでも白を敷いて描き直す
        if target == original, format != .jpeg {
            resized = image
        } else {
            // 透明を残せる形式では透明を残す。JPEG は白を下に敷く
            guard let ctx = ImageCodec.bitmapContext(width: Int(target.width), height: Int(target.height)) else { return nil }
            ctx.interpolationQuality = .high
            if format == .jpeg {
                ctx.setFillColor(NSColor.white.cgColor)
                ctx.fill(CGRect(origin: .zero, size: target))
            }
            ctx.draw(image, in: CGRect(origin: .zero, size: target))
            guard let r = ctx.makeImage() else { return nil }
            resized = r
        }
        guard let out = ImageCodec.encode(resized, typeIdentifier: format.typeIdentifier, quality: format.hasQuality ? quality : nil) else { return nil }
        return Output(data: out, size: target, format: format)
    }

    /// 貼り付け・コピー用に書く。画像の中身と、変換した形式のファイル（一時フォルダ）を一緒に渡す。
    /// ファイルを受け取るアプリ（チャットやブラウザのアップロード欄など）には、選んだ形式のまま渡る
    @discardableResult
    static func write(_ o: Output, baseName: String, to pb: NSPasteboard) -> URL? {
        let p = NSPasteboardItem()
        let url = temporaryFile(o, baseName: baseName)
        if let url { p.setString(url.absoluteString, forType: .fileURL) }
        ItemWriter.setImage(o.data, fileExtension: o.format.fileExtension, on: p)
        pb.writeObjects([p])
        return url
    }

    private static var temporaryDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("ClipPeek-Converted", isDirectory: true)
    }

    /// 変換した画像の一時ファイルを片付ける（暗号化していない写しを残さないため。起動・終了時、
    /// 一時履歴モードを終えたとき、履歴をすべて消したときに呼ぶ）
    static func removeTemporaryFiles() {
        try? FileManager.default.removeItem(at: temporaryDirectory)
    }

    /// クリップボードに残すためにコピーした一時ファイルと、そのときのクリップボードの changeCount
    private static var onClipboard: (url: URL, change: Int)?

    /// クリップボードに残している間だけ一時ファイルを残す（Finder などにファイルとして貼れるように）。
    /// クリップボードが別のものに変わったら消す（暗号化していない写しを残さないため）
    static func keepWhileOnClipboard(_ url: URL, change: Int) {
        if let old = onClipboard, old.url != url { try? FileManager.default.removeItem(at: old.url) }
        onClipboard = (url, change)
    }

    /// クリップボードが変わった（見張りから呼ぶ）
    static func clipboardChanged(_ change: Int) {
        guard let c = onClipboard, c.change != change else { return }
        try? FileManager.default.removeItem(at: c.url)
        onClipboard = nil
    }

    /// 貼り付けに使った一時ファイルを、少し後で消す（貼り付け先が読み終えるのを待つ）
    static func removeLater(_ url: URL) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { try? FileManager.default.removeItem(at: url) }
    }

    private static func temporaryFile(_ o: Output, baseName: String) -> URL? {
        let dir = temporaryDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // 前に作った一時ファイルのうち、1 日たったものを片付ける
        if let old = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) {
            for f in old {
                let d = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                if Date().timeIntervalSince(d) > 86_400 { try? FileManager.default.removeItem(at: f) }
            }
        }
        let name = ScreenshotNaming.sanitize(baseName)
        let url = dir.appendingPathComponent("\(name) \(Int(o.size.width))x\(Int(o.size.height)).\(o.format.fileExtension)")
        do { try o.data.write(to: url, options: .atomic) } catch { return nil }
        return url
    }
}

/// 「サイズと形式を変える」画面。変換して、貼り付け・コピー・保存する
final class ImageConvertDialog: NSObject, NSTextFieldDelegate {
    enum Action { case paste, copy, save }

    private let original: CGSize
    private let mode = NSPopUpButton()
    private let percent = NSTextField()
    private let widthField = NSTextField()
    private let heightField = NSTextField()
    private let keepRatio = NSButton(checkboxWithTitle: L("縦横比を保つ", "Keep aspect ratio"), target: nil, action: nil)
    private let formatPopup = NSPopUpButton()
    private let quality = NSSlider(value: 0.85, minValue: 0.3, maxValue: 1, target: nil, action: nil)
    private let qualityLabel = NSTextField(labelWithString: "")
    private let resultLabel = NSTextField(labelWithString: "")
    private let formats = ImageConverter.availableFormats

    init(original: CGSize, sourceFormat: ImageOutputFormat?) {
        self.original = original
        super.init()
        mode.addItems(withTitles: [L("倍率", "Scale"), L("幅・高さ（px）", "Width × height (px)")])
        mode.target = self
        mode.action = #selector(changed)
        percent.stringValue = "50"
        widthField.stringValue = "\(Int(original.width))"
        heightField.stringValue = "\(Int(original.height))"
        for f in [percent, widthField, heightField] {
            f.delegate = self
            f.alignment = .right
            f.formatter = Self.integerFormatter
        }
        keepRatio.state = .on
        keepRatio.target = self
        keepRatio.action = #selector(changed)
        formatPopup.addItems(withTitles: formats.map(\.rawValue))
        if let sourceFormat, let i = formats.firstIndex(of: sourceFormat) { formatPopup.selectItem(at: i) }
        formatPopup.target = self
        formatPopup.action = #selector(changed)
        quality.target = self
        quality.action = #selector(changed)
        resultLabel.textColor = .secondaryLabelColor
        resultLabel.font = .systemFont(ofSize: 11)
        changed()
    }

    private static let integerFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .none
        f.minimum = 1
        f.maximum = 100_000
        f.allowsFloats = false
        return f
    }()

    var spec: ResizeSpec {
        if mode.indexOfSelectedItem == 0 { return .scale(Double(max(1, percent.integerValue)) / 100) }
        let w = max(1, widthField.integerValue), h = max(1, heightField.integerValue)
        return keepRatio.state == .on ? .width(w) : .size(width: w, height: h)
    }

    var format: ImageOutputFormat { formats.indices.contains(formatPopup.indexOfSelectedItem) ? formats[formatPopup.indexOfSelectedItem] : .png }
    var qualityValue: Double { quality.doubleValue }

    func controlTextDidChange(_ obj: Notification) {
        // 縦横比を保つときは、幅を変えたら高さを合わせる（高さを変えたら幅を合わせる）
        if keepRatio.state == .on, let f = obj.object as? NSTextField, original.width > 0 {
            if f === widthField {
                heightField.stringValue = "\(Int(ResizeSpec.width(max(1, widthField.integerValue)).target(for: original).height))"
            } else if f === heightField {
                widthField.stringValue = "\(Int(ResizeSpec.height(max(1, heightField.integerValue)).target(for: original).width))"
            }
        }
        changed()
    }

    @objc private func changed() {
        let byScale = mode.indexOfSelectedItem == 0
        percent.isEnabled = byScale
        widthField.isEnabled = !byScale
        heightField.isEnabled = !byScale
        keepRatio.isEnabled = !byScale
        quality.isEnabled = format.hasQuality
        qualityLabel.stringValue = format.hasQuality ? L("画質 \(Int((quality.doubleValue * 100).rounded()))", "Quality \(Int((quality.doubleValue * 100).rounded()))") : L("画質（PNG は劣化しません）", "Quality (PNG is lossless)")
        let t = spec.target(for: original)
        resultLabel.stringValue = spec.isAcceptable(for: original)
            ? "\(Int(original.width)) × \(Int(original.height)) → \(Int(t.width)) × \(Int(t.height)) px"
            : L("大きすぎます（1 辺 \(Int(ResizeSpec.maxDimension)) px まで）", "Too large (up to \(Int(ResizeSpec.maxDimension)) px per side)")
    }

    /// 画面を出し、選んだ操作を返す（キャンセルなら nil）
    func run() -> Action? {
        let a = NSAlert()
        a.messageText = L("サイズと形式を変える", "Change Size and Format")
        a.informativeText = L("変換した画像を貼り付け・コピー・保存します。履歴の画像はそのままです。", "Pastes, copies, or saves the converted image. The image in your history is not changed.")
        func row(_ views: [NSView]) -> NSStackView {
            let r = NSStackView(views: views)
            r.spacing = 6
            return r
        }
        percent.widthAnchor.constraint(equalToConstant: 60).isActive = true
        widthField.widthAnchor.constraint(equalToConstant: 70).isActive = true
        heightField.widthAnchor.constraint(equalToConstant: 70).isActive = true
        quality.widthAnchor.constraint(equalToConstant: 140).isActive = true
        let stack = NSStackView(views: [
            row([NSTextField(labelWithString: L("大きさ", "Size")), mode]),
            row([percent, NSTextField(labelWithString: "%")]),
            row([widthField, NSTextField(labelWithString: "×"), heightField, keepRatio]),
            row([NSTextField(labelWithString: L("形式", "Format")), formatPopup]),
            row([quality, qualityLabel]),
            resultLabel,
        ])
        // macOS の版によっては、WebP などを書き出せない（読み込みはできる）
        let missing = ImageOutputFormat.allCases.filter { !formats.contains($0) }.map(\.rawValue)
        if !missing.isEmpty {
            let note = NSTextField(wrappingLabelWithString: L("\(missing.joined(separator: "、")) は、この macOS では書き出せません。", "\(missing.joined(separator: ", ")) can't be exported on this version of macOS."))
            note.font = .systemFont(ofSize: 11)
            note.textColor = .secondaryLabelColor
            note.preferredMaxLayoutWidth = 340
            stack.addArrangedSubview(note)
        }
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.frame = NSRect(x: 0, y: 0, width: 340, height: stack.fittingSize.height)
        a.accessoryView = stack
        a.addButton(withTitle: L("貼り付け", "Paste"))
        a.addButton(withTitle: L("コピー", "Copy"))
        a.addButton(withTitle: L("保存…", "Save…"))
        a.addButton(withTitle: L("キャンセル", "Cancel"))
        NSApp.activate(ignoringOtherApps: true)
        switch a.runModal() {
        case .alertFirstButtonReturn: return .paste
        case .alertSecondButtonReturn: return .copy
        case .alertThirdButtonReturn: return .save
        default: return nil
        }
    }
}

// MARK: - 画面の色を取る（スポイト。SPEC 8.5）

enum ColorPicker {
    /// macOS 標準のスポイト（ポインタの位置を拡大して出す）で色を取り、設定の形式でコピーする。
    /// コピーした色はテキストタブの履歴に入り、色見本付きで表示される
    static func start() {
        NSColorSampler().show { color in
            let rgba = color?.usingColorSpace(.sRGB).map { RGBA(r: Double($0.redComponent), g: Double($0.greenComponent), b: Double($0.blueComponent)) }
            DispatchQueue.main.async {
                defer { NotificationCenter.default.post(name: .captureSessionEnded, object: nil) }
                guard let rgba else { return }
                let text = AppModel.shared.settings.screenshot.colorPickFormat.string(rgba)
                AppModel.shared.copyAndRecord(text, source: ClipItem.colorPickerSourceName)
                HUD.shared.show(L("\(text) をコピーしました", "Copied \(text)"), duration: 1.5)
            }
        }
    }
}
