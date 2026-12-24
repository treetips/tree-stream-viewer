// アプリ本体の更新確認・ダウンロード・配置。
//
// GitHub Releases の update-info.json を取得し、実行中のバージョンより新しければ
// 配布ZIPをダウンロードして .app を置き換える。

import CryptoKit
import Foundation

public enum AppUpdaterError: LocalizedError {
    case message(String)
    public var errorDescription: String? {
        switch self { case let .message(m): return m }
    }
}

/// GitHub Releases を配布元とする更新実装。
nonisolated public final class GitHubAppUpdater: AppUpdater, @unchecked Sendable {
    public static let updateInfoURL = "https://github.com/treetips/tree-stream-viewer/releases/latest/download/update-info.json"

    private let downloadSession: URLSession
    private let infoSession: URLSession

    /// 表示言語。ViewModelが設定変更時に伝える。メインスレッドから書き換え、
    /// detachedタスクからも読むため、ロックで保護する。
    private let languageLock = NSLock()
    private var _language: AppLanguage = .japanese
    public var language: AppLanguage {
        get {
            languageLock.lock()
            defer { languageLock.unlock() }
            return _language
        }
        set {
            languageLock.lock()
            _language = newValue
            languageLock.unlock()
        }
    }

    private var locale: Locale { appLocale(for: language) }

    private func localized(_ resource: LocalizedStringResource) -> String {
        localizedString(resource, locale: locale)
    }

    private func message(_ resource: LocalizedStringResource) -> AppUpdaterError {
        AppUpdaterError.message(localized(resource))
    }

    private static func staticMessage(_ language: AppLanguage, _ resource: LocalizedStringResource) -> AppUpdaterError {
        AppUpdaterError.message(localizedString(resource, locale: appLocale(for: language)))
    }

    public init() {
        let infoConfig = URLSessionConfiguration.ephemeral
        infoConfig.timeoutIntervalForRequest = 10
        self.infoSession = URLSession(configuration: infoConfig)
        let downloadConfig = URLSessionConfiguration.ephemeral
        downloadConfig.timeoutIntervalForRequest = 30 * 60
        self.downloadSession = URLSession(configuration: downloadConfig)
    }

    // MARK: - 確認

    public func checkForUpdate() async throws -> UpdateInfo? {
        let info = try await fetchUpdateInfo()
        let current = try currentVersion()
        guard let latest = AppVersionNumber(parse: info.version) else {
            throw message(.更新情報のバージョン（）を読み取れませんでした(info.version))
        }
        return latest > current ? info : nil
    }

    public func currentVersion() throws -> AppVersionNumber {
        let value = AppInfo.version
        guard let version = AppVersionNumber(parse: value) else {
            throw message(.現在のアプリバージョン（）を読み取れませんでした(value))
        }
        return version
    }

    static var updateInfoURLString: String {
        ProcessInfo.processInfo.environment["TSV_UPDATE_INFO_URL"] ?? updateInfoURL
    }

    func fetchUpdateInfo() async throws -> UpdateInfo {
        let urlString = Self.updateInfoURLString
        guard let url = URL(string: urlString) else {
            throw message(.更新情報のUrlが不正です)
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await infoSession.data(from: url)
        } catch {
            throw message(.更新情報を取得できませんでした（）(urlString, error.localizedDescription))
        }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw message(.更新情報がHttpを返しました（）(http.statusCode, urlString))
        }
        guard data.count <= 64 * 1024 else {
            throw message(.更新情報が大きすぎます)
        }
        do {
            let info = try JSONDecoder().decode(UpdateInfo.self, from: data)
            try Self.validate(info: info, language: language)
            return info
        } catch let error as AppUpdaterError {
            throw error
        } catch {
            throw message(.更新情報の形式が正しくありません(error.localizedDescription))
        }
    }

    public static func validate(info: UpdateInfo, language: AppLanguage = .japanese) throws {
        if AppVersionNumber(parse: info.version) == nil {
            throw staticMessage(language, .更新情報のバージョン（）が不正です(info.version))
        }
        if !info.url.hasPrefix("https://") {
            throw staticMessage(language, .更新情報の配布元がHttpsではありません)
        }
        if info.sha256.count != 64 || !info.sha256.allSatisfy({ $0.isHexDigit }) {
            throw staticMessage(language, .更新情報のチェックサムが不正です)
        }
    }

    // MARK: - インストール

    public func installUpdates(_ info: UpdateInfo) -> AsyncStream<InstallEvent> {
        AsyncStream { continuation in
            let task = Task.detached(priority: .userInitiated) { [self] in
                let outcome: Result<InstallOutcome, Error>
                do {
                    outcome = .success(try await installInner(info: info, yieldEvent: { continuation.yield($0) }))
                } catch {
                    outcome = .failure(error)
                }
                switch outcome {
                case let .success(.installed(rollback)):
                    continuation.yield(.installed(app: rollback.destination, rollback: rollback))
                case let .success(.revealed(app)):
                    continuation.yield(.revealed(app: app))
                case let .failure(error):
                    continuation.yield(.failed(error.localizedDescription))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private enum InstallOutcome {
        case installed(AppPlacement)
        case revealed(URL)
    }

    private func installInner(info: UpdateInfo, yieldEvent: @escaping (InstallEvent) -> Void) async throws -> InstallOutcome {
        let runningApp = Self.runningAppBundle()
        let fileManager = FileManager.default
        let workDir: URL
        if let runningApp, let parent = runningApp.parentDirectory {
            workDir = parent.appendingPathComponent(".tree-stream-viewer-update-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        } else {
            workDir = fileManager.temporaryDirectory
                .appendingPathComponent("tree-stream-viewer-update-\(ProcessInfo.processInfo.processIdentifier)-\(Self.unixNanos())", isDirectory: true)
        }
        try? fileManager.removeItem(at: workDir)
        do {
            try fileManager.createDirectory(at: workDir, withIntermediateDirectories: true)
        } catch {
            throw message(.更新用の一時ディレクトリを作成できません(error.localizedDescription))
        }
        defer {
            // Revealed の場合は Finder で確認してもらうため残す（ここでは常に消す分岐を outcome で制御する）。
        }
        let result: Result<InstallOutcome, Error>
        do {
            result = .success(try await installInWorkDir(info: info, runningApp: runningApp, workDir: workDir, yieldEvent: yieldEvent))
        } catch {
            result = .failure(error)
        }
        switch result {
        case .success(.installed), .failure:
            try? fileManager.removeItem(at: workDir)
        case .success(.revealed):
            break
        }
        return try result.get()
    }

    private func installInWorkDir(info: UpdateInfo, runningApp: URL?, workDir: URL,
                                  yieldEvent: @escaping (InstallEvent) -> Void) async throws -> InstallOutcome {
        let zipPath = workDir.appendingPathComponent("update.zip")
        let actual = try await downloadUpdate(info: info, destination: zipPath, yieldEvent: yieldEvent)
        yieldEvent(.verifying)
        if actual.caseInsensitiveCompare(info.sha256) != .orderedSame {
            throw message(.更新Zipのチェックサムが一致しません)
        }
        yieldEvent(.extracting)
        let extractDir = workDir.appendingPathComponent("extracted", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)
        } catch {
            throw message(.更新Zipの展開先を作成できません(error.localizedDescription))
        }
        try Self.runCommand("/usr/bin/ditto", ["-x", "-k", zipPath.path, extractDir.path], language: language)
        guard let newApp = Self.findAppBundle(in: extractDir) else {
            throw message(.更新Zipにアプリケーションバンドルが含まれていません)
        }
        try Self.verifyApp(newApp, language: language)
        if let runningApp {
            yieldEvent(.placing)
            let placement = try Self.placeApp(target: runningApp, newApp: newApp, language: language)
            return .installed(placement)
        }
        return .revealed(newApp)
    }

    private func downloadUpdate(info: UpdateInfo, destination: URL,
                                yieldEvent: @escaping (InstallEvent) -> Void) async throws -> String {
        guard let url = URL(string: info.url) else {
            throw message(.更新ZipのUrlが不正です(info.url))
        }
        var lastError = ""
        let maxRetries = 3
        for attempt in 0...maxRetries {
            try? FileManager.default.removeItem(at: destination)
            yieldEvent(.downloading(received: 0, total: nil))
            do {
                return try await downloadOnce(url: url, destination: destination, yieldEvent: yieldEvent)
            } catch let error as AppUpdaterError {
                // HTTP ステータスエラーは再試行しない。
                if error.isPermanentDownloadError {
                    throw error
                }
                lastError = error.localizedDescription
                if attempt < maxRetries {
                    let delay = UInt64(1 << attempt) * 1_000_000_000
                    try await Task.sleep(nanoseconds: delay)
                }
            }
        }
        throw message(.更新Zipをダウンロードできませんでした（回再試行）(maxRetries, lastError))
    }

    private func downloadOnce(url: URL, destination: URL,
                              yieldEvent: @escaping (InstallEvent) -> Void) async throws -> String {
        let delegate = DownloadProgressDelegate(language: language, destination: destination, onProgress: { received, total in
            yieldEvent(.downloading(received: received, total: total))
        })
        let session = URLSession(configuration: downloadSession.configuration, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let result: (URL, URLResponse)
        do {
            result = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(URL, URLResponse), Error>) in
                let task = session.downloadTask(with: url)
                delegate.setContinuation(continuation)
                task.resume()
            }
        } catch let error as AppUpdaterError {
            throw error
        } catch {
            throw message(.更新Zipを保存できません(error.localizedDescription))
        }
        let response = result.1
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw message(.更新Zipの配布元がHttpを返しました（）(http.statusCode, url.absoluteString)).permanent()
        }
        return try Self.sha256Hex(of: destination, language: language)
    }

    // MARK: - 配置・起動・復元

    /// 現在のプロセスが完全に終了してから新しいアプリを開くよう外部シェルへ予約する。
    /// 旧プロセスが生きたまま `open -n` すると二重起動になるため、起動自体は呼び出し元の終了後に行わせる。
    /// 予約スクリプトの起動に失敗した場合は例外を投げ、呼び出し元で旧アプリの復元に回せるようにする。
    public func launchApp(_ app: URL) throws {
        // 予約後に open が失敗しても気づけないため、予約前にバンドルと実行ファイルの存在を検証する。
        let executable = app.appendingPathComponent("Contents/MacOS/\(app.deletingPathExtension().lastPathComponent)")
        guard FileManager.default.fileExists(atPath: app.path),
              FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw AppUpdaterError.message(localizedString(.を実行できません("/usr/bin/open", "起動対象のアプリが見つかりません: \(app.path)"), locale: appLocale(for: language)))
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c", Self.relaunchScript, "tsv-relaunch",
            String(ProcessInfo.processInfo.processIdentifier), app.path,
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw AppUpdaterError.message(localizedString(.を実行できません("/bin/sh", error.localizedDescription), locale: appLocale(for: language)))
        }
    }

    /// 第1引数（$1）の PID が消えるまで待ってから第2引数（$2）のアプリを開くスクリプト。
    /// パスはシェル文字列へ埋め込まず位置パラメータで渡して引用符や空白の影響を防ぐ。
    /// 万が一の残留に備えて待機は最大10秒で打ち切る。
    static let relaunchScript = """
    n=0
    while kill -0 "$1" 2>/dev/null && [ "$n" -lt 100 ]; do
      sleep 0.1
      n=$((n + 1))
    done
    exec /usr/bin/open -n "$2"
    """

    public func restore(_ placement: AppPlacement) throws {
        try Self.restorePlacement(placement, language: language)
    }

    public func cleanupBackups() {
        guard let app = Self.runningAppBundle(), let parent = app.parentDirectory else { return }
        Self.cleanupAppBackups(in: parent, nowNanos: Self.unixNanos())
    }

    // MARK: - 純粋寄りのファイル操作

    static func runCommand(_ program: String, _ args: [String], language: AppLanguage = .japanese) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            throw staticMessage(language, .を実行できません(program, error.localizedDescription))
        }
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let stderr = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw staticMessage(language, .が終了コードで終了しました(program, Int(process.terminationStatus), stderr.isEmpty ? "" : ": \(stderr)"))
        }
    }

    static func findAppBundle(in directory: URL) -> URL? {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isDirectoryKey], options: []) else { return nil }
        return entries.first { url in
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
                && isDir.boolValue && url.pathExtension.caseInsensitiveCompare("app") == .orderedSame
        }
    }

    static func verifyApp(_ app: URL, language: AppLanguage = .japanese) throws {
        do {
            try runCommand("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path], language: language)
        } catch {
            throw staticMessage(language, .新しいアプリの署名を検証できません(error.localizedDescription))
        }
        guard Bundle(path: app.path)?.bundleIdentifier == AppInfo.bundleID else {
            throw staticMessage(language, .新しいアプリのバンドルIdが一致しません)
        }
    }

    static func updatedAppPath(for target: URL) -> URL {
        target.deletingLastPathComponent()
            .appendingPathComponent("\(AppInfo.name).app", isDirectory: true)
    }

    static func sameAppBundle(_ left: URL, _ right: URL) -> Bool {
        if left == right { return true }
        guard let l = try? left.resourceValues(forKeys: [.fileIdentifierKey]),
              let r = try? right.resourceValues(forKeys: [.fileIdentifierKey]) else { return false }
        let li = l.fileIdentifier as? NSObject
        let ri = r.fileIdentifier as? NSObject
        return li != nil && li == ri
    }

    static let appBackupPrefix = ".tree-stream-viewer-backup-"
    static let appBackupMinAgeNanos: UInt64 = 60_000_000_000

    static func backupPath(for app: URL) -> URL {
        let name = app.lastPathComponent
        return app.deletingLastPathComponent()
            .appendingPathComponent("\(appBackupPrefix)\(name).backup-\(unixNanos())", isDirectory: true)
    }

    static func isStaleAppBackup(name: String, nowNanos: UInt64) -> Bool {
        guard let range = name.range(of: ".backup-", options: .backwards),
              let timestamp = UInt64(name[range.upperBound...]) else { return false }
        return nowNanos &- timestamp >= appBackupMinAgeNanos && nowNanos >= timestamp
    }

    static func cleanupAppBackups(in parent: URL, nowNanos: UInt64) {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: parent, includingPropertiesForKeys: [.isDirectoryKey], options: []) else {
            NSLog("[updater] アプリバックアップを確認できません（%@）", parent.path)
            return
        }
        for url in entries where url.lastPathComponent.hasPrefix(appBackupPrefix) {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue,
                  isStaleAppBackup(name: url.lastPathComponent, nowNanos: nowNanos) else { continue }
            try? FileManager.default.removeItem(at: url)
        }
    }

    static func placeApp(target: URL, newApp: URL, language: AppLanguage = .japanese) throws -> AppPlacement {
        let fileManager = FileManager.default
        let destination = updatedAppPath(for: target)
        if sameAppBundle(destination, target) {
            let backup = try replaceApp(target: target, newApp: newApp, language: language)
            return AppPlacement(target: target, destination: destination, targetBackup: backup, destinationBackup: nil)
        }
        let destinationBackup: URL?
        if fileManager.fileExists(atPath: destination.path) {
            destinationBackup = try replaceApp(target: destination, newApp: newApp, language: language)
        } else {
            do {
                try fileManager.moveItem(at: newApp, to: destination)
            } catch {
                throw staticMessage(language, .新しいアプリを配置できません(error.localizedDescription))
            }
            destinationBackup = nil
        }
        do {
            let targetBackup = try archiveAppBundle(target, language: language)
            return AppPlacement(target: target, destination: destination,
                                targetBackup: targetBackup, destinationBackup: destinationBackup)
        } catch {
            do {
                try restoreDestination(destination, backup: destinationBackup)
            } catch {
                throw staticMessage(language, .（新しいアプリの配置も復元できませんでした）(error.localizedDescription, error.localizedDescription))
            }
            throw error
        }
    }

    @discardableResult
    private static func restoreDestination(_ destination: URL, backup: URL?) throws -> Bool {
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }
        if let backup {
            try fileManager.moveItem(at: backup, to: destination)
        }
        return true
    }

    static func restorePlacement(_ placement: AppPlacement, language: AppLanguage = .japanese) throws {
        var errors: [String] = []
        do {
            try restoreDestination(placement.destination, backup: placement.destinationBackup)
        } catch {
            errors.append(localizedString(.配置先の復元(error.localizedDescription), locale: appLocale(for: language)))
        }
        if let backup = placement.targetBackup {
            let fileManager = FileManager.default
            if fileManager.fileExists(atPath: placement.target.path) {
                do { try fileManager.removeItem(at: placement.target) } catch {
                    errors.append(localizedString(.旧アプリの削除(error.localizedDescription), locale: appLocale(for: language)))
                }
            }
            if !fileManager.fileExists(atPath: placement.target.path) {
                do { try fileManager.moveItem(at: backup, to: placement.target) } catch {
                    errors.append(localizedString(.旧アプリの復元（バックアップ）(error.localizedDescription, backup.path), locale: appLocale(for: language)))
                }
            }
        }
        if !errors.isEmpty {
            throw AppUpdaterError.message(errors.joined(separator: " / "))
        }
    }

    static func archiveAppBundle(_ target: URL, language: AppLanguage = .japanese) throws -> URL {
        let backup = backupPath(for: target)
        do {
            try FileManager.default.moveItem(at: target, to: backup)
        } catch {
            throw staticMessage(language, .現在のアプリを退避できません（管理者権限が必要な場合があります）(error.localizedDescription))
        }
        return backup
    }

    static func replaceApp(target: URL, newApp: URL, language: AppLanguage = .japanese) throws -> URL {
        let backup = try archiveAppBundle(target, language: language)
        do {
            try FileManager.default.moveItem(at: newApp, to: target)
        } catch {
            do {
                try FileManager.default.moveItem(at: backup, to: target)
            } catch {
                throw staticMessage(language, .新しいアプリを配置できません（旧アプリの復元にも失敗しましたバックアップ）(error.localizedDescription, backup.path, error.localizedDescription))
            }
            throw staticMessage(language, .新しいアプリを配置できません(error.localizedDescription))
        }
        return backup
    }

    // MARK: - 実行中アプリとユーティリティ

    /// 実行中のバイナリが .app の中にある場合、そのバンドルのパスを返す。
    public static func runningAppBundle() -> URL? {
        let bundle = Bundle.main.bundleURL
        if bundle.pathExtension.caseInsensitiveCompare("app") == .orderedSame,
           !bundle.path.contains("/AppTranslocation/") {
            return bundle
        }
        return nil
    }

    static func appBundle(forExecutable executable: URL) -> URL? {
        let macosDir = executable.deletingLastPathComponent()
        guard macosDir.lastPathComponent == "MacOS" else { return nil }
        let contentsDir = macosDir.deletingLastPathComponent()
        guard contentsDir.lastPathComponent == "Contents" else { return nil }
        let app = contentsDir.deletingLastPathComponent()
        if app.path.contains("/AppTranslocation/") { return nil }
        guard app.pathExtension.caseInsensitiveCompare("app") == .orderedSame else { return nil }
        return app
    }

    /// テスト用: 実行中アプリの代わりに固定バンドルを返すための差し替えは行わない。
    static func unixNanos() -> UInt64 {
        UInt64(Date().timeIntervalSince1970 * 1_000_000_000)
    }

    static func sha256Hex(of file: URL, language: AppLanguage = .japanese) throws -> String {
        guard let handle = try? FileHandle(forReadingFrom: file) else {
            throw staticMessage(language, .更新Zipを開けませんでした)
        }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1024 * 1024) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func hexString(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }
}

nonisolated private extension AppUpdaterError {
    var isPermanentDownloadError: Bool {
        switch self {
        case .message(let m): return m.contains("配布元が HTTP") || m.contains("URLが不正") || m.contains("HTTP処理に失敗") || m.contains("returned HTTP") || m.contains("Invalid update ZIP URL") || m.contains("Invalid URL")
        }
    }
    func permanent() -> AppUpdaterError {
        switch self { case let .message(m): return .message(m) }
    }
}

nonisolated private extension URL {
    var parentDirectory: URL? {
        let parent = deletingLastPathComponent()
        return parent.path.isEmpty ? nil : parent
    }
}

/// URLSession のダウンロード進捗を転送するデリゲート。
/// 可変状態はロックで保護し、継続の再開はロックの外で行う。
nonisolated private final class DownloadProgressDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let stateLock = NSLock()
    private var continuation: CheckedContinuation<(URL, URLResponse), Error>?
    private let onProgress: (UInt64, UInt64?) -> Void
    private let language: AppLanguage
    private let destination: URL
    private var lastUpdate = Date.distantPast

    init(language: AppLanguage = .japanese, destination: URL, onProgress: @escaping (UInt64, UInt64?) -> Void) {
        self.language = language
        self.destination = destination
        self.onProgress = onProgress
    }

    func setContinuation(_ continuation: CheckedContinuation<(URL, URLResponse), Error>) {
        stateLock.lock()
        self.continuation = continuation
        stateLock.unlock()
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let now = Date()
        stateLock.lock()
        let shouldReport = now.timeIntervalSince(lastUpdate) >= 0.1
        if shouldReport { lastUpdate = now }
        stateLock.unlock()
        if shouldReport {
            let total: UInt64? = totalBytesExpectedToWrite > 0 ? UInt64(totalBytesExpectedToWrite) : nil
            onProgress(UInt64(totalBytesWritten), total)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let total = downloadTask.response?.expectedContentLength ?? -1
        onProgress(UInt64(max(totalBytesWritten(in: downloadTask), 0)), total > 0 ? UInt64(total) : nil)
        // location はこのメソッドが戻ると削除されるため、ここで同期的に宛先へ移動する。
        do {
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.moveItem(at: location, to: destination)
            takeContinuation()?.resume(returning: (destination, downloadTask.response ?? URLResponse()))
        } catch {
            takeContinuation()?.resume(throwing: error)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        // didFinishDownloadingTo 後に呼ばれる通常の完了では continuation は nil。
        guard let continuation = takeContinuation() else { return }
        if let http = task.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            continuation.resume(throwing: AppUpdaterError.message(localizedString(.更新Zipの配布元がHttpを返しました（）(http.statusCode, task.currentRequest?.url?.absoluteString ?? ""), locale: appLocale(for: language))))
        } else {
            continuation.resume(throwing: AppUpdaterError.message(error.localizedDescription))
        }
    }

    private func takeContinuation() -> CheckedContinuation<(URL, URLResponse), Error>? {
        stateLock.lock()
        defer { stateLock.unlock() }
        let current = continuation
        continuation = nil
        return current
    }

    private func totalBytesWritten(in task: URLSessionDownloadTask) -> Int64 {
        // 完了時の正確なバイト数は呼び出し側でファイルから求めるため、おおよそでよい。
        Int64(task.countOfBytesReceived)
    }
}