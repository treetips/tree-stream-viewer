// Blink（CEF）のブラウザサーフェスを SwiftUI から使う表現。

import AppKit
import QuartzCore
import SwiftUI

/// ペイン用のコンテナ。ホバー・クリック判定を配下のブラウザビューへ委ねる。
private final class PaneContainerView: NSView {
    var passThroughHits = false
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { .zero }
    override func hitTest(_ point: NSPoint) -> NSView? {
        if passThroughHits { return nil }
        guard let superview else { return nil }
        let localPoint = convert(point, from: superview)
        guard let browserView = subviews.first, browserView.frame.contains(localPoint) else { return nil }
        return super.hitTest(point)
    }
}

/// ブラウザの表示位置と状態。SwiftUI のモディファイアではなく NSView 側へ適用する。
public struct BrowserPanePlacement: Equatable {
    public let frame: CGRect
    public let isVisible: Bool
    public let isActive: Bool
    /// カード表示用の角丸（0 は角丸なし）。
    public let cornerRadius: CGFloat
    public init(frame: CGRect, isVisible: Bool, isActive: Bool, cornerRadius: CGFloat = 0) {
        self.frame = frame
        self.isVisible = isVisible
        self.isActive = isActive
        self.cornerRadius = cornerRadius
    }
}

/// CEF のブラウザビューを SwiftUI から使う表現。ビューはペインごとに1つだけ生成し、再利用する。
public struct CefPaneView: NSViewRepresentable {
    @ObservedObject public var pane: TabPane
    public var placement: BrowserPanePlacement

    public init(pane: TabPane, placement: BrowserPanePlacement) {
        self.pane = pane
        self.placement = placement
    }

    public final class Coordinator: NSObject, TSVCefBrowserViewDelegate {
        weak var pane: TabPane?
        /// 直前の表示状態。表示から非表示への切り替え時にホバープレビューを止めるために使う。
        var previousVisibility: Bool?
        weak var appliedVisibilityBrowserView: TSVCefBrowserView?
        var previousActiveness: Bool?
        /// 直前に非アクティブタイルのアニメーション停止を適用したか。差分適用で評価回数を抑える。
        var previousInactiveTilePaused: Bool?
        /// 自動リロードの暴走を防ぐための時刻記録（メインスレッド上でのみアクセス）。
        private var lastStallReloadAt: Date?
        private var processTerminationReloadDates: [Date] = []
        /// ブラウザビューのコンテナ。ホスト側の監視でビューを作り直すときに差し替え先として使う。
        weak var containerView: NSView?
        /// 現在のブラウザビュー。
        weak var browserView: TSVCefBrowserView?
        /// ホスト側監視の世代番号。ビューを作り直すと旧監視を無効にする。
        private var watchdogGeneration = 0
        /// 応答のないホスト側プローブが連続した回数（メインスレッド上でのみアクセス）。
        private var unresponsiveProbeCount = 0
        /// ビューの作り直しの時刻記録（メインスレッド上でのみアクセス）。
        private var recreationDates: [Date] = []

        /// ホスト側プローブの間隔。ページ側スクリプトはメインスレッドが固まると動けないため、ホストから応答を確かめる。
        private static let watchdogProbeInterval: TimeInterval = 15
        /// プローブがこの時間内に応答しなければメインスレッドがブロックされたとみなす。
        private static let watchdogProbeTimeout: TimeInterval = 5
        /// この回数連続で応答がなければビューを作り直す。
        private static let watchdogUnresponsiveLimit = 2

        /// プローブの応答を一度だけ通知するための箱。
        private final class ProbeBox: @unchecked Sendable {
            private let lock = NSLock()
            private var isResolved = false
            /// 未解決なら解決済みにして true、既に解決済みなら false。
            func resolve() -> Bool {
                lock.lock()
                defer { lock.unlock() }
                if isResolved { return false }
                isResolved = true
                return true
            }
        }

        init(pane: TabPane) {
            self.pane = pane
        }

        func attach(browserView: TSVCefBrowserView) {
            self.browserView = browserView
            pane?.onRendererDiscarded = { [weak self] in
                guard let self else { return }
                for subview in self.containerView?.subviews ?? [] where subview is TSVCefBrowserView {
                    subview.removeFromSuperview()
                }
                self.browserView = nil
            }
            scheduleWatchdogProbe(browserView: browserView)
        }

        /// 設定済みのブラウザビューを新規作成する（作り直し時も同じ構成で作り直すため共通化する）。
        func createBrowserView() -> TSVCefBrowserView {
            let view = TSVCefBrowserView(frame: .zero, delegate: self)
            attach(browserView: view)
            return view
        }

        /// 初期読み込みを即座に開始する。読み込みは全ペインで並行し、メディア初期化だけがゲートで直列化される。
        func loadInitial(browserView: TSVCefBrowserView, fallbackURLString: String?) {
            guard let pane else { return }
            let target = pane.pendingNavigationURL ?? fallbackURLString ?? pane.initialURL
            pane.pendingNavigationURL = nil
            browserView.loadURLString(target)
        }

        // MARK: - ホスト側監視（メインスレッド固着の検知と作り直し）

        /// ホスト側プローブを予約する。ページ側の監視はメインスレッドが固まると動けないため、
        /// ホストから定期的にスクリプトの応答を確かめ、連続して応答がなければビューを作り直す。
        private func scheduleWatchdogProbe(browserView: TSVCefBrowserView) {
            watchdogGeneration += 1
            let generation = watchdogGeneration
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.watchdogProbeInterval) { [weak self, weak browserView] in
                guard let self, let browserView, watchdogGeneration == generation, pane?.browserView === browserView else { return }
                guard !browserView.currentURLString.isEmpty else {
                    scheduleWatchdogProbe(browserView: browserView)
                    return
                }
                probeResponsive(browserView: browserView) { [weak self] responsive in
                    guard let self, watchdogGeneration == generation, pane?.browserView === browserView else { return }
                    if responsive {
                        unresponsiveProbeCount = 0
                    } else {
                        unresponsiveProbeCount += 1
                        NSLog("[cef] host probe unresponsive %d/%d", unresponsiveProbeCount, Self.watchdogUnresponsiveLimit)
                        if unresponsiveProbeCount >= Self.watchdogUnresponsiveLimit {
                            unresponsiveProbeCount = 0
                            recreateBrowserView(oldBrowserView: browserView)
                            // 作り替えられた場合は attach 側で次世代の監視が予約される。
                            guard pane?.browserView === browserView else { return }
                            // 上限で作り直せなかった場合は監視を止める（無限にプローブとログを繰り返さない）。
                            if recreationDates.count >= 2 { return }
                        }
                    }
                    scheduleWatchdogProbe(browserView: browserView)
                }
            }
        }

        /// 簡単なスクリプトを評価し、制限時間内に応答が返るか確かめる。
        private func probeResponsive(browserView: TSVCefBrowserView, completion: @escaping (Bool) -> Void) {
            let box = ProbeBox()
            browserView.evaluateJavaScript("1") { value in
                if box.resolve() { completion((value as? NSNumber)?.intValue == 1) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.watchdogProbeTimeout) {
                if box.resolve() { completion(false) }
            }
        }

        /// 応答のないビューを破棄して新しいビューへ作り替える。
        /// 固まったプロセスはページ内からのリロードでは回復できないため、ビュー自体を作り直す。
        /// 短時間の繰り返しは制限し、連続で作り直すときはログだけ残して停止する。
        private func recreateBrowserView(oldBrowserView: TSVCefBrowserView) {
            guard let pane, let containerView, pane.browserView === oldBrowserView else { return }
            let now = Date()
            recreationDates = recreationDates.filter { now.timeIntervalSince($0) < 600 }
            guard recreationDates.count < 2 else {
                NSLog("[cef] host probe unresponsive repeatedly; skip recreation")
                return
            }
            recreationDates.append(now)
            NSLog("[cef] host probe unresponsive; recreating browser view")
            let current = oldBrowserView.currentURLString
            let targetURLString = (!current.isEmpty && current != "about:blank") ? current : pane.currentURL
            PaneLoadGate.shared.cancel(id: pane.id)
            let newBrowserView = createBrowserView()
            newBrowserView.frame = oldBrowserView.frame
            newBrowserView.alphaValue = oldBrowserView.alphaValue
            newBrowserView.isHidden = oldBrowserView.isHidden
            pane.attach(browserView: newBrowserView)
            previousActiveness = nil
            oldBrowserView.closeBrowser()
            oldBrowserView.removeFromSuperview()
            containerView.addSubview(newBrowserView)
            loadInitial(browserView: newBrowserView, fallbackURLString: targetURLString)
        }

        // MARK: - TSVCefBrowserViewDelegate

        public func cefView(_ view: NSView, titleDidChange title: String) {
            guard !title.isEmpty else { return }
            Task { @MainActor [weak self] in
                self?.pane?.updateTitle(title)
            }
        }

        public func cefView(_ view: NSView, urlDidChange url: String, isMainFrame: Bool) {
            guard isMainFrame else { return }
            pane?.updateCurrentURL(url)
        }

        public func cefViewDidStartLoad(_ view: NSView) {
            // 画像やテキストなどスクリプトが走らない新規ドキュメントへ遷移した場合に、
            // 前のページのテーマカラーが残り続けないようクリアする。
            pane?.updateThemeColorHex(nil)
        }

        public func cefViewDidFinishLoad(_ view: NSView) {
            unresponsiveProbeCount = 0
            if let browserView, !browserView.currentURLString.isEmpty {
                pane?.updateCurrentURL(browserView.currentURLString)
            }
            pane?.applyMutedOnLoad()
            if previousInactiveTilePaused == true {
                pane?.applyInactiveTileAnimationPause(true)
            }
        }

        public func cefView(_ view: NSView, didFailLoadWithErrorText errorText: String) {
            NSLog("[cef] failed: %@", errorText)
        }

        public func cefView(_ view: NSView, receivedIpcMessage message: String, isMainFrame: Bool) {
            guard let pane else { return }
            let body = message
            if body == PaneScripts.activationMessage {
                guard isMainFrame else { return }
                pane.onActivate?()
            } else if body.hasPrefix(PaneScripts.faviconMessagePrefix) {
                guard isMainFrame else { return }
                let url = String(body.dropFirst(PaneScripts.faviconMessagePrefix.count))
                if url.hasPrefix("https://") { pane.updateFaviconURL(url) }
            } else if body.hasPrefix(PaneScripts.themeColorMessagePrefix) {
                guard isMainFrame else { return }
                let value = String(body.dropFirst(PaneScripts.themeColorMessagePrefix.count))
                pane.updateThemeColorHex(value.isEmpty ? nil : value)
            } else if body.hasPrefix(PaneScripts.mediaStateMessagePrefix) {
                guard isMainFrame else { return }
                pane.updateSavedMediaState(fromJSON: String(body.dropFirst(PaneScripts.mediaStateMessagePrefix.count)))
            } else if body == PaneScripts.playbackStalledMessage {
                // サブフレーム（広告・外部iframe）からの偽装リロード要求を拒否し、ネイティブ側でも10分のクールダウンを強制する。
                guard isMainFrame else { return }
                let now = Date()
                if let last = lastStallReloadAt, now.timeIntervalSince(last) < 600 { return }
                lastStallReloadAt = now
                pane.reload()
            } else if body == PaneScripts.mediaGateRequestMessage {
                // メインフレームからの初期化許可要求だけを受け付け、順番が来たらページへ許可を返す。
                guard isMainFrame else { return }
                PaneLoadGate.shared.request(id: pane.id) { [weak pane] in
                    pane?.grantMediaAppend()
                }
            } else if body == PaneScripts.mediaGateDoneMessage {
                guard isMainFrame else { return }
                PaneLoadGate.shared.finish(id: pane.id)
            } else if body.hasPrefix(PaneScripts.openTabMessagePrefix) {
                // サブフレームからの新規タブ要求の偽造を防ぐため、メインフレームからの通知に限る。
                guard isMainFrame else { return }
                let url = String(body.dropFirst(PaneScripts.openTabMessagePrefix.count))
                if isAllowedNavigation(url) { pane.onNewTabRequested?(url) }
            }
        }

        /// メモリ圧迫やクラッシュでレンダラープロセスが終了したとき、そのまま無音・再生不可のままにせず再読込する。
        public func cefViewDidActivate(_ view: NSView) {
            pane?.onActivate?()
        }

        public func cefViewDidTerminateRenderProcess(_ view: NSView) {
            let now = Date()
            processTerminationReloadDates = processTerminationReloadDates.filter { now.timeIntervalSince($0) < 300 }
            // クラッシュを繰り返すページで無限に再読込しないよう、5分間に最大2回までとする。
            guard processTerminationReloadDates.count < 2 else {
                NSLog("[cef] render process terminated repeatedly; skip auto reload")
                return
            }
            processTerminationReloadDates.append(now)
            NSLog("[cef] render process terminated; reloading")
            if let browserView, !browserView.currentURLString.isEmpty, browserView.currentURLString != "about:blank" {
                browserView.reload()
            } else if let pane {
                pane.navigate(to: pane.currentURL)
            }
        }

        public func cefView(_ view: NSView, fullscreenModeChanged fullscreen: Bool) {
            pane?.isInFullscreen = fullscreen
            guard let window = view.window else { return }
            if fullscreen && !window.styleMask.contains(.fullScreen) {
                window.toggleFullScreen(nil)
            } else if !fullscreen && window.styleMask.contains(.fullScreen) {
                window.toggleFullScreen(nil)
            }
        }

        public func cefView(_ view: NSView, localizedContextMenuLabels labels: [String]) -> [String] {
            labels.map { ContextMenuLocalizer.localizedTitle($0, action: nil) ?? $0 }
        }

        public func cefView(_ view: NSView, requestedNewTabForURL url: String) {
            if isAllowedNavigation(url) {
                pane?.onNewTabRequested?(url)
            }
        }
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(pane: pane)
    }

    public func makeNSView(context: Context) -> NSView {
        let container = PaneContainerView(frame: .zero)
        context.coordinator.containerView = container
        if let existing = pane.browserView {
            existing.delegate = context.coordinator
            context.coordinator.attach(browserView: existing)
            existing.wantsLayer = true
            existing.removeFromSuperview()
            container.addSubview(existing)
        } else if !pane.isRendererDiscarded || placement.isVisible {
            // 初回生成では非表示タブも事前に読み込む。破棄済みのペインは再表示時に作り直す。
            let browserView = makeBrowserView(
                context: context,
                fallbackURLString: pane.isRendererDiscarded ? pane.currentURL : nil)
            browserView.wantsLayer = true
            browserView.removeFromSuperview()
            container.addSubview(browserView)
        }
        container.passThroughHits = !placement.isVisible
        return container
    }

    private func makeBrowserView(context: Context, fallbackURLString: String?) -> TSVCefBrowserView {
        let browserView = context.coordinator.createBrowserView()
        pane.attach(browserView: browserView)
        // 初期読み込みは即座に開始する。メディア初期化だけがゲートで直列化される。
        context.coordinator.loadInitial(browserView: browserView, fallbackURLString: fallbackURLString)
        return browserView
    }

    public static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        // 一時的な dismantle では閉じない。ビューはペインが保持して再利用する前提であり、
        // 実際に閉じる経路はタブを閉じたとき（ペイン破棄に伴うビュー破棄）に限る。
    }

    public func updateNSView(_ view: NSView, context: Context) {
        context.coordinator.pane = pane
        guard let container = view as? PaneContainerView else { return }
        pane.setPaneVisible(placement.isVisible)
        if pane.browserView == nil, pane.isRendererDiscarded, placement.isVisible {
            // 非表示中に破棄したレンダラーを再表示時に作り直し、保存したURLから読み込み直す。
            for subview in container.subviews where subview is TSVCefBrowserView {
                subview.removeFromSuperview()
            }
            let newBrowserView = context.coordinator.createBrowserView()
            pane.attach(browserView: newBrowserView)
            newBrowserView.wantsLayer = true
            newBrowserView.removeFromSuperview()
            container.addSubview(newBrowserView)
            context.coordinator.loadInitial(browserView: newBrowserView, fallbackURLString: pane.currentURL)
        }
        guard let browserView = pane.browserView else {
            container.passThroughHits = !placement.isVisible
            return
        }
        // 位置・表示・ヒット判定は SwiftUI のモディファイアではなく NSView 側で適用する。
        // 状態に応じてモディファイアを変えると NSView が付け外しされ、ページが再描画される。
        if browserView.frame != placement.frame { browserView.frame = placement.frame }
        // カード表示のため角を丸める。全画面中は角丸を外す。
        if !browserView.wantsLayer { browserView.wantsLayer = true }
        let cornerRadius: CGFloat = pane.isInFullscreen ? 0 : placement.cornerRadius
        if browserView.layer?.cornerCurve != .continuous { browserView.layer?.cornerCurve = .continuous }
        if browserView.layer?.cornerRadius != cornerRadius { browserView.layer?.cornerRadius = cornerRadius }
        let masksToBounds = cornerRadius > 0
        if browserView.layer?.masksToBounds != masksToBounds { browserView.layer?.masksToBounds = masksToBounds }
        let targetAlpha: CGFloat = placement.isVisible ? 1 : 0
        // 非表示は alpha だけでなく isHidden にも反映し、レンダラー側でページを非表示扱いにして描画とタイマーを止める。
        // フレームは直前にタイル本来の位置へ更新済みのため、再表示時に全画面で一瞬描画されることはない。
        // アニメーションを無効にして透明度と隠蔽を同じトランザクションで切り替え、フェードによるフラッシュを防ぐ。
        if browserView.alphaValue != targetAlpha || browserView.isHidden == placement.isVisible {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0
                context.allowsImplicitAnimation = false
                browserView.alphaValue = targetAlpha
                browserView.isHidden = !placement.isVisible
            }, completionHandler: nil)
            CATransaction.commit()
        }
        // 画面から隠れたときは、ホバープレビューに加えてメイン動画も一時停止してデコードと通信を止める。
        if context.coordinator.previousVisibility != placement.isVisible
            || context.coordinator.appliedVisibilityBrowserView !== browserView {
            browserView.setHostVisible(placement.isVisible)
            context.coordinator.appliedVisibilityBrowserView = browserView
            if placement.isVisible {
                pane.setPlaybackSuspended(false)
            } else {
                pane.stopHoverPreview()
                pane.setPlaybackSuspended(true)
            }
        }
        context.coordinator.previousVisibility = placement.isVisible
        let inactiveTilePaused = placement.isVisible && !placement.isActive
        if context.coordinator.previousInactiveTilePaused != inactiveTilePaused {
            if inactiveTilePaused || context.coordinator.previousInactiveTilePaused != nil {
                pane.applyInactiveTileAnimationPause(inactiveTilePaused)
            }
            context.coordinator.previousInactiveTilePaused = inactiveTilePaused
        }
        browserView.setAccessibilityHidden(!placement.isVisible)
        container.passThroughHits = !placement.isVisible
        // ナビゲーション保留があれば適用する（make 後に navigate が呼ばれた場合）。
        if let pending = pane.pendingNavigationURL {
            pane.pendingNavigationURL = nil
            browserView.loadURLString(pending)
        }
        let becameActive = placement.isActive && context.coordinator.previousActiveness != true
        context.coordinator.previousActiveness = placement.isActive
        if becameActive, let window = browserView.window, !browserView.containsFirstResponder(),
           !(window.firstResponder is NSTextView) {
            // アクティブ化時にフォーカスを引き継ぐ。クリック直後は既にフォーカス済みのため安全。
            // タイトルやテーマ色の更新などで updateNSView が繰り返し呼ばれても、フォーカス済みなら積まない。
            DispatchQueue.main.async {
                if !browserView.isHidden, let window = browserView.window, !browserView.containsFirstResponder() {
                    // アドレスバー入力中は奪わないため、ファーストレスポンダがテキスト系の場合は避ける。
                    if !(window.firstResponder is NSTextView) {
                        browserView.focusHostView()
                    }
                }
            }
        }
    }
}
