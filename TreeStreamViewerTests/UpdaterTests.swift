import XCTest
@testable import TreeStreamViewer

final class UpdaterTests: XCTestCase {
    func testValidateInfo() {
        XCTAssertNoThrow(try GitHubAppUpdater.validate(info: UpdateInfo(
            version: "0.2.0", url: "https://example.com/app.zip", sha256: String(repeating: "a", count: 64))))
        XCTAssertThrowsError(try GitHubAppUpdater.validate(info: UpdateInfo(
            version: "x", url: "https://example.com/app.zip", sha256: String(repeating: "a", count: 64))))
        XCTAssertThrowsError(try GitHubAppUpdater.validate(info: UpdateInfo(
            version: "0.2.0", url: "http://example.com/app.zip", sha256: String(repeating: "a", count: 64))))
        XCTAssertThrowsError(try GitHubAppUpdater.validate(info: UpdateInfo(
            version: "0.2.0", url: "https://example.com/app.zip", sha256: "short")))
    }

    func testStaleBackup() {
        let now: UInt64 = 100_000_000_000
        XCTAssertTrue(GitHubAppUpdater.isStaleAppBackup(
            name: ".tree-stream-viewer-backup-Old.app.backup-10000000", nowNanos: now))
        XCTAssertFalse(GitHubAppUpdater.isStaleAppBackup(
            name: ".tree-stream-viewer-backup-Old.app.backup-99999999999", nowNanos: now))
        XCTAssertFalse(GitHubAppUpdater.isStaleAppBackup(name: "something", nowNanos: now))
    }

    private func makeFakeApp(in root: URL, name: String) throws -> URL {
        let app = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents/MacOS", isDirectory: true),
                                                  withIntermediateDirectories: true)
        try "fake".write(to: app.appendingPathComponent("Contents/MacOS/app"), atomically: true, encoding: .utf8)
        return app
    }

    func testReplaceExistingAppBundle() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tsv-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let target = try makeFakeApp(in: root, name: "TreeStreamViewer.app")
        let newApp = try makeFakeApp(in: root.appendingPathComponent("new", isDirectory: true), name: "TreeStreamViewer.app")
        let backup = try GitHubAppUpdater.replaceApp(target: target, newApp: newApp)
        XCTAssertTrue(FileManager.default.fileExists(atPath: backup.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.path))
    }

    func testMigratesToBundleName() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tsv-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let target = try makeFakeApp(in: root, name: "OldName.app")
        let newApp = try makeFakeApp(in: root.appendingPathComponent("new", isDirectory: true), name: "TreeStreamViewer.app")
        let placement = try GitHubAppUpdater.placeApp(target: target, newApp: newApp)
        XCTAssertEqual(placement.destination.lastPathComponent, "TreeStreamViewer.app")
        XCTAssertTrue(FileManager.default.fileExists(atPath: placement.destination.path))
        XCTAssertNotNil(placement.targetBackup)
    }

    func testFindAppBundle() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tsv-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try makeFakeApp(in: root, name: "TreeStreamViewer.app")
        XCTAssertEqual(GitHubAppUpdater.findAppBundle(in: root)?.resolvingSymlinksInPath().path, app.resolvingSymlinksInPath().path)
    }

    func testRelaunchScriptWaitsForProcessExitBeforeOpening() {
        let script = GitHubAppUpdater.relaunchScript
        XCTAssertTrue(script.contains("kill -0 \"$1\""))
        XCTAssertTrue(script.contains("/usr/bin/open -n \"$2\""))
        // 待機の上限を設け、無限に残るヘルパーにならないこと。
        XCTAssertTrue(script.contains("\"$n\" -lt 100"))
    }

    func testAppBundleForExecutable() {
        let exe = URL(fileURLWithPath: "/Applications/TreeStreamViewer.app/Contents/MacOS/TreeStreamViewer")
        XCTAssertEqual(GitHubAppUpdater.appBundle(forExecutable: exe)?.lastPathComponent, "TreeStreamViewer.app")
        XCTAssertNil(GitHubAppUpdater.appBundle(forExecutable: URL(fileURLWithPath: "/usr/bin/swift")))
    }
}