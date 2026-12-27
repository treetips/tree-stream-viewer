import Combine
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

final class ResultUpdater: AppUpdater, @unchecked Sendable {
    private let result: UpdateInfo?
    init(result: UpdateInfo?) { self.result = result }
    func checkForUpdate() async throws -> UpdateInfo? { result }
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

    /// 手動確認で更新が無い場合はダイアログを出さず、ピルとAboutの状態だけを更新する。
    func testManualCheckWithoutUpdateShowsNoDialog() async throws {
        let controller = UpdateController(appUpdater: StubUpdater())
        controller.checkManually()
        for _ in 0..<100 where controller.state != .upToDate {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(controller.state, .upToDate)
        XCTAssertNil(controller.alert)
        XCTAssertTrue(controller.noUpdateVisible)
    }

    /// 手動確認で更新が有る場合もダイアログを出さず、状態とピルだけを更新する。
    func testManualCheckWithUpdateShowsNoDialog() async throws {
        let controller = UpdateController(appUpdater: ResultUpdater(result: info()))
        controller.checkManually()
        for _ in 0..<100 where !controller.hasAppUpdate {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(controller.hasAppUpdate)
        XCTAssertNil(controller.alert)
        controller.dismissNotification()
        XCTAssertFalse(controller.isNotificationVisible)
        XCTAssertTrue(controller.hasAppUpdate)
    }

    /// UpdateControllerの変更がViewModel経由で転送されることを確認する。
    func testViewModelForwardsUpdateControllerChanges() {
        let store = JsonSettingsStore(path: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("tsv-forward-\(UUID().uuidString).json"))
        let sessionStore = JsonSessionStore(path: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("tsv-forward-session-\(UUID().uuidString).json"))
        let viewModel = AppViewModel(settingsStore: store, appUpdater: StubUpdater(), sessionStore: sessionStore, userCSSStore: JsonUserCSSStore(path: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).appendingPathComponent("tsv-usercss-\(UUID().uuidString).json")))
        let exp = expectation(description: "forwarded")
        exp.assertForOverFulfill = false
        let cancellable = viewModel.objectWillChange.sink { _ in exp.fulfill() }
        defer { cancellable.cancel() }
        viewModel.updateController.checkBackground()
        wait(for: [exp], timeout: 5)
    }

    /// ダウンロードボタンから確認ダイアログなしでインストールが始まることを確認する。
    func testInstallAvailableUpdateStartsDirectly() async throws {
        let controller = UpdateController(appUpdater: ResultUpdater(result: info()))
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

    /// 前回のサブタブとアクティブタブが起動時に復元されることを確認する。
    func testRestoreSessionRestoresSubtabsAndActive() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let settingsStore = JsonSettingsStore(path: dir.appendingPathComponent("tsv-restore-settings-\(UUID().uuidString).json"))
        let sessionStore = JsonSessionStore(path: dir.appendingPathComponent("tsv-restore-session-\(UUID().uuidString).json"))
        sessionStore.save(TabSession(subtabURLs: ["https://a.example/", "https://b.example/"], activeIndex: 1))
        let viewModel = AppViewModel(settingsStore: settingsStore, appUpdater: StubUpdater(), sessionStore: sessionStore, userCSSStore: JsonUserCSSStore(path: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).appendingPathComponent("tsv-usercss-\(UUID().uuidString).json")))
        XCTAssertEqual(viewModel.subtabs.count, 2)
        XCTAssertEqual(viewModel.pane(id: viewModel.subtabs[0])?.currentURL, "https://a.example/")
        XCTAssertEqual(viewModel.pane(id: viewModel.subtabs[1])?.currentURL, "https://b.example/")
        XCTAssertEqual(viewModel.activePaneID, viewModel.subtabs[1])
    }

    /// サブタブの追加とアクティブ化でセッションが保存されることを確認する。
    func testSessionSavedOnSubtabChanges() async throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let settingsStore = JsonSettingsStore(path: dir.appendingPathComponent("tsv-save-settings-\(UUID().uuidString).json"))
        let sessionStore = JsonSessionStore(path: dir.appendingPathComponent("tsv-save-session-\(UUID().uuidString).json"))
        let viewModel = AppViewModel(settingsStore: settingsStore, appUpdater: StubUpdater(), sessionStore: sessionStore, userCSSStore: JsonUserCSSStore(path: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).appendingPathComponent("tsv-usercss-\(UUID().uuidString).json")))
        let id = viewModel.createSubtab(url: "https://a.example/")
        viewModel.activatePane(id, focus: false)
        try await Task.sleep(nanoseconds: 700_000_000)
        let saved = sessionStore.load()
        XCTAssertEqual(saved.subtabURLs, ["https://a.example/"])
        XCTAssertEqual(saved.activeIndex, 0)
    }

    /// 無効なURLのサブタブを挟んでもアクティブ位置がずれないことを確認する。
    func testSessionSaveAdjustsActiveIndexForInvalidURLs() async throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let settingsStore = JsonSettingsStore(path: dir.appendingPathComponent("tsv-adj-settings-\(UUID().uuidString).json"))
        let sessionStore = JsonSessionStore(path: dir.appendingPathComponent("tsv-adj-session-\(UUID().uuidString).json"))
        let viewModel = AppViewModel(settingsStore: settingsStore, appUpdater: StubUpdater(), sessionStore: sessionStore, userCSSStore: JsonUserCSSStore(path: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).appendingPathComponent("tsv-usercss-\(UUID().uuidString).json")))
        let first = viewModel.createSubtab(url: "https://a.example/")
        let second = viewModel.createSubtab(url: "https://b.example/")
        viewModel.pane(id: first)?.updateCurrentURL("about:blank")
        viewModel.activatePane(second, focus: false)
        try await Task.sleep(nanoseconds: 700_000_000)
        let saved = sessionStore.load()
        XCTAssertEqual(saved.subtabURLs, ["https://b.example/"])
        XCTAssertEqual(saved.activeIndex, 0)
    }

    /// サブタブの列数設定が即時に保存され、範囲外の値が丸められることを確認する。
    func testSubtabColumnsSettingPersistsAndClamps() {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let settingsStore = JsonSettingsStore(path: dir.appendingPathComponent("tsv-columns-settings-\(UUID().uuidString).json"))
        let viewModel = AppViewModel(settingsStore: settingsStore,
                                     appUpdater: StubUpdater(),
                                     sessionStore: JsonSessionStore(path: dir.appendingPathComponent("tsv-columns-session-\(UUID().uuidString).json")),
                                     userCSSStore: JsonUserCSSStore(path: dir.appendingPathComponent("tsv-columns-usercss-\(UUID().uuidString).json")))
        XCTAssertEqual(viewModel.subtabColumns, 5)
        viewModel.subtabColumns = 6
        XCTAssertEqual(settingsStore.load().subtabColumns, 6)
        viewModel.subtabColumns = 99
        XCTAssertEqual(viewModel.subtabColumns, 10)
        XCTAssertEqual(settingsStore.load().subtabColumns, 10)
    }

    /// リダイレクトでURLが変わったとき、そのURLがセッションへ保存されることを確認する。
    func testSessionSavedWhenPaneURLChanges() async throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let settingsStore = JsonSettingsStore(path: dir.appendingPathComponent("tsv-redirect-settings-\(UUID().uuidString).json"))
        let sessionStore = JsonSessionStore(path: dir.appendingPathComponent("tsv-redirect-session-\(UUID().uuidString).json"))
        let viewModel = AppViewModel(
            settingsStore: settingsStore,
            appUpdater: StubUpdater(),
            sessionStore: sessionStore,
            userCSSStore: JsonUserCSSStore(path: dir.appendingPathComponent("tsv-redirect-usercss-\(UUID().uuidString).json")))
        let id = viewModel.createSubtab(url: "https://a.example/original")
        viewModel.pane(id: id)?.updateCurrentURL("https://b.example/redirected")
        try await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertEqual(sessionStore.load().subtabURLs, ["https://b.example/redirected"])
    }

    /// サブタブは固定の上限なしで追加できることを確認する。
    func testManySubtabsHaveNoLimit() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let viewModel = AppViewModel(
            settingsStore: JsonSettingsStore(path: dir.appendingPathComponent("tsv-many-settings-\(UUID().uuidString).json")),
            appUpdater: StubUpdater(),
            sessionStore: JsonSessionStore(path: dir.appendingPathComponent("tsv-many-session-\(UUID().uuidString).json")),
            userCSSStore: JsonUserCSSStore(path: dir.appendingPathComponent("tsv-many-usercss-\(UUID().uuidString).json")))
        for index in 0..<24 {
            viewModel.createSubtab(url: "https://tab\(index).example/")
        }
        XCTAssertEqual(viewModel.subtabs.count, 24)
        XCTAssertEqual(viewModel.panes.count, 24)
    }

    /// 再起動は新しいアプリの起動を成功させてから旧プロセスを終了する。
    func testRelaunchLaunchesNewAppThenQuits() async throws {
        let app = URL(fileURLWithPath: "/Applications/TreeStreamViewer.app")
        let rollback = AppPlacement(target: app, destination: app, targetBackup: nil, destinationBackup: nil)
        var order: [String] = []
        let updater = RelaunchUpdater(info: info(), events: [.installed(app: app, rollback: rollback)])
        updater.onLaunch = { order.append("launch") }
        let controller = UpdateController(appUpdater: updater)
        controller.checkBackground()
        for _ in 0..<100 where !controller.hasAppUpdate {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        controller.installAvailableUpdate()
        for _ in 0..<100 {
            if case .installed = controller.state { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        guard case .installed = controller.state else {
            return XCTFail("配置完了状態になっていません: \(controller.state)")
        }
        controller.relaunch { order.append("quit") }
        XCTAssertEqual(order, ["launch", "quit"])
        XCTAssertTrue(controller.isRelaunching)
        controller.relaunch { order.append("quit2") }
        XCTAssertEqual(order, ["launch", "quit"])
        XCTAssertEqual(updater.launched, [app])
        XCTAssertTrue(updater.restored.isEmpty)
        XCTAssertNil(controller.alert)
    }

    /// 新しいアプリの起動に失敗した場合は旧アプリへ復元し、終了しない。
    func testRelaunchFailureRestoresAndDoesNotQuit() async throws {
        let app = URL(fileURLWithPath: "/Applications/TreeStreamViewer.app")
        let rollback = AppPlacement(target: app, destination: app, targetBackup: nil, destinationBackup: nil)
        let updater = RelaunchUpdater(info: info(), events: [.installed(app: app, rollback: rollback)])
        updater.launchError = AppUpdaterError.message("起動失敗")
        let controller = UpdateController(appUpdater: updater)
        controller.checkBackground()
        for _ in 0..<100 where !controller.hasAppUpdate {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        controller.installAvailableUpdate()
        for _ in 0..<100 {
            if case .installed = controller.state { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        guard case .installed = controller.state else {
            return XCTFail("配置完了状態になっていません: \(controller.state)")
        }
        var quit = false
        controller.relaunch { quit = true }
        XCTAssertFalse(quit)
        XCTAssertEqual(updater.restored, [rollback])
        guard case .failed = controller.state else {
            return XCTFail("失敗状態になっていません: \(controller.state)")
        }
        XCTAssertNotNil(controller.alert)
    }

    /// ユーザーCSSの追加・削除で保存に反映されることを確認する。
    func testUserCSSAddAndRemovePersist() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let settingsStore = JsonSettingsStore(path: dir.appendingPathComponent("tsv-uc-settings-\(UUID().uuidString).json"))
        let sessionStore = JsonSessionStore(path: dir.appendingPathComponent("tsv-uc-session-\(UUID().uuidString).json"))
        let userCSSStore = JsonUserCSSStore(path: dir.appendingPathComponent("tsv-uc-usercss-\(UUID().uuidString).json"))
        let viewModel = AppViewModel(settingsStore: settingsStore, appUpdater: StubUpdater(), sessionStore: sessionStore, userCSSStore: userCSSStore)
        let style = viewModel.addUserCSSStyle()
        XCTAssertEqual(userCSSStore.load().map(\.id), [style.id])
        viewModel.removeUserCSSStyle(id: style.id)
        XCTAssertTrue(userCSSStore.load().isEmpty)
    }
}

final class RelaunchUpdater: AppUpdater, @unchecked Sendable {
    private let infoValue: UpdateInfo
    private let installEvents: [InstallEvent]
    var launchError: Error?
    var onLaunch: (() -> Void)?
    private(set) var launched: [URL] = []
    private(set) var restored: [AppPlacement] = []

    init(info: UpdateInfo, events: [InstallEvent]) {
        self.infoValue = info
        self.installEvents = events
    }

    func checkForUpdate() async throws -> UpdateInfo? { infoValue }

    func installUpdates(_ info: UpdateInfo) -> AsyncStream<InstallEvent> {
        let events = installEvents
        return AsyncStream { continuation in
            for event in events { continuation.yield(event) }
            continuation.finish()
        }
    }

    func launchApp(_ app: URL) throws {
        if let launchError { throw launchError }
        launched.append(app)
        onLaunch?()
    }

    func restore(_ placement: AppPlacement) throws {
        restored.append(placement)
    }

    func cleanupBackups() {}
}
