import CoreGraphics
import Foundation

/// フォルダ常時表示（フォルダの中身を小さく出し続ける窓）の判定
public enum FolderPeekLogic {
    public static let minimumSize = CGSize(width: 140, height: 160)
    public static let defaultSize = CGSize(width: 180, height: 480)
    /// サムネイルの左右の余白
    public static let sideInset: CGFloat = 6
    /// 絵の下の、名前 2 行と余白の高さ
    static let labelHeight: CGFloat = 42

    /// 今、画面に出してよいか。一時履歴モードでフォルダを隠す設定のときは、パネルのタブと同じく隠す（SPEC 10 章）
    public static func shouldShow(wanted: Bool, temporaryMode: Bool, hidesFolders: Bool) -> Bool {
        wanted && !(temporaryMode && hidesFolders)
    }

    /// 出すフォルダ。前に選んだもの、なければスクリーンショットの保存先、それも登録していなければ先頭
    public static func folder(saved: UUID?, screenshotPath: String, in folders: [RegisteredFolder]) -> RegisteredFolder? {
        folders.first { $0.id == saved } ?? folders.first { $0.isAt(screenshotPath) } ?? folders.first
    }

    /// フォルダの並び。設定で決めたタブの順にし、パネルで隠しているフォルダも含める（常時表示だけで見るフォルダがありうるため）
    public static func ordered(_ folders: [RegisteredFolder], tabOrder: [String]) -> [RegisteredFolder] {
        func key(_ f: RegisteredFolder) -> String { "folder:" + f.id.uuidString }
        return TabLayout.ordered(available: folders.map(key), order: tabOrder).compactMap { k in folders.first { key($0) == k } }
    }

    /// ⌃Tab で移る先。端まで来たら反対の端へ回る。ほかにフォルダがなければ nil
    public static func next(after current: UUID?, by delta: Int, in folders: [RegisteredFolder]) -> UUID? {
        guard folders.count > 1 else { return nil }
        guard let i = folders.firstIndex(where: { $0.id == current }) else { return folders[0].id }
        return folders[((i + delta) % folders.count + folders.count) % folders.count].id
    }

    /// ⇧矢印で選択を広げる・縮める。動いた先がもう選ばれていれば、元の項目を外す（パネルと同じ）
    public static func extended(_ selection: Set<Int>, from cursor: Int?, by delta: Int, count: Int) -> (selection: Set<Int>, cursor: Int)? {
        let from = cursor ?? (delta > 0 ? selection.max() : selection.min())
        guard let to = moved(from: from, by: delta, count: count) else { return nil }
        guard let from, from != to else { return (selection.union([to]), to) }
        return (selection.contains(to) ? selection.subtracting([from]) : selection.union([to]), to)
    }

    /// サムネイル 1 つの幅。1 列にして窓の幅に合わせる
    public static func side(width: CGFloat) -> CGFloat { max(60, (width - sideInset * 2).rounded(.down)) }

    public static func itemSize(side: CGFloat) -> CGSize {
        CGSize(width: side, height: (side * 3 / 4).rounded() + labelHeight)
    }

    /// 作るサムネイルの大きさ。窓を広げるたびに作り直さないよう、32 刻みに切り上げる
    public static func thumbnailSide(_ side: CGFloat) -> CGFloat { (side / 32).rounded(.up) * 32 }

    /// 矢印キーで動いた先。まだ選んでいないときは先頭
    public static func moved(from index: Int?, by delta: Int, count: Int) -> Int? {
        guard count > 0 else { return nil }
        guard let index else { return 0 }
        return min(max(index + delta, 0), count - 1)
    }

    /// 前回の枠を、今ある画面に収まる形にする。覚えていないか、どの画面にも重ならないときは、fallback の画面の左上に出す
    public static func frame(saved: CGRect?, visibleFrames: [CGRect], fallback: CGRect) -> CGRect {
        func overlap(_ a: CGRect, _ b: CGRect) -> CGFloat {
            let r = a.intersection(b)
            return r.isNull ? 0 : r.width * r.height
        }
        let screen = saved.flatMap { s in visibleFrames.filter { overlap(s, $0) > 0 }.max { overlap(s, $0) < overlap(s, $1) } }
        let area = screen ?? fallback
        var r = saved ?? CGRect(origin: .zero, size: defaultSize)
        r.size.width = min(max(r.width, minimumSize.width), area.width)
        r.size.height = min(max(r.height, minimumSize.height), area.height)
        if screen == nil { r.origin = CGPoint(x: area.minX + 16, y: area.maxY - r.height - 16) }
        r.origin.x = min(max(r.minX, area.minX), area.maxX - r.width)
        r.origin.y = min(max(r.minY, area.minY), area.maxY - r.height)
        return r
    }
}
