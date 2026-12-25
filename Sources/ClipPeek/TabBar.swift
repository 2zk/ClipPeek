import AppKit
import ClipPeekCore

/// パネル上部のタブ。横に入りきらないタブは次の行に折り返す（タブが増えてもパネルの幅を広げない）。
/// 見た目は macOS の切り替えボタン（NSSegmentedControl）のまま、選択は全体で 1 つにまとめる。
/// 標準のタブとフォルダのタブは、種類が切り替わるところで別の切り替えボタンに分けて間を空け、
/// フォルダのタブには小さなフォルダのアイコンを付けて見分けやすくする
final class TabBar: NSView {
    struct Item: Equatable {
        var title: String
        var toolTip: String?
        /// 登録フォルダのタブ
        var isFolder = false
    }

    var items: [Item] = [] {
        didSet {
            guard items != oldValue else { return }
            widthCache = [:]
            builtWidth = -1
            needsLayout = true
        }
    }

    /// 選んでいるタブの番号。-1 はどれも選ばない（すべてのタブから探しているとき）
    var selectedIndex = -1 {
        didSet { applySelection() }
    }

    /// 利用者がタブを押したとき
    var onSelect: ((Int) -> Void)?

    /// 1 行の高さ
    static let rowHeight: CGFloat = NSSegmentedControl(labels: ["A"], trackingMode: .selectOne, target: nil, action: nil).fittingSize.height
    private let rowSpacing: CGFloat = 4
    /// 標準のタブとフォルダのタブの間
    private let groupSpacing: CGFloat = 10

    private static let folderIcon: NSImage? = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)?
        .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 11, weight: .regular))

    /// 行ごとの、まとまり（同じ種類が続くタブの番号）の並び
    private var layoutRows: [[[Int]]] = []
    /// まとまりごとの切り替えボタンと、その先頭のタブの番号、何行目か
    private var controls: [NSSegmentedControl] = []
    private var controlStarts: [Int] = []
    private var controlRows: [Int] = []
    /// いまの行の分け方を決めたときの幅（-1 は作り直しが要る）
    private var builtWidth: CGFloat = -1
    private var widthCache: [[Int]: CGFloat] = [:]

    override var isFlipped: Bool { true }

    override var intrinsicContentSize: NSSize {
        // 幅は求めない（パネルの幅に合わせて折り返す）。高さは行の数で決まる
        let n = CGFloat(max(layoutRows.count, 1))
        return NSSize(width: NSView.noIntrinsicMetric, height: n * Self.rowHeight + (n - 1) * rowSpacing)
    }

    override func layout() {
        super.layout()
        if bounds.width != builtWidth { rebuildRows(width: bounds.width) }
        var x: CGFloat = 0
        var lastRow = -1
        for (control, r) in zip(controls, controlRows) {
            if r != lastRow { x = 0; lastRow = r }
            let y = CGFloat(r) * (Self.rowHeight + rowSpacing)
            let w = max(0, min(control.fittingSize.width, bounds.width - x))
            control.frame = NSRect(x: x, y: y, width: w, height: Self.rowHeight)
            x += w + groupSpacing
        }
    }

    /// まとまり 1 つの幅。幅を変えるたびに測り直さないよう覚えておく
    private func measure(_ run: [Int]) -> CGFloat {
        if let w = widthCache[run] { return w }
        let w = makeControl(tag: 0, indices: run).fittingSize.width
        widthCache[run] = w
        return w
    }

    private func rebuildRows(width: CGFloat) {
        builtWidth = width
        let newRows = TabBarLayout.rows(isFolder: items.map(\.isFolder), width: width, groupSpacing: groupSpacing, measure: measure)
        if newRows != layoutRows || controls.count != newRows.reduce(0, { $0 + $1.count }) {
            controls.forEach { $0.removeFromSuperview() }
            controls = []
            controlStarts = []
            controlRows = []
            for (r, row) in newRows.enumerated() {
                for run in row {
                    let c = makeControl(tag: controls.count, indices: run)
                    controls.append(c)
                    controlStarts.append(run.first ?? 0)
                    controlRows.append(r)
                    addSubview(c)
                }
            }
            if newRows.count != layoutRows.count { invalidateIntrinsicContentSize() }
            layoutRows = newRows
        } else {
            // 分け方は同じ。名前だけ変わったときのために書き直す
            for (c, run) in zip(controls, newRows.flatMap { $0 }) { label(c, indices: run) }
        }
        applySelection()
    }

    private func makeControl(tag: Int, indices: [Int]) -> NSSegmentedControl {
        let c = NSSegmentedControl()
        c.segmentStyle = .automatic
        c.trackingMode = .selectOne
        c.segmentCount = indices.count
        c.tag = tag
        c.target = self
        c.action = #selector(controlClicked(_:))
        c.refusesFirstResponder = true
        let folder = indices.first.map { items[$0].isFolder } ?? false
        c.setAccessibilityLabel(folder ? L("フォルダのタブ", "Folder tabs") : L("タブ", "Tabs"))
        label(c, indices: indices)
        return c
    }

    private func label(_ c: NSSegmentedControl, indices: [Int]) {
        for (k, i) in indices.enumerated() where i < items.count {
            c.setLabel(items[i].title, forSegment: k)
            c.setToolTip(items[i].toolTip, forSegment: k)
            c.setImage(items[i].isFolder ? Self.folderIcon : nil, forSegment: k)
        }
    }

    @objc private func controlClicked(_ sender: NSSegmentedControl) {
        guard controlStarts.indices.contains(sender.tag), sender.selectedSegment >= 0 else { return }
        let index = controlStarts[sender.tag] + sender.selectedSegment
        selectedIndex = index
        onSelect?(index)
    }

    /// 選んでいるタブを含むまとまりだけに印を付け、ほかは何も選ばない
    private func applySelection() {
        for (n, c) in controls.enumerated() where controlStarts.indices.contains(n) {
            let local = selectedIndex - controlStarts[n]
            c.selectedSegment = (0..<c.segmentCount).contains(local) ? local : -1
        }
    }
}
