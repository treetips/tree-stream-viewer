// アプリ本体の更新状態とダイアログ表示状態。
//
// 通信とファイル操作は Application の port が担い、ここでは確認・インストール・再起動の状態を保持する。

import AppKit
import Foundation

/// アプリ本体のインストール処理の段階。
public enum InstallPhase: Equatable {
    case downloading(received: UInt64, total: UInt64?)
    case verifying
    case extracting
    case placing

    public var label: String { label(locale: Locale(identifier: "ja_JP")) }

    /// 指定ロケールでの段階ラベル（進捗率を含む）。
    public func label(locale: Locale) -> String {
        switch self {
        case let .downloading(received, total):
            if let total, total > 0 {
                let percent = min(max(Double(received) / Double(total) * 100, 0), 100)
                return localizedString("ダウンロード %lld%%", locale: locale, args: Int(percent))
            }
            return localizedString("ダウンロード中", locale: locale)
        case .verifying: return localizedString("ダウンロードを検証中", locale: locale)
        case .extracting: return localizedString("展開中", locale: locale)
        case .placing: return localizedString("アプリを配置中", locale: locale)
        }
    }

    public var statusLabel: String { statusLabel(locale: Locale(identifier: "ja_JP")) }

    /// 指定ロケールでの段階ラベル。
    public func statusLabel(locale: Locale) -> String {
        switch self {
        case .downloading: return localizedString("ダウンロード中", locale: locale)
        case .verifying: return localizedString("ダウンロードを検証中", locale: locale)
        case .extracting: return localizedString("展開中", locale: locale)
        case .placing: return localizedString("アプリを配置中", locale: locale)
        }
    }

    public var percent: Double? {
        switch self {
        case let .downloading(received, total):
            guard let total, total > 0 else { return nil }
            return min(max(Double(received) / Double(total) * 100, 0), 100)
        default: return nil
        }
    }
}

/// アプリ本体の更新確認・インストールの状態。
public enum UpdateState: Equatable {
    case idle
    case checking
    case upToDate
    case checkFailed(String)
    case available(UpdateInfo)
    case installing(InstallPhase)
    case installed(app: URL, rollback: AppPlacement)
    case failed(String)

    public var isChecking: Bool { self == .checking }
    public var isInstalling: Bool {
        if case .installing = self { return true }
        return false
    }
}

/// ダイアログ表示要求。表示はルートビューが alert として担う。
public struct UpdateAlert: Identifiable, Equatable {
    public let id = UUID()
    public enum Kind: Equatable {
        case available(info: UpdateInfo, currentVersion: String)
        case upToDate(currentVersion: String)
        case error(title: String, message: String)
    }
    public let kind: Kind
    public init(kind: Kind) { self.kind = kind }
}

/// 更新状態を保持し、確認・インストール・再起動を調整する。
@MainActor
public final class UpdateController: ObservableObject {
    private let appUpdater: any AppUpdater

    /// 表示言語。ViewModelが設定変更時に伝える。
    public var language: AppLanguage = .japanese

    private var locale: Locale { appLocale(for: language) }

    private func localized(_ key: String, _ args: CVarArg...) -> String {
        localizedString(key, locale: locale, args: args)
    }

    @Published public private(set) var state: UpdateState = .idle
    @Published public var alert: UpdateAlert?
    @Published public private(set) var notificationDismissed = false
    @Published public private(set) var noUpdateVisible = false

    private var available: UpdateInfo?
    private var dialogInfo: UpdateInfo?
    private var hideTask: Task<Void, Never>?

    public init(appUpdater: any AppUpdater) {
        self.appUpdater = appUpdater
    }

    public var isChecking: Bool { state.isChecking }
    public var isInstalling: Bool { state.isInstalling }
    public var isBusy: Bool { isChecking || isInstalling }
    public var hasAppUpdate: Bool {
        if case .available = state { return true }
        return false
    }
    public var isNotificationVisible: Bool { !notificationDismissed }

    /// 更新通知を表示できるか。閉じても更新自体の状態は保持する。
    public var availableUpdateLabel: String? {
        if case .checkFailed = state { return nil }
        return (hasAppUpdate && isNotificationVisible) ? localized("アプリの更新が有ります") : nil
    }

    public static let appUpdateCompletedMessage = "アプリの更新が完了しました。再起動すると適用されます。"
    public static func appUpdateAvailableMessage(version: String) -> String {
        "アプリを v\(version) にアップデートできます。"
    }

    // MARK: - 確認

    /// 起動時のアプリ更新確認。ダイアログは表示しない。
    public func checkBackground() {
        guard case .idle = state else { return }
        state = .checking
        notificationDismissed = false
        let updater = appUpdater
        Task { [weak self] in
            let result: Result<UpdateInfo?, Error>
            do {
                result = .success(try await updater.checkForUpdate())
            } catch {
                result = .failure(error)
            }
            self?.finishBackgroundCheck(result)
        }
    }

    /// メニュー・About からの手動確認。結果をダイアログで通知する。
    public func checkManually(onInfoMessage: ((String) -> Void)? = nil) {
        if isBusy || alert != nil { return }
        if case .installed = state {
            onInfoMessage?(localized("アプリの更新が完了しています。再起動してください。"))
            alert = UpdateAlert(kind: .error(title: localized("アップデート"), message: localized("アプリの更新が完了しています。再起動してください。")))
            return
        }
        let previous = state
        state = .checking
        noUpdateVisible = false
        notificationDismissed = false
        cancelHide()
        let updater = appUpdater
        Task { [weak self] in
            let result: Result<UpdateInfo?, Error>
            do {
                result = .success(try await updater.checkForUpdate())
            } catch {
                result = .failure(error)
            }
            self?.finishManualCheck(result, previous: previous)
        }
    }

    private func finishBackgroundCheck(_ result: Result<UpdateInfo?, Error>) {
        switch result {
        case let .success(.some(info)):
            available = info
            state = .available(info)
        case .success(.none):
            available = nil
            state = .upToDate
        case let .failure(error):
            state = .checkFailed(error.localizedDescription)
        }
    }

    private func finishManualCheck(_ result: Result<UpdateInfo?, Error>, previous: UpdateState) {
        var errorMessage: String?
        switch result {
        case let .success(.some(info)):
            available = info
            state = .available(info)
        case .success(.none):
            available = nil
            state = .upToDate
        case let .failure(error):
            state = previous
            errorMessage = error.localizedDescription
        }

        if let errorMessage {
            hideNotificationsAfterFailedCheck()
            alert = UpdateAlert(kind: .error(title: localized("アップデートを確認できませんでした"), message: errorMessage))
        } else if available == nil {
            noUpdateVisible = true
            scheduleHide()
            alert = UpdateAlert(kind: .upToDate(currentVersion: AppInfo.version))
        } else {
            openAvailableDialog()
        }
    }

    // MARK: - ダイアログとインストール

    /// 利用可能な更新を確認ダイアログで表示する。
    public func openAvailableDialog() {
        guard hasAppUpdate, alert == nil, let info = available else { return }
        dialogInfo = info
        alert = UpdateAlert(kind: .available(info: info, currentVersion: AppInfo.version))
    }

    /// 確認ダイアログで確定した更新を開始する。対象が変わっていれば現在の更新を改めて示す。
    public func installDialogUpdates() {
        guard let info = dialogInfo else { return }
        dialogInfo = nil
        if available != info {
            openAvailableDialog()
            return
        }
        startAppInstall()
    }

    private func startAppInstall() {
        guard !isInstalling, let info = available else { return }
        cancelHide()
        notificationDismissed = false
        state = .installing(.downloading(received: 0, total: nil))
        let stream = appUpdater.installUpdates(info)
        Task { [weak self] in
            var terminalReceived = false
            for await event in stream {
                terminalReceived = Self.isTerminal(event)
                self?.finishAppInstall(event)
                if terminalReceived { break }
            }
            if !terminalReceived {
                self?.finishAppInstall(.failed(self?.localized("アプリの更新処理が途中で終了しました。") ?? "アプリの更新処理が途中で終了しました。"))
            }
        }
    }

    private static func isTerminal(_ event: InstallEvent) -> Bool {
        switch event {
        case .installed, .revealed, .failed: return true
        default: return false
        }
    }

    private func finishAppInstall(_ event: InstallEvent) {
        switch event {
        case let .downloading(received, total):
            state = .installing(.downloading(received: received, total: total))
        case .verifying: state = .installing(.verifying)
        case .extracting: state = .installing(.extracting)
        case .placing: state = .installing(.placing)
        case let .installed(app, rollback):
            state = .installed(app: app, rollback: rollback)
        case let .revealed(app):
            state = .idle
            NSWorkspace.shared.activateFileViewerSelecting([app])
            alert = UpdateAlert(kind: .error(
                title: localized("アップデート"),
                message: localized("開発ビルドのため自動更新できません。Finderで表示したアプリを確認してください。")))
        case let .failed(message):
            state = .failed(message)
            alert = UpdateAlert(kind: .error(title: localized("インストールに失敗しました"), message: message))
        }
    }

    /// 利用可能な更新をダイアログを介さず直接インストールする（ピルのダウンロードボタン）。
    public func installAvailableUpdate() {
        guard hasAppUpdate, !isInstalling else { return }
        dialogInfo = nil
        startAppInstall()
    }

    /// 配置済みの新しいアプリを起動し、現在のプロセスを終了する。
    public func relaunch(onQuit: (() -> Void)? = nil) {
        guard case let .installed(app, rollback) = state else { return }
        do {
            try appUpdater.launchApp(app)
            if let onQuit { onQuit() } else { NSApplication.shared.terminate(nil) }
        } catch {
            let message: String
            do {
                try appUpdater.restore(rollback)
                message = localized("%@（旧アプリを復元しました）", error.localizedDescription)
            } catch {
                message = localized("%@（旧アプリの復元に失敗しました: %@）", error.localizedDescription, error.localizedDescription)
            }
            state = .failed(message)
            notificationDismissed = false
            alert = UpdateAlert(kind: .error(title: localized("再起動できませんでした"), message: message))
        }
    }

    /// 失敗した更新をやり直す。
    public func retry() {
        guard !isBusy, case .failed = state else { return }
        startAppInstall()
    }

    // MARK: - 通知の表示制御

    private func hideNotificationsAfterFailedCheck() {
        noUpdateVisible = false
        notificationDismissed = true
        cancelHide()
    }

    /// 更新通知を閉じる。確認中・インストール中は進捗を失わないよう無視する。
    public func dismissNotification() {
        _ = dismissNotificationState()
    }

    private func dismissNotificationState() -> Bool {
        if isBusy { return false }
        var changed = false
        switch state {
        case .failed:
            notificationDismissed = true
            changed = true
        case .installed:
            notificationDismissed = true
            noUpdateVisible = false
            cancelHide()
            changed = true
        case .available:
            notificationDismissed = true
            changed = true
        case .upToDate where noUpdateVisible:
            noUpdateVisible = false
            cancelHide()
            changed = true
        default:
            break
        }
        if changed, state != .upToDate {
            noUpdateVisible = false
            cancelHide()
        }
        return changed
    }

    private func scheduleHide() {
        cancelHide()
        hideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, case .upToDate = self.state else { return }
                self.noUpdateVisible = false
            }
        }
    }

    private func cancelHide() {
        hideTask?.cancel()
        hideTask = nil
    }
}