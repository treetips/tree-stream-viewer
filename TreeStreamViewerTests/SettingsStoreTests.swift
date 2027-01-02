import XCTest
@testable import TreeStreamViewer

final class SettingsStoreTests: XCTestCase {
    private func tempStore() -> JsonSettingsStore {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("tree-stream-viewer-settings-\(UUID().uuidString).json")
        return JsonSettingsStore(path: url)
    }

    func testLoadMissingReturnsDefault() {
        let store = tempStore()
        XCTAssertEqual(store.load(), AppSettings())
    }

    func testSaveAndLoadRoundtripNormalizes() {
        let store = tempStore()
        defer { try? FileManager.default.removeItem(at: store.path) }
        store.save(AppSettings(pinnedURLs: ["youtube.com/@example", "not a url"],
                                appearanceIndex: 9, fontSizeIndex: 1, languageIndex: 1,
                                subtabColumns: 6))
        let loaded = store.load()
        XCTAssertEqual(loaded.pinnedURLs, ["https://youtube.com/@example"])
        XCTAssertEqual(loaded.appearanceIndex, 0)
        XCTAssertEqual(loaded.fontSizeIndex, 1)
        XCTAssertEqual(loaded.subtabColumns, 6)
    }

    func testSanitizeClamps() {
        let sanitized = JsonSettingsStore.sanitize(AppSettings(
            pinnedURLs: ["https://a.example/", "https://a.example/"],
            appearanceIndex: 5, fontSizeIndex: 9, languageIndex: 9))
        XCTAssertEqual(sanitized.pinnedURLs, ["https://a.example/"])
        XCTAssertEqual(sanitized.appearanceIndex, 0)
        XCTAssertEqual(sanitized.fontSizeIndex, 1)
        XCTAssertEqual(sanitized.languageIndex, 1)
    }

    func testSanitizeClampsNegativeIndices() {
        let sanitized = JsonSettingsStore.sanitize(AppSettings(
            pinnedURLs: [], appearanceIndex: -1, fontSizeIndex: -2, languageIndex: -1))
        XCTAssertEqual(sanitized.appearanceIndex, 0)
        XCTAssertEqual(sanitized.fontSizeIndex, 1)
        XCTAssertEqual(sanitized.languageIndex, 1)
    }

    func testSanitizeClampsSubtabColumns() {
        XCTAssertEqual(JsonSettingsStore.sanitize(AppSettings(subtabColumns: 0)).subtabColumns, 1)
        XCTAssertEqual(JsonSettingsStore.sanitize(AppSettings(subtabColumns: 99)).subtabColumns, 10)
        XCTAssertEqual(JsonSettingsStore.sanitize(AppSettings(subtabColumns: 6)).subtabColumns, 6)
    }

    func testSubtabColumnsDefaultAndLegacyDecode() {
        XCTAssertEqual(AppSettings().subtabColumns, 5)
        let legacy = try? JSONDecoder().decode(AppSettings.self, from: Data("{\"pinned_urls\":[]}".utf8))
        XCTAssertEqual(legacy?.subtabColumns, 5)
    }

    func testSanitizePreservesHoverSettings() {
        let sanitized = JsonSettingsStore.sanitize(AppSettings(
            hoverPreviewEnabled: false, hoverPreviewAudioEnabled: true))
        XCTAssertFalse(sanitized.hoverPreviewEnabled)
        XCTAssertTrue(sanitized.hoverPreviewAudioEnabled)
    }

    func testSanitizeKeepsManyPinnedURLs() {
        let urls = (0..<20).map { "https://pinned\($0).example/" }
        XCTAssertEqual(JsonSettingsStore.sanitize(AppSettings(pinnedURLs: urls)).pinnedURLs, urls)
    }

    func testWindowGeometryDefaultLegacyAndRoundtrip() {
        XCTAssertNil(AppSettings().windowGeometry)
        let legacy = try? JSONDecoder().decode(AppSettings.self, from: Data("{\"pinned_urls\":[]}".utf8))
        XCTAssertNil(legacy?.windowGeometry)

        let store = tempStore()
        defer { try? FileManager.default.removeItem(at: store.path) }
        let geometry = WindowGeometry(displayID: 2, x: 120, y: 80, width: 1440, height: 900)
        store.save(AppSettings(windowGeometry: geometry))
        XCTAssertEqual(store.load().windowGeometry, geometry)
    }

    func testWindowGeometrySanitizeDropsInvalid() {
        let valid = WindowGeometry(displayID: 1, x: 10, y: 20, width: 1200, height: 800)
        XCTAssertEqual(JsonSettingsStore.sanitize(AppSettings(windowGeometry: valid)).windowGeometry, valid)
        let tooSmall = WindowGeometry(displayID: 1, x: 10, y: 20, width: 500, height: 400)
        XCTAssertNil(JsonSettingsStore.sanitize(AppSettings(windowGeometry: tooSmall)).windowGeometry)
        let nonFinite = WindowGeometry(displayID: 1, x: .nan, y: 20, width: 1200, height: 800)
        XCTAssertNil(JsonSettingsStore.sanitize(AppSettings(windowGeometry: nonFinite)).windowGeometry)
    }

    func testAutomationSettingsDefaultsLegacySanitizeAndRoundtrip() {
        let defaults = AppSettings()
        XCTAssertFalse(defaults.autoRatingEnabled)
        XCTAssertEqual(defaults.autoRatingIntervalMinutes, 15)
        XCTAssertEqual(defaults.autoRatingChoiceIndex, 0)

        let legacy = try? JSONDecoder().decode(AppSettings.self, from: Data("{\"pinned_urls\":[]}".utf8))
        XCTAssertEqual(legacy?.autoRatingChoiceIndex, 0)

        let invalid = AppSettings(
            autoRatingEnabled: true, autoRatingIntervalMinutes: 65, autoRatingChoiceIndex: 3)
        let sanitized = JsonSettingsStore.sanitize(invalid)
        XCTAssertEqual(sanitized.autoRatingIntervalMinutes, 15)
        XCTAssertEqual(sanitized.autoRatingChoiceIndex, 0)

        let store = tempStore()
        defer { try? FileManager.default.removeItem(at: store.path) }
        store.save(AppSettings(autoRatingEnabled: true, autoRatingIntervalMinutes: 30,
                               autoRatingChoiceIndex: 1))
        let loaded = store.load()
        XCTAssertTrue(loaded.autoRatingEnabled)
        XCTAssertEqual(loaded.autoRatingIntervalMinutes, 30)
        XCTAssertEqual(loaded.autoRatingChoiceIndex, 1)
    }

    func testMemorySettingsDefaultsLegacySanitizeAndRoundtrip() {
        let defaults = AppSettings()
        XCTAssertEqual(defaults.hiddenPaneDiscardMinutes, 15)
        XCTAssertEqual(defaults.periodicPurgeMinutes, 0)

        let legacy = try? JSONDecoder().decode(AppSettings.self, from: Data("{\"pinned_urls\":[]}".utf8))
        XCTAssertEqual(legacy?.hiddenPaneDiscardMinutes, 15)
        XCTAssertEqual(legacy?.periodicPurgeMinutes, 0)

        let invalid = AppSettings(hiddenPaneDiscardMinutes: -1, periodicPurgeMinutes: 1441)
        let sanitized = JsonSettingsStore.sanitize(invalid)
        XCTAssertEqual(sanitized.hiddenPaneDiscardMinutes, 0)
        XCTAssertEqual(sanitized.periodicPurgeMinutes, 0)
        XCTAssertEqual(AppSettings(hiddenPaneDiscardMinutes: 1440, periodicPurgeMinutes: 5).hiddenPaneDiscardMinutes, 1440)

        let store = tempStore()
        defer { try? FileManager.default.removeItem(at: store.path) }
        store.save(AppSettings(hiddenPaneDiscardMinutes: 30, periodicPurgeMinutes: 10))
        let loaded = store.load()
        XCTAssertEqual(loaded.hiddenPaneDiscardMinutes, 30)
        XCTAssertEqual(loaded.periodicPurgeMinutes, 10)
    }

    @MainActor
    func testResolvedWindowFrameClampsToVisibleArea() {
        let geometry = WindowGeometry(displayID: 999_999, x: -100_000, y: -100_000, width: 9_999, height: 9_999)
        let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1600, height: 1000)
        let resolved = resolvedWindowFrame(for: geometry)
        XCTAssertEqual(resolved.origin.x, visible.minX)
        XCTAssertEqual(resolved.origin.y, visible.minY)
        XCTAssertEqual(resolved.width, visible.width)
        XCTAssertEqual(resolved.height, visible.height)
    }

    func testSessionSanitizeKeepsManyURLs() {
        let urls = (0..<20).map { "https://subtab\($0).example/" }
        XCTAssertEqual(JsonSessionStore.sanitize(TabSession(subtabURLs: urls)).subtabURLs, urls)
    }

    func testSessionSanitizeNormalizesAndClamps() {
        let sanitized = JsonSessionStore.sanitize(TabSession(
            subtabURLs: ["example.com/a", "not a url", "example.com/a"], activeIndex: -5))
        XCTAssertEqual(sanitized.subtabURLs, ["https://example.com/a", "https://example.com/a"])
        XCTAssertEqual(sanitized.activeIndex, -1)
    }

    func testSessionSaveLoadRoundtrip() {
        let url = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("tree-stream-viewer-session-\(UUID().uuidString).json")
        let store = JsonSessionStore(path: url)
        defer { try? FileManager.default.removeItem(at: url) }
        store.save(TabSession(subtabURLs: ["https://a.example/", "https://b.example/"], activeIndex: 3))
        XCTAssertEqual(store.load(), TabSession(subtabURLs: ["https://a.example/", "https://b.example/"], activeIndex: 3))
    }

    func testUserCSSSaveLoadRoundtripAndSanitize() {
        let url = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("tree-stream-viewer-usercss-\(UUID().uuidString).json")
        let store = JsonUserCSSStore(path: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let valid = UserCSSStyle(name: "dark", urlRegex: "youtube\\.com/feed", css: "body{background:#000}", enabled: true)
        let invalid = UserCSSStyle(name: "bad", urlRegex: "[", css: "x{}", enabled: true)
        store.save([valid, invalid, valid])
        // 不正な正規表現のエントリは保持し、重複するIDだけを落とす。
        XCTAssertEqual(store.load(), [valid, invalid])
    }
}
