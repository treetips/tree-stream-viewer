import AppKit
import SwiftUI

/// 設定ウィンドウ。Escキーで閉じられるようにする。
/// Why not 標準の NSWindow をそのまま使うか: 通常のウィンドウは Esc で閉じないため、
/// `cancelOperation(_:)`（Esc で応答チェーンへ送られる）を上書きする。
final class SettingsWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) {
        performClose(nil)
    }
}

/// 設定ウィンドウを単一インスタンスで管理する。
/// Why not シートで表示するか: シートは親ウィンドウに固定され、ツールバーのドラッグで
/// 移動できないため、独立ウィンドウにして Liquid Glass の透け具合を背後の内容と比較できるようにする。
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private var window: SettingsWindow?
    private weak var viewModel: AppViewModel?
    /// フォーカス中のコントロールが Esc を消費しても閉じられるようにするローカルモニタ。
    private var escapeKeyMonitor: Any?

    func bind(viewModel: AppViewModel) {
        self.viewModel = viewModel
        viewModel.openSettingsWindow = { [weak self] tab in
            self?.open(tab: tab)
        }
    }

    func open(tab: Int) {
        guard let viewModel else { return }
        viewModel.settingsSelectedTab = tab
        // すでに開いていればアクティブにするだけ。最小化中は復元してから前面へ出す。
        if let existing = window {
            existing.deminiaturize(nil)
            existing.makeKeyAndOrderFront(nil)
            viewModel.showingSettingsDialog = true
            return
        }
        let size = NSSize(width: 720, height: 540)
        let rootView = SettingsWindowView(viewModel: viewModel) { [weak self] in
            self?.close()
        }
        let hosting = NSHostingController(rootView: rootView)
        // Why not 生成後に styleMask を変えるか: コンテンツ設定後の styleMask 変更は
        // 制約の再評価を招き、表示直後のレイアウトを不安定にするため、生成時に指定する。
        let window = SettingsWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = hosting
        window.title = String(localized: .設定)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        // 初回表示時に不透明な白が一瞬出ないよう、生成時点で透明にしておく。
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView?.wantsLayer = true
        window.contentView?.layer?.backgroundColor = NSColor.clear.cgColor
        if let superview = window.contentView?.superview {
            superview.wantsLayer = true
            superview.layer?.backgroundColor = NSColor.clear.cgColor
        }
        window.isReleasedWhenClosed = false
        window.delegate = self
        // Why not 表示してから保持するか: 表示直後のレイアウト中にウィンドウが
        // 解放されないよう、先に保持してから前面へ出す。
        self.window = window
        installEscapeKeyMonitor(for: window)
        window.center()
        window.makeKeyAndOrderFront(nil)
        viewModel.showingSettingsDialog = true
    }

    func close() {
        window?.performClose(nil)
    }

    private func installEscapeKeyMonitor(for window: NSWindow) {
        if let escapeKeyMonitor {
            NSEvent.removeMonitor(escapeKeyMonitor)
        }
        // Why not cancelOperation だけにするか: フォーカス中のコントロールに Esc が
        // 奪われる場合があるため、このウィンドウ宛てだけ先に受ける。
        escapeKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.window === window,
                  event.keyCode == 53,
                  event.modifierFlags.isDisjoint(with: [.command, .control, .option]),
                  NSApp.modalWindow == nil,
                  NSApp.keyWindow?.attachedSheet == nil
            else { return event }
            self?.close()
            return nil
        }
    }

    private func removeEscapeKeyMonitor() {
        if let escapeKeyMonitor {
            NSEvent.removeMonitor(escapeKeyMonitor)
        }
        escapeKeyMonitor = nil
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, window === closing else { return }
        window = nil
        removeEscapeKeyMonitor()
        // ウィンドウ操作で閉じた場合も状態を閉じる（再クローズの再入を避け直接代入する）。
        viewModel?.showingSettingsDialog = false
    }
}

/// 設定ウィンドウの中身。
struct SettingsWindowView: View {
    @ObservedObject var viewModel: AppViewModel
    var onClose: () -> Void

    private func dynamicTypeSize(for index: Int) -> DynamicTypeSize {
        switch index {
        case 0: return .small
        case 2: return .xLarge
        default: return .large
        }
    }

    var body: some View {
        SettingsDialog(viewModel: viewModel, onClose: onClose)
            // 信号ボタンとツールバーを同じ行に置くため、タイトルバー領域まで広げる。
            .ignoresSafeArea()
            .environment(\.dynamicTypeSize, dynamicTypeSize(for: viewModel.fontSizeIndex))
            .environment(\.locale, viewModel.locale)
            .preferredColorScheme(appearanceColorScheme(index: viewModel.settings.appearanceIndex))
    }
}
