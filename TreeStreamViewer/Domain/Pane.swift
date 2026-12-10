// ペインの識別子とタブ操作の純粋ロジック。

import Foundation
import UniformTypeIdentifiers
import CoreTransferable

/// ペインの安定した識別子。
public struct PaneId: Hashable, Comparable, Codable, Transferable {
    public static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .text)
    }
    public let rawValue: UInt64
    public init(_ rawValue: UInt64) { self.rawValue = rawValue }
    public static func < (lhs: PaneId, rhs: PaneId) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// タブ（ペイン）の最大数。自動タイリングは最大3行・1行4タブを想定する。
public let maxPanes = 12

/// 現在のインデックスから前後のタブのインデックスを求める。端では循環する。
public func adjacentIndex(current: Int?, count: Int, forward: Bool) -> Int? {
    if count == 0 { return nil }
    switch current {
    case let .some(index) where forward:
        return (index + 1) % count
    case let .some(index):
        return (index + count - 1) % count
    case .none:
        return forward ? 0 : count - 1
    }
}

/// Cmd+数字で選ばれるタブの種類。
public enum TabPositionTarget: Equatable {
    case pinned(Int)
    case group
    case subtab(Int)
}

/// Cmd+数字の位置（1始まり）を、ピン留め数とサブタブ数から対象へ変換する。
public func tabPositionTarget(position: Int, pinnedCount: Int, subtabCount: Int) -> TabPositionTarget? {
    if position == 0 { return nil }
    if position <= pinnedCount { return .pinned(position - 1) }
    if position == pinnedCount + 1 {
        return subtabCount > 0 ? .group : nil
    }
    let subtabIndex = position - pinnedCount - 2
    if subtabIndex < subtabCount { return .subtab(subtabIndex) }
    return nil
}

/// サブタブの並び順を移動して並び替える。変更したら true。
public func reorderSubtabs(_ subtabs: inout [PaneId], dragged: PaneId, target: PaneId, after: Bool) -> Bool {
    if dragged == target { return false }
    guard let from = subtabs.firstIndex(of: dragged), subtabs.contains(target) else { return false }
    let moved = subtabs.remove(at: from)
    guard let targetIndex = subtabs.firstIndex(of: target) else { return false }
    let insertIndex = after ? targetIndex + 1 : targetIndex
    subtabs.insert(moved, at: insertIndex)
    return insertIndex != from
}