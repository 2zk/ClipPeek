import Foundation

/// パネルに出すタブの並びと表示・非表示（SPEC 11.3）
public enum TabLayout {
    /// 標準のタブのキー。既定の並び（テキスト、スニペット、画像、ファイル）の順。フォルダタブは "folder:<UUID>"
    public static let builtinKeys = ["text", "snippets", "image", "file"]

    private static let folderPrefix = "folder:"
    /// フォルダタブのキー（設定に保存する形なので、変えない）
    public static func folderKey(_ id: UUID) -> String { folderPrefix + id.uuidString }
    /// フォルダタブのキーから、フォルダの id を取り出す。フォルダタブのキーでなければ nil
    public static func folderID(_ key: String) -> UUID? {
        key.hasPrefix(folderPrefix) ? UUID(uuidString: String(key.dropFirst(folderPrefix.count))) : nil
    }

    /// 設定画面に出す並び（非表示のタブも含む）。
    /// 設定で決めた順を先に、まだ順を決めていないタブ（新しく登録したフォルダなど）を後ろに足す。
    public static func ordered(available: [String], order: [String]) -> [String] {
        var result: [String] = []
        for k in order where available.contains(k) && !result.contains(k) { result.append(k) }
        for k in available where !result.contains(k) { result.append(k) }
        return result
    }

    /// パネルに出すタブ。すべて非表示にしたときは、先頭のタブだけを出す
    public static func visible(available: [String], order: [String], hidden: Set<String>) -> [String] {
        let all = ordered(available: available, order: order)
        let shown = all.filter { !hidden.contains($0) }
        if shown.isEmpty, let first = all.first { return [first] }
        return shown
    }

    /// 並べ替え。i 番目のタブを delta だけ動かした並びを返す
    public static func move(_ keys: [String], index i: Int, by delta: Int) -> [String] {
        let j = i + delta
        guard keys.indices.contains(i), keys.indices.contains(j) else { return keys }
        var k = keys
        k.swapAt(i, j)
        return k
    }
}

/// パネル上部のタブを、幅に合わせて行に分ける（SPEC 5.1）。タブは番号で扱い、幅は呼び出し側が測る
public enum TabBarLayout {
    /// 続いている番号を、標準のタブとフォルダのタブが切り替わるところで分ける
    private static func runs(_ indices: [Int], isFolder: [Bool]) -> [[Int]] {
        var result: [[Int]] = []
        for i in indices {
            if let last = result.last?.last, isFolder[last] == isFolder[i] {
                result[result.count - 1].append(i)
            } else {
                result.append([i])
            }
        }
        return result
    }

    /// 前から順に、入るだけ同じ行に詰める。行ごとに、まとまり（同じ種類が続くタブの番号）の並びを返す
    /// - Parameters:
    ///   - groupSpacing: まとまりの間
    ///   - measure: まとまり 1 つの幅
    public static func rows(isFolder: [Bool], width: CGFloat, groupSpacing: CGFloat, measure: ([Int]) -> CGFloat) -> [[[Int]]] {
        // 幅が決まる前は 1 行にしておく（1 つずつの行にして、パネルの高さを一時的に押し上げないように）
        guard width > 0 else { return isFolder.isEmpty ? [] : [runs(Array(isFolder.indices), isFolder: isFolder)] }
        func rowWidth(_ indices: [Int]) -> CGFloat {
            let rs = runs(indices, isFolder: isFolder)
            return rs.reduce(0) { $0 + measure($1) } + CGFloat(max(rs.count - 1, 0)) * groupSpacing
        }
        var result: [[[Int]]] = []
        var current: [Int] = []
        for i in isFolder.indices {
            if !current.isEmpty, rowWidth(current + [i]) > width {
                result.append(runs(current, isFolder: isFolder))
                current = []
            }
            current.append(i)
        }
        if !current.isEmpty { result.append(runs(current, isFolder: isFolder)) }
        return result
    }
}

/// 一覧の行に振る番号（1〜9、0 のキーで選ぶ。SPEC 5.1）
public enum RowNumbering {
    /// ピン留めには振らず、それ以外の行に上から 1〜10 を振る（10 は 0 のキーで選ぶ）
    public static func numbers(pinned: [Bool]) -> [Int?] {
        var n = 0
        return pinned.map { isPinned in
            if isPinned { return nil }
            n += 1
            return n <= 10 ? n : nil
        }
    }
}

/// パネルで行った「取り消せる操作」の順番（SPEC 5.9）。
/// 履歴の削除とフォルダタブのゴミ箱はそれぞれ別に取り消しの記録を持つので、
/// どちらを後に行ったかだけをここに残し、⌘Z で新しいものから 1 つずつ戻す。
public struct UndoJournal: Sendable {
    public enum Kind: String, Sendable {
        case historyDelete
        case fileTrash
    }

    /// 履歴の削除（10 回・10 分）とゴミ箱（20 回）の記録より十分大きくし、期限切れで残った記録に押し出されないようにする
    public static let limit = 200
    public private(set) var entries: [Kind] = []
    /// 記録した順の通し番号（上限で古いものを捨てても、新しさを比べられるように）
    private var serials: [Int] = []
    public private(set) var recorded = 0

    public init() {}

    public mutating func record(_ kind: Kind) {
        recorded += 1
        entries.append(kind)
        serials.append(recorded)
        if entries.count > UndoJournal.limit {
            entries.removeFirst(entries.count - UndoJournal.limit)
            serials.removeFirst(serials.count - UndoJournal.limit)
        }
    }

    /// まだ取り消していない、いちばん新しい操作の通し番号
    public var newestSerial: Int? { serials.last }

    /// その種類のうち、いちばん新しい記録を 1 つ捨てる（フォルダ常時表示で、ゴミ箱だけを取り消したとき）。
    /// 残すと、パネルの ⌘Z が、後で消した履歴より先に古いゴミ箱を戻してしまう
    public mutating func removeNewest(_ kind: Kind) {
        guard let i = entries.lastIndex(of: kind) else { return }
        entries.remove(at: i)
        serials.remove(at: i)
    }

    /// 次に取り消す操作を取り出す。期限切れなどで、もう取り消せない操作は読み飛ばして捨てる
    public mutating func popNext(canUndo: (Kind) -> Bool) -> Kind? {
        while let last = entries.popLast() {
            serials.removeLast()
            if canUndo(last) { return last }
        }
        return nil
    }
}

/// Quick Look の窓を、パネルに重ならない場所に置く（SPEC 6.4）
public enum QuickLookPlacement {
    /// パネルとの間をあける幅
    public static let gap: CGFloat = 12
    /// これより狭い所には置かない（縮めすぎると見えないため）
    public static let minimumSide: CGFloat = 240

    /// size の窓を panel の横に、入らなければ上下に置いた枠。いちばん大きく見える（縮めずに済む）場所を選び、
    /// 同じ大きさで置けるなら右・左・下・上の順にする。入りきらないときは縦横の比を保って縮める。どこにも置けないときは nil
    public static func frame(for size: CGSize, beside panel: CGRect, in visible: CGRect) -> CGRect? {
        guard size.width > 0, size.height > 0 else { return nil }
        let left = CGRect(x: visible.minX, y: visible.minY, width: panel.minX - gap - visible.minX, height: visible.height)
        let right = CGRect(x: panel.maxX + gap, y: visible.minY, width: visible.maxX - panel.maxX - gap, height: visible.height)
        let below = CGRect(x: visible.minX, y: visible.minY, width: visible.width, height: panel.minY - gap - visible.minY)
        let above = CGRect(x: visible.minX, y: panel.maxY + gap, width: visible.width, height: visible.maxY - panel.maxY - gap)

        // 縮めずに済むか、縮めても一番大きく見える場所を選ぶ。同じなら右・左・下・上の順
        var best: (rect: CGRect, scale: CGFloat)?
        enum Side { case right, left, below, above }
        for (area, side) in [(right, Side.right), (left, .left), (below, .below), (above, .above)] {
            guard area.width >= minimumSide, area.height >= minimumSide else { continue }
            let scale = min(1, area.width / size.width, area.height / size.height)
            let w = (size.width * scale).rounded(.down), h = (size.height * scale).rounded(.down)
            guard w >= minimumSide || h >= minimumSide else { continue }
            let x: CGFloat, y: CGFloat
            switch side {
            case .right, .left:
                x = side == .right ? area.minX : area.maxX - w
                y = clamp(panel.midY - h / 2, area.minY, area.maxY - h)
            case .below, .above:
                x = clamp(panel.midX - w / 2, area.minX, area.maxX - w)
                y = side == .below ? area.maxY - h : area.minY
            }
            let r = CGRect(x: x, y: y, width: w, height: h)
            if best == nil || scale > best!.scale + 0.001 { best = (r, scale) }
        }
        return best?.rect
    }

    private static func clamp(_ v: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> CGFloat { max(lo, min(v, hi)) }
}
