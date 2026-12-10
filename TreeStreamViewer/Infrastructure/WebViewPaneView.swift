// WKWebView によるブラウザサーフェスの実装。

import AppKit
import Foundation
import SwiftUI
import WebKit

/// WebView へ設定するユーザーエージェント。
/// WKWebView の既定の表記には Version と Safari のトークンが無く、Google のログインで
/// 埋め込みブラウザとみなされて拒否される。エンジンと一致する Safari の表記を使う。
public let webViewUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/27.2 Safari/605.1.15"

/// ページへ注入するスクリプトとミュート適用スクリプト。
public enum WebViewScripts {
    public static let activationMessage = "__tsv_activated"
    public static let faviconMessagePrefix = "__tsv_favicon:"
    public static let openTabMessagePrefix = "__tsv_open_tab:"

    /// 全フレームへ注入し、マウスダウンとファビコンをホストへ通知する初期化スクリプト。
    public static let uiScript = """
    (() => { if (!window.__tsvUiGuard) { window.__tsvUiGuard = true; const post = (m) => { try { if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.ipc) { window.webkit.messageHandlers.ipc.postMessage(m); } } catch (e) {} }; document.addEventListener('mousedown', () => post('__tsv_activated'), true); document.addEventListener('click', (e) => { if (e.metaKey || e.button === 1) { const a = e.target && e.target.closest ? e.target.closest('a[href]') : null; if (a) { e.preventDefault(); e.stopPropagation(); post('__tsv_open_tab:' + a.href); } } }, true); const sendFavicon = () => { try { const l = document.querySelector('link[rel~="icon"]') || document.querySelector('link[rel="apple-touch-icon"]'); if (l && l.href) post('__tsv_favicon:' + l.href); } catch (e) {} }; document.addEventListener('DOMContentLoaded', sendFavicon); window.addEventListener('load', sendFavicon); } })();
    """

    /// ページ内の video 要素へミュート状態を適用するスクリプト。
    /// メインの video 要素（表示面積が最大）にだけ状態を適用し、他は常にミュートに保つ。
    public static func muteScript(muted: Bool) -> String {
        let flag = muted ? "true" : "false"
        return "{ window.__tsvMuted = \(flag); const apply = () => { const muted = window.__tsvMuted; const videos = Array.from(document.querySelectorAll('video')); if (!videos.length) return; const area = (v) => v.clientWidth * v.clientHeight; const main = videos.reduce((a, b) => area(b) > area(a) ? b : a); videos.forEach((v) => { try { const targetMuted = v === main && area(v) > 0 ? muted : true; if (v.muted !== targetMuted) v.muted = targetMuted; if (!targetMuted && v.volume !== 1) v.volume = 1; } catch (e) {} }); }; apply(); if (!window.__tsvMuteGuard) { window.__tsvMuteGuard = true; setInterval(apply, 2000); } }"
    }
}

/// WKWebView を SwiftUI から使う表現。ビューはペインごとに1つだけ生成し、再利用する。
public struct WebViewPaneView: NSViewRepresentable {
    @ObservedObject public var pane: TabPane
    public var isActive: Bool

    public init(pane: TabPane, isActive: Bool) {
        self.pane = pane
        self.isActive = isActive
    }

    public final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        weak var pane: TabPane?
        private var titleObservation: NSKeyValueObservation?

        init(pane: TabPane) {
            self.pane = pane
        }

        func attach(webView: WKWebView) {
            titleObservation = webView.observe(\.title, options: [.new]) { [weak self] webView, _ in
                guard let title = webView.title, !title.isEmpty else { return }
                DispatchQueue.main.async { self?.pane?.updateTitle(title) }
            }
        }

        // MARK: - WKScriptMessageHandler

        public func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let pane, let body = message.body as? String else { return }
            if body == WebViewScripts.activationMessage {
                pane.onActivate?()
            } else if body.hasPrefix(WebViewScripts.faviconMessagePrefix) {
                let url = String(body.dropFirst(WebViewScripts.faviconMessagePrefix.count))
                if url.hasPrefix("https://") { pane.updateFaviconURL(url) }
            } else if body.hasPrefix(WebViewScripts.openTabMessagePrefix) {
                let url = String(body.dropFirst(WebViewScripts.openTabMessagePrefix.count))
                if isAllowedNavigation(url) { pane.onNewTabRequested?(url) }
            }
        }

        // MARK: - WKUIDelegate (fullscreen)

        /// フルスクリーン状態を WebView 側へ通知する。
        /// macOS 13 以降は fullscreenState で自動処理されるが、
        /// YouTube は旧来の webViewDidEnterFullScreen 等の有無で全画面可否を判定するため併せて実装する。
        public var showingFullScreen: Bool { pane?.isInFullscreen ?? false }

        public func webViewDidEnterFullscreen(_ webView: WKWebView) {
            pane?.isInFullscreen = true
        }

        public func webViewDidExitFullscreen(_ webView: WKWebView) {
            pane?.isInFullscreen = false
        }

        /// 全画面化する。ウィンドウ全体をフルスクリーンにする。
        public func enterFullScreen(_ webView: WKWebView) {
            pane?.isInFullscreen = true
            guard let window = webView.window else { return }
            if !window.styleMask.contains(.fullScreen) {
                window.toggleFullScreen(nil)
            }
        }

        /// 全画面を終了する。
        public func exitFullScreen(_ webView: WKWebView) {
            pane?.isInFullscreen = false
            guard let window = webView.window, window.styleMask.contains(.fullScreen) else { return }
            window.toggleFullScreen(nil)
        }

        /// フルスクリーン状態の変化（新しい形式）を監視する。
        private var fullscreenObservation: NSKeyValueObservation?

        func attachFullscreenObservation(webView: WKWebView) {
            fullscreenObservation = webView.observe(\.fullscreenState, options: [.new]) { [weak self] _, change in
                guard let state = change.newValue else { return }
                DispatchQueue.main.async { [weak self] in
                    switch state {
                    case .inFullscreen: self?.pane?.isInFullscreen = true
                    case .notInFullscreen: self?.pane?.isInFullscreen = false
                    case .enteringFullscreen, .exitingFullscreen: break
                    @unknown default: break
                    }
                }
            }
        }

        // MARK: - WKNavigationDelegate

        public func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.cancel)
                return
            }
            // 新規ウィンドウ要求（target=_blank 等）は新しいタブとして開く。
            if navigationAction.targetFrame == nil {
                let urlString = url.absoluteString
                if isAllowedNavigation(urlString) {
                    pane?.onNewTabRequested?(urlString)
                    decisionHandler(.cancel)
                    return
                }
            }
            if isAllowedNavigation(url.absoluteString) {
                decisionHandler(.allow)
            } else {
                decisionHandler(.cancel)
            }
        }

        public func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                            decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            // ダウンロードは開始しない。表示できないコンテンツはキャンセルする。
            decisionHandler(.allow)
        }

        public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            if let url = webView.url {
                pane?.updateCurrentURL(url.absoluteString)
            }
            pane?.applyMutedOnLoad()
        }

        public func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            if let url = webView.url {
                pane?.updateCurrentURL(url.absoluteString)
            }
        }

        public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            NSLog("[webview] failed: %@", error.localizedDescription)
        }

        public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            NSLog("[webview] failed provisional: %@", error.localizedDescription)
        }

        // MARK: - WKUIDelegate

        public func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                            for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = navigationAction.request.url, isAllowedNavigation(url.absoluteString) {
                pane?.onNewTabRequested?(url.absoluteString)
            }
            return nil
        }
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(pane: pane)
    }

    public func makeNSView(context: Context) -> WKWebView {
        if let existing = pane.webView {
            return existing
        }
        let controller = WKUserContentController()
        let script = WKUserScript(source: WebViewScripts.uiScript, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        controller.addUserScript(script)
        controller.add(context.coordinator, name: "ipc")

        let configuration = WKWebViewConfiguration()
        configuration.userContentController = controller
        // Fullscreen API（要素の全画面化）を有効にする。既定は NO のため、
        // これが無いと YouTube 等が「全画面表示はできません」と判定する。
        let preferences = WKPreferences()
        preferences.isElementFullscreenEnabled = true
        configuration.preferences = preferences
        // ピクチャーインピクチャーを許可する（全画面表示の前提条件）。
        // macOS SDK では直接プロパティが公開されていないため、存在する場合のみ設定する。
        if configuration.responds(to: Selector("setAllowsPictureInPictureMediaPlayback:")) {
            configuration.setValue(true, forKey: "allowsPictureInPictureMediaPlayback")
        }
        // 全ペインで単一の永続プロファイル（既定の共有データストア）を共有し、ログイン状態を共有する。
        configuration.websiteDataStore = WKWebsiteDataStore.default()

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.customUserAgent = webViewUserAgent
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        #if DEBUG
        webView.isInspectable = true
        #endif
        context.coordinator.attach(webView: webView)
        context.coordinator.attachFullscreenObservation(webView: webView)
        pane.attach(webView: webView)
        if let url = URL(string: pane.initialURL) {
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    public func updateNSView(_ nsView: WKWebView, context: Context) {
        context.coordinator.pane = pane
        // ナビゲーション保留があれば適用する（make 後に navigate が呼ばれた場合）。
        if let pending = pane.pendingNavigationURL {
            pane.pendingNavigationURL = nil
            if let url = URL(string: pending) {
                nsView.load(URLRequest(url: url))
            }
        }
        if isActive {
            // アクティブ化時にフォーカスを引き継ぐ。クリック直後は既にフォーカス済みのため安全。
            DispatchQueue.main.async {
                if let window = nsView.window, window.firstResponder !== nsView {
                    // SwiftUI のタブ操作からのアクティブ化に限らず、WebView 表示時に必要。
                    // ただしアドレスバー入力中は奪わないため、ファーストレスポンダがテキスト系の場合は避ける。
                    if !(window.firstResponder is NSTextView) {
                        window.makeFirstResponder(nsView)
                    }
                }
            }
        }
    }
}