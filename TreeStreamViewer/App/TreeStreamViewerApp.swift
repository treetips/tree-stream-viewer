// アプリケーションエントリ。メニューと組み立て（Composition Root）を担う。

import AppKit
import Combine
import SwiftUI

/// 組み立て（Composition Root）。具象実装を生成して ViewModel へ渡す。
public enum CompositionRoot {
    @MainActor
    public static func makeViewModel() -> AppViewModel {
        AppViewModel(
            settingsStore: JsonSettingsStore(),
            appUpdater: GitHubAppUpdater(),
            sessionStore: JsonSessionStore(),
            userCSSStore: JsonUserCSSStore()
        )
    }
}

/// 指定ディスプレイの CGDirectDisplayID を取り出す。
public func displayID(of screen: NSScreen) -> UInt32? {
    (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
}

/// ウィンドウの現在のディスプレイ・座標・サイズを設定へ保存する形式へ変換する。
public func windowGeometry(of window: NSWindow) -> WindowGeometry {
    let frame = window.frame
    return WindowGeometry(
        displayID: window.screen.flatMap(displayID(of:)),
        x: frame.origin.x, y: frame.origin.y, width: frame.width, height: frame.height)
}

/// 保存済みのウィンドウ寸法を、接続中のディスプレイの可視領域へ収めて復元する。
/// 保存時のディスプレイが無くなった場合はメインディスプレイを使う。
public func resolvedWindowFrame(
    for geometry: WindowGeometry,
    screens: [NSScreen] = NSScreen.screens,
    minimumSize: NSSize = NSSize(width: 1000, height: 700)
) -> NSRect {
    let target = screens.first { displayID(of: $0) == geometry.displayID } ?? screens.first ?? NSScreen.main
    let visible = target?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1600, height: 1000)
    let width = min(max(geometry.width, minimumSize.width), visible.width)
    let height = min(max(geometry.height, minimumSize.height), visible.height)
    let x = min(max(geometry.x, visible.minX), visible.maxX - width)
    let y = min(max(geometry.y, visible.minY), visible.maxY - height)
    return NSRect(x: x, y: y, width: width, height: height)
}

/// アプリのデリゲート。ショートカットモニタとコンテキストメニュー日本語化を登録する。
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let viewModel = CompositionRoot.makeViewModel()
    private let settingsWindowController = SettingsWindowController()
    private var shortcutMonitor: ShortcutMonitor?
    private var settingsSubscription: AnyCancellable?
    private var didRestoreWindowFrame = false
    private var geometrySaveTask: Task<Void, Never>?
    private var memoryPressureMonitor: MemoryPressureMonitor?
    private var memoryPressureTask: Task<Void, Never>?
    /// 位置・サイズを保存・復元する対象のメインウィンドウ。
    private weak var mainWindow: NSWindow?

    func applicationWillFinishLaunching(_ notification: Notification) {
        TSVCefBootstrap.setAdBlockURLPatterns(AdBlockRules.urlPatterns)
        // CEF のロケールと Accept-Language をアプリの言語設定に合わせる（YouTube 等の表示言語に反映される）。
        let identifier = viewModel.locale.identifier.replacingOccurrences(of: "_", with: "-")
        let languageCode = viewModel.locale.language.languageCode?.identifier ?? "en"
        let acceptLanguage: String
        if languageCode == "ja" {
            acceptLanguage = "\(identifier),ja;q=0.9,en-US;q=0.8,en;q=0.7"
        } else if languageCode == "en" {
            acceptLanguage = "\(identifier),en;q=0.9"
        } else {
            acceptLanguage = "\(identifier),\(languageCode);q=0.9,en;q=0.7"
        }
        if !TSVCefBootstrap.start(withLocale: identifier, acceptLanguage: acceptLanguage) {
            NSLog("[cef] bootstrap failed; browser panes will stay blank")
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let icon = NSImage(named: "TreeIcon") {
            NSApp.applicationIconImage = icon
        }
        settingsWindowController.bind(viewModel: viewModel)
        // タイトルバー領域をコンテンツに統合する（トラフィックライトは最上行に残る）。
        // Scene の windowStyle だけでは保存済みウィンドウでタイトルバー行が残る場合があるため、実ウィンドウにも適用する。
        NotificationCenter.default.addObserver(self, selector: #selector(windowDidBecomeKey(_:)),
                                               name: NSWindow.didBecomeKeyNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(windowGeometryDidChange(_:)),
                                               name: NSWindow.didMoveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(windowGeometryDidChange(_:)),
                                               name: NSWindow.didResizeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(windowWillClose(_:)),
                                               name: NSWindow.willCloseNotification, object: nil)
        for window in NSApp.windows {
            // styleMask は表示前に適用する（表示中の変更は macOS 27 で落ちることがある）。
            applyMainWindowStyle(to: window)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.restoreWindowFrameIfNeeded(to: window)
            }
        }
        let vm = viewModel
        let monitor = ShortcutMonitor(actions: .init(
            addTab: { [weak vm] in vm?.showingAddTabDialog = true },
            closeActiveTab: { [weak vm] in vm?.closeActivePane() },
            reloadActiveTab: { [weak vm] in vm?.activePane?.reload() },
            focusPreviousTab: { [weak vm] in vm?.focusPreviousTab() },
            focusNextTab: { [weak vm] in vm?.focusNextTab() },
            selectTabPosition: { [weak vm] position in vm?.selectTabPosition(position) },
            findInPage: { [weak vm] in vm?.activePane?.openFindBar() },
            focusAddressBar: { [weak vm] in vm?.focusAddressBar() },
            findNextInPage: { [weak vm] backwards in vm?.activePane?.findNext(backwards: backwards) },
            hasVisibleFindBar: { [weak vm] in
                guard let pane = vm?.activePane, pane.isFindBarVisible else { return false }
                if pane.isFindFieldFocused { return true }
                guard let responder = NSApp.keyWindow?.firstResponder else { return false }
                return WebEditingShortcut.responderChainContainsBrowserView(responder)
            },
            closeFindInPage: { [weak vm] in vm?.activePane?.closeFindBar() }
        ))
        monitor.install()
        shortcutMonitor = monitor
        applyAppearanceIndex(viewModel.settings.appearanceIndex)
        settingsSubscription = viewModel.$settings.sink { [weak self] settings in
            self?.applyAppearanceIndex(settings.appearanceIndex)
        }
        let pressureMonitor = MemoryPressureMonitor { [weak self] critical in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.memoryPressureTask?.cancel()
                self.memoryPressureTask = Task { @MainActor [weak self] in
                    self?.viewModel.handleMemoryPressure(critical: critical)
                }
            }
        }
        pressureMonitor.start()
        memoryPressureMonitor = pressureMonitor
        Task.detached {
            GitHubAppUpdater().cleanupBackups()
        }
    }


    @objc private func windowDidBecomeKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        applyMainWindowStyle(to: window)
        restoreWindowFrameIfNeeded(to: window)
    }

    /// メインウィンドウを閉じたら設定ウィンドウも閉じ、設定だけが残る状態にしない。
    @objc private func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, isMainWindow(window) else { return }
        settingsWindowController.close()
    }

    /// 保存済みのディスプレイ・座標・サイズをメインウィンドウへ1回だけ復元する。
    private func restoreWindowFrameIfNeeded(to window: NSWindow) {
        guard isMainWindow(window) else { return }
        guard !didRestoreWindowFrame else { return }
        didRestoreWindowFrame = true
        if let geometry = viewModel.settings.windowGeometry {
            window.setFrame(resolvedWindowFrame(for: geometry), display: true)
        }
    }

    /// ウィンドウの移動・サイズ変更を短い間隔でまとめて settings.json へ保存する。
    @objc private func windowGeometryDidChange(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, isMainWindow(window) else { return }
        geometrySaveTask?.cancel()
        let geometry = windowGeometry(of: window)
        geometrySaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.viewModel.saveWindowGeometry(geometry)
        }
    }

    /// 最初にキーとなった通常ウィンドウを保存・復元の対象に固定する。
    private func isMainWindow(_ window: NSWindow) -> Bool {
        guard !window.isSheet, !(window is NSPanel), !(window is SettingsWindow) else { return false }
        if let mainWindow {
            return window === mainWindow
        }
        mainWindow = window
        return true
    }

    /// メインウィンドウだけにタイトルバー統合のスタイルを適用する。
    /// 警告ダイアログやシートなどの補助ウィンドウへ適用すると、表示時のレイアウト変更で例外になる。
    private func applyMainWindowStyle(to window: NSWindow) {
        guard isMainWindow(window) else { return }
        if window.titlebarAppearsTransparent != true { window.titlebarAppearsTransparent = true }
        if window.titleVisibility != .hidden { window.titleVisibility = .hidden }
        // 可視中の styleMask 変更は macOS 27 でアサーションにより落ちることがあるため、非表示時のみ適用する。
        if !window.isVisible, !window.styleMask.contains(.fullSizeContentView) {
            window.styleMask.insert(.fullSizeContentView)
        }
        // タブバー／ツールバーの Liquid Glass が背後の壁紙・他ウィンドウを屈折できるようにする。
        window.isOpaque = false
        window.backgroundColor = .clear
        if let contentView = window.contentView {
            contentView.wantsLayer = true
            contentView.layer?.backgroundColor = NSColor.clear.cgColor
        }
    }

    /// 外観モードをウィンドウ全体（WebViewを含む）へ即時反映する。
    private func applyAppearanceIndex(_ index: Int) {
        let appearance: NSAppearance?
        switch index {
        case 1: appearance = NSAppearance(named: .aqua)
        case 2: appearance = NSAppearance(named: .darkAqua)
        default: appearance = nil
        }
        NSApp.appearance = appearance
        for window in NSApp.windows {
            window.appearance = appearance
        }
    }
    func applicationWillTerminate(_ notification: Notification) {
        // 終了処理が始まったため、強制終了は長めに先延ばしする。
        memoryPressureTask?.cancel()
        memoryPressureTask = nil
        memoryPressureMonitor?.cancel()
        memoryPressureMonitor = nil
        viewModel.updateController.postponeForceExit()
        geometrySaveTask?.cancel()
        if let mainWindow, mainWindow.isVisible {
            viewModel.saveWindowGeometry(windowGeometry(of: mainWindow))
        }
        viewModel.persistSession()
        // セッションと幾何を保存してから CEF を終了する（終了処理で固まっても状態を失わないため）。
        TSVCefBootstrap.shutdown()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@main
struct TreeStreamViewerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup {
            AppView(viewModel: delegate.viewModel)
                .frame(minWidth: 1000, minHeight: 700)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1600, height: 1000)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button(.設定) {
                    delegate.viewModel.openSettings(tab: 0)
                }
                .keyboardShortcut(",", modifiers: .command)
            }
            CommandGroup(after: .appInfo) {
                Button(.アップデートを確認) {
                    delegate.viewModel.checkForUpdates()
                }
            }
            CommandMenu(.ファイル) {
                Button(.urlからタブを一括追加) {
                    delegate.viewModel.showingAddTabDialog = true
                }
                .keyboardShortcut("t", modifiers: .command)
                Button(.再読込) {
                    delegate.viewModel.activePane?.reload()
                }
                .keyboardShortcut("r", modifiers: .command)
                Button(.タブを閉じる) {
                    delegate.viewModel.closeActivePane()
                }
                .keyboardShortcut("w", modifiers: .command)
                Divider()
                Button(.前のタブ) {
                    delegate.viewModel.focusPreviousTab()
                }
                .keyboardShortcut("[", modifiers: [.command, .shift])
                Button(.次のタブ) {
                    delegate.viewModel.focusNextTab()
                }
                .keyboardShortcut("]", modifiers: [.command, .shift])
            }
        }
    }
}