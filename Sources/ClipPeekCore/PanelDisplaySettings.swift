import Foundation

/// 設定のうち、パネルの一覧・プレビュー・足元の案内に出るもの。
/// パネルを出したまま（固定中など）設定を変えたとき、出し直すかどうかを決めるのに使う（SPEC 4.3）。
/// タブの選択や見え方の切り替えなど、パネル自身の操作で変わる設定は入れない（出し直しが二重になる）
public struct PanelDisplaySettings: Equatable, Sendable {
    private let shiftReturn: ReturnAction
    private let optionReturn: ReturnAction
    private let alwaysPlainText: Bool
    private let autoPaste: Bool
    private let colorSwatches: Bool
    private let bareHexColors: Bool
    private let cssColorNames: Bool
    private let listExcerptLength: Int
    private let sortOrder: HistorySortOrder
    private let separator: AppSettings.Separator
    private let linkPreview: LinkPreviewMode

    public init(_ s: AppSettings) {
        shiftReturn = s.shiftReturn
        optionReturn = s.optionReturn
        alwaysPlainText = s.alwaysPlainText
        autoPaste = s.autoPaste
        colorSwatches = s.colorSwatches
        bareHexColors = s.bareHexColors
        cssColorNames = s.cssColorNames
        listExcerptLength = s.listExcerptLength
        sortOrder = s.sortOrder
        separator = s.separator
        linkPreview = s.linkPreview
    }
}
