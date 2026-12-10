//! タブ数に応じた固定グリッドのレイアウト計算。

/// グリッド内の1タブの配置。
public struct GridCell: Equatable {
    /// 左上から列順に数えたタブの並び順（0始まり）。
    public let tabIndex: Int
    /// 縦方向の占有行数。不足セルと統合した場合はその分を含む。
    public let rowSpan: Int
    public init(tabIndex: Int, rowSpan: Int) {
        self.tabIndex = tabIndex
        self.rowSpan = rowSpan
    }
}

/// タブ数から行数を求める。
/// - 1〜4タブ: 1行
/// - 5〜8タブ: 2行
/// - 9〜12タブ: 3行
/// 13タブ以上は4タブごとに1行を増やす。
public func gridRowCount(count: Int) -> Int {
    if count <= 0 { return 0 }
    return (count + 3) / 4
}

/// タブ数から列数を求める（ceil(タブ数 / 行数)）。
public func gridColumns(count: Int) -> Int {
    if count == 0 { return 0 }
    let rows = gridRowCount(count: count)
    return (count + rows - 1) / rows
}

/// タブ数から列ごとの配置を求める。
/// 固定グリッドを左上から縦方向に埋め、最終列に不足するセルは空白にせず、
/// 直上のタブを縦に伸ばして統合する。
public func gridLayout(count: Int) -> [[GridCell]] {
    if count == 0 { return [] }
    let rows = gridRowCount(count: count)
    let cols = gridColumns(count: count)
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