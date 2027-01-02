// ペインの識別子とタブ操作の純粋ロジック。

import Foundation
import UniformTypeIdentifiers
import CoreTransferable

/// ペインの安定した識別子。
nonisolated public struct PaneId: Hashable, Comparable, Codable, Transferable {
    public static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .text)
    }
    public let rawValue: UInt64
    public init(_ rawValue: UInt64) { self.rawValue = rawValue }
    public static func < (lhs: PaneId, rhs: PaneId) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// 現在のインデックスから前後のタブのインデックスを求める。端では循環する。
nonisolated public func adjacentIndex(current: Int?, count: Int, forward: Bool) -> Int? {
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
nonisolated public enum TabPositionTarget: Equatable {
    case pinned(Int)
    case group
    case subtab(Int)
}

/// Cmd+数字の位置（1始まり）を、ピン留め数とサブタブ数から対象へ変換する。
nonisolated public func tabPositionTarget(position: Int, pinnedCount: Int, subtabCount: Int) -> TabPositionTarget? {
    if position == 0 { return nil }
    if position <= pinnedCount { return .pinned(position - 1) }
    if position == pinnedCount + 1 {
        return subtabCount > 0 ? .group : nil
    }
    let subtabIndex = position - pinnedCount - 2
    if subtabIndex < subtabCount { return .subtab(subtabIndex) }
    return nil
}

/// `<meta name="theme-color">` の色指定（`#rgb` または `#rrggbb`）を `#rrggbb`（小文字）へ正規化する。
nonisolated public func normalizedThemeColorHex(_ raw: String) -> String? {
    var hex = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard hex.hasPrefix("#") else { return nil }
    hex.removeFirst()
    if hex.count == 3, hex.allSatisfy(\.isHexDigit) {
        hex = hex.map { "\($0)\($0)" }.joined()
    }
    guard hex.count == 6, hex.allSatisfy(\.isHexDigit) else { return nil }
    return "#" + hex.lowercased()
}

/// 正規化済みの `#rrggbb` 文字列から RGB 各成分（0.0〜1.0）を取り出す。
nonisolated public func themeColorRGB(_ hex: String) -> (red: Double, green: Double, blue: Double)? {
    guard normalizedThemeColorHex(hex) == hex else { return nil }
    let digits = Array(hex.dropFirst())
    func component(_ offset: Int) -> Double? {
        UInt8(String(digits[offset..<(offset + 2)]), radix: 16).map { Double($0) / 255.0 }
    }
    guard let r = component(0), let g = component(2), let b = component(4) else { return nil }
    return (r, g, b)
}

/// テーマカラーをタブバー背景へ重ねる不透明度。前景色とのコントラストを保つため、
/// 明るい外観では暗すぎる色、暗い外観では明るすぎる色を薄くする。
nonisolated public func themeColorOverlayOpacity(red: Double, green: Double, blue: Double, isDarkAppearance: Bool) -> Double {
    let baseOpacity = 0.7
    let luminance = 0.2126 * red + 0.7152 * green + 0.0722 * blue
    let headroom = isDarkAppearance ? 1.0 - luminance : luminance
    return baseOpacity * max(0.25, min(1.0, headroom / 0.45))
}

/// YouTubeのページかどうか。購読フィードの取得元を選ぶために使う。
nonisolated public func isYouTubeURL(_ urlString: String) -> Bool {
    guard let host = URL(string: urlString)?.host?.lowercased() else { return false }
    return host == "youtu.be" || host == "youtube.com" || host.hasSuffix(".youtube.com")
}

/// YouTubeのURLから動画IDを求める。watch・youtu.be・shorts の形式に対応する。
nonisolated public func youtubeVideoID(from urlString: String) -> String? {
    guard let url = URL(string: urlString), let host = url.host?.lowercased() else { return nil }
    if host == "youtu.be" {
        let id = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return id.isEmpty ? nil : id
    }
    guard host == "youtube.com" || host.hasSuffix(".youtube.com") else { return nil }
    if url.path == "/watch" {
        let values = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.filter { $0.name == "v" }.compactMap { $0.value }.filter { !$0.isEmpty }
        return values?.first
    }
    if url.path.hasPrefix("/shorts/") || url.path.hasPrefix("/live/") {
        let id = url.path.split(separator: "/").dropFirst().first.map(String.init)
        return id
    }
    return nil
}

/// タブの重複判定に使うキー。
/// 動画ページは再生位置や追跡パラメータが違っても同じ動画として扱い、
/// それ以外は正規化したURLで比較する。
nonisolated public func tabIdentity(for urlString: String) -> String {
    if let videoID = youtubeVideoID(from: urlString) { return "youtube:\(videoID)" }
    if case let .success(normalized) = normalizeUserURL(urlString) {
        var components = URLComponents(string: normalized)
        let scheme = components?.scheme?.lowercased()
        let host = components?.host?.lowercased()
        components?.scheme = scheme
        components?.host = host
        if let canonical = components?.url?.absoluteString { return "url:\(canonical)" }
        return "url:\(normalized)"
    }
    return "raw:\(urlString.trimmingCharacters(in: .whitespacesAndNewlines))"
}

/// ISO 8601文字列（小数秒なし・あり両対応）を日付へ変換する。
nonisolated public func parseISO8601Date(_ value: String) -> Date? {
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = fractional.date(from: value) { return date }
    let plain = ISO8601DateFormatter()
    plain.formatOptions = [.withInternetDateTime]
    return plain.date(from: value)
}

/// ページ内データから取得した開始時刻を、期待する動画と一致する場合のみ採用する。
/// SPA遷移直後など別動画の応答を拾わないための照合。時刻はISO 8601文字列を優先し、
/// なければepoch秒（定期配信の待機画面が持つ値）を使う。
nonisolated public func youTubeStartDate(videoID: String?, expectedVideoID: String?, startTimestamp: String?, scheduledStartEpoch: TimeInterval?) -> Date? {
    if let expectedVideoID, !expectedVideoID.isEmpty, videoID != expectedVideoID { return nil }
    if let startTimestamp, let date = parseISO8601Date(startTimestamp) { return date }
    if let scheduledStartEpoch, scheduledStartEpoch > 0 {
        return Date(timeIntervalSince1970: scheduledStartEpoch)
    }
    return nil
}

/// 購読フィードから取得したライブ配信・配信予定。開始時刻は分かる場合だけ持つ。
nonisolated public struct YouTubeStreamCandidate: Equatable, Sendable {
    public let videoID: String
    public let title: String
    public let channelName: String?
    public let isLive: Bool
    public let startEpoch: TimeInterval?
    public let startTimestamp: String?

    public init(videoID: String, title: String, channelName: String? = nil, isLive: Bool,
                startEpoch: TimeInterval? = nil, startTimestamp: String? = nil) {
        self.videoID = videoID
        self.title = title
        self.channelName = channelName
        self.isLive = isLive
        self.startEpoch = startEpoch
        self.startTimestamp = startTimestamp
    }

    /// 配信予定の開始日時。epoch秒を優先し、無ければISO 8601文字列を使う。
    public var startsAt: Date? {
        if let startEpoch, startEpoch > 0 { return Date(timeIntervalSince1970: startEpoch) }
        if let startTimestamp, let date = parseISO8601Date(startTimestamp) { return date }
        return nil
    }
}

/// 購読フィードの候補から、今から指定時間後までに始まる配信だけを選ぶ。
/// 配信中のものは開始日時が分からなくても含め、配信予定は開始日時が現在以降かつ指定時間以内のものだけを含める。
/// 同じ動画IDは先に現れたものを採用する。
nonisolated public func upcomingYouTubeStreams(_ candidates: [YouTubeStreamCandidate],
                                               withinHours hours: Int,
                                               now: Date = Date()) -> [YouTubeStreamCandidate] {
    let limit = now.addingTimeInterval(Double(max(hours, 0)) * 60 * 60)
    var seen = Set<String>()
    return candidates.filter { candidate in
        guard !candidate.videoID.isEmpty, seen.insert(candidate.videoID).inserted else { return false }
        if candidate.isLive { return true }
        guard let start = candidate.startsAt else { return false }
        return start >= now && start <= limit
    }
}

/// 購読フィードの配信候補を表の表示順へ並べる。
/// 配信中のものを先頭に置き、その後は開始時間の昇順、開始日時が分からないものは末尾に置く。
/// 同じ区分内では元の順序を保つ（安定ソート）。
nonisolated public func sortedYouTubeStreamsByStartAscending(_ streams: [YouTubeStreamCandidate]) -> [YouTubeStreamCandidate] {
    let decorated = Array(streams.enumerated())
    let live = decorated.filter { $0.element.isLive }
    let known = decorated.filter { !$0.element.isLive && $0.element.startsAt != nil }
    let unknown = decorated.filter { !$0.element.isLive && $0.element.startsAt == nil }
    let sortedKnown = known.sorted { lhs, rhs in
        let left = lhs.element.startsAt!
        let right = rhs.element.startsAt!
        if left != right { return left < right }
        return lhs.offset < rhs.offset
    }
    return (live + sortedKnown + unknown).map(\.element)
}

/// 購読フィードの配信候補を配信予定時間の降順に並べる。
/// 開始日時が分からないもの（配信中のものなど）は後ろに置き、元の順序を保つ。
nonisolated public func sortedYouTubeStreamsByStartDescending(_ streams: [YouTubeStreamCandidate]) -> [YouTubeStreamCandidate] {
    let decorated = Array(streams.enumerated())
    let known = decorated.filter { $0.element.startsAt != nil }
    let unknown = decorated.filter { $0.element.startsAt == nil }
    let sortedKnown = known.sorted { lhs, rhs in
        let left = lhs.element.startsAt!
        let right = rhs.element.startsAt!
        if left != right { return left > right }
        return lhs.offset < rhs.offset
    }
    return (sortedKnown + unknown).map(\.element)
}

/// メモリ解放の間隔として扱う分数の上限（0は無効）。0〜1440分に収める。
nonisolated public let maxMemoryIntervalMinutes = 1440
nonisolated public let defaultHiddenPaneDiscardMinutes = 15
nonisolated public let defaultPeriodicPurgeMinutes = 0

/// メモリ解放の間隔を0〜1440分へ正規化する。範囲外は0（無効）へ戻す。
nonisolated public func normalizedMemoryIntervalMinutes(_ minutes: Int) -> Int {
    (0...maxMemoryIntervalMinutes).contains(minutes) ? minutes : 0
}

/// 自動監視の監視間隔として選べる分数（5〜60分の5分刻み。初期値は15分）。
nonisolated public let autoMonitorIntervalOptions = Array(stride(from: 5, through: 60, by: 5))
nonisolated public let defaultAutoMonitorIntervalMinutes = 15

/// 監視間隔を選択肢（15・30・60分）のいずれかへ正規化する。範囲外は15分へ戻す。
nonisolated public func normalizedAutoMonitorInterval(_ minutes: Int) -> Int {
    autoMonitorIntervalOptions.contains(minutes) ? minutes : defaultAutoMonitorIntervalMinutes
}

/// 基準時刻より後の、壁時計に揃えた次の監視時刻を返す。
/// 0時起点で間隔を区切るため、15分なら毎時 0・15・30・45分、5分なら5分ごとの時刻になる。
nonisolated public func nextAlignedMonitoringDate(intervalMinutes: Int, after now: Date = Date(), calendar: Calendar = .current) -> Date {
    let interval = max(1, normalizedAutoMonitorInterval(intervalMinutes))
    let dayStart = calendar.startOfDay(for: now)
    let minuteOfDay = calendar.component(.hour, from: now) * 60 + calendar.component(.minute, from: now)
    let nextSlotMinute = (minuteOfDay / interval + 1) * interval
    var candidate = calendar.date(byAdding: .minute, value: nextSlotMinute, to: dayStart)
        ?? dayStart.addingTimeInterval(TimeInterval(nextSlotMinute * 60))
    // 夏時間の切り替えで時刻が重複・欠落して候補が現在より前になった場合も、必ず現在より後へ進める。
    var safety = 0
    while candidate <= now, safety < 64 {
        let next = calendar.date(byAdding: .minute, value: interval, to: candidate)
            ?? candidate.addingTimeInterval(TimeInterval(interval * 60))
        guard next > candidate else { break }
        candidate = next
        safety += 1
    }
    if candidate <= now { return now.addingTimeInterval(TimeInterval(interval * 60)) }
    return candidate
}

/// サブタブを配信予定時間の順に並び替えた結果を返す。昇順は早く始まる順、降順は遅く始まる順。
/// 時刻が不明なタブは元の順序を保ったまま末尾に残し、同刻のタブも元の順序を保つ（安定ソート）。
nonisolated public func sortedSubtabsByStartTime(_ subtabs: [PaneId], startTimes: [PaneId: Date], ascending: Bool) -> [PaneId] {
    let decorated = Array(subtabs.enumerated())
    let known = decorated.filter { startTimes[$0.element] != nil }
    let unknown = decorated.filter { startTimes[$0.element] == nil }
    let sortedKnown = known.sorted { lhs, rhs in
        let left = startTimes[lhs.element]!
        let right = startTimes[rhs.element]!
        if left != right { return ascending ? left < right : left > right }
        return lhs.offset < rhs.offset
    }
    return (sortedKnown + unknown).map { $0.element }
}

/// メディア初期化の許可を1件ずつ出すゲート。
/// 読み込みは全ペインで並行できるが、複数のペインがメディアの初期化（最初のバッファ追加）を
/// 同時に行うと、Chromium内部で競合して固まることがある。
/// そのため初期化だけを直列化し、初期化完了の通知を受けた時点で次のペインを許可する。
/// 固定の待ち時間は設けず、完了通知が来ない場合だけタイムアウトで次へ進める。
@MainActor
public final class PaneLoadGate {
    /// アプリ全体で共有するゲート。
    public static let shared = PaneLoadGate()

    private let holdTimeout: Duration

    /// 現在初期化を許可されているペイン。
    private var holderID: PaneId?
    /// 許可の順番待ち（先入れ先出し）。
    private var queue: [(id: PaneId, grant: () -> Void)] = []
    /// 保持者のタイムアウトタスク。完了通知がなくても次へ進めるための保険。
    private var holdTimeoutTask: Task<Void, Never>?

    public init(holdTimeout: Duration = .seconds(4)) {
        self.holdTimeout = holdTimeout
    }

    /// メディア初期化の許可を要求する。保持者がいなければ即座に、そうでなければ順番が来たときに許可クロージャが呼ばれる。
    public func request(id: PaneId, onGrant: @escaping () -> Void) {
        guard holderID != id, !queue.contains(where: { $0.id == id }) else { return }
        queue.append((id: id, grant: onGrant))
        grantNextIfAvailable()
    }

    /// 初期化完了を通知する。保持者からの通知でのみ次を許可し、それ以外は無視する。
    public func finish(id: PaneId) {
        guard holderID == id else { return }
        releaseHolder()
        grantNextIfAvailable()
    }

    /// 順番待ちを取り消す。保持者であれば解放して次を許可する。
    public func cancel(id: PaneId) {
        queue.removeAll { $0.id == id }
        if holderID == id {
            releaseHolder()
            grantNextIfAvailable()
        }
    }

    private func releaseHolder() {
        holderID = nil
        holdTimeoutTask?.cancel()
        holdTimeoutTask = nil
    }

    private func grantNextIfAvailable() {
        guard holderID == nil, !queue.isEmpty else { return }
        let next = queue.removeFirst()
        holderID = next.id
        let timeout = holdTimeout
        holdTimeoutTask = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            self?.finish(id: next.id)
        }
        next.grant()
    }
}

/// サブタブの並び順を移動して並び替える。変更したら true。
nonisolated public func reorderSubtabs(_ subtabs: inout [PaneId], dragged: PaneId, target: PaneId, after: Bool) -> Bool {
    if dragged == target { return false }
    guard let from = subtabs.firstIndex(of: dragged), subtabs.contains(target) else { return false }
    let moved = subtabs.remove(at: from)
    guard let targetIndex = subtabs.firstIndex(of: target) else { return false }
    let insertIndex = after ? targetIndex + 1 : targetIndex
    subtabs.insert(moved, at: insertIndex)
    return insertIndex != from
}