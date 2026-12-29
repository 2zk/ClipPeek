import AppKit
import ClipPeekCore

// MARK: - グリッド表示（SPEC 6.3）

/// サムネイルの格子。フォルダタブと画像タブでは、選択の元はパネルの表（見えないまま残す）で、ここはその写しを見せる。
/// フォルダ常時表示の小窓（PeekCollectionView）では、ここの選択をそのまま使う。
/// キー入力は検索欄に残したいので、操作中の部品にはならない
class GridCollectionView: NSCollectionView {
    override var acceptsFirstResponder: Bool { false }

    /// クリックして離したときに呼ぶ（ダブルクリックとドラッグでは呼ばない）。
    /// 複数を選んだ中の 1 つをクリックして、それだけを選び直したときは、その番号を渡す
    var onClick: ((Int?) -> Void)?
    /// 今の押下からドラッグが始まった（使う側が、ドラッグが始まった知らせで true にする）
    var dragged = false

    /// 押したときの項目と、押す前の選択。離したときに使い終える
    private var press: (item: Int?, selection: Set<Int>)?

    private func item(at event: NSEvent) -> Int? { indexPathForItem(at: convert(event.locationInWindow, from: nil))?.item }

    override func mouseDown(with event: NSEvent) {
        dragged = false
        press = (item(at: event), Set(selectionIndexPaths.map(\.item)))
        super.mouseDown(with: event)
    }

    /// 選択は離したときに決まる
    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        let press = press
        self.press = nil
        guard !dragged, event.clickCount < 2 else { return }
        // macOS の一覧は選択を変えないので、そのままでは 1 つだけ消すつもりで全部消してしまう
        let narrowed = GridClick.narrowed(pressed: press?.item, released: item(at: event), selectionAtPress: press?.selection ?? [],
                                          hasModifiers: !event.modifierFlags.isDisjoint(with: [.command, .shift, .control, .option]))
        if let narrowed { selectionIndexPaths = [IndexPath(item: narrowed, section: 0)] }
        onClick?(narrowed)
    }
}

final class GridCell: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("GridCell")

    private let thumb = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    /// 名前の 2 行目（フォルダタブだけ）。入りきらないときは、ここの真ん中を省略して拡張子を残す
    private let nameLabel2 = NSTextField(labelWithString: "")
    private var singleLine: NSLayoutConstraint!
    var onDoubleClick: (() -> Void)?
    /// 窓がキーを持っていないときも、最初のクリックやドラッグをそのまま受ける（フォルダ常時表示の小窓だけ）
    var takesFirstClick = false
    private var shownPath: String?

    override func loadView() {
        let v = GridCellView()
        v.cell = self
        v.wantsLayer = true
        v.layer?.cornerRadius = 8
        thumb.imageScaling = .scaleProportionallyUpOrDown
        thumb.unregisterDraggedTypes()
        for l in [nameLabel, nameLabel2] {
            l.font = .systemFont(ofSize: 10.5)
            l.lineBreakMode = .byTruncatingMiddle
            l.alignment = .center
            l.textColor = .labelColor
            l.maximumNumberOfLines = 1
            // 絵が大きくても名前の行は押しつぶさない
            l.setContentCompressionResistancePriority(.defaultHigh, for: .vertical)
            l.setContentHuggingPriority(.defaultHigh, for: .vertical)
        }
        singleLine = nameLabel2.heightAnchor.constraint(equalToConstant: 0)
        thumb.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        thumb.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for s in [thumb, nameLabel, nameLabel2] {
            s.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(s)
        }
        NSLayoutConstraint.activate([
            thumb.topAnchor.constraint(equalTo: v.topAnchor, constant: 6),
            thumb.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 6),
            thumb.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -6),
            thumb.bottomAnchor.constraint(equalTo: nameLabel.topAnchor, constant: -3),
            nameLabel.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 4),
            nameLabel.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -4),
            nameLabel.bottomAnchor.constraint(equalTo: nameLabel2.topAnchor),
            nameLabel2.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            nameLabel2.trailingAnchor.constraint(equalTo: nameLabel.trailingAnchor),
            nameLabel2.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -4),
        ])
        v.setAccessibilityElement(true)
        v.setAccessibilityRole(.cell)
        view = v
    }

    /// thumbnailSide は作るサムネイルの大きさ（nil なら side と同じ）
    func configure(_ f: FolderEntry, side: CGFloat, thumbnailSide: CGFloat? = nil) {
        // サブフォルダの中のファイルは、フォルダ名を薄い色で前に添える（SPEC 6.2）
        let font = nameLabel.font ?? .systemFont(ofSize: 10.5)
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.lineBreakMode = .byTruncatingMiddle
        let name = NSMutableAttributedString()
        if let sub = f.subfolder {
            name.append(NSAttributedString(string: "\(sub)/", attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: para]))
        }
        name.append(NSAttributedString(string: f.name, attributes: [.font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: para]))
        // 1 行目に入るところで分け、残りを 2 行目に置く（12 は左右の余白と、文字の部品の内側の余白）
        let first = min(name.length, max(1, CTTypesetterSuggestClusterBreak(CTTypesetterCreateWithAttributedString(name), 0, Double(side - 12))))
        singleLine.isActive = false
        nameLabel.attributedStringValue = name.attributedSubstring(from: NSRange(location: 0, length: first))
        nameLabel2.attributedStringValue = name.attributedSubstring(from: NSRange(location: first, length: name.length - first))
        view.toolTip = f.searchName
        view.setAccessibilityLabel(f.accessibilityText)
        shownPath = f.url.path
        let path = f.url.path
        let placeholder = NSWorkspace.shared.icon(forFile: path)
        // 文書は、中身の縮小版ではなくファイルのアイコンで見せる（SPEC 6.2）
        thumb.image = !f.hasThumbnail ? placeholder : FolderService.shared.thumbnail(f.url, size: thumbnailSide ?? side, modified: f.modified) { [weak self] img in
            // 読み込みの間に別のファイルの表示に使い回されていたら、絵を置かない
            guard let self, self.shownPath == path else { return }
            self.thumb.image = img
        } ?? placeholder
        updateSelection()
    }

    /// 画像タブの項目（SPEC 5.1）
    func configure(_ item: ClipItem, side: CGFloat) {
        FileTracker.shared.follow(item)
        singleLine.isActive = true
        nameLabel2.stringValue = ""
        if let name = item.name {
            RowCell.setTitle(nameLabel, name, pinned: item.pinned)
        } else if item.kind == .image {
            RowCell.setTitle(nameLabel, "\(item.imageWidth ?? 0)×\(item.imageHeight ?? 0)", pinned: item.pinned)
        } else {
            let files = item.files ?? []
            RowCell.setTitle(nameLabel, files.count == 1 ? files[0].fileName : L("\(files.count) 個の画像", "\(files.count) images"), pinned: item.pinned)
        }
        // 大きな画像を並べても固まらないよう、裏で縮めてから置く
        let id = item.id.uuidString
        shownPath = id
        thumb.image = AppModel.shared.thumbnailAsync(for: item, size: side) { [weak self] img in
            guard let self, self.shownPath == id else { return }
            self.thumb.image = img
        } ?? NSImage(systemSymbolName: "photo", accessibilityDescription: nil)
        view.toolTip = L("コピー \(RowCell.exactDate(item.createdAt))", "Copied \(RowCell.exactDate(item.createdAt))")
        view.setAccessibilityLabel(L("画像、\(nameLabel.stringValue)", "Image, \(nameLabel.stringValue)"))
        updateSelection()
    }

    override var isSelected: Bool {
        didSet { updateSelection() }
    }

    private func updateSelection() {
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        view.layer?.backgroundColor = isSelected ? NSColor.selectedContentBackgroundColor.withAlphaComponent(0.35).cgColor : NSColor.clear.cgColor
        view.layer?.borderWidth = isSelected ? (contrast ? 3 : 2) : 0
        view.layer?.borderColor = NSColor.controlAccentColor.cgColor
        view.setAccessibilitySelected(isSelected)
    }
}

final class GridCellView: NSView {
    weak var cell: GridCell?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { cell?.takesFirstClick ?? false }

    /// 中の絵や文字が最初のクリックを断らないよう、セルで受ける
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit != nil && cell?.takesFirstClick == true ? self : hit
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            cell?.onDoubleClick?()
            return
        }
        super.mouseDown(with: event)
    }
}

/// フォルダを落として登録できるパネルの地（SPEC 6.1）
final class PanelContentView: NSVisualEffectView {
    /// 落とされたフォルダ。登録したら true を返す
    var onDropFolders: (([URL]) -> Bool)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError() }

    /// ドラッグ中は、入ったときに調べた結果を使う（動かすたびにファイルを調べない）
    private var droppable: [URL] = []
    private var checkedDrag: Int?

    /// 一覧の表の上に落とされたときも、フォルダの登録として受ける（表はピン留めの並べ替えのためにドロップを受けるので）
    func validateForwarded(_ info: NSDraggingInfo) -> NSDragOperation {
        if checkedDrag != info.draggingSequenceNumber {
            checkedDrag = info.draggingSequenceNumber
            droppable = info.draggingSource == nil ? folders(in: info) : []
        }
        return droppable.isEmpty ? [] : .link
    }

    func acceptForwarded(_ info: NSDraggingInfo) -> Bool {
        _ = validateForwarded(info)
        checkedDrag = nil
        return performDragOperation(info)
    }

    private func folders(in info: NSDraggingInfo) -> [URL] {
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        let dirs = urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])).map { $0.isDirectory == true && $0.isPackage != true } ?? false }
        // フォルダだけを落としたときに受ける（ファイルが混ざっていたら受けない）
        return dirs.count == urls.count ? dirs : []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        // パネル自身から出したドラッグ（ファイルを渡す操作）は受けない
        droppable = sender.draggingSource == nil ? folders(in: sender) : []
        checkedDrag = sender.draggingSequenceNumber
        return droppable.isEmpty ? [] : .link
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { droppable.isEmpty ? [] : .link }

    override func draggingExited(_ sender: NSDraggingInfo?) { droppable = [] }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let dirs = droppable
        droppable = []
        guard !dirs.isEmpty else { return false }
        return onDropFolders?(dirs) ?? false
    }
}
