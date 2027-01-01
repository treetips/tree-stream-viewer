// アプリ本体の更新状態とダイアログ表示状態。
//
// 通信とファイル操作は Application の port が担い、ここでは確認・インストール・再起動の状態を保持する。

import AppKit
import Combine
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
                return localizedString(.ダウンロード(Int(percent)), locale: locale)
            }
            return localizedString(.ダウンロード中, locale: locale)
        case .verifying: return localizedString(.ダウンロードを検証中, locale: locale)
        case .extracting: return localizedString(.展開中, locale: locale)
        case .placing: return localizedString(.アプリを配置中, locale: locale)
        }
    }

    public var statusLabel: String { statusLabel(locale: Locale(identifier: "ja_JP")) }

    /// 指定ロケールでの段階ラベル。
    public func statusLabel(locale: Locale) -> String {
        switch self {
        case .downloading: return localizedString(.ダウンロード中, locale: locale)
        case .verifying: return localizedString(.ダウンロードを検証中, locale: locale)
        case .extracting: return localizedString(.展開中, locale: locale)
        case .placing: return localizedString(.アプリを配置中, locale: locale)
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

    private func localized(_ resource: LocalizedStringResource) -> String {
        localizedString(resource, locale: locale)
    }

    @Published public private(set) var state: UpdateState = .idle
    @Published public var alert: UpdateAlert?
    @Published public private(set) var notificationDismissed = false
    @Published public private(set) var noUpdateVisible = false
    /// 再起動スクリプトの起動に成功し、旧プロセスの終了を待っている状態。
    @Published public private(set) var isRelaunching = false

    private var available: UpdateInfo?
    private var hideTask: Task<Void, Never>?
    private var forceExitWorkItem: DispatchWorkItem?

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
        return (hasAppUpdate && isNotificationVisible) ? localized(.アプリの更新が有ります) : nil
    }

    public static let appUpdateCompletedMessage = localizedString(
        .アプリの更新が完了しました再起動すると適用されます, locale: Locale(identifier: "ja_JP"))
    public static func appUpdateAvailableMessage(version: String) -> String {
        localizedString(.アプリをVにアップデートできます(version), locale: Locale(identifier: "ja_JP"))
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

    /// メニュー・About からの手動確認。結果は状態として保持し、ピルとAbout画面へ反映する。
    /// 更新の有無をダイアログで通知せず、エラー時のみダイアログを表示する。
    public func checkManually() {
        if isBusy || alert != nil { return }
        if case .installed = state {
            alert = UpdateAlert(kind: .error(title: localized(.アップデート), message: localized(.アプリの更新が完了しています再起動してください)))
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
            alert = UpdateAlert(kind: .error(title: localized(.アップデートを確認できませんでした), message: errorMessage))
        } else if available == nil {
            // 更新が無い場合はダイアログを出さず、ピルの一時表示とAboutの状態だけに留める。
            noUpdateVisible = true
            scheduleHide()
        }
    }

    // MARK: - インストール

    private func startAppInstall() {
        guard !isInstalling, let info = available else { return }
        cancelHide()
        notificationDismissed = false
        state = .installing(.downloading(received: 0, total: nil))
        let stream = appUpdater.installUpdates(info)
        let fallbackMessage = localized(.アプリの更新処理が途中で終了しました)
        Task { [weak self] in
            var terminalReceived = false
            for await event in stream {
                terminalReceived = Self.isTerminal(event)
                self?.finishAppInstall(event)
                if terminalReceived { break }
            }
            if !terminalReceived {
                self?.finishAppInstall(.failed(self?.localized(.アプリの更新処理が途中で終了しました) ?? fallbackMessage))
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
                title: localized(.アップデート),
                message: localized(.開発ビルドのため自動更新できませんFinderで表示したアプリを確認してください)))
        case let .failed(message):
            state = .failed(message)
            alert = UpdateAlert(kind: .error(title: localized(.インストールに失敗しました), message: message))
        }
    }

    /// 利用可能な更新をダイアログを介さず直接インストールする（ピルとAboutのボタン）。
    public func installAvailableUpdate() {
        guard hasAppUpdate, !isInstalling else { return }
        startAppInstall()
    }

    /// 配置済みの新しいアプリの起動を予約し（旧プロセス終了後に起動する）、現在のプロセスを終了する。
    /// 予約の成否に関わらず待機状態を先に立て、失敗時のみ戻す。終了が完了するまでボタンへ戻さない。
    public func relaunch(onQuit: (() -> Void)? = nil) {
        guard !isRelaunching, case let .installed(app, rollback) = state else { return }
        isRelaunching = true
        do {
            try appUpdater.launchApp(app)
            if let onQuit {
                onQuit()
            } else {
                terminateAfterClosingSheets()
            }
        } catch {
            isRelaunching = false
            let message: String
            do {
                try appUpdater.restore(rollback)
                message = localized(.（旧アプリを復元しました）(error.localizedDescription))
            } catch {
                message = localized(.（旧アプリの復元に失敗しました）(error.localizedDescription, error.localizedDescription))
            }
            state = .failed(message)
            notificationDismissed = false
            alert = UpdateAlert(kind: .error(title: localized(.再起動できませんでした), message: message))
        }
    }

    /// シートやモーダルを表示したままだと `terminate` が無視されて旧プロセスが残るため、
    /// それらを閉じて完全に消えてから終了する。万が一 `terminate` が拒否・無視されても
    /// 旧プロセスが残り続けて新しいアプリと二重起動しないよう、一定時間後にプロセスを強制終了する。
    private func terminateAfterClosingSheets() {
        let application = NSApplication.shared
        // 強制終了時にもセッションを失わないよう、先にメインスレッドで保存しておく（保存は冪等で二重実行してもよい）。
        if let delegate = application.delegate as? AppDelegate {
            delegate.viewModel.persistSession()
        }
        for window in application.windows {
            if let sheet = window.attachedSheet {
                window.endSheet(sheet)
            }
        }
        if application.modalWindow != nil {
            application.abortModal()
        }
        terminateWhenSheetsClosed()
        // 通常終了できた場合はその前にプロセスが消えるため実行されない。
        // メインスレッドがモーダルループや終了処理で止まっていても確実に終わるよう、
        // メインスレッドへの同期を挟まず別キューでそのまま終了する。通常終了の処理時間を考慮し余裕を持たせる。
        // 終了処理が始まったら `postponeForceExit()` で先延ばしするため、正常に進んでいる終了処理は途中で切断しない。
        let workItem = DispatchWorkItem { exit(0) }
        forceExitWorkItem = workItem
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 5.0, execute: workItem)
    }

    /// 終了処理が始まったことを通知し、強制終了を長めに再予約する。
    /// 終了処理内で固まった場合の最後の砦として残し、起動スクリプトの待機上限（20秒）より前に終了させる。
    public func postponeForceExit() {
        forceExitWorkItem?.cancel()
        let workItem = DispatchWorkItem { exit(0) }
        forceExitWorkItem = workItem
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 15.0, execute: workItem)
    }

    /// シートやモーダルがすべて閉じてから終了する。閉じ切り前に `terminate` すると無視されるため、
    /// 短い間隔で確認し続ける。閉じない場合は強制終了が最終手段として残る。
    private func terminateWhenSheetsClosed() {
        let application = NSApplication.shared
        let hasSheetOrModal = application.modalWindow != nil
            || application.windows.contains { $0.attachedSheet != nil }
        guard hasSheetOrModal else {
            application.terminate(nil)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            MainActor.assumeIsolated {
                self?.terminateWhenSheetsClosed()
            }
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