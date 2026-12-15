// 1つのペイン（WebView）の状態。

import AppKit
import Foundation
import WebKit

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

    /// ページ内クリックでアクティブ化されたときに呼ばれる。
    public var onActivate: (() -> Void)?
    /// 新規ウィンドウ要求（target=_blank / Cmd+クリック等）を新しいタブとして開くために呼ばれる。
    public var onNewTabRequested: ((String) -> Void)?

    /// 生成済みのネイティブビュー。Infrastructure の表現が保持する。
    public private(set) weak var webView: WKWebView?
    var pendingNavigationURL: String?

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
    }

    func updateTitle(_ value: String) {
        if title != value { title = value }
    }

    func updateCurrentURL(_ value: String) {
        if currentURL != value { currentURL = value }
    }

    func updateFaviconURL(_ value: String?) {
        if faviconURL != value { faviconURL = value }
    }

    public func setMuted(_ muted: Bool) {
        isMuted = muted
    }

    public func navigate(to url: String) {
        currentURL = url
        if let webView {
            // 表示中ならそのまま読み込む。保留にすると次回 updateNSView で二重に読み込まれる。
            pendingNavigationURL = nil
            webView.load(URLRequest(url: URL(string: url)!))
        } else {
            pendingNavigationURL = url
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

    private func applyMuted() {
        guard let webView else { return }
        let script = WebViewScripts.mediaPolicyScript(paneMuted: isMuted, hoverVideo: hoverPreviewEnabled, hoverAudio: hoverPreviewAudioEnabled)
        webView.evaluateJavaScript(script, completionHandler: nil)
    }

    func applyMutedOnLoad() {
        applyMuted()
        applyUserCSS()
    }

    /// 現在のユーザーCSSをページへ再適用する。
    public func applyUserCSS() {
        guard let webView else { return }
        let script = WebViewScripts.userCSSScript(styles: userCSSStyles)
        webView.evaluateJavaScript(script, completionHandler: nil)
    }
}