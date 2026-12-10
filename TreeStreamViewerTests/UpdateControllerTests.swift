import XCTest
@testable import TreeStreamViewer

final class StubUpdater: AppUpdater, @unchecked Sendable {
    func checkForUpdate() async throws -> UpdateInfo? { nil }
    func installUpdates(_ info: UpdateInfo) -> AsyncStream<InstallEvent> {
        AsyncStream { continuation in
            continuation.yield(.failed("stub"))
            continuation.finish()
        }
    }
    func launchApp(_ app: URL) throws {}
    func restore(_ placement: AppPlacement) throws {}
    func cleanupBackups() {}
}

@MainActor
final class UpdateControllerTests: XCTestCase {
    private func info() -> UpdateInfo {
        UpdateInfo(version: "0.2.0", url: "https://example.com/app.zip", sha256: String(repeating: "a", count: 64))
    }

    func testPhaseLabels() {
        XCTAssertEqual(InstallPhase.downloading(received: 42, total: 100).label, "ダウンロード 42%")
        XCTAssertEqual(InstallPhase.downloading(received: 0, total: nil).label, "ダウンロード中")
        XCTAssertEqual(InstallPhase.verifying.statusLabel, "ダウンロードを検証中")
        XCTAssertEqual(InstallPhase.extracting.statusLabel, "展開中")
        XCTAssertEqual(InstallPhase.placing.statusLabel, "アプリを配置中")
        XCTAssertEqual(InstallPhase.downloading(received: 50, total: 100).percent ?? -1, 50, accuracy: 0.001)
        XCTAssertNil(InstallPhase.verifying.percent)
    }

    func testDismissAvailableKeepsState() async throws {
        let controller = UpdateController(appUpdater: StubUpdater())
        // 状態を直接組み立てる代わりに、公開APIで検証できる範囲をテストする。
        XCTAssertFalse(controller.hasAppUpdate)
        XCTAssertEqual(controller.availableUpdateLabel, nil)
        controller.dismissNotification()
        XCTAssertFalse(controller.isBusy)
    }

    func testAvailableMessage() {
        XCTAssertEqual(UpdateController.appUpdateAvailableMessage(version: "1.2.3"), "アプリを v1.2.3 にアップデートできます。")
    }

    /// 更新がある状態を返すスタブで、通知を閉じた後もダイアログを開けることを確認する。
    func testOpenAvailableDialogAfterDismissingNotification() async throws {
        final class AvailableUpdater: AppUpdater, @unchecked Sendable {
            func checkForUpdate() async throws -> UpdateInfo? {
                UpdateInfo(version: "0.2.0", url: "https://example.com/app.zip", sha256: String(repeating: "a", count: 64))
            }
            func installUpdates(_ info: UpdateInfo) -> AsyncStream<InstallEvent> { AsyncStream { $0.yield(.failed("stub")); $0.finish() } }
            func launchApp(_ app: URL) throws {}
            func restore(_ placement: AppPlacement) throws {}
            func cleanupBackups() {}
        }
        let controller = UpdateController(appUpdater: AvailableUpdater())
        controller.checkBackground()
        for _ in 0..<100 where !controller.hasAppUpdate {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(controller.hasAppUpdate)
        controller.dismissNotification()
        controller.openAvailableDialog()
        XCTAssertNotNil(controller.alert)
    }

    /// UpdateControllerの変更がViewModel経由で転送されることを確認する。
    func testViewModelForwardsUpdateControllerChanges() {
        let store = JsonSettingsStore(path: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("tsv-forward-\(UUID().uuidString).json"))
        let viewModel = AppViewModel(settingsStore: store, appUpdater: StubUpdater())
        let exp = expectation(description: "forwarded")
        exp.assertForOverFulfill = false
        let cancellable = viewModel.objectWillChange.sink { _ in exp.fulfill() }
        defer { cancellable.cancel() }
        viewModel.updateController.checkBackground()
        wait(for: [exp], timeout: 5)
    }

    /// ダウンロードボタンから確認ダイアログなしでインストールが始まることを確認する。
    func testInstallAvailableUpdateStartsDirectly() async throws {
        final class AvailableUpdater: AppUpdater, @unchecked Sendable {
            func checkForUpdate() async throws -> UpdateInfo? {
                UpdateInfo(version: "0.2.0", url: "https://example.com/app.zip", sha256: String(repeating: "a", count: 64))
            }
            func installUpdates(_ info: UpdateInfo) -> AsyncStream<InstallEvent> { AsyncStream { $0.yield(.failed("stub")); $0.finish() } }
            func launchApp(_ app: URL) throws {}
            func restore(_ placement: AppPlacement) throws {}
            func cleanupBackups() {}
        }
        let controller = UpdateController(appUpdater: AvailableUpdater())
        controller.checkBackground()
        for _ in 0..<100 where !controller.hasAppUpdate {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(controller.hasAppUpdate)
        controller.installAvailableUpdate()
        XCTAssertNil(controller.alert)
        for _ in 0..<100 {
            if case .failed = controller.state { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        guard case .failed = controller.state else {
            return XCTFail("インストールが開始されませんでした: \(controller.state)")
        }
    }
}
