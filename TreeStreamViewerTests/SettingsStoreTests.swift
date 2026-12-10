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
                                appearanceIndex: 9, fontSizeIndex: 1, languageIndex: 1))
        let loaded = store.load()
        XCTAssertEqual(loaded.pinnedURLs, ["https://youtube.com/@example"])
        XCTAssertEqual(loaded.appearanceIndex, 0)
        XCTAssertEqual(loaded.fontSizeIndex, 1)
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
}