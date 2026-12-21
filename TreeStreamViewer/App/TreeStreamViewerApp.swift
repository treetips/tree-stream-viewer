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

/// アプリのデリゲート。ショートカットモニタとコンテキストメニュー日本語化を登録する。
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let viewModel = CompositionRoot.makeViewModel()
    private var shortcutMonitor: ShortcutMonitor?
    private var settingsSubscription: AnyCancellable?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let icon = NSImage(named: "TreeIcon") {
            NSApp.applicationIconImage = icon
        }
        // タイトルバー領域をコンテンツに統合する（トラフィックライトは最上行に残る）。
        // Scene の windowStyle だけでは保存済みウィンドウでタイトルバー行が残る場合があるため、実ウィンドウにも適用する。
        NotificationCenter.default.addObserver(self, selector: #selector(windowDidBecomeKey(_:)),
                                               name: NSWindow.didBecomeKeyNotification, object: nil)
        for window in NSApp.windows {
            applyMainWindowStyle(to: window)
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
                return WebEditingShortcut.responderChainContainsWebView(responder)
            },
            closeFindInPage: { [weak vm] in vm?.activePane?.closeFindBar() }
        ))
        monitor.install()
        shortcutMonitor = monitor
        applyAppearanceIndex(viewModel.settings.appearanceIndex)
        settingsSubscription = viewModel.$settings.sink { [weak self] settings in
            self?.applyAppearanceIndex(settings.appearanceIndex)
        }
        ContextMenuLocalizer.install()
        Task.detached {
            GitHubAppUpdater().cleanupBackups()
        }
    }


    @objc private func windowDidBecomeKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        applyMainWindowStyle(to: window)
    }

    /// メインウィンドウだけにタイトルバー統合のスタイルを適用する。
    /// 警告ダイアログやシートなどの補助ウィンドウへ適用すると、表示時のレイアウト変更で例外になる。
    private func applyMainWindowStyle(to window: NSWindow) {
        guard !window.isSheet, !(window is NSPanel) else { return }
        if window.titlebarAppearsTransparent != true { window.titlebarAppearsTransparent = true }
        if window.titleVisibility != .hidden { window.titleVisibility = .hidden }
        if !window.styleMask.contains(.fullSizeContentView) {
            window.styleMask.insert(.fullSizeContentView)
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
        viewModel.persistSession()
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