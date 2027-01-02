// タブバーとアクティブタブの状態を保持する ViewModel。

import AppKit
import Combine
import Foundation
import SwiftUI

/// 言語選択肢。設定の言語インデックスと対応する。
public let languageOptions = ["自動", "日本語 (ja-JP)", "英語 (en-US)"]

/// 文字の大きさのインデックスに対応するremサイズ（px）。
nonisolated public func fontRemSize(index: Int) -> CGFloat {
    switch index {
    case 0: return 14
    case 2: return 18
    default: return 16
    }
}
/// 言語設定に対応するロケール。自動の場合はOSのロケールに追随する。
nonisolated public func appLocale(for language: AppLanguage) -> Locale {
    switch language {
    case .japanese: return Locale(identifier: "ja_JP")
    case .english: return Locale(identifier: "en_US")
    case .automatic: return Locale.autoupdatingCurrent
    }
}

/// 外観モードのインデックス（0=自動, 1=ライト, 2=ダーク）に対応するカラースキーム。
nonisolated public func appearanceColorScheme(index: Int) -> ColorScheme? {
    switch index {
    case 1: return .light
    case 2: return .dark
    default: return nil
    }
}

/// Localizableカタログのシンボルを指定ロケールで解決する。
nonisolated public func localizedString(_ resource: LocalizedStringResource, locale: Locale) -> String {
    var resource = resource
    resource.locale = locale
    return String(localized: resource)
}

/// 一括オープンの候補となる配信の1行。ダイアログのチェックリストで使う。
public struct StreamSelectionRow: Identifiable, Equatable, Sendable {
    public let id: String
    public let videoID: String
    public let title: String
    public let channelName: String?
    public let startsAt: Date?
    public let isLive: Bool

    public init(candidate: YouTubeStreamCandidate) {
        self.id = candidate.videoID
        self.videoID = candidate.videoID
        self.title = candidate.title
        self.channelName = candidate.channelName
        self.startsAt = candidate.startsAt
        self.isLive = candidate.isLive
    }
}

/// タブとアクティブタブ、設定、表示中ダイアログを保持する。
@MainActor
public final class AppViewModel: ObservableObject {
    @Published public private(set) var panes: [TabPane] = []
    @Published public private(set) var subtabs: [PaneId] = []
    @Published public private(set) var activePaneID: PaneId?
    @Published public var settings: AppSettings
    @Published public private(set) var userCSSStyles: [UserCSSStyle] = []
    @Published public var showingAddTabDialog = false
    @Published public var showingSettingsDialog = false
    /// 独立した設定ウィンドウを開くハンドラ。App層で注入する。
    public var openSettingsWindow: ((Int) -> Void)?
    /// 一括オープンする配信の選択ダイアログに渡す候補。nil のときはダイアログを閉じる。
    @Published public var streamSelectionRows: [StreamSelectionRow]?
    /// 設定ダイアログで選択中のタブ（0=基本設定, 1=ピン留め設定, 2=About, 3=ユーザーCSS, 4=自動化）。
    @Published public var settingsSelectedTab = 0
    @Published public var warningMessage: String?
    /// ⌘Lでアドレスバーへフォーカスを移して全選択するよう View へ要求するためのトークン。
    @Published public private(set) var addressFocusToken: Int = 0
    /// 配信予定時間順の並び替えを実行中かどうか。
    @Published public private(set) var isSortingSubtabs = false
    /// 今日の配信を一括で開く処理を実行中かどうか。
    @Published public private(set) var isOpeningTodaysStreams = false
    /// 一括オープンする配信の取得中かどうか。
    @Published public private(set) var isPreparingStreamSelection = false
    /// 自動評価の次回実行予定時刻。無効時は nil。
    @Published public private(set) var nextAutoRatingAt: Date?
    /// 自動評価の処理を現在実行中かどうか。
    @Published public private(set) var isAutoRatingRunning = false

    public let updateController: UpdateController

    private let settingsStore: any SettingsStore
    private let appUpdater: any AppUpdater
    private let sessionStore: any SessionStore
    private let userCSSStore: any UserCSSStore
    private var userCSSSaveTask: Task<Void, Never>?
    /// 起動時の復元中にセッション保存を行わないためのフラグ。
    private var isRestoringSession = false
    private var nextPaneID: UInt64 = 1
    private var paneSubscriptions: [PaneId: AnyCancellable] = [:]
    private var updateControllerSubscription: AnyCancellable?
    private var autoRatingTask: Task<Void, Never>?
    private var autoQualitySaveTask: Task<Void, Never>?
    private var periodicPurgeTask: Task<Void, Never>?
    /// 終了処理が始まったかどうか。終了確定後のメモリパージを抑止する。
    private var isTerminating = false

    public init(settingsStore: any SettingsStore, appUpdater: any AppUpdater, sessionStore: any SessionStore, userCSSStore: any UserCSSStore) {
        self.settingsStore = settingsStore
        self.appUpdater = appUpdater
        self.sessionStore = sessionStore
        self.userCSSStore = userCSSStore
        self.settings = settingsStore.load()
        self.userCSSStyles = userCSSStore.load()
        self.updateController = UpdateController(appUpdater: appUpdater)
        updateControllerSubscription = updateController.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        applyLanguage()
        isRestoringSession = true
        defer { isRestoringSession = false }
        restorePinnedPanes()
        restoreSession()
        updateController.checkBackground()
        restartAutomationTasks()
        restartPeriodicPurgeTask()
    }

    // MARK: - 参照

    public var activePane: TabPane? {
        panes.first { $0.id == activePaneID }
    }

    public func pane(id: PaneId) -> TabPane? {
        panes.first { $0.id == id }
    }

    public var orderedTabIDs: [PaneId] {
        panes.filter { $0.isPinned }.map { $0.id } + subtabs
    }

    /// 配信の取得または一括オープンの実行中かどうか。
    public var isStreamsBusy: Bool {
        isPreparingStreamSelection || isOpeningTodaysStreams
    }

    private var fallbackActiveID: PaneId? {
        subtabs.first ?? panes.first?.id
    }

    /// タイル表示かどうか。アクティブがサブタブのとき、またはサブタブだけ残っているときにタイルにする。
    public var showsTiles: Bool {
        if let activePaneID { return subtabs.contains(activePaneID) }
        return !subtabs.isEmpty
    }

    /// 表示すべきペインのID一覧（タイル時はサブタブ、手動表示時はアクティブのみ）。
    public var visiblePaneIDs: [PaneId] {
        if panes.isEmpty { return [] }
        if showsTiles { return subtabs }
        if let activePaneID { return [activePaneID] }
        return []
    }

    // MARK: - 設定

    public var appearanceIndex: Int {
        get { settings.appearanceIndex }
        set {
            settings.appearanceIndex = newValue
            saveSettings()
        }
    }

    public var fontSizeIndex: Int {
        get { settings.fontSizeIndex }
        set {
            settings.fontSizeIndex = newValue
            saveSettings()
        }
    }

    public var languageIndex: Int {
        get { settings.languageIndex }
        set {
            settings.languageIndex = newValue
            saveSettings()
            applyLanguage()
        }
    }

    /// ウィンドウの境界線の表示。変更は即時に設定ファイルへ保存される。
    public var windowBorderEnabled: Bool {
        get { settings.windowBorderEnabled }
        set {
            settings.windowBorderEnabled = newValue
            saveSettings()
        }
    }


    /// サブタブが横に並ぶ列数。変更は即時に設定ファイルへ保存される。
    public var subtabColumns: Int {
        get { settings.subtabColumns }
        set {
            settings.subtabColumns = clampedSubtabColumns(newValue)
            saveSettings()
        }
    }

    // MARK: - 自動監視の設定

    public var autoRatingEnabled: Bool {
        get { settings.autoRatingEnabled }
        set { settings.autoRatingEnabled = newValue; saveSettings(); restartAutomationTasks() }
    }

    public var autoRatingIntervalMinutes: Int {
        get { settings.autoRatingIntervalMinutes }
        set {
            settings.autoRatingIntervalMinutes = normalizedAutoMonitorInterval(newValue)
            saveSettings()
            restartAutomationTasks()
        }
    }

    /// 自動評価の選択（0=設定しない, 1=👍, 2=👎）。
    public var autoRatingSelection: Int {
        get {
            guard settings.autoRatingEnabled else { return 0 }
            return settings.autoRatingChoiceIndex == 0 ? 1 : 2
        }
        set {
            settings.autoRatingEnabled = newValue != 0
            if newValue != 0 { settings.autoRatingChoiceIndex = newValue == 2 ? 1 : 0 }
            saveSettings()
            restartAutomationTasks()
        }
    }

    public var autoRatingChoiceIndex: Int {
        get { settings.autoRatingChoiceIndex }
        set {
            settings.autoRatingChoiceIndex = (0...1).contains(newValue) ? newValue : 0
            saveSettings()
        }
    }

    // MARK: - メモリ解放の設定

    /// 非表示ペインを破棄するまでの時間（分。0は無効）。
    public var hiddenPaneDiscardMinutes: Int {
        get { settings.hiddenPaneDiscardMinutes }
        set {
            let normalized = normalizedMemoryIntervalMinutes(newValue)
            settings.hiddenPaneDiscardMinutes = normalized
            saveSettings()
            for pane in panes {
                pane.hiddenPaneDiscardMinutes = normalized
            }
        }
    }

    /// 非表示ペインを定期パージする間隔（分。0は無効）。
    public var periodicPurgeMinutes: Int {
        get { settings.periodicPurgeMinutes }
        set {
            settings.periodicPurgeMinutes = normalizedMemoryIntervalMinutes(newValue)
            saveSettings()
            restartPeriodicPurgeTask()
        }
    }

    /// macOSのメモリ圧迫通知に応じてパージする。warningは非表示ペイン、criticalは全ペインが対象。
    public func handleMemoryPressure(critical: Bool) {
        guard !isTerminating else { return }
        let targets = panes.filter { critical || !$0.isPaneVisible }
        guard !targets.isEmpty else { return }
        NSLog("[memory] pressure %@; purging %d pane(s)", critical ? "critical" : "warning", targets.count)
        for pane in targets {
            pane.purgeMemory(critical: critical)
        }
    }

    /// 非表示ペインだけを低頻度でパージするタスクを設定に合わせて作り直す。
    private func restartPeriodicPurgeTask() {
        periodicPurgeTask?.cancel()
        periodicPurgeTask = nil
        let minutes = settings.periodicPurgeMinutes
        guard minutes > 0 else { return }
        periodicPurgeTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(minutes * 60))
                guard !Task.isCancelled, let self else { return }
                let targets = self.panes.filter { !$0.isPaneVisible && $0.browserView != nil }
                guard !targets.isEmpty else { continue }
                NSLog("[memory] periodic purge of %d hidden pane(s)", targets.count)
                for pane in targets {
                    pane.purgeMemory(critical: false)
                }
            }
        }
    }

    // MARK: - Liquid Glass 設定

    public var glassEnabled: Bool {
        get { settings.glassEnabled }
        set { settings.glassEnabled = newValue; saveSettings() }
    }

    public var glassStyleIndex: Int {
        get { settings.glassStyleIndex }
        set {
            settings.glassStyleIndex = (0...3).contains(newValue) ? newValue : 1
            saveSettings()
        }
    }

    public var glassTintOpacity: Double {
        get { settings.glassTintOpacity }
        set { settings.glassTintOpacity = min(max(newValue, 0.0), 0.6); saveSettings() }
    }

    public var glassUseSeparateDarkTint: Bool {
        get { settings.glassUseSeparateDarkTint }
        set { settings.glassUseSeparateDarkTint = newValue; saveSettings() }
    }

    public var glassLightTintOpacity: Double {
        get { settings.glassLightTintOpacity }
        set { settings.glassLightTintOpacity = min(max(newValue, 0.0), 0.6); saveSettings() }
    }

    public var glassFollowsThemeColor: Bool {
        get { settings.glassFollowsThemeColor }
        set { settings.glassFollowsThemeColor = newValue; saveSettings() }
    }

    /// Liquid Glass 関連の設定だけを既定値へ戻す。
    public func resetLiquidGlassSettings() {
        settings.glassEnabled = true
        settings.glassStyleIndex = 1
        settings.glassTintOpacity = 0.30
        settings.glassUseSeparateDarkTint = false
        settings.glassLightTintOpacity = 0.15
        settings.glassFollowsThemeColor = false
        saveSettings()
    }

    /// ウィンドウのディスプレイ・座標・サイズを設定ファイルへ保存する。
    public func saveWindowGeometry(_ geometry: WindowGeometry) {
        guard settings.windowGeometry != geometry else { return }
        settings.windowGeometry = geometry
        saveSettings()
    }

    /// 現在の表示言語ロケール。
    public var locale: Locale { appLocale(for: settings.language) }

    /// Localizableカタログのシンボルを現在の表示言語で解決する。
    public func localized(_ resource: LocalizedStringResource) -> String {
        localizedString(resource, locale: locale)
    }

    /// 言語の選択肢ラベル（現在の表示言語）。
    public func languageOptionLabel(_ index: Int) -> String {
        switch index {
        case 0: return localized(.自動)
        case 1: return localized(.日本語JaJp)
        default: return localized(.英語EnUs)
        }
    }

    /// 表示言語を更新コントローラ・更新実装・コンテキストメニューへ伝える。
    /// あわせて次回起動時にメニュー等へ反映されるよう AppleLanguages へも保存する。
    private func applyLanguage() {
        let language = settings.language
        updateController.language = language
        if let updater = appUpdater as? GitHubAppUpdater {
            updater.language = language
        }
        ContextMenuLocalizer.language = language
        let defaults = UserDefaults.standard
        if let identifier = language.localeIdentifier {
            defaults.set([identifier], forKey: "AppleLanguages")
        } else {
            defaults.removeObject(forKey: "AppleLanguages")
        }
    }
    /// ホバー時の動画プレビューの再生可否。
    public var hoverPreviewEnabled: Bool {
        get { settings.hoverPreviewEnabled }
        set {
            settings.hoverPreviewEnabled = newValue
            saveSettings()
            propagateHoverSettings()
        }
    }

    /// ホバー時の動画プレビューで音声を再生するか。
    public var hoverPreviewAudioEnabled: Bool {
        get { settings.hoverPreviewAudioEnabled }
        set {
            settings.hoverPreviewAudioEnabled = newValue
            saveSettings()
            propagateHoverSettings()
        }
    }

    /// タブの表示幅に応じてYouTube画質を自動調整するか。
    public var youtubeAutoQualityEnabled: Bool {
        get { settings.youtubeAutoQualityEnabled }
        set {
            settings.youtubeAutoQualityEnabled = newValue
            saveSettings()
            for pane in panes {
                pane.youtubeAutoQualityEnabled = newValue
            }
        }
    }

    /// 画質自動調整の段階（0が最小幅・低画質、3が最大幅・高画質）。
    public var autoQualityTier1MaxWidth: Int {
        get { settings.autoQualityTiers[0].maxWidth }
        set { updateAutoQualityTier(index: 0) { $0.maxWidth = newValue } }
    }

    public var autoQualityTier1Quality: String {
        get { settings.autoQualityTiers[0].quality }
        set { updateAutoQualityTier(index: 0) { $0.quality = newValue } }
    }

    public var autoQualityTier2MaxWidth: Int {
        get { settings.autoQualityTiers[1].maxWidth }
        set { updateAutoQualityTier(index: 1) { $0.maxWidth = newValue } }
    }

    public var autoQualityTier2Quality: String {
        get { settings.autoQualityTiers[1].quality }
        set { updateAutoQualityTier(index: 1) { $0.quality = newValue } }
    }

    public var autoQualityTier3MaxWidth: Int {
        get { settings.autoQualityTiers[2].maxWidth }
        set { updateAutoQualityTier(index: 2) { $0.maxWidth = newValue } }
    }

    public var autoQualityTier3Quality: String {
        get { settings.autoQualityTiers[2].quality }
        set { updateAutoQualityTier(index: 2) { $0.quality = newValue } }
    }

    /// 任意の段階の上限幅への束縛（グリッド表示用）。
    public func autoQualityTierMaxWidthBinding(at index: Int) -> Binding<Int> {
        Binding(
            get: { self.settings.autoQualityTiers[index].maxWidth },
            set: { newValue in
                self.updateAutoQualityTier(index: index) { tier in tier.maxWidth = newValue }
            })
    }

    /// 任意の段階の画質への束縛（グリッド表示用）。
    public func autoQualityTierQualityBinding(at index: Int) -> Binding<String> {
        Binding(
            get: { self.settings.autoQualityTiers[index].quality },
            set: { newValue in
                self.updateAutoQualityTier(index: index) { tier in tier.quality = newValue }
            })
    }

    /// 画質の1段階を変更して正規化し、全ペインへ伝える。値が変わらない変更では再適用しない。
    private func updateAutoQualityTier(index: Int, mutate: (inout AutoQualityTier) -> Void) {
        var tiers = settings.autoQualityTiers
        mutate(&tiers[index])
        let normalized = normalizedAutoQualityTiers(tiers)
        guard normalized != settings.autoQualityTiers else { return }
        settings.autoQualityTiers = normalized
        scheduleAutoQualitySave()
        for pane in panes {
            pane.autoQualityTiers = settings.autoQualityTiers
        }
    }

    /// 画質自動調整を全ペインへ再適用する。タブ追加時とタイル境界ドラッグ終了時だけ呼ぶ。
    /// 設定画面の変更は `youtubeAutoQualityEnabled` / `autoQualityTiers` の `didSet` から個別に適用される。
    public func applyAutoQualityToAllPanes() {
        for pane in panes {
            pane.applyAutoQuality()
        }
    }

    /// 画質設定の保存をまとめる（ドラッグや数値入力の連続変更で同期書き込みを繰り返さない）。
    private func scheduleAutoQualitySave() {
        autoQualitySaveTask?.cancel()
        autoQualitySaveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            self?.saveSettings()
        }
    }

    /// ホバー再生の設定を全ペインへ伝える。
    private func propagateHoverSettings() {
        for pane in panes {
            pane.hoverPreviewEnabled = settings.hoverPreviewEnabled
            pane.hoverPreviewAudioEnabled = settings.hoverPreviewAudioEnabled
        }
    }

    /// 指定タブで設定ウィンドウを開く。
    public func openSettings(tab: Int) {
        settingsSelectedTab = tab
        showingSettingsDialog = true
        openSettingsWindow?(tab)
    }

    // MARK: - ユーザーCSS

    /// 空のユーザーCSSエントリを追加して保存する。
    @discardableResult
    public func addUserCSSStyle() -> UserCSSStyle {
        let style = UserCSSStyle()
        userCSSStyles.append(style)
        saveUserCSS()
        return style
    }

    /// エントリを更新する。保存と適用はデバウンスしてまとめる。
    public func updateUserCSSStyle(_ style: UserCSSStyle) {
        guard let index = userCSSStyles.firstIndex(where: { $0.id == style.id }) else { return }
        userCSSStyles[index] = style
        scheduleSaveUserCSS()
    }

    /// エントリを削除して保存する。
    public func removeUserCSSStyle(id: UUID) {
        userCSSStyles.removeAll { $0.id == id }
        saveUserCSS()
    }

    private func scheduleSaveUserCSS() {
        userCSSSaveTask?.cancel()
        userCSSSaveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled else { return }
            self?.saveUserCSS()
        }
    }

    private func saveUserCSS() {
        // 保存時に正規化された内容を画面側にも反映し、ファイルと表示を一致させる。
        let sanitized = userCSSStore.save(userCSSStyles)
        userCSSStyles = sanitized
        for pane in panes {
            pane.userCSSStyles = sanitized
            pane.applyUserCSS()
        }
    }

    func saveSettings() {
        settingsStore.save(settings)
    }

    // MARK: - ペインの生成・追加

    private func restorePinnedPanes() {
        for url in settings.pinnedURLs {
            addPane(url: url, isPinned: true, activate: true)
        }
    }

    /// 前回開いていたサブタブとアクティブタブを復元する。
    private func restoreSession() {
        let session = sessionStore.load()
        for url in session.subtabURLs {
            createSubtab(url: url)
        }
        let ordered = orderedTabIDs
        if ordered.indices.contains(session.activeIndex) {
            activePaneID = ordered[session.activeIndex]
        }
    }

    private var sessionSaveTask: Task<Void, Never>?

    /// 現在のサブタブとアクティブタブをセッションへ保存する（連続する変更はまとめて1回だけ書き込む）。
    private func saveSession() {
        guard !isRestoringSession else { return }
        sessionSaveTask?.cancel()
        sessionSaveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            self?.writeSession()
        }
    }

    /// セッションをその場で書き込む。保存前にURLを正規化し、アクティブ位置は正規化後の並びで算出する。
    private func writeSession() {
        var urls: [String] = []
        var activeIndex = -1
        let pinnedPanes = panes.filter { $0.isPinned }
        for (offset, pane) in pinnedPanes.enumerated() where pane.id == activePaneID {
            activeIndex = offset
        }
        for id in subtabs {
            guard let pane = pane(id: id), case let .success(url) = normalizeUserURL(pane.currentURL) else { continue }
            if pane.id == activePaneID {
                activeIndex = pinnedPanes.count + urls.count
            }
            urls.append(url)
        }
        sessionStore.save(TabSession(subtabURLs: urls, activeIndex: activeIndex))
    }

    /// アプリ終了時に現在のタブ状態を保存する。
    public func persistSession() {
        isTerminating = true
        sessionSaveTask?.cancel()
        userCSSSaveTask?.cancel()
        autoQualitySaveTask?.cancel()
        autoQualitySaveTask = nil
        saveSettings()
        autoRatingTask?.cancel()
        periodicPurgeTask?.cancel()
        periodicPurgeTask = nil
        nextAutoRatingAt = nil
        isAutoRatingRunning = false
        isRestoringSession = false
        writeSession()
        saveUserCSS()
    }

    // MARK: - 自動監視

    private func restartAutomationTasks() {
        autoRatingTask?.cancel()
        nextAutoRatingAt = nil
        isAutoRatingRunning = false

        if settings.autoRatingEnabled {
            let interval = settings.autoRatingIntervalMinutes
            nextAutoRatingAt = nextAlignedMonitoringDate(intervalMinutes: interval)
            autoRatingTask = Task { [weak self] in
                while !Task.isCancelled {
                    guard let self, let fireAt = self.nextAutoRatingAt else { return }
                    try? await Task.sleep(for: .seconds(max(0, fireAt.timeIntervalSinceNow)))
                    guard !Task.isCancelled else { return }
                    await self.autoRateOpenVideosNow()
                    guard !Task.isCancelled, self.settings.autoRatingEnabled else { return }
                    self.nextAutoRatingAt = nextAlignedMonitoringDate(intervalMinutes: interval)
                }
            }
        }
    }

    /// 開いているYouTube動画ページに対して、選択された👍または👎を未評価の場合だけ押す。
    public func autoRateOpenVideosNow() async {
        guard settings.autoRatingEnabled else { return }
        isAutoRatingRunning = true
        nextAutoRatingAt = nil
        defer { isAutoRatingRunning = false }
        let like = settings.autoRatingChoiceIndex == 0
        for pane in panes {
            guard !Task.isCancelled, settings.autoRatingEnabled else { return }
            _ = await pane.clickAutoRating(like: like)
        }
    }

    @discardableResult
    public func addPane(url: String, isPinned: Bool, activate: Bool) -> PaneId {
        let id = PaneId(nextPaneID)
        nextPaneID += 1
        let pane = TabPane(id: id, initialURL: url, isPinned: isPinned)
        pane.hoverPreviewEnabled = settings.hoverPreviewEnabled
        pane.hoverPreviewAudioEnabled = settings.hoverPreviewAudioEnabled
        pane.youtubeAutoQualityEnabled = settings.youtubeAutoQualityEnabled
        pane.autoQualityTiers = settings.autoQualityTiers
        pane.userCSSStyles = userCSSStyles
        pane.hiddenPaneDiscardMinutes = settings.hiddenPaneDiscardMinutes
        pane.onActivate = { [weak self] in
            self?.setActivePane(id, focus: false)
        }
        pane.onNewTabRequested = { [weak self] newURL in
            self?.openNewTabInBackground(url: newURL)
        }
        // リダイレクトを含むURL変化をセッションへ反映する。
        pane.onCurrentURLChanged = { [weak self] _ in
            self?.saveSession()
        }
        // ペイン側のタイトル・URL・ミュート等の変化をタブバーへ反映する。
        paneSubscriptions[id] = pane.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        panes.append(pane)
        if activate { activePaneID = id }
        // タブ追加で既存タブのサイズが変わるため、全ペインへ再適用する。新しいペイン側は読み込み完了時に反映される。
        applyAutoQualityToAllPanes()
        return id
    }

    /// 同じタブとして扱うペインが既にあればそのIDを返す。
    /// 今日の配信の一括オープンだけでなく、新規タブやURLの一括追加でも重複を防ぐために使う。
    public func existingPaneID(matchingURL url: String) -> PaneId? {
        let identity = tabIdentity(for: url)
        return panes.first { tabIdentity(for: $0.currentURL) == identity }?.id
    }

    /// サブタブを追加する。同じタブが既にあれば追加せず、その既存タブのIDを返す。
    @discardableResult
    public func createSubtab(url: String) -> PaneId {
        if let existing = existingPaneID(matchingURL: url) { return existing }
        let id = addPane(url: url, isPinned: false, activate: false)
        subtabs.append(id)
        saveSession()
        return id
    }

    /// Cmd+クリック等で開かれたページをサブタブとして末尾へ追加する。表示中のタブは切り替えない。
    /// 同じタブが既にある場合は追加しない。
    public func openNewTabInBackground(url: String) {
        createSubtab(url: url)
    }

    /// テキストエリアの各行をサブタブとして追加する。最後に追加したタブをアクティブにする。
    /// 同じタブが既にある行は追加せず、その既存タブをアクティブにする。
    @discardableResult
    public func addTabsFromText(_ text: String) -> Bool {
        var lastAdded: PaneId?
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            switch normalizeUserURL(trimmed) {
            case let .success(url):
                lastAdded = createSubtab(url: url)
            case let .failure(error):
                print("[url]\(error.description)")
            }
        }
        if let lastAdded {
            activatePane(lastAdded, focus: true)
            return true
        }
        return false
    }

    // MARK: - ピン留め

    public func addPinnedURL(_ url: String) -> Result<Void, URLPolicyError> {
        if settings.isPinned(url) { return .failure(URLPolicyError("既にピン留めされています")) }
        let activate = activePaneID == nil
        addPane(url: url, isPinned: true, activate: activate)
        settings.pinURL(url)
        saveSettings()
        saveSession()
        return .success(())
    }

    public func removePinnedURL(_ url: String) {
        settings.unpinURL(url)
        saveSettings()
        if let pane = panes.first(where: { $0.pinnedURL == url }) {
            closePane(pane.id, force: true)
        }
    }

    // MARK: - アクティブ化・遷移・閉じる

    public func activatePane(_ id: PaneId, focus: Bool) {
        guard panes.contains(where: { $0.id == id }) else { return }
        setActivePane(id, focus: focus)
    }

    func setActivePane(_ id: PaneId?, focus: Bool) {
        guard let id else {
            if activePaneID != nil { activePaneID = nil; saveSession() }
            return
        }
        guard panes.contains(where: { $0.id == id }) else { return }
        let changed = activePaneID != id
        activePaneID = id
        if changed { saveSession() }
        if focus { pane(id: id)?.focusSurface() }
    }

    /// アドレスバーへフォーカスを移して全選択するよう View へ要求する。
    public func focusAddressBar() {
        guard activePane != nil else { return }
        addressFocusToken &+= 1
    }

    public func submitAddress(_ raw: String) {
        guard let pane = activePane else { return }
        switch normalizeUserURL(raw) {
        case let .success(url):
            pane.navigate(to: url)
            pane.focusSurface()
        case let .failure(error):
            warningMessage = localized(error.message)
        }
    }

    public func toggleActiveMuted() {
        guard let pane = activePane else { return }
        pane.setMuted(!pane.isMuted)
    }

    public func closeActivePane() {
        guard let id = activePaneID else { return }
        closePane(id, force: false)
    }

    public func closePane(_ id: PaneId, force: Bool) {
        guard let index = panes.firstIndex(where: { $0.id == id }) else { return }
        let pane = panes[index]
        if pane.isPinned && !force { return }
        let wasActive = activePaneID == id
        pane.teardown()
        panes.remove(at: index)
        paneSubscriptions[id]?.cancel()
        paneSubscriptions[id] = nil

        var fallbackHint: PaneId?
        if let position = subtabs.firstIndex(of: id) {
            subtabs.remove(at: position)
            fallbackHint = subtabs.indices.contains(position) ? subtabs[position] : subtabs.last
        }
        if wasActive {
            activePaneID = fallbackHint ?? fallbackActiveID
            if let activeID = activePaneID {
                self.pane(id: activeID)?.focusSurface()
            }
        }
        saveSession()
    }

    // MARK: - ショートカット

    public func selectTabPosition(_ position: Int) {
        let pinnedIDs = panes.filter { $0.isPinned }.map { $0.id }
        let targetID: PaneId?
        switch tabPositionTarget(position: position, pinnedCount: pinnedIDs.count, subtabCount: subtabs.count) {
        case let .pinned(index):
            targetID = pinnedIDs.indices.contains(index) ? pinnedIDs[index] : nil
        case .group:
            targetID = activePaneID.flatMap { subtabs.contains($0) ? $0 : nil } ?? subtabs.first
        case let .subtab(index):
            targetID = subtabs.indices.contains(index) ? subtabs[index] : nil
        case nil:
            targetID = nil
        }
        if let targetID { activatePane(targetID, focus: true) }
    }

    public func focusNextTab() { focusAdjacentTab(forward: true) }
    public func focusPreviousTab() { focusAdjacentTab(forward: false) }

    private func focusAdjacentTab(forward: Bool) {
        let ordered = orderedTabIDs
        let current = activePaneID.flatMap { ordered.firstIndex(of: $0) }
        guard let index = adjacentIndex(current: current, count: ordered.count, forward: forward) else { return }
        activatePane(ordered[index], focus: true)
    }

    // MARK: - サブタブ並び替え

    /// 配信予定時間の順にサブタブを並び替える。昇順は早く始まる順、降順は遅く始まる順。
    /// 時刻を取得できないタブは元の順序を保ったまま末尾に残し、件数を警告に表示する。
    public func sortSubtabsByScheduledStart(ascending: Bool) async {
        guard !isSortingSubtabs, !isOpeningTodaysStreams, subtabs.count >= 2 else { return }
        isSortingSubtabs = true
        defer { isSortingSubtabs = false }
        let startTimes = await scheduledStartTimes(for: subtabs)
        applySubtabSort(startTimes: startTimes, ascending: ascending)
    }

    /// 指定したサブタブの配信予定時間を並列で取得する。既知の開始時刻は再取得せずそのまま使う。
    private func scheduledStartTimes(for ids: [PaneId], known: [PaneId: Date] = [:]) async -> [PaneId: Date] {
        let targets = ids.filter { known[$0] == nil }.compactMap { id in pane(id: id).map { (id: id, pane: $0) } }
        var startTimes = known
        await withTaskGroup(of: (PaneId, Date?).self) { group in
            for target in targets {
                group.addTask {
                    (target.id, await target.pane.scheduledStartTime())
                }
            }
            for await (id, date) in group where date != nil {
                startTimes[id] = date
            }
        }
        return startTimes
    }

    /// 取得済みの開始時刻で現在のサブタブを並び替える。手動の並び替えでは時刻不明のタブがあれば警告する。
    private func applySubtabSort(startTimes: [PaneId: Date], ascending: Bool, warnsWhenUnknown: Bool = true) {
        // 取得中にユーザーがタブを閉じる・追加する・並び替えた場合に備え、書き戻し時点の現在の並びを基準にする。
        let sorted = sortedSubtabsByStartTime(subtabs, startTimes: startTimes, ascending: ascending)
        if sorted != subtabs {
            subtabs = sorted
            saveSession()
        }
        guard warnsWhenUnknown else { return }
        let unknownCount = subtabs.filter { startTimes[$0] == nil }.count
        if unknownCount > 0 {
            warningMessage = localized(.件の開始時刻を取得できませんでした取得できたタブのみを並び替えています(unknownCount))
        }
    }

    /// 購読フィードから指定範囲の配信を取得し、未オープンのものを選択ダイアログへ渡す。
    /// 取得元には開いているYouTubeページのログインセッションを使う。
    public func prepareStreamSelection(withinHours hours: Int) async {
        guard streamSelectionRows == nil, !isOpeningTodaysStreams, !isPreparingStreamSelection,
              !isSortingSubtabs else { return }
        guard let source = youtubeSourcePane else {
            warningMessage = localized(.配信を開くにはYouTubeのページを開いてください)
            return
        }
        isPreparingStreamSelection = true
        defer { isPreparingStreamSelection = false }
        switch await source.fetchYouTubeSubscriptionStreams() {
        case let .success(candidates):
            let streams = upcomingYouTubeStreams(candidates, withinHours: hours)
            let openedVideoIDs = Set(panes.compactMap { youtubeVideoID(from: $0.currentURL) })
            let newStreams = streams.filter { !openedVideoIDs.contains($0.videoID) }
            guard !newStreams.isEmpty else {
                warningMessage = localized(.時間後までの配信はありませんまたはすでにすべて開いています(hours))
                return
            }
            streamSelectionRows = sortedYouTubeStreamsByStartAscending(newStreams).map(StreamSelectionRow.init)
        case .failure(.notSignedIn):
            warningMessage = localized(.youTubeにログインしてください)
        case .failure:
            warningMessage = localized(.配信を取得できませんでした)
        }
    }

    /// 選択ダイアログでチェックされた配信をサブタブとして開く。
    public func openSelectedStreams(_ rows: [StreamSelectionRow]) async {
        guard !isOpeningTodaysStreams, !isSortingSubtabs, !rows.isEmpty else { return }
        streamSelectionRows = nil
        isOpeningTodaysStreams = true
        defer { isOpeningTodaysStreams = false }
        let streams = rows.map {
            YouTubeStreamCandidate(videoID: $0.videoID, title: $0.title, channelName: $0.channelName,
                                   isLive: $0.isLive, startEpoch: $0.startsAt?.timeIntervalSince1970)
        }
        var knownStartTimes: [PaneId: Date] = [:]
        var firstNewID: PaneId?
        for stream in sortedYouTubeStreamsByStartDescending(streams) {
            let id = createSubtab(url: "https://www.youtube.com/watch?v=\(stream.videoID)")
            if firstNewID == nil { firstNewID = id }
            if let startsAt = stream.startsAt { knownStartTimes[id] = startsAt }
        }
        // 開始時刻の取得前に新規タブをアクティブにし、取得完了後にフォーカスを奪わないようにする。
        if let firstNewID { activatePane(firstNewID, focus: true) }
        // 既存のサブタブと新しく開いたサブタブを合わせて配信予定時間の降順に並べる。
        // 通常ページなど開始時刻が取れないタブが混ざるのは正常なため、警告は出さない。
        let startTimes = await scheduledStartTimes(for: subtabs, known: knownStartTimes)
        applySubtabSort(startTimes: startTimes, ascending: false, warnsWhenUnknown: false)
    }

    /// 購読フィードの取得元にするYouTubeペイン。アクティブなYouTubeペインを優先し、
    /// なければ購読フィードのペイン、それもなければ先頭のYouTubeペインを使う。
    private var youtubeSourcePane: TabPane? {
        let youtubePanes = panes.filter { isYouTubeURL($0.currentURL) }
        guard !youtubePanes.isEmpty else { return nil }
        // WEBクライアントの購読フィードは www.youtube.com を前提にしているため、通常のwwwページを優先する。
        let standardPanes = youtubePanes.filter { URL(string: $0.currentURL)?.host?.lowercased() == "www.youtube.com" }
        let pool = standardPanes.isEmpty ? youtubePanes : standardPanes
        if let activePane, pool.contains(where: { $0.id == activePane.id }) {
            return activePane
        }
        return pool.first(where: { $0.currentURL.contains("/feed/subscriptions") }) ?? pool.first
    }

    @discardableResult
    public func moveSubtab(dragged: PaneId, target: PaneId, after: Bool) -> Bool {
        let changed = reorderSubtabs(&subtabs, dragged: dragged, target: target, after: after)
        if changed { saveSession() }
        return changed
    }

    // MARK: - 更新

    /// メニュー・About からの手動確認。結果はピルとAbout画面へ反映し、Aboutは開いたままにする。
    public func checkForUpdates() {
        updateController.checkManually()
    }

    /// About画面のインストールボタンから確認ダイアログなしで更新を始める。
    public func installUpdate() {
        updateController.installAvailableUpdate()
    }

    public func retryUpdate() {
        updateController.retry()
    }
}