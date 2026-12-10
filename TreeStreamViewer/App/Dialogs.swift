// ダイアログ（シート）: タブ一括追加・設定・About・更新確認。

import SwiftUI

/// URL入力ダイアログ。各行のURLをタブとして追加する。
public struct AddTabDialog: View {
    @ObservedObject public var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var text: String = ""
    @FocusState private var focused: Bool

    public init(viewModel: AppViewModel) { self.viewModel = viewModel }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("URLからタブを一括追加").font(.headline)
            Text("URLを1行につき1つずつ入力してください")
                .font(.callout)
            TextEditor(text: $text)
                .font(.body.monospaced())
                .frame(width: 640, height: 140)
                .border(Color(nsColor: .separatorColor))
                .focused($focused)
            HStack {
                Spacer()
                Button("キャンセル") { dismiss() }
                Button("追加") {
                    let hasValid = text.split(separator: "\n", omittingEmptySubsequences: false)
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                        .filter { !$0.isEmpty }
                        .contains { if case .success = normalizeUserURL($0) { return true } else { return false } }
                    if !hasValid {
                        viewModel.warningMessage = viewModel.localized("https:// で始まるURLを1行に1件入力してください")
                        return
                    }
                    guard viewModel.addTabsFromText(text) else {
                        viewModel.warningMessage = viewModel.localized("タブを追加できませんでした")
                        return
                    }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .onAppear { focused = true }
    }
}

/// 設定ダイアログ。ピン留めと外観・文字の大きさ・言語は即時反映される。
public struct SettingsDialog: View {
    @ObservedObject public var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var pinnedURLText: String = ""

    public init(viewModel: AppViewModel) { self.viewModel = viewModel }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("設定").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    section(title: "ピン留め設定") {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 12) {
                                TextField("https://www.youtube.com/feed/subscriptions", text: $pinnedURLText)
                                    .textFieldStyle(.roundedBorder)
                                    .onSubmit { submitPinned() }
                                Button("追加") { submitPinned() }
                                    .buttonStyle(.borderedProminent)
                            }
                            Text("Enterまたは追加ボタンでピン留めします。ピン留めはタブバーの左にアイコンだけ表示されます。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            ForEach(viewModel.settings.pinnedURLs, id: \.self) { url in
                                HStack(spacing: 8) {
                                    FaviconView(faviconURL: nil, fallbackURL: url)
                                    Text(url).lineLimit(1).truncationMode(.middle)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    Button {
                                        viewModel.removePinnedURL(url)
                                    } label: {
                                        Image(systemName: "xmark")
                                    }
                                    .buttonStyle(.borderless)
                                    .help("ピン留めを解除")
                                }
                            }
                        }
                    }

                    section(title: "基本設定") {
                        VStack(alignment: .leading, spacing: 12) {
                            optionRow(label: "外観モード") {
                                Picker("", selection: Binding(get: { viewModel.appearanceIndex }, set: { viewModel.appearanceIndex = $0 })) {
                                    Text("自動").tag(0)
                                    Text("ライト").tag(1)
                                    Text("ダーク").tag(2)
                                }
                                .labelsHidden()
                                .pickerStyle(.segmented)
                                .frame(width: 280)
                            }
                            optionRow(label: "言語") {
                                Picker("", selection: Binding(get: { viewModel.languageIndex }, set: { viewModel.languageIndex = $0 })) {
                                    ForEach(Array(languageOptions.enumerated()), id: \.offset) { index, _ in
                                        Text(viewModel.languageOptionLabel(index)).tag(index)
                                    }
                                }
                                .labelsHidden()
                                .frame(width: 300)
                                Image(systemName: "info.circle")
                                    .help("表示言語を選択します。自動の場合はOSの言語設定に従います。")
                            }
                            optionRow(label: "文字の大きさ") {
                                Picker("", selection: Binding(get: { viewModel.fontSizeIndex }, set: { viewModel.fontSizeIndex = $0 })) {
                                    Text("小さい").tag(0)
                                    Text("標準").tag(1)
                                    Text("大きい").tag(2)
                                }
                                .labelsHidden()
                                .pickerStyle(.segmented)
                                .frame(width: 280)
                            }
                        }
                    }
                }
            }
            HStack {
                Spacer()
                Button("閉じる") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560)
    }

    private func section<Content: View>(title: LocalizedStringKey, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            content()
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .controlBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(nsColor: .separatorColor)))
        }
    }

    private func optionRow<Content: View>(label: LocalizedStringKey, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 12) {
            Text(label).frame(width: 112, alignment: .leading)
            content()
        }
    }

    private func submitPinned() {
        let raw = pinnedURLText
        if raw.trimmingCharacters(in: .whitespaces).isEmpty { return }
        switch normalizeUserURL(raw) {
        case let .success(url):
            switch viewModel.addPinnedURL(url) {
            case .success:
                pinnedURLText = ""
            case let .failure(error):
                viewModel.warningMessage = viewModel.localized(error.messageKey)
            }
        case let .failure(error):
            viewModel.warningMessage = viewModel.localized(error.messageKey)
        }
    }
}

/// Aboutダイアログ。アプリ更新の状態と操作もここから行う。
public struct AboutDialog: View {
    @ObservedObject public var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    public init(viewModel: AppViewModel) { self.viewModel = viewModel }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("About").font(.headline)
            VStack(alignment: .leading, spacing: 16) {
                section(title: "アプリケーション") {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 12) {
                            Image(systemName: "tree")
                                .font(.system(size: 24))
                                .frame(width: 50, height: 50)
                                .background(Color.secondary.opacity(0.15))
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                            Text("TreeStreamViewer").font(.title3.weight(.semibold))
                        }
                        infoRow(label: "バージョン", value: AppInfo.version)
                        HStack(spacing: 12) {
                            Text("GitHub").frame(width: 112, alignment: .leading)
                            Link(AppInfo.repositoryURL, destination: URL(string: AppInfo.repositoryURL)!)
                        }
                        infoRow(label: "Copyright", value: "Copyright @2026 treetips")
                    }
                }

                section(title: "アップデート") {
                    VStack(alignment: .leading, spacing: 12) {
                        if let message = updateAlertText {
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: updateAlertSymbol)
                                Text(message)
                            }
                            .padding(8)
                            .background(updateAlertTint.opacity(0.12))
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(updateAlertTint.opacity(0.4)))
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                        updateButton
                    }
                }
            }
            HStack {
                Spacer()
                Button("閉じる") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560)
    }

    private func section<Content: View>(title: LocalizedStringKey, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            content()
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 6).stroke(Color(nsColor: .separatorColor)))
        }
    }

    private func infoRow(label: LocalizedStringKey, value: String) -> some View {
        HStack(spacing: 12) {
            Text(label).frame(width: 112, alignment: .leading)
            Text(value)
        }
    }

    private var updateAlertText: String? {
        switch viewModel.updateController.state {
        case .idle: return nil
        case .checking: return viewModel.localized("アプリの更新を確認しています…")
        case .upToDate: return viewModel.localized("アプリは最新です。")
        case let .checkFailed(message): return viewModel.localized("アプリの更新を確認できませんでした。%@", message)
        case let .available(info): return viewModel.localized("アプリを v%@ にアップデートできます。", info.version)
        case let .installing(phase): return viewModel.localized("アプリをインストール中: %@", phase.label(locale: viewModel.locale))
        case .installed: return viewModel.localized("アプリの更新が完了しました。再起動すると適用されます。")
        case let .failed(message): return viewModel.localized("アプリのインストールに失敗しました。%@", message)
        }
    }

    private var updateAlertTint: Color {
        switch viewModel.updateController.state {
        case .upToDate, .installed: return .green
        case .available: return .orange
        case .checkFailed, .failed: return .red
        default: return .blue
        }
    }

    private var updateAlertSymbol: String {
        switch viewModel.updateController.state {
        case .upToDate, .installed: return "checkmark.circle.fill"
        case .checkFailed, .failed: return "exclamationmark.circle.fill"
        case .available: return "arrow.down.circle.fill"
        default: return "info.circle.fill"
        }
    }

    @ViewBuilder
    private var updateButton: some View {
        let controller = viewModel.updateController
        let busy = controller.isBusy
        switch controller.state {
        case .available:
            Button("インストール") {
                viewModel.openUpdateDialog()
            }
            .buttonStyle(.borderedProminent)
            .disabled(busy)
            .frame(maxWidth: .infinity)
        case .installed:
            Button("再起動") {
                controller.relaunch()
            }
            .buttonStyle(.borderedProminent)
            .tint(.green)
            .disabled(busy)
            .frame(maxWidth: .infinity)
        case .failed:
            Button("再実行") {
                viewModel.retryUpdate()
            }
            .disabled(busy)
            .frame(maxWidth: .infinity)
        default:
            Button {
                viewModel.checkForUpdates()
            } label: {
                HStack {
                    if controller.isChecking { ProgressView().controlSize(.small) }
                    Text("アップデートを確認")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(busy)
        }
    }
}

/// 更新確認結果のダイアログ（シート）。
public struct UpdateAlertDialog: View {
    @ObservedObject public var viewModel: AppViewModel
    public var alert: UpdateAlert
    @Environment(\.dismiss) private var dismiss

    public init(viewModel: AppViewModel, alert: UpdateAlert) {
        self.viewModel = viewModel
        self.alert = alert
    }

    public var body: some View {
        let controller = viewModel.updateController
        VStack(alignment: .leading, spacing: 12) {
            switch alert.kind {
            case let .available(info, currentVersion):
                Text("アップデートが有ります").font(.headline)
                Text("アプリ: v\(currentVersion) → v\(info.version)")
                Text("ダウンロード後にアプリを置き換えます。完了後は任意のタイミングで再起動できます。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("後で") { close() }
                    Button("インストール") {
                        controller.alert = nil
                        viewModel.installDialogUpdates()
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                }
            case let .upToDate(currentVersion):
                Text("お使いのアプリは最新です").font(.headline)
                Text("現在のアプリバージョンは v\(currentVersion) です。")
                HStack {
                    Spacer()
                    Button("閉じる") { close() }
                        .keyboardShortcut(.defaultAction)
                }
            case let .error(title, message):
                Text(title).font(.headline)
                Text(message)
                HStack {
                    Spacer()
                    Button("OK") { close() }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 520)
    }

    private func close() {
        viewModel.updateController.alert = nil
        dismiss()
    }
}