//! タブ数と列数に応じたグリッドのレイアウト計算。

/// グリッド内の1タブの配置。
nonisolated public struct GridCell: Equatable {
    /// 左上から列順に数えたタブの並び順（0始まり）。
    public let tabIndex: Int
    /// 縦方向の占有行数。不足セルと統合した場合はその分を含む。
    public let rowSpan: Int
    public init(tabIndex: Int, rowSpan: Int) {
        self.tabIndex = tabIndex
        self.rowSpan = rowSpan
    }
}

/// サブタブの列数の既定値（ワイドディスプレイを想定した5列）。
nonisolated public let defaultSubtabColumns = 5

/// サブタブの列数として許可する範囲。
nonisolated public let subtabColumnRange = 1...10

/// サブタブの列数を許可範囲へ丸める。
nonisolated public func clampedSubtabColumns(_ value: Int) -> Int {
    min(max(value, subtabColumnRange.lowerBound), subtabColumnRange.upperBound)
}

/// タブ数と設定値から行数を求める。
nonisolated public func gridRowCount(count: Int, columns: Int) -> Int {
    if count <= 0 { return 0 }
    let capacity = clampedSubtabColumns(columns)
    return (count + capacity - 1) / capacity
}

/// タブ数と設定値から実際の列数を求める。空の列は作らない。
nonisolated public func gridColumnCount(count: Int, columns: Int) -> Int {
    if count <= 0 { return 0 }
    let rows = gridRowCount(count: count, columns: columns)
    return (count + rows - 1) / rows
}

/// タブ数と設定値から実際の列数を求める。
nonisolated public func gridColumns(count: Int, columns: Int) -> Int {
    gridColumnCount(count: count, columns: columns)
}

/// タブ数と設定値から列ごとの配置を求める。
/// 左の列から縦方向に順序どおり並べ、空いた列が出ないよう行数を決める。
/// 最終列に不足するセルは空白にせず、直上のタブを縦に伸ばして統合する。
nonisolated public func gridLayout(count: Int, columns: Int) -> [[GridCell]] {
    let cols = gridColumnCount(count: count, columns: columns)
    if cols == 0 { return [] }
    let rows = gridRowCount(count: count, columns: columns)
    var result: [[GridCell]] = []
    result.reserveCapacity(cols)
    for col in 0..<cols {
        var column: [GridCell] = []
        for row in 0..<rows {
            let tabIndex = col * rows + row
            if tabIndex >= count { continue }
            let rowSpan = (row + 1 < rows && col * rows + row + 1 >= count) ? rows - row : 1
            column.append(GridCell(tabIndex: tabIndex, rowSpan: rowSpan))
        }
        result.append(column)
    }
    return result
}
