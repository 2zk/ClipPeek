import AppKit
import ClipPeekCore

// MARK: - 一覧の行

final class RowCell: NSTableCellView {
    static let id = NSUserInterfaceItemIdentifier("RowCell")
    private let numberLabel = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let subtitle = NSTextField(labelWithString: "")
    private let right = NSTextField(labelWithString: "")
    private let swatch = NSView()
    private var iconSize: NSLayoutConstraint!
    /// サムネイルが後から届いたとき、行が使い回されていないか確かめるため
    private var shownPath: String?

    init() {
        super.init(frame: .zero)
        identifier = RowCell.id
        numberLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        numberLabel.textColor = .secondaryLabelColor
        numberLabel.alignment = .right
        title.lineBreakMode = .byTruncatingTail
        title.font = .systemFont(ofSize: 13)
        subtitle.font = .systemFont(ofSize: 10.5)
        subtitle.textColor = .secondaryLabelColor
        subtitle.lineBreakMode = .byTruncatingMiddle
        right.font = .systemFont(ofSize: 10.5)
        right.textColor = .secondaryLabelColor
        right.alignment = .right
        right.setContentCompressionResistancePriority(.required, for: .horizontal)
        icon.imageScaling = .scaleProportionallyUpOrDown
        swatch.wantsLayer = true
        swatch.layer?.cornerRadius = 3
        swatch.layer?.borderWidth = 0.5
        swatch.layer?.borderColor = NSColor.separatorColor.cgColor

        let texts = NSStackView(views: [title, subtitle])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 0
        for v in [numberLabel, icon, texts, right, swatch] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        iconSize = icon.widthAnchor.constraint(equalToConstant: 22)
        NSLayoutConstraint.activate([
            numberLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            numberLabel.widthAnchor.constraint(equalToConstant: 16),
            numberLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.leadingAnchor.constraint(equalTo: numberLabel.trailingAnchor, constant: 6),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconSize,
            icon.heightAnchor.constraint(equalTo: icon.widthAnchor),
            texts.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            texts.centerYAnchor.constraint(equalTo: centerYAnchor),
            texts.trailingAnchor.constraint(lessThanOrEqualTo: swatch.leadingAnchor, constant: -6),
            swatch.widthAnchor.constraint(equalToConstant: 14),
            swatch.heightAnchor.constraint(equalToConstant: 14),
            swatch.centerYAnchor.constraint(equalTo: centerYAnchor),
            swatch.trailingAnchor.constraint(equalTo: right.leadingAnchor, constant: -6),
            right.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            right.centerYAnchor.constraint(equalTo: centerYAnchor),
            right.widthAnchor.constraint(lessThanOrEqualToConstant: 140),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    /// 文字の大きさ（SPEC 11.1）
    private func applyTextSize(_ size: PanelTextSize) {
        title.font = .systemFont(ofSize: size.titleSize)
        subtitle.font = .systemFont(ofSize: size.detailSize)
        right.font = .systemFont(ofSize: size.detailSize)
        numberLabel.font = .monospacedDigitSystemFont(ofSize: size.detailSize + 0.5, weight: .medium)
    }

    func configure(_ row: PanelRow, number: Int?, disabled: Bool, excerptLimit: Int) {
        applyTextSize(AppModel.shared.settings.panelTextSize)
        numberLabel.stringValue = number.map { $0 == 10 ? "0" : String($0) } ?? ""
        swatch.isHidden = true
        subtitle.isHidden = true
        alphaValue = disabled ? 0.35 : 1
        shownPath = nil
        toolTip = nil
        title.lineBreakMode = .byTruncatingTail
        defer {
            // 読み上げでも、ピン留め・付けた名前・選べないことが分かるように
            var label = accessibilityLabel() ?? ""
            if case .item(let item) = row {
                if let name = item.name { label = L("\(name)、", "\(name), ") + label }
                if item.pinned { label = L("ピン留め、", "Pinned, ") + label }
            }
            if disabled { label += L("、選べません", ", unavailable") }
            setAccessibilityLabel(label)
        }
        let model = AppModel.shared
        switch row {
        case .file(let f):
            let path = f.url.path
            shownPath = path
            let thumb = f.hasThumbnail
            iconSize.constant = thumb ? 48 : 22
            icon.image = NSWorkspace.shared.icon(forFile: path)
            if thumb, let t = FolderService.shared.thumbnail(f.url, size: 48, modified: f.modified, ready: { [weak self] img in
                if self?.shownPath == path { self?.icon.image = img }
            }) {
                icon.image = t
            }
            // 長い名前は真ん中を省略し、番号や拡張子の付く末尾を残す
            title.lineBreakMode = .byTruncatingMiddle
            title.stringValue = f.name
            let size = f.sizeText
            // サブフォルダの中のファイルは、フォルダ名を添える（SPEC 6.2）
            subtitle.stringValue = f.subfolder.map { "📁 \($0)　\(size)" } ?? size
            subtitle.isHidden = false
            right.stringValue = Formatters.ago(f.added, short: true)
            // 正確な日時とフルパスは、ポインタを乗せたときに出す（SPEC 5.2）
            toolTip = L("\(path)\n追加 \(Self.exactDate(f.added))", "\(path)\nAdded \(Self.exactDate(f.added))")
            setAccessibilityLabel(f.accessibilityText)
        case .snippet(let f, let s):
            iconSize.constant = 18
            icon.image = NSImage(systemSymbolName: "text.quote", accessibilityDescription: L("スニペット", "Snippet"))
            title.stringValue = s.title
            // 画像や書式付きのスニペットは、そのことを添える
            let marks = (s.imagePNG != nil ? "🖼 " : "") + (s.rtf != nil ? "Aa " : "")
            subtitle.stringValue = marks + (s.body.isEmpty && s.imagePNG != nil ? L("画像", "Image") : TextClassifier.excerpt(s.body, limit: excerptLimit))
            subtitle.isHidden = false
            right.stringValue = f.title
            setAccessibilityLabel(L("スニペット、\(f.title)、\(s.title)", "Snippet, \(f.title), \(s.title)"))
        case .snippetFolder(let f):
            let count = PanelController.snippetCount(f.enabledSnippets.count)
            iconSize.constant = 18
            icon.image = NSImage(systemSymbolName: "folder", accessibilityDescription: L("フォルダ", "Folder"))
            title.stringValue = f.title
            // 中に入れることを、メニューのサブメニューと同じ向きの印で示す
            right.stringValue = count + "　›"
            setAccessibilityLabel(L("フォルダ、\(f.title)、\(count)", "Folder, \(f.title), \(count)"))
        case .item(let item):
            let when = Formatters.ago(item.createdAt, short: true)
            right.stringValue = [item.displaySourceName, when].compactMap { $0 }.joined(separator: " · ")
            // 正確な日時（と、ファイルならフルパス）は、ポインタを乗せたときに出す（SPEC 5.2）
            var tip = [L("コピー \(Self.exactDate(item.createdAt))", "Copied \(Self.exactDate(item.createdAt))")]
            if let files = item.files, !files.isEmpty {
                tip.insert(contentsOf: files.prefix(20).map(\.effectivePath) + (files.count > 20 ? [L("ほか \(files.count - 20) 個", "and \(files.count - 20) more")] : []), at: 0)
            }
            toolTip = tip.joined(separator: "\n")
            iconSize.constant = 22
            icon.image = appIcon(item.sourceBundleID)
            switch item.kind {
            case .text:
                let text = item.text ?? ""
                setTitle(item.name ?? TextClassifier.excerpt(text, limit: excerptLimit), pinned: item.pinned)
                switch TextClassifier.classify(text) {
                case .url(let u):
                    // ページ情報を取ってあれば、アイコンにファビコンを出す（SPEC 5.1。ここで新たに取りには行かない）
                    if case .done(let r)? = LinkPreviewService.shared.state(for: u), let fav = r.icon { icon.image = fav }
                    // 名前がなければ URL を題にし、取ってあればページの題を下に出す（SPEC 4.4、5.3）
                    if item.name == nil {
                        setTitle(TextClassifier.displayURL(u), pinned: item.pinned)
                        subtitle.stringValue = item.pageTitle ?? ""
                        subtitle.isHidden = item.pageTitle == nil
                    } else {
                        subtitle.stringValue = TextClassifier.displayURL(u)
                        subtitle.isHidden = false
                    }
                case .color(let c):
                    // 色見本は設定で隠せる（SPEC 11.2）。そのときもコードの文字は出す
                    swatch.isHidden = !AppModel.shared.settings.colorSwatches
                    swatch.layer?.backgroundColor = NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a).cgColor
                case .plain: break
                }
                setAccessibilityLabel(L("テキスト、\(TextClassifier.excerpt(text, limit: 60))、\(item.displaySourceName ?? "")、\(when)", "Text, \(TextClassifier.excerpt(text, limit: 60)), \(item.displaySourceName ?? ""), \(when)"))
            case .image:
                iconSize.constant = 48
                showThumbnail(item, placeholder: NSImage(systemSymbolName: "photo", accessibilityDescription: nil))
                let bytes = ByteCountFormatter.string(fromByteCount: Int64(item.imageBytes ?? 0), countStyle: .file)
                setTitle(item.name ?? "\(item.imageWidth ?? 0)×\(item.imageHeight ?? 0)", pinned: item.pinned)
                subtitle.stringValue = bytes
                subtitle.isHidden = false
                // 画像の中の文字が読めていれば、それも読み上げる（SPEC 13.2）
                let words = (item.ocrText ?? "").isEmpty ? "" : L("、文字「\(TextClassifier.excerpt(item.ocrText ?? "", limit: 60))」", ", text “\(TextClassifier.excerpt(item.ocrText ?? "", limit: 60))”")
                setAccessibilityLabel(L("画像、\(item.imageWidth ?? 0)×\(item.imageHeight ?? 0) ピクセル\(words)、\(when)", "Image, \(item.imageWidth ?? 0)×\(item.imageHeight ?? 0) pixels\(words), \(when)"))
            case .file:
                let files = item.files ?? []
                FileTracker.shared.follow(item)
                let missing = !files.contains { model.fileExists($0) }
                if item.isAllImageFiles, files.count == 1 {
                    iconSize.constant = 48
                    let fileIcon = FileProbe.shared.icon(files[0].effectivePath)
                    if item.imageBlobID != nil || !missing { showThumbnail(item, placeholder: fileIcon) } else { icon.image = fileIcon }
                } else if item.isAllImageFiles, !missing {
                    // 複数の画像ファイルは、重ねたサムネイルで見せる（SPEC 5.1）。ファイルを読むので裏で作る
                    iconSize.constant = 48
                    let id = item.id.uuidString
                    shownPath = id
                    icon.image = model.thumbnailAsync(for: item, size: 48) { [weak self] img in
                        if self?.shownPath == id { self?.icon.image = img }
                    } ?? NSImage(systemSymbolName: "photo.on.rectangle", accessibilityDescription: nil)
                } else {
                    icon.image = files.count == 1 && !missing ? FileProbe.shared.icon(files[0].effectivePath) : NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
                }
                let name = files.count == 1 ? (files.first?.fileName ?? "") : L("\(files.count) 個のファイル", "\(files.count) files")
                setTitle(item.name ?? name, pinned: item.pinned)
                subtitle.stringValue = missing ? L("見つかりません — ", "Not found — ") + (files.first?.effectivePath ?? "") : abbreviate(files.first?.effectivePath ?? "")
                subtitle.isHidden = false
                setAccessibilityLabel(L("ファイル、\(files.map(\.fileName).joined(separator: "、"))、\(files.first?.effectivePath ?? "")", "File, \(files.map(\.fileName).joined(separator: ", ")), \(files.first?.effectivePath ?? "")"))
            }
        }
    }

    /// 画像のサムネイルを出す。できていなければ placeholder を出しておき、裏で作れたら差し替える
    /// （行を描くたびにメインスレッドで元の大きさの画像を読んで縮めると、スクロールが止まるため）
    private func showThumbnail(_ item: ClipItem, placeholder: NSImage?) {
        let id = item.id.uuidString
        shownPath = id
        icon.image = AppModel.shared.thumbnailAsync(for: item, size: 48) { [weak self] img in
            if self?.shownPath == id { self?.icon.image = img }
        } ?? placeholder
    }

    private func setTitle(_ text: String, pinned: Bool) {
        Self.setTitle(title, text, pinned: pinned)
    }

    /// 題を出す。ピン留めは絵文字ではなく SF Symbols の記号を前に付ける（文字の大きさに合わせて描かれ、明暗どちらでも見える）
    static func setTitle(_ field: NSTextField, _ text: String, pinned: Bool) {
        let font = field.font ?? .systemFont(ofSize: 13)
        guard pinned, let pin = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: L("ピン留め", "Pinned"))?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: font.pointSize - 2, weight: .semibold)
                .applying(NSImage.SymbolConfiguration(paletteColors: [.systemOrange]))) else {
            field.stringValue = text
            return
        }
        let mark = NSTextAttachment()
        mark.image = pin
        // 記号を文字の高さの真ん中にそろえる
        mark.bounds = NSRect(x: 0, y: (font.capHeight - pin.size.height) / 2, width: pin.size.width, height: pin.size.height)
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = field.lineBreakMode
        para.alignment = field.alignment
        let s = NSMutableAttributedString(attachment: mark)
        s.append(NSAttributedString(string: " " + text))
        s.addAttributes([.font: font, .foregroundColor: field.textColor ?? .labelColor, .paragraphStyle: para], range: NSRange(location: 0, length: s.length))
        field.attributedStringValue = s
    }

    private static let exactFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Lang.locale
        f.dateFormat = "yyyy/MM/dd (E) HH:mm:ss"
        return f
    }()

    static func exactDate(_ d: Date) -> String { exactFormatter.string(from: d) }

    private func abbreviate(_ path: String) -> String {
        (path as NSString).abbreviatingWithTildeInPath
    }

    private static var iconCache: [String: NSImage] = [:]

    private func appIcon(_ bundleID: String?) -> NSImage? {
        guard let bundleID else { return NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: nil) }
        if let i = RowCell.iconCache[bundleID] { return i }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let i = NSWorkspace.shared.icon(forFile: url.path)
        RowCell.iconCache[bundleID] = i
        return i
    }
}
