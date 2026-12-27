// 1つのペイン（WebView）の状態。

import AppKit
import Combine
import Foundation
import WebKit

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

    /// ページ内クリックでアクティブ化されたときに呼ばれる。
    public var onActivate: (() -> Void)?
    /// 新規ウィンドウ要求（target=_blank / Cmd+クリック等）を新しいタブとして開くために呼ばれる。
    public var onNewTabRequested: ((String) -> Void)?
    /// リダイレクト等でページのURLが変化したときに呼ばれる。セッション保存に使う。
    public var onCurrentURLChanged: ((String) -> Void)?

    /// 生成済みのネイティブビュー。SwiftUI が一時的に破棄しても再生成せず再利用するため強く保持する。
    public private(set) var webView: WKWebView?
    var pendingNavigationURL: String?
    /// 非表示などの理由で再生を保留しているか。読み込み完了時にも適用する。
    public private(set) var isPlaybackSuspended: Bool = false

    public init(id: PaneId, initialURL: String, isPinned: Bool) {
        self.id = id
        self.initialURL = initialURL
        self.isPinned = isPinned
        self.pinnedURL = isPinned ? initialURL : nil
        self.currentURL = initialURL
        self.title = initialURL
    }

    func attach(webView: WKWebView) {
        self.webView = webView
        installUserContentScripts(on: webView)
    }

    /// ドキュメント開始時に注入するスクリプト群を現在の状態で張り直す。
    private func installUserContentScripts(on webView: WKWebView) {
        let controller = webView.configuration.userContentController
        controller.removeAllUserScripts()
        controller.addUserScript(WKUserScript(
            source: WebViewScripts.uiScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false))
        controller.addUserScript(WKUserScript(
            source: WebViewScripts.mediaPolicyScript(
                paneMuted: isMuted,
                hoverVideo: hoverPreviewEnabled,
                hoverAudio: hoverPreviewAudioEnabled),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false))
        controller.addUserScript(WKUserScript(
            source: WebViewScripts.playbackMaintenanceScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true))
        controller.addUserScript(WKUserScript(
            source: WebViewScripts.userCSSScript(styles: userCSSStyles),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true))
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
        if let webView {
            // 表示中ならそのまま読み込む。保留にすると次回 updateNSView で二重に読み込まれる。
            pendingNavigationURL = nil
            webView.load(URLRequest(url: URL(string: url)!))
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
        webView?.evaluateJavaScript(WebViewScripts.clearFindScript, completionHandler: nil)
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
            webView?.evaluateJavaScript(WebViewScripts.clearFindScript, completionHandler: nil)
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
        guard let webView else { return }
        if findQuery.isEmpty {
            findMatchCount = 0
            findCurrentMatch = 0
            webView.evaluateJavaScript(WebViewScripts.clearFindScript, completionHandler: nil)
            return
        }
        let query = findQuery
        let script = WebViewScripts.findScript(query: query, backwards: backwards, reset: reset)
        webView.evaluateJavaScript(script) { [weak self] result, _ in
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
        guard let webView else { return nil }
        // SPA遷移では currentURL が更新されないため、WebViewの現在URLを優先する。
        let expectedVideoID = youtubeVideoID(from: webView.url?.absoluteString ?? currentURL)
        let extracted: (videoID: String?, locationVideoID: String?, startTimestamp: String?, epoch: Double?) = await withCheckedContinuation { (continuation: CheckedContinuation<(videoID: String?, locationVideoID: String?, startTimestamp: String?, epoch: Double?), Never>) in
            webView.evaluateJavaScript(WebViewScripts.scheduledStartScript) { value, _ in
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
        guard let webView else { return .failure(.unavailable) }
        let outcome: (streams: [YouTubeStreamCandidate], errorCode: String?) = await withCheckedContinuation { continuation in
            webView.callAsyncJavaScript(
                WebViewScripts.youtubeSubscriptionStreamsScript,
                arguments: [:],
                in: nil,
                in: .page
            ) { result in
                switch result {
                case .failure:
                    continuation.resume(returning: ([], "requestFailed"))
                case let .success(value):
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

    /// メイン動画が終了したかどうか。YouTubeの動画ページ以外では常に false を返す。
    public func isVideoEnded() async -> Bool {
        guard let webView,
              youtubeVideoID(from: webView.url?.absoluteString ?? currentURL) != nil else { return false }
        return await withCheckedContinuation { continuation in
            webView.evaluateJavaScript(WebViewScripts.videoEndedScript) { value, _ in
                continuation.resume(returning: (value as? NSNumber)?.boolValue ?? (value as? Bool) ?? false)
            }
        }
    }

    /// 高評価または低評価を自動で押す。既にどちらか押されていれば何もしない。
    @discardableResult
    public func clickAutoRating(like: Bool) async -> Bool {
        guard let webView,
              youtubeVideoID(from: webView.url?.absoluteString ?? currentURL) != nil else { return false }
        return await withCheckedContinuation { continuation in
            webView.evaluateJavaScript(WebViewScripts.autoRatingScript(like: like)) { value, _ in
                continuation.resume(returning: (value as? NSNumber)?.boolValue ?? (value as? Bool) ?? false)
            }
        }
    }

    public func goBack() { _ = webView?.goBack() }
    public func goForward() { _ = webView?.goForward() }
    public func reload() { _ = webView?.reload() }

    public func focusSurface() {
        guard let webView, let window = webView.window else { return }
        window.makeFirstResponder(webView)
    }

    /// タブを閉じる前に音声を止める。
    public func teardown() {
        isMuted = true
        applyMuted()
        webView?.stopLoading()
    }

    /// 非表示化などで画面から外れた際に、再生中のホバープレビューだけを停止する。
    public func stopHoverPreview() {
        webView?.evaluateJavaScript(WebViewScripts.stopHoverPreviewScript, completionHandler: nil)
    }

    private func applyMuted() {
        guard let webView else { return }
        // 次回の読み込みでも現在のミュート方針が注入されるようスクリプトを更新する。
        installUserContentScripts(on: webView)
        evaluateMediaPolicy(on: webView)
    }

    private func evaluateMediaPolicy(on webView: WKWebView) {
        let script = WebViewScripts.mediaPolicyScript(
            paneMuted: isMuted,
            hoverVideo: hoverPreviewEnabled,
            hoverAudio: hoverPreviewAudioEnabled)
        webView.evaluateJavaScript(script, completionHandler: nil)
    }

    func applyMutedOnLoad() {
        guard let webView else { return }
        evaluateMediaPolicy(on: webView)
        evaluateUserCSS(on: webView)
        if isPlaybackSuspended {
            webView.evaluateJavaScript(WebViewScripts.playbackSuspensionScript(suspended: true), completionHandler: nil)
        }
        if isFindBarVisible, !findQuery.isEmpty {
            performFind(backwards: false, reset: true)
        }
    }

    /// 非表示ペインの動画再生を一時停止・再開する。状態が変わるときだけページへ通知する。
    public func setPlaybackSuspended(_ suspended: Bool) {
        guard isPlaybackSuspended != suspended else { return }
        isPlaybackSuspended = suspended
        webView?.evaluateJavaScript(WebViewScripts.playbackSuspensionScript(suspended: suspended), completionHandler: nil)
    }

    /// 非アクティブなタイルの動画プレーヤー外アニメーションを止めるかどうかを適用する。
    public func applyInactiveTileAnimationPause(_ paused: Bool) {
        webView?.evaluateJavaScript(WebViewScripts.tileAnimationPauseScript(paused: paused), completionHandler: nil)
    }

    /// 現在のユーザーCSSをページへ再適用する。
    public func applyUserCSS() {
        guard let webView else { return }
        // 次回の読み込みでも現在のスタイルが注入されるようスクリプトを更新する。
        installUserContentScripts(on: webView)
        evaluateUserCSS(on: webView)
    }

    private func evaluateUserCSS(on webView: WKWebView) {
        let script = WebViewScripts.userCSSScript(styles: userCSSStyles)
        webView.evaluateJavaScript(script, completionHandler: nil)
    }
}