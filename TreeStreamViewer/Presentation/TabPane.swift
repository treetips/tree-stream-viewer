// 1つのペイン（WebView）の状態。

import AppKit
import Combine
import Foundation

/// 購読フィードから配信候補を取得できなかった理由。
nonisolated public enum YouTubeStreamsFetchError: Error, Equatable, Sendable {
    case unavailable
    case notSignedIn
    case requestFailed
}

/// WebView を持つペイン。ツールバーは共通のものがアクティブタブに対して働く。
@MainActor
public final class TabPane: ObservableObject, Identifiable {
    public let id: PaneId
    public let isPinned: Bool
    public let pinnedURL: String?
    public let initialURL: String

    /// フルスクリーン表示中かどうか。
    @Published public var isInFullscreen: Bool = false

    @Published public var currentURL: String
    @Published public var title: String
    @Published public private(set) var faviconURL: String?
    /// ページの `<meta name="theme-color">` から取得した色（`#rrggbb`）。未指定や不明な値では nil。
    @Published public private(set) var themeColorHex: String?
    @Published public private(set) var isMuted: Bool = false {
        didSet { applyMuted() }
    }

    /// ホバー時の動画プレビューの再生可否（ViewModelから設定される）。
    public var hoverPreviewEnabled: Bool = true {
        didSet { applyMuted() }
    }

    /// ホバー時の動画プレビューで音声を再生するか。
    public var hoverPreviewAudioEnabled: Bool = false {
        didSet { applyMuted() }
    }

    /// タブの表示幅に応じてYouTube画質を制限するか（ViewModelから設定される）。
    public var youtubeAutoQualityEnabled: Bool = false {
        didSet { applyAutoQuality() }
    }

    /// 画質自動調整の3段階（表示幅の上限と解像度の上限。ViewModelから設定される）。
    public var autoQualityTiers: [AutoQualityTier] = AutoQualityTier.defaults {
        didSet { applyAutoQuality() }
    }

    /// このペインへ適用するユーザーCSS一覧（ViewModelから設定される）。
    public var userCSSStyles: [UserCSSStyle] = []

    /// ページ内検索バーを表示しているか。
    @Published public var isFindBarVisible: Bool = false
    /// 検索バーの入力欄へフォーカスを移すための更新トークン。
    @Published public var findBarFocusToken: Int = 0
    /// ページ内検索の入力文字列。
    @Published public var findQuery: String = ""
    /// ページ内検索の一致件数。
    @Published public private(set) var findMatchCount: Int = 0
    /// ページ内検索の現在位置（1始まり、0は一致なし）。
    @Published public private(set) var findCurrentMatch: Int = 0
    /// ページ内検索の入力欄にフォーカスがあるか。
    public var isFindFieldFocused: Bool = false
    private var findDebounceTask: Task<Void, Never>?
    private var autoQualityApplyTask: Task<Void, Never>?
    /// 明示トリガーで適用を頼まれたが、まだページへ反映できていないかどうか。読み込み完了時に1回だけ反映する。
    private var needsAutoQualityApply = false

    /// ページ内クリックでアクティブ化されたときに呼ばれる。
    public var onActivate: (() -> Void)?
    /// 新規ウィンドウ要求（target=_blank / Cmd+クリック等）を新しいタブとして開くために呼ばれる。
    public var onNewTabRequested: ((String) -> Void)?
    /// リダイレクト等でページのURLが変化したときに呼ばれる。セッション保存に使う。
    public var onCurrentURLChanged: ((String) -> Void)?

    /// 生成済みのネイティブビュー。SwiftUI が一時的に破棄しても再生成せず再利用するため強く保持する。
    public private(set) var browserView: TSVCefBrowserView?
    /// レンダラー破棄時にホストビューを階層から外すための通知。
    var onRendererDiscarded: (() -> Void)?
    var pendingNavigationURL: String?
    /// 非表示などの理由で再生を保留しているか。読み込み完了時にも適用する。
    public private(set) var isPlaybackSuspended: Bool = false
    /// 現在画面に表示しているか。非表示ペインの破棄と定期パージの対象判定に使う。
    public private(set) var isPaneVisible: Bool = false
    /// メモリ解放のためレンダラーを破棄済みか。再表示時に作り直して読み込み直す。
    public private(set) var isRendererDiscarded: Bool = false
    /// 再読み込み時に復元するメイン動画の音量とミュート状態。
    public private(set) var savedMediaVolume: Double?
    public private(set) var savedMediaMuted: Bool?
    /// 非表示になってからレンダラーを破棄するまでの時間（分。0は無効）。
    public var hiddenPaneDiscardMinutes: Int = defaultHiddenPaneDiscardMinutes {
        didSet { if hiddenPaneDiscardMinutes != oldValue { scheduleHiddenDiscardIfNeeded() } }
    }
    private var hiddenSince: Date?
    private var hiddenDiscardTask: Task<Void, Never>?

    public init(id: PaneId, initialURL: String, isPinned: Bool) {
        self.id = id
        self.initialURL = initialURL
        self.isPinned = isPinned
        self.pinnedURL = isPinned ? initialURL : nil
        self.currentURL = initialURL
        self.title = initialURL
    }

    func attach(browserView: TSVCefBrowserView) {
        let isNewAttachment = self.browserView !== browserView
        self.browserView = browserView
        isRendererDiscarded = false
        updateDocumentStartScripts()
        // 初回生成・破棄後の再生成・ウォッチドッグによる作り直しのいずれでも画質設定を反映する。
        if isNewAttachment, youtubeAutoQualityEnabled {
            applyAutoQuality()
        }
    }

    /// ビューを閉じた後に保持を解く。
    func clearBrowserView() {
        browserView = nil
    }

    /// 画面への表示状態を反映する。非表示になったら破棄タイマーを開始し、再表示で取り消す。
    public func setPaneVisible(_ visible: Bool) {
        if isPaneVisible == visible {
            if !visible, !isRendererDiscarded, hiddenSince == nil {
                hiddenSince = Date()
                scheduleHiddenDiscardIfNeeded()
            }
            return
        }
        isPaneVisible = visible
        if visible {
            hiddenSince = nil
            hiddenDiscardTask?.cancel()
            hiddenDiscardTask = nil
        } else {
            hiddenSince = Date()
            scheduleHiddenDiscardIfNeeded()
        }
    }

    private func scheduleHiddenDiscardIfNeeded() {
        hiddenDiscardTask?.cancel()
        hiddenDiscardTask = nil
        let minutes = hiddenPaneDiscardMinutes
        guard minutes > 0, let hiddenSince, !isPaneVisible, !isRendererDiscarded, browserView != nil else {
            return
        }
        let elapsed = Date().timeIntervalSince(hiddenSince)
        let remaining = max(0, Double(minutes * 60) - elapsed)
        hiddenDiscardTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(remaining))
            guard !Task.isCancelled else { return }
            self?.discardHiddenRendererIfNeeded()
        }
    }

    private func discardHiddenRendererIfNeeded() {
        guard !isPaneVisible, !isRendererDiscarded, let view = browserView else { return }
        PaneLoadGate.shared.cancel(id: id)
        // SPA遷移では currentURL が古いことがあるため、破棄直前の現在URLを復元先として取り込む。
        let lastURL = view.currentURLString
        if !lastURL.isEmpty, lastURL != "about:blank" { updateCurrentURL(lastURL) }
        view.closeBrowser()
        clearBrowserView()
        isRendererDiscarded = true
        hiddenSince = nil
        hiddenDiscardTask = nil
        onRendererDiscarded?()
        NSLog("[cef] discarded hidden renderer pane=%llu", id.rawValue)
    }

    /// レンダラーへメモリ圧迫通知を送る。critical ではJavaScriptヒープの強制解放も行う。
    public func purgeMemory(critical: Bool) {
        guard let browserView else { return }
        browserView.simulateMemoryPressureNotification(withLevel: critical ? "critical" : "moderate")
        if critical {
            browserView.forciblyPurgeJavaScriptMemory()
        }
    }

    func updateSavedMediaState(fromJSON json: String) {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let dict = object as? [String: Any] else { return }
        if let volume = dict["volume"] as? NSNumber {
            savedMediaVolume = min(max(volume.doubleValue, 0), 1)
        }
        if let muted = dict["muted"] as? NSNumber {
            savedMediaMuted = muted.boolValue
        }
    }

    private func restoreSavedMediaState(on browserView: TSVCefBrowserView) {
        guard let volume = savedMediaVolume, let muted = savedMediaMuted else { return }
        browserView.executeJavaScript(PaneScripts.restoreMediaStateScript(volume: volume, muted: muted))
    }

    /// ドキュメント開始時に注入するスクリプト群を現在の状態でレンダラへ送る。
    private func updateDocumentStartScripts() {
        guard let browserView else { return }
        browserView.updateDocumentStartScripts(
            [
                PaneScripts.uiScript,
                PaneScripts.mediaPolicyScript(
                    paneMuted: isMuted,
                    hoverVideo: hoverPreviewEnabled,
                    hoverAudio: hoverPreviewAudioEnabled,
                    savedVolume: savedMediaVolume,
                    savedMuted: savedMediaMuted),
                PaneScripts.mediaGateScript,
                PaneScripts.playbackMaintenanceScript,
                PaneScripts.userCSSScript(styles: userCSSStyles),
                PaneScripts.autoQualityScript(enabled: youtubeAutoQualityEnabled, tiers: autoQualityTiers, trigger: false),
            ],
            mainFrameOnly: [false, false, true, true, true, true])
    }

    func updateTitle(_ value: String) {
        if title != value { title = value }
    }

    func updateCurrentURL(_ value: String) {
        if currentURL != value {
            currentURL = value
            onCurrentURLChanged?(value)
        }
    }

    func updateFaviconURL(_ value: String?) {
        if faviconURL != value { faviconURL = value }
    }

    func updateThemeColorHex(_ value: String?) {
        let normalized = value.flatMap { normalizedThemeColorHex($0) }
        if themeColorHex != normalized { themeColorHex = normalized }
    }

    public func setMuted(_ muted: Bool) {
        isMuted = muted
    }

    public func navigate(to url: String) {
        updateCurrentURL(url)
        if let browserView {
            // 表示中ならそのまま読み込む。保留にすると次回 updateNSView で二重に読み込まれる。
            pendingNavigationURL = nil
            browserView.loadURLString(url)
        } else {
            pendingNavigationURL = url
        }
    }

    /// ページ内検索バーを開く。
    public func openFindBar() {
        isFindBarVisible = true
        findBarFocusToken &+= 1
        if !findQuery.isEmpty { performFind(backwards: false, reset: true) }
    }

    /// ページ内検索バーを閉じ、ハイライトを解除する。
    public func closeFindBar() {
        isFindBarVisible = false
        isFindFieldFocused = false
        findDebounceTask?.cancel()
        findDebounceTask = nil
        findQuery = ""
        findMatchCount = 0
        findCurrentMatch = 0
        browserView?.executeJavaScript(PaneScripts.clearFindScript)
        focusSurface()
    }

    /// 検索文字列を設定して検索する。入力のたびに全走査しないようデバウンスする。
    public func setFindQuery(_ query: String) {
        findQuery = query
        findDebounceTask?.cancel()
        findDebounceTask = nil
        if query.isEmpty {
            findMatchCount = 0
            findCurrentMatch = 0
            browserView?.executeJavaScript(PaneScripts.clearFindScript)
            return
        }
        findDebounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            self?.performFind(backwards: false, reset: true)
        }
    }

    /// 次または前の一致へ移動する。
    public func findNext(backwards: Bool) {
        guard !findQuery.isEmpty else { return }
        findDebounceTask?.cancel()
        findDebounceTask = nil
        performFind(backwards: backwards, reset: false)
    }

    private func performFind(backwards: Bool, reset: Bool) {
        guard let browserView else { return }
        if findQuery.isEmpty {
            findMatchCount = 0
            findCurrentMatch = 0
            browserView.executeJavaScript(PaneScripts.clearFindScript)
            return
        }
        let query = findQuery
        let script = PaneScripts.findScript(query: query, backwards: backwards, reset: reset)
        browserView.evaluateJavaScript(script) { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self, let dict = result as? [String: Any] else { return }
                // 入力中に古い結果が届いた場合は無視する。
                guard self.findQuery == query else { return }
                let count = (dict["count"] as? NSNumber)?.intValue ?? 0
                let index = (dict["index"] as? NSNumber)?.intValue ?? 0
                self.findMatchCount = count
                self.findCurrentMatch = index
            }
        }
    }

    /// YouTube配信の開始時刻（配信予定または配信中の開始時刻）をページ内データから取得する。
    /// 取得できないページや別動画の応答しか得られない場合は nil。
    public func scheduledStartTime() async -> Date? {
        guard let browserView else { return nil }
        // SPA遷移では currentURL が更新されないため、ブラウザの現在URLを優先する。
        let expectedVideoID = youtubeVideoID(from: browserView.currentURLString.isEmpty ? currentURL : browserView.currentURLString)
        let extracted: (videoID: String?, locationVideoID: String?, startTimestamp: String?, epoch: Double?) = await withCheckedContinuation { (continuation: CheckedContinuation<(videoID: String?, locationVideoID: String?, startTimestamp: String?, epoch: Double?), Never>) in
            browserView.evaluateJavaScript(PaneScripts.scheduledStartScript) { value in
                let dict = value as? [String: Any]
                continuation.resume(returning: (
                    videoID: dict?["videoId"] as? String,
                    locationVideoID: dict?["locationVideoId"] as? String,
                    startTimestamp: dict?["startTimestamp"] as? String,
                    epoch: (dict?["scheduledStartEpoch"] as? NSNumber)?.doubleValue))
            }
        }
        return youTubeStartDate(
            videoID: extracted.videoID,
            expectedVideoID: extracted.locationVideoID ?? expectedVideoID,
            startTimestamp: extracted.startTimestamp,
            scheduledStartEpoch: extracted.epoch)
    }

    /// ログイン中のYouTubeセッションで購読フィードからライブ配信と配信予定を取得する。
    /// 画面のHTMLではなくYouTubeのJSONを読むため、ページの見た目が変わっても影響を受けにくい。
    public func fetchYouTubeSubscriptionStreams() async -> Result<[YouTubeStreamCandidate], YouTubeStreamsFetchError> {
        guard let browserView else { return .failure(.unavailable) }
        let outcome: (streams: [YouTubeStreamCandidate], errorCode: String?) = await withCheckedContinuation { continuation in
            browserView.evaluateAsyncJavaScript(PaneScripts.youtubeSubscriptionStreamsScript) { value in
                guard let dict = value as? [String: Any] else {
                    continuation.resume(returning: ([], "requestFailed"))
                    return
                }
                if let errorCode = dict["error"] as? String {
                    continuation.resume(returning: ([], errorCode))
                    return
                }
                let rawStreams = dict["streams"] as? [[String: Any]] ?? []
                let streams = rawStreams.compactMap { item -> YouTubeStreamCandidate? in
                    guard let videoID = item["videoId"] as? String, !videoID.isEmpty else { return nil }
                    let title = item["title"] as? String ?? videoID
                    let channelName = item["channelName"] as? String
                    let isLive = (item["isLive"] as? NSNumber)?.boolValue ?? false
                    let startEpoch = (item["startEpoch"] as? NSNumber)?.doubleValue
                    let startTimestamp = item["startTimestamp"] as? String
                    return YouTubeStreamCandidate(videoID: videoID, title: title, channelName: channelName,
                                                  isLive: isLive, startEpoch: startEpoch, startTimestamp: startTimestamp)
                }
                continuation.resume(returning: (streams, nil))
            }
        }
        if let errorCode = outcome.errorCode {
            switch errorCode {
            case "notSignedIn": return .failure(.notSignedIn)
            case "unavailable": return .failure(.unavailable)
            default: return .failure(.requestFailed)
            }
        }
        return .success(outcome.streams)
    }

    /// 高評価または低評価を自動で押す。既にどちらか押されていれば何もしない。
    @discardableResult
    public func clickAutoRating(like: Bool) async -> Bool {
        guard let browserView,
              youtubeVideoID(from: browserView.currentURLString.isEmpty ? currentURL : browserView.currentURLString) != nil else { return false }
        return await withCheckedContinuation { continuation in
            browserView.evaluateJavaScript(PaneScripts.autoRatingScript(like: like)) { value in
                continuation.resume(returning: (value as? NSNumber)?.boolValue ?? (value as? Bool) ?? false)
            }
        }
    }

    public func goBack() { browserView?.goBack() }
    public func goForward() { browserView?.goForward() }
    public func reload() { browserView?.reload() }

    public func focusSurface() {
        browserView?.focusHostView()
    }

    /// タブを閉じる前に音声を止める。
    public func teardown() {
        // メディア初期化の順番待ちや保持が残ると後続のペインが進まなくなるため先に取り消す。
        PaneLoadGate.shared.cancel(id: id)
        isMuted = true
        applyMuted()
        browserView?.stopLoading()
        browserView?.closeBrowser()
        clearBrowserView()
        hiddenDiscardTask?.cancel()
        hiddenDiscardTask = nil
        hiddenSince = nil
    }

    /// メディア初期化の許可をページへ伝える。保留されていた最初のバッファ追加が再開される。
    public func grantMediaAppend() {
        browserView?.executeJavaScript("window.__tsvGrantMediaAppend && window.__tsvGrantMediaAppend()")
    }

    /// 非表示化などで画面から外れた際に、再生中のホバープレビューだけを停止する。
    public func stopHoverPreview() {
        browserView?.executeJavaScript(PaneScripts.stopHoverPreviewScript)
    }

    private func applyMuted() {
        guard let browserView else { return }
        // 次回の読み込みでも現在のミュート方針が注入されるようスクリプトを更新する。
        browserView.setAudioMuted(isMuted)
        updateDocumentStartScripts()
        evaluateMediaPolicy(on: browserView)
    }

    private func evaluateMediaPolicy(on browserView: TSVCefBrowserView) {
        let script = PaneScripts.mediaPolicyScript(
            paneMuted: isMuted,
            hoverVideo: hoverPreviewEnabled,
            hoverAudio: hoverPreviewAudioEnabled,
            savedVolume: savedMediaVolume,
            savedMuted: savedMediaMuted)
        browserView.executeJavaScript(script)
    }

    func applyMutedOnLoad() {
        guard let browserView else { return }
        browserView.setAudioMuted(isMuted)
        evaluateMediaPolicy(on: browserView)
        restoreSavedMediaState(on: browserView)
        evaluateUserCSS(on: browserView)
        // 読み込み完了自体はトリガーにしない。タブ追加など明示トリガーで保留された適用だけをここで反映する。
        // 初期の about:blank の完了では消費しない（本ページの読み込み完了時に反映するため）。
        if needsAutoQualityApply, hasRealPage(browserView) {
            needsAutoQualityApply = false
            autoQualityApplyTask?.cancel()
            autoQualityApplyTask = nil
            updateDocumentStartScripts()
            evaluateAutoQuality(on: browserView)
        }
        if isPlaybackSuspended {
            browserView.executeJavaScript(PaneScripts.playbackSuspensionScript(suspended: true))
        }
        if isFindBarVisible, !findQuery.isEmpty {
            performFind(backwards: false, reset: true)
        }
    }

    /// 非表示ペインの動画再生を一時停止・再開する。状態が変わるときだけページへ通知する。
    public func setPlaybackSuspended(_ suspended: Bool) {
        guard isPlaybackSuspended != suspended else { return }
        isPlaybackSuspended = suspended
        browserView?.executeJavaScript(PaneScripts.playbackSuspensionScript(suspended: suspended))
    }

    /// 非アクティブなタイルの動画プレーヤー外アニメーションを止めるかどうかを適用する。
    public func applyInactiveTileAnimationPause(_ paused: Bool) {
        browserView?.executeJavaScript(PaneScripts.tileAnimationPauseScript(paused: paused))
    }

    /// 現在のユーザーCSSをページへ再適用する。
    public func applyUserCSS() {
        guard let browserView else { return }
        // 次回の読み込みでも現在のスタイルが注入されるようスクリプトを更新する。
        updateDocumentStartScripts()
        evaluateUserCSS(on: browserView)
    }

    private func evaluateUserCSS(on browserView: TSVCefBrowserView) {
        let script = PaneScripts.userCSSScript(styles: userCSSStyles)
        browserView.executeJavaScript(script)
    }

    /// 現在の画質自動調整の設定をページへ再適用する。設定値の連続変更のような連続トリガーはまとめて1回だけ適用する。
    /// ビューがまだ無いときは保留し、読み込み完了時に反映する（タブ追加時に新しいタブへ適用するため）。
    public func applyAutoQuality() {
        needsAutoQualityApply = true
        guard browserView != nil else { return }
        autoQualityApplyTask?.cancel()
        autoQualityApplyTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, let self, let browserView = self.browserView else { return }
            // 読み込み中は適用しても遷移で破棄されるため、保留したまま読み込み完了時に反映させる。
            guard !browserView.isLoading, self.hasRealPage(browserView) else { return }
            self.needsAutoQualityApply = false
            // 次回の読み込みでも現在の設定が注入されるようスクリプトを更新する。
            self.updateDocumentStartScripts()
            self.evaluateAutoQuality(on: browserView)
        }
    }

    /// 実際のページが表示されているかどうか（初期の about:blank を除く）。
    private func hasRealPage(_ browserView: TSVCefBrowserView) -> Bool {
        let url = browserView.currentURLString
        return !url.isEmpty && url != "about:blank"
    }

    private func evaluateAutoQuality(on browserView: TSVCefBrowserView) {
        let script = PaneScripts.autoQualityScript(enabled: youtubeAutoQualityEnabled, tiers: autoQualityTiers, trigger: true)
        browserView.executeJavaScript(script)
    }
}