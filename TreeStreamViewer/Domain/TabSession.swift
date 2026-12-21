// 前回の起動時に開いていたタブを復元するためのセッション状態。

import Foundation

/// 前回開いていたタブの情報。ピン留めタブは設定側で保持するため、ここにはサブタブのみを置く。
nonisolated public struct TabSession: Codable, Equatable {
    /// サブタブのURL（表示順）。
    public var subtabURLs: [String]
    /// アクティブだったタブの位置（ピン留め＋サブタブの通し順のインデックス）。なしは -1。
    public var activeIndex: Int

    public init(subtabURLs: [String] = [], activeIndex: Int = -1) {
        self.subtabURLs = subtabURLs
        self.activeIndex = activeIndex
    }

    private enum CodingKeys: String, CodingKey {
        case subtabURLs = "subtab_urls"
        case activeIndex = "active_index"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        subtabURLs = try c.decodeIfPresent([String].self, forKey: .subtabURLs) ?? []
        activeIndex = try c.decodeIfPresent(Int.self, forKey: .activeIndex) ?? -1
    }
}