import SwiftUI
import XCTest
@testable import TreeStreamViewer

final class DomainTests: XCTestCase {
    func testAdjacentIndex() {
        XCTAssertEqual(adjacentIndex(current: 0, count: 3, forward: true), 1)
        XCTAssertEqual(adjacentIndex(current: 1, count: 3, forward: false), 0)
        XCTAssertEqual(adjacentIndex(current: 2, count: 3, forward: true), 0)
        XCTAssertEqual(adjacentIndex(current: 0, count: 3, forward: false), 2)
        XCTAssertEqual(adjacentIndex(current: nil, count: 3, forward: true), 0)
        XCTAssertEqual(adjacentIndex(current: nil, count: 3, forward: false), 2)
        XCTAssertNil(adjacentIndex(current: nil, count: 0, forward: true))
    }

    func testNormalizedThemeColorHex() {
        XCTAssertEqual(normalizedThemeColorHex("#C85A7C"), "#c85a7c")
        XCTAssertEqual(normalizedThemeColorHex(" #f0a "), "#ff00aa")
        XCTAssertNil(normalizedThemeColorHex("rgb(255, 0, 0)"))
        XCTAssertNil(normalizedThemeColorHex("#12345"))
        XCTAssertNil(normalizedThemeColorHex(""))
    }

    func testThemeColorRGB() {
        let rgb = themeColorRGB("#ff8000")
        XCTAssertEqual(rgb?.red ?? 0, 1.0, accuracy: 0.001)
        XCTAssertEqual(rgb?.green ?? 0, 128.0 / 255.0, accuracy: 0.001)
        XCTAssertEqual(rgb?.blue ?? 1, 0.0, accuracy: 0.001)
        XCTAssertNil(themeColorRGB("red"))
    }

    func testThemeColorOverlayOpacity() {
        let darkOnLight = themeColorOverlayOpacity(red: 0.06, green: 0.06, blue: 0.06, isDarkAppearance: false)
        let pinkOnLight = themeColorOverlayOpacity(red: 0.86, green: 0.44, blue: 0.58, isDarkAppearance: false)
        XCTAssertEqual(pinkOnLight, 0.7, accuracy: 0.001)
        XCTAssertEqual(darkOnLight, 0.7 * 0.25, accuracy: 0.001)
        let brightOnDark = themeColorOverlayOpacity(red: 0.95, green: 0.95, blue: 0.6, isDarkAppearance: true)
        XCTAssertEqual(brightOnDark, 0.7 * 0.25, accuracy: 0.001)
    }

    func testTabPosition() {
        XCTAssertEqual(tabPositionTarget(position: 1, pinnedCount: 1, subtabCount: 3), .pinned(0))
        XCTAssertEqual(tabPositionTarget(position: 2, pinnedCount: 1, subtabCount: 3), .group)
        XCTAssertEqual(tabPositionTarget(position: 3, pinnedCount: 1, subtabCount: 3), .subtab(0))
        XCTAssertEqual(tabPositionTarget(position: 2, pinnedCount: 2, subtabCount: 1), .pinned(1))
        XCTAssertEqual(tabPositionTarget(position: 3, pinnedCount: 2, subtabCount: 1), .group)
        XCTAssertNil(tabPositionTarget(position: 1, pinnedCount: 0, subtabCount: 0))
        XCTAssertNil(tabPositionTarget(position: 0, pinnedCount: 2, subtabCount: 2))
        XCTAssertNil(tabPositionTarget(position: 9, pinnedCount: 1, subtabCount: 1))
    }

    func testReorderSubtabs() {
        var order = [PaneId(1), PaneId(2), PaneId(3), PaneId(4)]
        XCTAssertTrue(reorderSubtabs(&order, dragged: PaneId(1), target: PaneId(3), after: true))
        XCTAssertEqual(order, [PaneId(2), PaneId(3), PaneId(1), PaneId(4)])
        XCTAssertTrue(reorderSubtabs(&order, dragged: PaneId(4), target: PaneId(2), after: false))
        XCTAssertEqual(order, [PaneId(4), PaneId(2), PaneId(3), PaneId(1)])
    }

    func testReorderUnchanged() {
        var order = [PaneId(1), PaneId(2), PaneId(3)]
        XCTAssertFalse(reorderSubtabs(&order, dragged: PaneId(2), target: PaneId(2), after: true))
        XCTAssertFalse(reorderSubtabs(&order, dragged: PaneId(1), target: PaneId(2), after: false))
        XCTAssertFalse(reorderSubtabs(&order, dragged: PaneId(9), target: PaneId(1), after: true))
        XCTAssertEqual(order, [PaneId(1), PaneId(2), PaneId(3)])
    }

    func testSortedSubtabsByStartTime() {
        let order = [PaneId(1), PaneId(2), PaneId(3), PaneId(4), PaneId(5)]
        let times: [PaneId: Date] = [
            PaneId(1): Date(timeIntervalSince1970: 300),
            PaneId(2): Date(timeIntervalSince1970: 100),
            PaneId(3): Date(timeIntervalSince1970: 200),
            PaneId(5): Date(timeIntervalSince1970: 200),
        ]
        // 昇順は早く始まる順。PaneId(4) は時刻不明で末尾、同刻の 3 と 5 は元の順序を保つ。
        XCTAssertEqual(sortedSubtabsByStartTime(order, startTimes: times, ascending: true),
                       [PaneId(2), PaneId(3), PaneId(5), PaneId(1), PaneId(4)])
        // 降順は遅く始まる順（左上に遅い枠）。
        XCTAssertEqual(sortedSubtabsByStartTime(order, startTimes: times, ascending: false),
                       [PaneId(1), PaneId(3), PaneId(5), PaneId(2), PaneId(4)])
        XCTAssertEqual(sortedSubtabsByStartTime([], startTimes: times, ascending: true), [])
        XCTAssertEqual(sortedSubtabsByStartTime(order, startTimes: [:], ascending: true), order)
    }

    func testYouTubeVideoID() {
        XCTAssertEqual(youtubeVideoID(from: "https://www.youtube.com/watch?v=abcDEF12345&t=10s"), "abcDEF12345")
        XCTAssertEqual(youtubeVideoID(from: "https://youtu.be/abcDEF12345"), "abcDEF12345")
        XCTAssertEqual(youtubeVideoID(from: "https://www.youtube.com/shorts/abcDEF12345"), "abcDEF12345")
        XCTAssertNil(youtubeVideoID(from: "https://example.com/watch?v=abcDEF12345"))
        XCTAssertNil(youtubeVideoID(from: "https://www.youtube.com/watch?v="))
        XCTAssertNil(youtubeVideoID(from: "https://www.youtube.com/feed/subscriptions"))
        XCTAssertNil(youtubeVideoID(from: "not a url"))
    }

    func testTabIdentity() {
        // 動画ページは再生位置や追跡パラメータ、URL形式が違っても同じタブとして扱う。
        XCTAssertEqual(tabIdentity(for: "https://www.youtube.com/watch?v=abcDEF12345"),
                       tabIdentity(for: "https://youtu.be/abcDEF12345?t=10"))
        XCTAssertEqual(tabIdentity(for: "https://www.youtube.com/live/abcDEF12345"),
                       tabIdentity(for: "https://www.youtube.com/watch?v=abcDEF12345"))
        // 動画以外は正規化したURLで比較する。
        XCTAssertEqual(tabIdentity(for: "https://example.com/page"),
                       tabIdentity(for: "https://EXAMPLE.com/page"))
        XCTAssertNotEqual(tabIdentity(for: "https://example.com/page"),
                          tabIdentity(for: "https://example.com/other"))
        XCTAssertNotEqual(tabIdentity(for: "https://www.youtube.com/watch?v=abcDEF12345"),
                          tabIdentity(for: "https://www.youtube.com/watch?v=zzzZZZ99999"))
    }

    func testIsYouTubeURL() {
        XCTAssertTrue(isYouTubeURL("https://www.youtube.com/feed/subscriptions"))
        XCTAssertTrue(isYouTubeURL("https://youtube.com/watch?v=abc"))
        XCTAssertTrue(isYouTubeURL("https://m.youtube.com/feed/subscriptions"))
        XCTAssertTrue(isYouTubeURL("https://youtu.be/abc"))
        XCTAssertFalse(isYouTubeURL("https://example.com/watch?v=abc"))
        XCTAssertFalse(isYouTubeURL("not a url"))
    }

    func testUpcomingYouTubeStreamsWithinHours() {
        let now = parseISO8601Date("2023-11-14T22:00:00Z")!
        let past = now.addingTimeInterval(-3600)
        let soon = now.addingTimeInterval(3600)
        let inTwoHours = now.addingTimeInterval(2 * 3600)
        let inFourHours = now.addingTimeInterval(4 * 3600)
        let tooLate = now.addingTimeInterval(12 * 3600 + 60)
        let candidates = [
            YouTubeStreamCandidate(videoID: "live", title: "Live", isLive: true),
            YouTubeStreamCandidate(videoID: "past", title: "Past", isLive: false, startEpoch: past.timeIntervalSince1970),
            YouTubeStreamCandidate(videoID: "soon", title: "Soon", isLive: false, startEpoch: soon.timeIntervalSince1970),
            YouTubeStreamCandidate(videoID: "twoHours", title: "Two Hours", isLive: false, startTimestamp: "2023-11-15T00:00:00Z"),
            YouTubeStreamCandidate(videoID: "fourHours", title: "Four Hours", isLive: false, startEpoch: inFourHours.timeIntervalSince1970),
            YouTubeStreamCandidate(videoID: "tooLate", title: "Too Late", isLive: false, startEpoch: tooLate.timeIntervalSince1970),
            YouTubeStreamCandidate(videoID: "unknown", title: "Unknown", isLive: false),
            YouTubeStreamCandidate(videoID: "soon", title: "Duplicate", isLive: false, startEpoch: soon.timeIntervalSince1970),
        ]
        XCTAssertEqual(upcomingYouTubeStreams(candidates, withinHours: 1, now: now).map(\.videoID),
                       ["live", "soon"])
        XCTAssertEqual(upcomingYouTubeStreams(candidates, withinHours: 2, now: now).map(\.videoID),
                       ["live", "soon", "twoHours"])
        XCTAssertEqual(upcomingYouTubeStreams(candidates, withinHours: 4, now: now).map(\.videoID),
                       ["live", "soon", "twoHours", "fourHours"])
        XCTAssertEqual(upcomingYouTubeStreams(candidates, withinHours: 12, now: now).map(\.videoID),
                       ["live", "soon", "twoHours", "fourHours"])
        XCTAssertEqual(inTwoHours, now.addingTimeInterval(2 * 3600))
    }

    func testNextAlignedMonitoringDate() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        func date(_ hour: Int, _ minute: Int, _ second: Int = 0) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 12, day: 27, hour: hour, minute: minute, second: second))!
        }
        let next15 = nextAlignedMonitoringDate(intervalMinutes: 15, after: date(22, 2), calendar: calendar)
        XCTAssertEqual(calendar.component(.minute, from: next15), 15)
        XCTAssertEqual(calendar.component(.second, from: next15), 0)
        XCTAssertEqual(nextAlignedMonitoringDate(intervalMinutes: 15, after: date(22, 2), calendar: calendar),
                       date(22, 15))
        // ちょうど15分の場合も次の枠（22:30）へ進める。
        XCTAssertEqual(nextAlignedMonitoringDate(intervalMinutes: 15, after: date(22, 15), calendar: calendar),
                       date(22, 30))
        XCTAssertEqual(nextAlignedMonitoringDate(intervalMinutes: 15, after: date(22, 50), calendar: calendar),
                       date(23, 0))
        XCTAssertEqual(nextAlignedMonitoringDate(intervalMinutes: 30, after: date(22, 2), calendar: calendar),
                       date(22, 30))
        XCTAssertEqual(nextAlignedMonitoringDate(intervalMinutes: 30, after: date(22, 40), calendar: calendar),
                       date(23, 0))
        XCTAssertEqual(nextAlignedMonitoringDate(intervalMinutes: 60, after: date(22, 2), calendar: calendar),
                       date(23, 0))
        XCTAssertEqual(nextAlignedMonitoringDate(intervalMinutes: 5, after: date(22, 2), calendar: calendar),
                       date(22, 5))
        // 1時間で割り切れない間隔も、時の頭で短い間隔を挟まず次の区切りへ進める（22:30の次は23:15）。
        XCTAssertEqual(nextAlignedMonitoringDate(intervalMinutes: 45, after: date(22, 50), calendar: calendar),
                       date(23, 15))
        // 夏時間の終了日に時刻が重複するタイムゾーンでも、次回時刻は必ず現在より後を返す。
        var eastern = Calendar(identifier: .gregorian)
        eastern.timeZone = TimeZone(identifier: "America/New_York")!
        let fallbackDay = eastern.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 1, minute: 5))!
        let nextOnFallback = nextAlignedMonitoringDate(intervalMinutes: 15, after: fallbackDay, calendar: eastern)
        XCTAssertGreaterThan(nextOnFallback, fallbackDay)
    }

    func testNormalizedAutoMonitorInterval() {
        XCTAssertEqual(normalizedAutoMonitorInterval(15), 15)
        XCTAssertEqual(normalizedAutoMonitorInterval(5), 5)
        XCTAssertEqual(normalizedAutoMonitorInterval(10), 10)
        XCTAssertEqual(normalizedAutoMonitorInterval(45), 45)
        XCTAssertEqual(normalizedAutoMonitorInterval(60), 60)
        XCTAssertEqual(normalizedAutoMonitorInterval(12), 15)
        XCTAssertEqual(normalizedAutoMonitorInterval(65), 15)
        XCTAssertEqual(normalizedAutoMonitorInterval(0), 15)
    }

    func testSortedYouTubeStreamsByStartAscending() {
        let early = Date(timeIntervalSince1970: 1_000)
        let late = Date(timeIntervalSince1970: 2_000)
        let streams = [
            YouTubeStreamCandidate(videoID: "late", title: "Late", isLive: false, startEpoch: late.timeIntervalSince1970),
            YouTubeStreamCandidate(videoID: "live", title: "Live", isLive: true),
            YouTubeStreamCandidate(videoID: "early", title: "Early", isLive: false, startEpoch: early.timeIntervalSince1970),
            YouTubeStreamCandidate(videoID: "live2", title: "Live2", isLive: true, startEpoch: late.timeIntervalSince1970),
            YouTubeStreamCandidate(videoID: "early2", title: "Early2", isLive: false, startEpoch: early.timeIntervalSince1970),
        ]
        let sorted = sortedYouTubeStreamsByStartAscending(streams)
        XCTAssertEqual(sorted.map(\.videoID), ["live", "live2", "early", "early2", "late"])
    }

    func testSortedYouTubeStreamsByStartDescending() {
        let early = Date(timeIntervalSince1970: 1_000)
        let late = Date(timeIntervalSince1970: 2_000)
        let streams = [
            YouTubeStreamCandidate(videoID: "live", title: "Live", isLive: true),
            YouTubeStreamCandidate(videoID: "early", title: "Early", isLive: false, startEpoch: early.timeIntervalSince1970),
            YouTubeStreamCandidate(videoID: "late", title: "Late", isLive: false, startEpoch: late.timeIntervalSince1970),
            YouTubeStreamCandidate(videoID: "late2", title: "Late2", isLive: false, startEpoch: late.timeIntervalSince1970),
        ]
        let sorted = sortedYouTubeStreamsByStartDescending(streams)
        XCTAssertEqual(sorted.map(\.videoID), ["late", "late2", "early", "live"])
    }

    func testYouTubeStartDate() {
        let expected = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertEqual(youTubeStartDate(videoID: "abc", expectedVideoID: "abc",
                                        startTimestamp: "2023-11-14T22:13:20Z", scheduledStartEpoch: nil), expected)
        XCTAssertEqual(youTubeStartDate(videoID: "abc", expectedVideoID: "abc",
                                        startTimestamp: "2023-11-14T22:13:20.000Z", scheduledStartEpoch: nil), expected)
        // ISO 8601 が無ければ epoch 秒へフォールバックする。
        XCTAssertEqual(youTubeStartDate(videoID: "abc", expectedVideoID: "abc",
                                        startTimestamp: nil, scheduledStartEpoch: 1_700_000_000), expected)
        // 期待する動画と一致しない応答は採用しない。
        XCTAssertNil(youTubeStartDate(videoID: "xyz", expectedVideoID: "abc",
                                      startTimestamp: "2023-11-14T22:13:20Z", scheduledStartEpoch: 1_700_000_000))
        XCTAssertNil(youTubeStartDate(videoID: "abc", expectedVideoID: "abc",
                                      startTimestamp: "not-a-date", scheduledStartEpoch: nil))
        XCTAssertNil(youTubeStartDate(videoID: "abc", expectedVideoID: "abc",
                                      startTimestamp: nil, scheduledStartEpoch: 0))
    }

    func testGridRowCountAndColumns() {
        XCTAssertEqual(gridRowCount(count: 1, columns: 4), 1)
        XCTAssertEqual(gridRowCount(count: 4, columns: 4), 1)
        XCTAssertEqual(gridRowCount(count: 5, columns: 4), 2)
        XCTAssertEqual(gridRowCount(count: 8, columns: 4), 2)
        XCTAssertEqual(gridRowCount(count: 9, columns: 4), 3)
        XCTAssertEqual(gridRowCount(count: 12, columns: 4), 3)
        XCTAssertEqual(gridColumns(count: 4, columns: 4), 4)
        XCTAssertEqual(gridColumns(count: 5, columns: 4), 3)
        XCTAssertEqual(gridColumns(count: 7, columns: 8), 7)
        XCTAssertEqual(gridColumns(count: 12, columns: 2), 2)
        XCTAssertEqual(gridColumns(count: 0, columns: 4), 0)
    }

    func testGridLayoutOrdersDownColumns() {
        // 7タブを3列で並べると、横から見た並びは 1,4,7 / 2,5 / 3,6 になる。
        XCTAssertEqual(gridLayout(count: 7, columns: 3), [
            [GridCell(tabIndex: 0, rowSpan: 1), GridCell(tabIndex: 1, rowSpan: 1), GridCell(tabIndex: 2, rowSpan: 1)],
            [GridCell(tabIndex: 3, rowSpan: 1), GridCell(tabIndex: 4, rowSpan: 1), GridCell(tabIndex: 5, rowSpan: 1)],
            [GridCell(tabIndex: 6, rowSpan: 3)],
        ])
        XCTAssertEqual(gridLayout(count: 5, columns: 4), [
            [GridCell(tabIndex: 0, rowSpan: 1), GridCell(tabIndex: 1, rowSpan: 1)],
            [GridCell(tabIndex: 2, rowSpan: 1), GridCell(tabIndex: 3, rowSpan: 1)],
            [GridCell(tabIndex: 4, rowSpan: 2)],
        ])
        XCTAssertEqual(gridLayout(count: 8, columns: 4), [
            [GridCell(tabIndex: 0, rowSpan: 1), GridCell(tabIndex: 1, rowSpan: 1)],
            [GridCell(tabIndex: 2, rowSpan: 1), GridCell(tabIndex: 3, rowSpan: 1)],
            [GridCell(tabIndex: 4, rowSpan: 1), GridCell(tabIndex: 5, rowSpan: 1)],
            [GridCell(tabIndex: 6, rowSpan: 1), GridCell(tabIndex: 7, rowSpan: 1)],
        ])
        XCTAssertEqual(gridLayout(count: 3, columns: 2), [
            [GridCell(tabIndex: 0, rowSpan: 1), GridCell(tabIndex: 1, rowSpan: 1)],
            [GridCell(tabIndex: 2, rowSpan: 2)],
        ])
        XCTAssertEqual(gridLayout(count: 1, columns: 4), [[GridCell(tabIndex: 0, rowSpan: 1)]])
        XCTAssertTrue(gridLayout(count: 0, columns: 4).isEmpty)
    }

    func testGridLayoutCoversAll() {
        for columns in subtabColumnRange {
            for count in 1...20 {
                let layout = gridLayout(count: count, columns: columns)
                let seen = layout.flatMap { $0.map { $0.tabIndex } }.sorted()
                XCTAssertEqual(seen, Array(0..<count), "count \(count), columns \(columns)")
                XCTAssertEqual(layout.count, gridColumns(count: count, columns: columns))
                for column in layout {
                    XCTAssertEqual(column.reduce(0) { $0 + $1.rowSpan }, gridRowCount(count: count, columns: columns))
                }
            }
        }
    }

    func testNormalizeUserURL() {
        XCTAssertEqual(try? normalizeUserURL("www.youtube.com/watch?v=abc").get(), "https://www.youtube.com/watch?v=abc")
        XCTAssertEqual(try? normalizeUserURL("http://example.com/live").get(), "https://example.com/live")
        if case .failure = normalizeUserURL("  ") {} else { XCTFail("empty should fail") }
        if case .failure = normalizeUserURL("file:///etc/hosts") {} else { XCTFail("file should fail") }
    }

    func testFaviconAndNavigation() {
        XCTAssertEqual(faviconURL(for: "https://www.youtube.com/watch?v=abc"), "https://www.youtube.com/favicon.ico")
        XCTAssertNil(faviconURL(for: "not a url"))
        XCTAssertTrue(isAllowedNavigation("https://www.youtube.com/"))
        XCTAssertTrue(isAllowedNavigation("about:blank"))
        XCTAssertFalse(isAllowedNavigation("http://example.com/"))
        XCTAssertFalse(isAllowedNavigation("file:///etc/hosts"))
    }

    func testSettingsPin() {
        var settings = AppSettings()
        settings.pinURL("https://example.com/live")
        settings.pinURL("https://example.com/live")
        XCTAssertEqual(settings.pinnedURLs.count, 1)
        XCTAssertTrue(settings.isPinned("https://example.com/live"))
        settings.unpinURL("https://example.com/live")
        XCTAssertTrue(settings.pinnedURLs.isEmpty)
        XCTAssertEqual(AppSettings().appearanceIndex, 0)
        XCTAssertEqual(AppSettings().fontSizeIndex, 1)
        XCTAssertEqual(AppSettings().languageIndex, 1)
    }

    func testHoverPreviewDefaults() {
        XCTAssertTrue(AppSettings().hoverPreviewEnabled)
        XCTAssertFalse(AppSettings().hoverPreviewAudioEnabled)
        let legacy = try? JSONDecoder().decode(AppSettings.self, from: Data("{\"pinned_urls\":[]}".utf8))
        XCTAssertEqual(legacy?.hoverPreviewEnabled, true)
        XCTAssertEqual(legacy?.hoverPreviewAudioEnabled, false)
    }

    func testFontRemSize() {
        XCTAssertEqual(fontRemSize(index: 0), 14)
        XCTAssertEqual(fontRemSize(index: 1), 16)
        XCTAssertEqual(fontRemSize(index: 2), 18)
        XCTAssertEqual(fontRemSize(index: 9), 16)
    }

    func testVersionParse() {
        XCTAssertEqual(AppVersionNumber(parse: "v1.2.3"), AppVersionNumber(major: 1, minor: 2, patch: 3))
        XCTAssertNil(AppVersionNumber(parse: "1.2"))
        XCTAssertGreaterThan(AppVersionNumber(parse: "1.10.0")!, AppVersionNumber(parse: "1.9.9")!)
    }

    func testScriptsAndAdBlockRules() {
        // Blink の既定ユーザーエージェントをそのまま使う（上書きしない）。
        XCTAssertTrue(AdBlockRules.urlPatterns.contains { $0.contains("doubleclick") })
        XCTAssertTrue(PaneScripts.uiScript.contains("e.metaKey || e.button === 1"))
        let policy = PaneScripts.mediaPolicyScript(paneMuted: true, hoverVideo: false, hoverAudio: false)
        XCTAssertTrue(policy.contains("window.__tsvMediaPolicy = { paneMuted: true, hoverVideo: false, hoverAudio: false }"))
        XCTAssertTrue(policy.contains("#movie_player"))
        XCTAssertTrue(policy.contains("#shorts-player"))
        XCTAssertTrue(policy.contains("__tsvHoverCss"))
        XCTAssertTrue(policy.contains("'volumechange'"))
        XCTAssertTrue(policy.contains("'play'"))
        XCTAssertTrue(policy.contains("__tsvForcedMuted"))
        XCTAssertTrue(policy.contains("__tsvScriptMuted"))
        XCTAssertTrue(policy.contains("__tsvMainVideos"))
        XCTAssertTrue(policy.contains("previewSelector"))
        XCTAssertTrue(policy.contains("restoreState"))
        XCTAssertTrue(policy.contains("forceMuted(v, p.paneMuted)"))
        XCTAssertTrue(policy.contains("__tsv_media_state:"))
        XCTAssertTrue(policy.contains("v.volume"))
        XCTAssertTrue(policy.contains("applyMain(v)"))
        XCTAssertTrue(PaneScripts.restoreMediaStateScript(volume: 0.4, muted: true).contains("restoreState(0.400000, true)"))
        let autoQuality = PaneScripts.autoQualityScript(enabled: true, tiers: AutoQualityTier.defaults, trigger: false)
        XCTAssertTrue(autoQuality.contains("setPlaybackQualityRange('auto', 'auto')"))
        XCTAssertTrue(autoQuality.contains("const videoKey = () =>"))
        XCTAssertTrue(autoQuality.contains("const key = videoKey()"))
        XCTAssertTrue(PaneScripts.mediaPolicyScript(paneMuted: false, hoverVideo: true, hoverAudio: true).contains("hoverVideo: true, hoverAudio: true"))
        let userCSS = PaneScripts.userCSSScript(styles: [UserCSSStyle(urlRegex: "youtube", css: "body{color:red}")])
        XCTAssertTrue(userCSS.contains("data-tsv-usercss"))
        XCTAssertTrue(userCSS.contains("body{color:red}"))
        XCTAssertTrue(userCSS.contains("new RegExp(s.regex)"))
        XCTAssertTrue(PaneScripts.scheduledStartScript.contains("ytInitialPlayerResponse"))
        XCTAssertTrue(PaneScripts.scheduledStartScript.contains("liveBroadcastDetails"))
        XCTAssertTrue(PaneScripts.scheduledStartScript.contains("startTimestamp"))
        XCTAssertTrue(PaneScripts.scheduledStartScript.contains("scheduledStartTime"))
        XCTAssertTrue(PaneScripts.scheduledStartScript.contains("getPlayerResponse"))
        XCTAssertTrue(PaneScripts.scheduledStartScript.contains("locationVideoId"))
        let streamsScript = PaneScripts.youtubeSubscriptionStreamsScript
        XCTAssertTrue(streamsScript.contains("FEsubscriptions"))
        XCTAssertTrue(streamsScript.contains("SAPISIDHASH"))
        XCTAssertTrue(streamsScript.contains("upcomingEventData"))
        XCTAssertTrue(streamsScript.contains("ytcfg"))
        XCTAssertTrue(streamsScript.contains("youtubei/v1/browse"))
        XCTAssertTrue(streamsScript.contains("lockupViewModel"))
        XCTAssertTrue(streamsScript.contains("contentId"))
        XCTAssertTrue(streamsScript.contains("parseScheduledEpoch"))
        XCTAssertTrue(streamsScript.contains("contentMetadataViewModel"))
        XCTAssertTrue(streamsScript.contains("channelOf"))
        XCTAssertTrue(streamsScript.contains("FEsubscriptions"))
    }

    @MainActor
    func testMenuLocalization() {
        let original = ContextMenuLocalizer.language
        defer { ContextMenuLocalizer.language = original }
        ContextMenuLocalizer.language = .japanese
        XCTAssertEqual(ContextMenuLocalizer.localizedTitle("Copy", action: NSSelectorFromString("copy:")), "コピー")
        XCTAssertEqual(ContextMenuLocalizer.localizedTitle("Copy link URL", action: nil), "リンクのURLをコピー")
        XCTAssertEqual(ContextMenuLocalizer.localizedTitle("Copy Link Address", action: nil), "リンクのURLをコピー")
        XCTAssertEqual(ContextMenuLocalizer.localizedTitle("リンクのアドレスをコピー", action: nil), "リンクのURLをコピー")
        XCTAssertEqual(ContextMenuLocalizer.localizedTitle("Open Link in New Window", action: nil), "新しいウィンドウでリンクを開く")
        XCTAssertNil(ContextMenuLocalizer.localizedTitle("Unknown", action: nil))
    }

    func testAppLanguageMapping() {
        XCTAssertEqual(AppLanguage(index: 0), .automatic)
        XCTAssertEqual(AppLanguage(index: 1), .japanese)
        XCTAssertEqual(AppLanguage(index: 2), .english)
        XCTAssertEqual(AppLanguage(index: 9), .automatic)
        XCTAssertEqual(AppLanguage.english.index, 2)
        XCTAssertEqual(AppLanguage.english.localeIdentifier, "en_US")
        XCTAssertEqual(AppLanguage.japanese.localeIdentifier, "ja_JP")
        XCTAssertNil(AppLanguage.automatic.localeIdentifier)
        XCTAssertEqual(AppSettings(languageIndex: 2).language, .english)
    }

    func testAppearanceColorSchemeMapping() {
        XCTAssertNil(appearanceColorScheme(index: 0))
        XCTAssertEqual(appearanceColorScheme(index: 1), .light)
        XCTAssertEqual(appearanceColorScheme(index: 2), .dark)
        XCTAssertNil(appearanceColorScheme(index: 9))
    }

    func testLocalizedStringEnglish() {
        let en = Locale(identifier: "en_US")
        XCTAssertEqual(localizedString(.設定, locale: en), "Settings")
        XCTAssertEqual(localizedString(.ダウンロード(42), locale: en), "Downloading 42%")
        XCTAssertEqual(localizedString(.設定, locale: Locale(identifier: "ja_JP")), "設定")
        XCTAssertEqual(localizedString(.並び替え, locale: en), "Sort")
        XCTAssertEqual(localizedString(.配信予定時間の昇順で並び替え, locale: en), "Sort by Scheduled Start Time (Ascending)")
        XCTAssertEqual(localizedString(.配信予定時間の降順で並び替え, locale: en), "Sort by Scheduled Start Time (Descending)")
        XCTAssertEqual(localizedString(.配信予定時間の昇順で並び替え, locale: Locale(identifier: "ja_JP")), "配信予定時間の昇順で並び替え")
    }

    @MainActor
    func testMenuLocalizationEnglish() {
        let original = ContextMenuLocalizer.language
        defer { ContextMenuLocalizer.language = original }
        ContextMenuLocalizer.language = .english
        XCTAssertEqual(ContextMenuLocalizer.localizedTitle("Copy", action: NSSelectorFromString("copy:")), "Copy")
        XCTAssertEqual(ContextMenuLocalizer.localizedTitle("コピー", action: nil), "Copy")
        XCTAssertEqual(ContextMenuLocalizer.localizedTitle("Open Link in New Window", action: nil), "Open Link in New Window")
    }

    func testWebEditingShortcut() {
        XCTAssertEqual(WebEditingShortcut.action(characters: "v", alt: false, shift: false), NSSelectorFromString("paste:"))
        XCTAssertEqual(WebEditingShortcut.action(characters: "Z", alt: false, shift: true), NSSelectorFromString("redo:"))
        XCTAssertNil(WebEditingShortcut.action(characters: "v", alt: true, shift: false))
    }

    @MainActor
    func testPaneLoadGateGrantsOneAtATime() async {
        let gate = PaneLoadGate(holdTimeout: .seconds(5))
        let recorder = GrantRecorder()
        gate.request(id: PaneId(1)) { recorder.record(PaneId(1)) }
        gate.request(id: PaneId(2)) { recorder.record(PaneId(2)) }
        // 空いていれば即座に許可され、次は完了通知まで待つ。
        XCTAssertEqual(recorder.granted, [PaneId(1)])
        gate.finish(id: PaneId(1))
        XCTAssertEqual(recorder.granted, [PaneId(1), PaneId(2)])
    }

    @MainActor
    func testPaneLoadGateIgnoresFinishFromNonHolder() async {
        let gate = PaneLoadGate(holdTimeout: .seconds(5))
        let recorder = GrantRecorder()
        gate.request(id: PaneId(1)) { recorder.record(PaneId(1)) }
        gate.request(id: PaneId(2)) { recorder.record(PaneId(2)) }
        gate.finish(id: PaneId(2))
        XCTAssertEqual(recorder.granted, [PaneId(1)])
        gate.finish(id: PaneId(1))
        XCTAssertEqual(recorder.granted, [PaneId(1), PaneId(2)])
    }

    @MainActor
    func testPaneLoadGateTimeoutReleasesNext() async {
        let gate = PaneLoadGate(holdTimeout: .milliseconds(120))
        let recorder = GrantRecorder()
        gate.request(id: PaneId(1)) { recorder.record(PaneId(1)) }
        gate.request(id: PaneId(2)) { recorder.record(PaneId(2)) }
        XCTAssertEqual(recorder.granted, [PaneId(1)])
        // 完了通知がなくてもタイムアウトで次が許可される。
        await waitForGrant(recorder, PaneId(2))
        XCTAssertEqual(recorder.granted, [PaneId(1), PaneId(2)])
    }

    @MainActor
    func testPaneLoadGateCancelHolderGrantsNext() async {
        let gate = PaneLoadGate(holdTimeout: .seconds(5))
        let recorder = GrantRecorder()
        gate.request(id: PaneId(1)) { recorder.record(PaneId(1)) }
        gate.request(id: PaneId(2)) { recorder.record(PaneId(2)) }
        gate.cancel(id: PaneId(1))
        XCTAssertEqual(recorder.granted, [PaneId(1), PaneId(2)])
    }

    @MainActor
    func testPaneLoadGateCancelQueued() async {
        let gate = PaneLoadGate(holdTimeout: .seconds(5))
        let recorder = GrantRecorder()
        gate.request(id: PaneId(1)) { recorder.record(PaneId(1)) }
        gate.request(id: PaneId(2)) { recorder.record(PaneId(2)) }
        gate.request(id: PaneId(3)) { recorder.record(PaneId(3)) }
        gate.cancel(id: PaneId(2))
        gate.finish(id: PaneId(1))
        XCTAssertEqual(recorder.granted, [PaneId(1), PaneId(3)])
    }

    private func waitForGrant(_ recorder: GrantRecorder, _ id: PaneId, timeout: TimeInterval = 3) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !recorder.granted.contains(id), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }
}

/// 許可されたペインの並びを記録するテスト用の受け台。
private final class GrantRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [PaneId] = []

    func record(_ id: PaneId) {
        lock.lock()
        values.append(id)
        lock.unlock()
    }

    var granted: [PaneId] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }
}