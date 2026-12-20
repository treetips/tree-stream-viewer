// アプリ本体更新の契約。

import Foundation

nonisolated public struct UpdateInfo: Codable, Equatable, Sendable {
    public let version: String
    public let url: String
    public let sha256: String
    public init(version: String, url: String, sha256: String) {
        self.version = version
        self.url = url
        self.sha256 = sha256
    }
}

/// Major.Minor.Patch の3要素バージョン。
nonisolated public struct AppVersionNumber: Comparable, Equatable, Sendable {
    public let major: UInt64
    public let minor: UInt64
    public let patch: UInt64
    public init(major: UInt64, minor: UInt64, patch: UInt64) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }
    public init?(parse value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped = trimmed.hasPrefix("v") ? String(trimmed.dropFirst()) : trimmed
        let parts = stripped.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3,
              let major = UInt64(parts[0]), let minor = UInt64(parts[1]), let patch = UInt64(parts[2]) else {
            return nil
        }
        self.init(major: major, minor: minor, patch: patch)
    }
    public static func < (lhs: AppVersionNumber, rhs: AppVersionNumber) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }
}

/// 配置のロールバックに必要な、置き換え前後のアプリの場所。
nonisolated public struct AppPlacement: Equatable, Sendable {
    public let target: URL
    public let destination: URL
    public let targetBackup: URL?
    public let destinationBackup: URL?
    public init(target: URL, destination: URL, targetBackup: URL?, destinationBackup: URL?) {
        self.target = target
        self.destination = destination
        self.targetBackup = targetBackup
        self.destinationBackup = destinationBackup
    }
}

/// インストール処理の進捗イベント。
nonisolated public enum InstallEvent: Sendable {
    case downloading(received: UInt64, total: UInt64?)
    case verifying
    case extracting
    case placing
    case installed(app: URL, rollback: AppPlacement)
    case revealed(app: URL)
    case failed(String)
}

/// アプリ本体の更新確認・インストールのポート。実装は Infrastructure 層が担う。
nonisolated public protocol AppUpdater: AnyObject, Sendable {
    func checkForUpdate() async throws -> UpdateInfo?
    func installUpdates(_ info: UpdateInfo) -> AsyncStream<InstallEvent>
    func launchApp(_ app: URL) throws
    func restore(_ placement: AppPlacement) throws
    func cleanupBackups()
}