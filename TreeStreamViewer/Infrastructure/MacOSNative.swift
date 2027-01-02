// macOS のブラウザ編集操作・コンテキストメニュー日本語化・ウィンドウドラッグ。

import AppKit
import Dispatch
import Foundation
import SwiftUI

/// macOSのメモリ圧迫通知を監視する。warning/criticalを受けたら真偽値で通知する。
/// sourceへのアクセスはロックで保護し、メインアクター以外から呼ばれても競合しない。
nonisolated public final class MemoryPressureMonitor: @unchecked Sendable {
    private let lock = NSLock()
    private var _source: DispatchSourceMemoryPressure?
    private let onPressure: @Sendable (Bool) -> Void

    public init(onPressure: @escaping @Sendable (Bool) -> Void) {
        self.onPressure = onPressure
    }

    private var source: DispatchSourceMemoryPressure? {
        get { lock.lock(); defer { lock.unlock() }; return _source }
        set { lock.lock(); _source = newValue; lock.unlock() }
    }

    public func start() {
        lock.lock()
        guard _source == nil else { lock.unlock(); return }
        lock.unlock()
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            let event = source.data
            guard !event.isEmpty else { return }
            self.onPressure(event.contains(.critical))
        }
        // resume前に代入しておき、resume直後のイベントを取りこぼさない。
        self.source = source
        source.resume()
    }

    public func cancel() {
        let current = source
        source = nil
        current?.cancel()
    }

    deinit {
        _source?.cancel()
    }
}

/// WebView にフォーカスがあるとき、標準の編集ショートカット（コピー等）を実行する。
/// アプリのツールバーやアドレスバーにフォーカスがある場合は false を返し、元の配送を維持する。
nonisolated public enum WebEditingShortcut {
    public static func action(characters: String, alt: Bool, shift: Bool) -> Selector? {
        if alt { return nil }
        switch (characters, shift) {
        case ("v", false): return NSSelectorFromString("paste:")
        case ("c", false): return NSSelectorFromString("copy:")
        case ("x", false): return NSSelectorFromString("cut:")
        case ("a", false): return NSSelectorFromString("selectAll:")
        case ("z", false): return NSSelectorFromString("undo:")
        case ("z", true), ("Z", true): return NSSelectorFromString("redo:")
        default: return nil
        }
    }

    @MainActor
    public static func forwardIfWebViewFocused(characters: String, alt: Bool, shift: Bool) -> Bool {
        guard let action = action(characters: characters.lowercased(), alt: alt, shift: shift) else { return false }
        guard let window = NSApp.keyWindow, let responder = window.firstResponder else { return false }
        guard let browserView = cefBrowserView(for: responder) else { return false }
        // CEF 経由のペーストはレンダラ側の非同期クリップボード読み取りで異常終了するため、
        // キー入力の文脈でメインスレッドから同期的に読み取り、ページへ直接挿入する（テキストのみ）。
        if action == NSSelectorFromString("paste:") {
            // テキストが得られない場合は通常配送に委ねる（画像・ファイル等の貼り付けを優先するため）。
            guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty,
                  let data = try? JSONSerialization.data(withJSONObject: [text]),
                  let json = String(data: data, encoding: .utf8) else { return false }
            let literal = String(json.dropFirst().dropLast())
            browserView.executeJavaScript("document.execCommand('insertText', false, \(literal))")
            return true
        }
        return NSApp.sendAction(action, to: nil, from: nil)
    }

    @MainActor
    static func cefBrowserView(for responder: NSResponder) -> TSVCefBrowserView? {
        var current: NSResponder? = responder
        while let candidate = current {
            var view = candidate as? NSView
            while let candidateView = view {
                if let browserView = candidateView as? TSVCefBrowserView {
                    return browserView
                }
                view = candidateView.superview
            }
            current = candidate.nextResponder
        }
        return nil
    }

    @MainActor
    static func responderChainContainsBrowserView(_ responder: NSResponder) -> Bool {
        cefBrowserView(for: responder) != nil
    }
}

/// Cmd+文字系のショートカットを WebView のフォーカス時にも効かせるローカルイベントモニタ。
@MainActor
public final class ShortcutMonitor {
    public struct Actions {
        public var addTab: () -> Void
        public var closeActiveTab: () -> Void
        public var reloadActiveTab: () -> Void
        public var focusPreviousTab: () -> Void
        public var focusNextTab: () -> Void
        public var selectTabPosition: (Int) -> Void
        public var findInPage: () -> Void
        public var focusAddressBar: () -> Void
        public var findNextInPage: (Bool) -> Void
        public var hasVisibleFindBar: () -> Bool
        public var closeFindInPage: () -> Void
        public init(addTab: @escaping () -> Void, closeActiveTab: @escaping () -> Void,
                    reloadActiveTab: @escaping () -> Void = {},
                    focusPreviousTab: @escaping () -> Void, focusNextTab: @escaping () -> Void,
                    selectTabPosition: @escaping (Int) -> Void,
                    findInPage: @escaping () -> Void = {},
                    focusAddressBar: @escaping () -> Void = {},
                    findNextInPage: @escaping (Bool) -> Void = { _ in },
                    hasVisibleFindBar: @escaping () -> Bool = { false },
                    closeFindInPage: @escaping () -> Void = {}) {
            self.addTab = addTab
            self.closeActiveTab = closeActiveTab
            self.reloadActiveTab = reloadActiveTab
            self.focusPreviousTab = focusPreviousTab
            self.focusNextTab = focusNextTab
            self.selectTabPosition = selectTabPosition
            self.findInPage = findInPage
            self.focusAddressBar = focusAddressBar
            self.findNextInPage = findNextInPage
            self.hasVisibleFindBar = hasVisibleFindBar
            self.closeFindInPage = closeFindInPage
        }
    }

    private var monitor: Any?
    private let actions: Actions

    public init(actions: Actions) {
        self.actions = actions
    }

    public func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return handle(event)
        }
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        // 設定ウィンドウがキーウィンドウのときは、Esc や ⌘W などの操作をそちらへ渡す。
        if NSApp.keyWindow is SettingsWindow {
            return event
        }
        let flags = event.modifierFlags
        // 検索バーのフォーカスが外れていても Esc で閉じられるようにする。
        // ダイアログ（シート）表示中はそちらの Esc を優先する。
        if event.keyCode == 53, !flags.contains(.command), !flags.contains(.control), !flags.contains(.option),
           actions.hasVisibleFindBar(),
           NSApp.modalWindow == nil,
           NSApp.keyWindow?.isSheet != true,
           NSApp.keyWindow?.attachedSheet == nil,
           NSApp.mainWindow?.attachedSheet == nil {
            actions.closeFindInPage()
            return nil
        }
        guard flags.contains(.command), !flags.contains(.control) else { return event }
        let alt = flags.contains(.option)
        let shift = flags.contains(.shift)
        let chars = event.charactersIgnoringModifiers ?? ""
        if WebEditingShortcut.forwardIfWebViewFocused(characters: chars, alt: alt, shift: shift) {
            return nil
        }
        // Cmd+Q は CEF にキーイベントを渡さず、イベント配送完了後に終了処理へ移る
        // （キーストローク処理中のメッセージループ再入を避ける）。
        if chars.lowercased() == "q", !alt, !shift {
            DispatchQueue.main.async { NSApp.terminate(nil) }
            return nil
        }
        switch chars {
        case "f" where !alt && !shift: actions.findInPage()
        case "l" where !alt && !shift, "L" where !alt && !shift: actions.focusAddressBar()
        case "g" where !alt, "G" where !alt: actions.findNextInPage(shift)
        case "t" where !alt && !shift: actions.addTab()
        case "r" where !alt && !shift: actions.reloadActiveTab()
        case "w" where !alt && !shift: actions.closeActiveTab()
        case "[" where alt || shift: actions.focusPreviousTab()
        case "{" where alt || shift: actions.focusPreviousTab()
        case "]" where alt || shift: actions.focusNextTab()
        case "}" where alt || shift: actions.focusNextTab()
        case "\u{F702}" where alt: actions.focusPreviousTab()
        case "\u{F703}" where alt: actions.focusNextTab()
        case "1" where !alt && !shift: actions.selectTabPosition(1)
        case "2" where !alt && !shift: actions.selectTabPosition(2)
        case "3" where !alt && !shift: actions.selectTabPosition(3)
        case "4" where !alt && !shift: actions.selectTabPosition(4)
        case "5" where !alt && !shift: actions.selectTabPosition(5)
        case "6" where !alt && !shift: actions.selectTabPosition(6)
        case "7" where !alt && !shift: actions.selectTabPosition(7)
        case "8" where !alt && !shift: actions.selectTabPosition(8)
        case "9" where !alt && !shift: actions.selectTabPosition(9)
        case "0" where !alt && !shift: actions.selectTabPosition(10)
        default: return event
        }
        return nil
    }
}

/// CEF のコンテキストメニューの表示文言を日本語へ置き換える（文言の対応表のみを持つ）。
public enum ContextMenuLocalizer {
    private static let stateLock = NSLock()
    nonisolated(unsafe) private static var installed = false
    nonisolated(unsafe) private static var storedLanguage: AppLanguage = .japanese

    /// 表示言語。ViewModelが設定変更時に伝える（既定は日本語で、テストの前提を安定させる）。
    public static var language: AppLanguage {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            return storedLanguage
        }
        set {
            stateLock.lock()
            storedLanguage = newValue
            stateLock.unlock()
        }
    }

    private static var resolvedLanguage: AppLanguage { language.resolved }

    /// アクションから引く項目の表示文言。日本語・英語の順。
    private static let actionTitles: [(Selector, String, String)] = [
        (NSSelectorFromString("copy:"), "コピー", "Copy"),
        (NSSelectorFromString("cut:"), "切り取り", "Cut"),
        (NSSelectorFromString("paste:"), "ペースト", "Paste"),
        (NSSelectorFromString("selectAll:"), "すべて選択", "Select All"),
        (NSSelectorFromString("undo:"), "元に戻す", "Undo"),
        (NSSelectorFromString("redo:"), "やり直す", "Redo"),
        (NSSelectorFromString("delete:"), "削除", "Delete"),
    ]

    /// タイトルから引く項目。(英語の元タイトル, 日本語の元タイトル／日本語表示, 日本語表示, 英語表示)
    private static let titleMappings: [(String, String, String, String)] = [
        ("Copy", "コピー", "コピー", "Copy"),
        ("Cut", "切り取り", "切り取り", "Cut"),
        ("Paste", "ペースト", "ペースト", "Paste"),
        ("Select All", "すべて選択", "すべて選択", "Select All"),
        ("Undo", "元に戻す", "元に戻す", "Undo"),
        ("Redo", "やり直す", "やり直す", "Redo"),
        ("Delete", "削除", "削除", "Delete"),
        ("Copy Link", "リンクのURLをコピー", "リンクのURLをコピー", "Copy Link URL"),
        ("Copy Link Address", "リンクのアドレスをコピー", "リンクのURLをコピー", "Copy Link URL"),
        ("Copy link URL", "リンクのURLをコピー", "リンクのURLをコピー", "Copy Link URL"),
        ("Open Link in New Window", "新しいウィンドウでリンクを開く", "新しいウィンドウでリンクを開く", "Open Link in New Window"),
        ("Open Link in New Tab", "新しいタブでリンクを開く", "新しいタブでリンクを開く", "Open Link in New Tab"),
        ("Open Frame in New Window", "新しいウィンドウでフレームを開く", "新しいウィンドウでフレームを開く", "Open Frame in New Window"),
        ("Open Frame in New Tab", "新しいタブでフレームを開く", "新しいタブでフレームを開く", "Open Frame in New Tab"),
        ("Open Image in New Window", "新しいウィンドウで画像を開く", "新しいウィンドウで画像を開く", "Open Image in New Window"),
        ("Open Image in New Tab", "新しいタブで画像を開く", "新しいタブで画像を開く", "Open Image in New Tab"),
        ("Open Media in New Window", "新しいウィンドウで動画を開く", "新しいウィンドウで動画を開く", "Open Media in New Window"),
        ("Open Media in New Tab", "新しいタブで動画を開く", "新しいタブで動画を開く", "Open Media in New Tab"),
        ("Copy Image", "画像をコピー", "画像をコピー", "Copy Image"),
        ("Copy Image Address", "画像のアドレスをコピー", "画像のアドレスをコピー", "Copy Image Address"),
        ("Copy Video Address", "動画のアドレスをコピー", "動画のアドレスをコピー", "Copy Video Address"),
        ("Copy Media Address", "動画のアドレスをコピー", "動画のアドレスをコピー", "Copy Video Address"),
        ("Save Image As", "画像を保存", "画像を保存", "Save Image As"),
        ("Download Image", "画像を保存", "画像を保存", "Save Image As"),
        ("Download Linked File", "リンク先を保存", "リンク先を保存", "Download Linked File"),
        ("Download Media", "動画を保存", "動画を保存", "Download Media"),
        ("Add to Reading List", "リーディングリストに追加", "リーディングリストに追加", "Add to Reading List"),
        ("Reload", "再読み込み", "再読み込み", "Reload"),
        ("Copy image", "コピー", "コピー", "Copy Image"),
        ("Copy link address", "リンクのアドレスをコピー", "リンクのURLをコピー", "Copy Link URL"),
        ("Open link in new tab", "新しいタブでリンクを開く", "新しいタブでリンクを開く", "Open Link in New Tab"),
        ("Open link in new window", "新しいウィンドウでリンクを開く", "新しいウィンドウでリンクを開く", "Open Link in New Window"),
        ("Open image in new tab", "新しいタブで画像を開く", "新しいタブで画像を開く", "Open Image in New Tab"),
        ("Copy image address", "画像のアドレスをコピー", "画像のアドレスをコピー", "Copy Image Address"),
        ("Save link as", "リンク先を保存", "リンク先を保存", "Save Link As"),
        ("Inspect element", "要素を検証", "要素を検証", "Inspect Element"),
        ("Go Back", "戻る", "戻る", "Go Back"),
        ("Go Forward", "進む", "進む", "Go Forward"),
        ("Inspect Element", "要素を検証", "要素を検証", "Inspect Element"),
    ]

    public static func localizedTitle(_ title: String, action: Selector?) -> String? {
        let isJapanese = resolvedLanguage == .japanese
        if let action,
           let entry = actionTitles.first(where: { $0.0 == action }) {
            return isJapanese ? entry.1 : entry.2
        }
        guard let entry = titleMappings.first(where: { $0.0 == title || $0.1 == title }) else {
            return nil
        }
        return isJapanese ? entry.2 : entry.3
    }

}

/// ツールバーの空き領域をウィンドウのドラッグ領域にする表現。
public struct WindowDragRepresentable: NSViewRepresentable {
    public init() {}
    public func makeNSView(context: Context) -> WindowDragView { WindowDragView() }
    public func updateNSView(_ nsView: WindowDragView, context: Context) {}
}

/// ツールバーの空き領域をウィンドウのドラッグ領域にするビュー。
/// Why not 自前で `setFrameOrigin` を毎イベント呼ぶか: SwiftUI の再レイアウトが
/// イベントごとに走ってガクガクするため、AppKit のネイティブなウィンドウ移動に任せる。
public final class WindowDragView: NSView {
    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    public override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }
}