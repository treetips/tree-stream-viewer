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

/// `count`件の重みを合計1へ正規化する。件数の不一致や不正な値では均等な重みを返す。
nonisolated public func normalizedGridWeights(_ weights: [Double], count: Int) -> [Double] {
    if count <= 0 { return [] }
    let equal = Array(repeating: 1.0 / Double(count), count: count)
    guard weights.count == count, !weights.contains(where: { !$0.isFinite || $0 <= 0 }) else { return equal }
    let sum = weights.reduce(0, +)
    guard sum.isFinite, sum > 0 else { return equal }
    return weights.map { $0 / sum }
}

/// 境界の左右の重みを合計を保ったまま移動する。両側が最小重み未満にならないよう丸める。
nonisolated public func adjustedGridWeights(_ weights: [Double], boundary: Int, deltaFraction: Double, minimumFraction: Double) -> [Double] {
    guard weights.indices.contains(boundary), weights.indices.contains(boundary + 1), deltaFraction.isFinite else { return weights }
    var result = normalizedGridWeights(weights, count: weights.count)
    let pair = result[boundary] + result[boundary + 1]
    let minimum = min(max(minimumFraction, 0), pair / 2)
    let left = min(max(result[boundary] + deltaFraction, minimum), pair - minimum)
    result[boundary] = left
    result[boundary + 1] = pair - left
    return result
}

/// 利用可能な長さから間隔を除き、重みの比率で各トラックの長さを求める。
nonisolated public func gridTrackSizes(available: Double, gap: Double, weights: [Double]) -> [Double] {
    guard !weights.isEmpty else { return [] }
    let normalized = normalizedGridWeights(weights, count: weights.count)
    let tracksAvailable = max(available - gap * Double(weights.count - 1), 0)
    return normalized.map { $0 * tracksAvailable }
}
