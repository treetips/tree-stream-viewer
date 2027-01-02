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
            Text(.urlからタブを一括追加).font(.headline)
            Text(.urlを1行につき1つずつ入力してください（CmdEnterでも追加できます）)
                .font(.callout)
            TextEditor(text: $text)
                .font(.body.monospaced())
                .scrollContentBackground(.hidden)
                .padding(6)
                .frame(width: 640, height: 140)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.04)))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color(nsColor: .separatorColor).opacity(0.35), lineWidth: 1)
                )
                .focused($focused)
            HStack {
                Button { dismiss() } label: {
                    Text(.キャンセル).frame(width: 140)
                }
                Spacer()
                Button {
                    let hasValid = text.split(separator: "\n", omittingEmptySubsequences: false)
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                        .filter { !$0.isEmpty }
                        .contains { if case .success = normalizeUserURL($0) { return true } else { return false } }
                    if !hasValid {
                        viewModel.warningMessage = viewModel.localized(.httpsで始まるUrlを1行に1件入力してください)
                        return
                    }
                    guard viewModel.addTabsFromText(text) else {
                        viewModel.warningMessage = viewModel.localized(.タブを追加できませんでした)
                        return
                    }
                    dismiss()
                } label: {
                    Text(.追加).frame(width: 140)
                }
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent)
                .tint(Color.accentColor)
            }
        }
        .padding(20)
        .liquidGlassSheet(settings: viewModel.settings)
        .onAppear { focused = true }
    }
}

/// 一括で開く配信をチェックボックス付きの表から選ぶダイアログ。
/// 開始時間の昇順で表示し、初期状態ではすべてチェック済みにする。
public struct StreamSelectionDialog: View {
    @ObservedObject public var viewModel: AppViewModel
    public let rows: [StreamSelectionRow]
    @Environment(\.dismiss) private var dismiss
    @State private var selection: Set<StreamSelectionRow.ID>
    private let timeFormatter: DateFormatter

    public init(viewModel: AppViewModel, rows: [StreamSelectionRow]) {
        self.viewModel = viewModel
        self.rows = rows
        _selection = State(initialValue: Set(rows.map(\.id)))
        let formatter = DateFormatter()
        formatter.locale = viewModel.locale
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        self.timeFormatter = formatter
    }

    private var allSelected: Bool {
        !rows.isEmpty && selection.count == rows.count
    }

    private func toggleAll() {
        if allSelected {
            selection.removeAll()
        } else {
            selection = Set(rows.map(\.id))
        }
    }

    private func toggleRow(_ id: StreamSelectionRow.ID) {
        if selection.contains(id) {
            selection.remove(id)
        } else {
            selection.insert(id)
        }
    }

    public var body: some View {
        VStack(spacing: 12) {
            VStack(spacing: 0) {
                // ヘッダー行のチェックボックスで全行のチェックをまとめて切り替える。
                HStack(spacing: 8) {
                    Toggle("", isOn: Binding(get: { allSelected }, set: { _ in toggleAll() }))
                        .labelsHidden()
                        .toggleStyle(.checkbox)
                        .frame(width: 20)
                    Text(viewModel.localized(.配信時間))
                        .font(.callout.weight(.semibold))
                        .frame(width: 140, alignment: .leading)
                    Text(viewModel.localized(.チャンネル名))
                        .font(.callout.weight(.semibold))
                        .frame(width: 180, alignment: .leading)
                    Text(viewModel.localized(.タイトル))
                        .font(.callout.weight(.semibold))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color(nsColor: .controlBackgroundColor))

                Divider()

                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { row in
                            StreamSelectionRowView(
                                row: row,
                                isSelected: selection.contains(row.id),
                                timeFormatter: timeFormatter,
                                onToggle: { toggleRow(row.id) }
                            )
                        }
                    }
                }
            }
            .frame(width: 900, height: 420)
            .background(Color(nsColor: .windowBackgroundColor))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(nsColor: .separatorColor), lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 6))

            HStack {
                Button(.キャンセル) { dismiss() }
                    .frame(width: 140)
                Spacer()
                Button(.一括で開く) {
                    let selected = rows.filter { selection.contains($0.id) }
                    dismiss()
                    if !selected.isEmpty {
                        Task { await viewModel.openSelectedStreams(selected) }
                    }
                }
                .frame(width: 140)
                .buttonStyle(.borderedProminent)
                .tint(Color.accentColor)
                .disabled(selection.isEmpty)
            }
        }
        .padding(20)
    }
}

/// ホバーでハイライトとポインタカーソルを示し、行のどこをクリックしてもチェックを切り替える1行。
private struct StreamSelectionRowView: View {
    let row: StreamSelectionRow
    let isSelected: Bool
    let timeFormatter: DateFormatter
    let onToggle: () -> Void
    @State private var isHovering = false
    @State private var isCursorPushed = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                // クリックは行全体で受けるため、チェックボックス自体は表示専用にする（二重トグル防止）。
                Toggle("", isOn: Binding(get: { isSelected }, set: { _ in onToggle() }))
                    .labelsHidden()
                    .toggleStyle(.checkbox)
                    .allowsHitTesting(false)
                    .frame(width: 20)
                Text(row.startsAt.map { timeFormatter.string(from: $0) } ?? "")
                    .font(.callout.monospacedDigit())
                    .frame(width: 140, alignment: .leading)
                Text(row.channelName ?? "")
                    .lineLimit(1)
                    .frame(width: 180, alignment: .leading)
                Text(row.title)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
            .background(isHovering ? Color.primary.opacity(0.08) : Color.clear)
            .onTapGesture { onToggle() }
            .accessibilityAction { onToggle() }
            .onHover { hovering in
                isHovering = hovering
                syncCursor()
            }
            .onDisappear {
                if isCursorPushed {
                    isCursorPushed = false
                    NSCursor.pop()
                }
                isHovering = false
            }
            Divider()
        }
    }

    /// ホバー中だけポインタカーソルを押し込む。画面から消えた行が残した押し込みは onDisappear で戻す。
    private func syncCursor() {
        if isHovering && !isCursorPushed {
            isCursorPushed = true
            NSCursor.pointingHand.push()
        } else if !isHovering && isCursorPushed {
            isCursorPushed = false
            NSCursor.pop()
        }
    }
}

/// 列数設定に応じたタブの並びを数字付きの枠で示すプレビュー。
private struct TabLayoutPreview: View {
    let columns: Int

    var body: some View {
        // 3行になる見本を用意し、実際のレイアウト計算で列ごとの並びを求める。
        let sampleCount = max(columns * 3 - 1, 1)
        let layout = gridLayout(count: sampleCount, columns: columns)
        HStack(alignment: .top, spacing: 6) {
            ForEach(Array(layout.enumerated()), id: \.offset) { _, column in
                VStack(spacing: 6) {
                    ForEach(column, id: \.tabIndex) { cell in
                        Text("\(cell.tabIndex + 1)")
                            .font(.caption2.monospacedDigit())
                            .frame(width: 24, height: 24)
                            .background(RoundedRectangle(cornerRadius: 4).fill(Color(nsColor: .controlBackgroundColor)))
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color(nsColor: .separatorColor), lineWidth: 1))
                    }
                }
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .windowBackgroundColor)))
    }
}

/// ガラスシートの内側に置くグループ枠。
/// ガラスの二重化（ガラス上のガラス）を避けるため、ガラスではなく薄い半透明の塗りとヘアライン枠にする。
@MainActor
private func liquidGlassCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
    return content()
        .background(shape.fill(Color.primary.opacity(0.03)))
        .overlay(shape.strokeBorder(Color(nsColor: .separatorColor).opacity(0.35), lineWidth: 1))
}

/// シートのウィンドウ自体を非不透明・透明背景にし、ガラスが背後のコンテンツを屈折できるようにする。
private struct GlassSheetWindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        GlassSheetWindowProbeView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? GlassSheetWindowProbeView)?.configureWindow()
    }
}

private final class GlassSheetWindowProbeView: NSView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        configureWindow()
        for delay in [0.05, 0.4, 1.5] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.configureWindow() }
        }
    }

    func configureWindow() {
        guard let window else { return }
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        if let contentView = window.contentView {
            contentView.wantsLayer = true
            contentView.layer?.backgroundColor = NSColor.clear.cgColor
            if let superview = contentView.superview {
                superview.wantsLayer = true
                superview.layer?.backgroundColor = NSColor.clear.cgColor
            }
        }
        // AppKit のシート用マテリアル（内部に 90% 濃度の塗りを持つ全面レイヤ）を隠す。
        if let contentLayer = window.contentView?.layer, let rootLayer = contentLayer.superlayer {
            func hasStrongTint(_ layer: CALayer) -> Bool {
                if (layer.backgroundColor?.alpha ?? 0) > 0.5 { return true }
                return (layer.sublayers ?? []).contains { hasStrongTint($0) }
            }
            for sibling in rootLayer.sublayers ?? [] where sibling !== contentLayer {
                if sibling.bounds == contentLayer.bounds, hasStrongTint(sibling) {
                    sibling.isHidden = true
                }
            }
        }
    }
}

private struct LiquidGlassSheetModifier: ViewModifier {
    let settings: AppSettings
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return content
            .background {
                ConfigurableGlassBackground(settings: settings, shape: shape)
            }
            .presentationBackground(.clear)
            .background(GlassSheetWindowConfigurator())
    }
}

private extension View {
    /// シート全体を1枚の Liquid Glass にする外枠。内側のグループ枠には liquidGlassCard を使う。
    func liquidGlassSheet(settings: AppSettings, cornerRadius: CGFloat = 10) -> some View {
        modifier(LiquidGlassSheetModifier(settings: settings, cornerRadius: cornerRadius))
    }
}

/// 設定ダイアログ。サイドバーで項目を切り替え、右側にグループカード形式で設定を表示する。
/// ピン留めと外観・文字の大きさ・言語は即時反映される。
public struct SettingsDialog: View {
    @ObservedObject public var viewModel: AppViewModel
    /// 独立ウィンドウで開く場合の閉じるハンドラ。未指定時はシートの dismiss を使う。
    var onClose: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var pinnedURLText: String = ""

    public init(viewModel: AppViewModel, onClose: (() -> Void)? = nil) {
        self.viewModel = viewModel
        self.onClose = onClose
    }

    private func closeDialog() {
        if let onClose {
            onClose()
        } else {
            dismiss()
        }
    }

    public var body: some View {
        dialogBody
            .liquidGlassSheet(settings: viewModel.settings)
            // 独立ウィンドウではタイトルバー領域まで含めた高さに追従させる。
            .frame(width: 720)
            .frame(minHeight: 540)
    }

    /// ダイアログ上部のドラッグ用ツールバー。
    /// ウィンドウを動かして Liquid Glass の透け具合を背後の内容と比較できるようにする。
    private var settingsToolbar: some View {
        HStack(spacing: 8) {
            Text(.設定)
                .font(.headline)
                .allowsHitTesting(false)
            Spacer()
            Button {
                closeDialog()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(.閉じる)
        }
        // 赤黄緑のトラフィックライト領域を空ける（メインウィンドウと同じ余白）。
        .padding(.leading, 74)
        .padding(.trailing, 14)
        .frame(height: 36)
        .background {
            // Why not WindowDragGesture か: タイトルバー非表示のウィンドウでは移動が始まらないため、
            // AppKit の performDrag に任せる。背景全体を起点にし、前面のボタンは通常どおりヒットする。
            WindowDragRepresentable()
        }
        .overlay(alignment: .bottom) {
            Divider().opacity(0.5)
        }
    }

    private var dialogBody: some View {
        VStack(spacing: 0) {
            settingsToolbar
            HStack(spacing: 0) {
                sidebar
                    .frame(width: 190)
                Divider().opacity(0.6)
                VStack(spacing: 0) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            Text(tabTitle).font(.title3.weight(.semibold))
                            content
                        }
                        .padding(20)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    HStack {
                        Spacer()
                        Button(.閉じる) { closeDialog() }
                            .keyboardShortcut(.defaultAction)
                    }
                    .padding(12)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    private var tabTitle: LocalizedStringResource {
        switch viewModel.settingsSelectedTab {
        case 1: return .ピン留め設定
        case 2: return "About"
        case 3: return .ユーザーCss
        case 4: return "YouTube"
        default: return .基本設定
        }
    }

    @ViewBuilder
    private var content: some View {
        switch viewModel.settingsSelectedTab {
        case 1: pinnedTab
        case 3: userCSSTab
        case 4: automationTab
        case 2: AboutContent(viewModel: viewModel)
        default: generalTab
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Image("TreeIcon")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 30, height: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text("TreeStreamViewer").font(.callout.weight(.semibold))
                    Text("v\(AppInfo.version)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 8)
            .padding(.bottom, 12)

            sidebarItem(title: .基本設定, systemImage: "gearshape",
                        iconColor: Color(red: 0.56, green: 0.56, blue: 0.58), tab: 0)
            sidebarItem(title: .ピン留め設定, systemImage: "pin.fill",
                        iconColor: Color(red: 0.04, green: 0.52, blue: 1.0), tab: 1)
            sidebarItem(title: .ユーザーCss, systemImage: "paintbrush.fill",
                        iconColor: Color(red: 0.95, green: 0.55, blue: 0.15), tab: 3)
            sidebarItem(title: "YouTube", systemImage: "play.rectangle.fill",
                        iconColor: Color(red: 1.0, green: 0.0, blue: 0.0), tab: 4)
            Spacer()
            sidebarItem(title: "About", systemImage: "info.circle",
                        iconColor: Color(red: 0.56, green: 0.56, blue: 0.58), tab: 2)
        }
        .padding(8)
        .frame(maxHeight: .infinity)
        .background(Color.primary.opacity(0.03))
    }

    private func sidebarItem(title: LocalizedStringResource, systemImage: String, iconColor: Color, tab: Int) -> some View {
        let selected = viewModel.settingsSelectedTab == tab
        return Button {
            viewModel.settingsSelectedTab = tab
        } label: {
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 5).fill(iconColor).frame(width: 22, height: 22)
                    Image(systemName: systemImage)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                }
                Text(title).font(.callout.weight(selected ? .semibold : .regular))
                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(selected ? Color.primary.opacity(0.08) : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func settingsRow<Content: View>(label: LocalizedStringResource, @ViewBuilder control: () -> Content) -> some View {
        HStack(spacing: 12) {
            Text(label).font(.callout)
            Spacer()
            control()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var generalTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            liquidGlassCard {
                VStack(alignment: .leading, spacing: 0) {
                    settingsRow(label: .外観モード) {
                        Picker("", selection: Binding(get: { viewModel.appearanceIndex }, set: { viewModel.appearanceIndex = $0 })) {
                            Text(.自動).tag(0)
                            Text(.ライト).tag(1)
                            Text(.ダーク).tag(2)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(width: 200)
                    }
                    Divider().padding(.horizontal, 16)
                    settingsRow(label: .言語) {
                        Picker("", selection: Binding(get: { viewModel.languageIndex }, set: { viewModel.languageIndex = $0 })) {
                            ForEach(Array(languageOptions.enumerated()), id: \.offset) { index, _ in
                                Text(viewModel.languageOptionLabel(index)).tag(index)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 190)
                        Image(systemName: "info.circle")
                            .help(.表示言語を選択します自動の場合はOsの言語設定に従います)
                    }
                    Divider().padding(.horizontal, 16)
                    settingsRow(label: .文字の大きさ) {
                        Picker("", selection: Binding(get: { viewModel.fontSizeIndex }, set: { viewModel.fontSizeIndex = $0 })) {
                            Text(.小さい).tag(0)
                            Text(.標準).tag(1)
                            Text(.大きい).tag(2)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(width: 200)
                    }
                    Divider().padding(.horizontal, 16)
                    settingsRow(label: .ウィンドウの境界線を表示) {
                        Toggle("", isOn: Binding(get: { viewModel.windowBorderEnabled }, set: { viewModel.windowBorderEnabled = $0 }))
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                }
            }
            liquidGlassCard {
                VStack(alignment: .leading, spacing: 0) {
                    settingsRow(label: .タブの列数) {
                        HStack(spacing: 8) {
                            Slider(value: Binding(
                                get: { Double(viewModel.subtabColumns) },
                                set: { viewModel.subtabColumns = Int($0.rounded()) }
                            ), in: Double(subtabColumnRange.lowerBound)...Double(subtabColumnRange.upperBound), step: 1)
                            .frame(width: 180)
                            Text(.列(viewModel.subtabColumns))
                                .frame(width: 48, alignment: .trailing)
                            Image(systemName: "info.circle")
                                .help(.左の列から縦にタブが並びこの数だけ列が並びます)
                        }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(.並びのプレビュー)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TabLayoutPreview(columns: viewModel.subtabColumns)
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 10)
                }
            }
            liquidGlassCard {
                VStack(alignment: .leading, spacing: 0) {
                    settingsRow(label: .ホバー時に動画を再生) {
                        Toggle("", isOn: Binding(get: { viewModel.hoverPreviewEnabled }, set: { viewModel.hoverPreviewEnabled = $0 }))
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                    settingsRow(label: .ホバー時に音声を再生) {
                        Toggle("", isOn: Binding(get: { viewModel.hoverPreviewAudioEnabled }, set: { viewModel.hoverPreviewAudioEnabled = $0 }))
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                    .disabled(!viewModel.hoverPreviewEnabled)
                }
            }
            liquidGlassCard {
                VStack(alignment: .leading, spacing: 0) {
                    settingsRow(label: "Liquid Glass") {
                        Toggle("", isOn: Binding(get: { viewModel.glassEnabled }, set: { viewModel.glassEnabled = $0 }))
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        Divider().padding(.horizontal, 16)
                        settingsRow(label: .ガラスの厚み) {
                            Picker("", selection: Binding(
                                get: { viewModel.glassStyleIndex },
                                set: { viewModel.glassStyleIndex = $0 }
                            )) {
                                Text(.薄い).tag(0)
                                Text(.標準).tag(1)
                                Text(.厚い).tag(2)
                                Text(.クリア).tag(3)
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .frame(width: 260)
                        }
                        Divider().padding(.horizontal, 16)
                        glassSliderRow(
                            label: .ティントの濃さ,
                            value: Binding(get: { viewModel.glassTintOpacity }, set: { viewModel.glassTintOpacity = $0 }),
                            subtitle: .見た目の厚みと透明度をティントの濃さで調整します
                        )
                        Divider().padding(.horizontal, 16)
                        settingsRow(label: .ライト／ダークでティントを分ける) {
                            Toggle("", isOn: Binding(get: { viewModel.glassUseSeparateDarkTint }, set: { viewModel.glassUseSeparateDarkTint = $0 }))
                                .labelsHidden()
                                .toggleStyle(.switch)
                        }
                        if viewModel.glassUseSeparateDarkTint {
                            Divider().padding(.horizontal, 16)
                            glassSliderRow(
                                label: .ライト時のティントの濃さ,
                                value: Binding(get: { viewModel.glassLightTintOpacity }, set: { viewModel.glassLightTintOpacity = $0 })
                            )
                        }
                        Divider().padding(.horizontal, 16)
                        settingsRow(label: .ページのテーマ色に合わせる) {
                            Toggle("", isOn: Binding(get: { viewModel.glassFollowsThemeColor }, set: { viewModel.glassFollowsThemeColor = $0 }))
                                .labelsHidden()
                                .toggleStyle(.switch)
                        }
                    }
                    .disabled(!viewModel.glassEnabled)
                    Divider().padding(.horizontal, 16)
                    HStack {
                        Spacer()
                        Button(LocalizedStringResource("Liquid Glass設定をリセット")) { viewModel.resetLiquidGlassSettings() }
                            .buttonStyle(.borderless)
                            .font(.caption)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }
            }
        }
    }

    private func glassSliderRow(
        label: LocalizedStringResource,
        value: Binding<Double>,
        subtitle: LocalizedStringResource? = nil
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            settingsRow(label: label) {
                HStack(spacing: 8) {
                    Slider(value: value, in: 0.0...0.6, step: 0.01)
                        .frame(width: 180)
                    Text("\(Int((value.wrappedValue * 100).rounded()))%")
                        .font(.caption.monospacedDigit())
                        .frame(width: 44, alignment: .trailing)
                }
            }
            if let subtitle {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }
        }
    }

    private var pinnedTab: some View {
        liquidGlassCard {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    TextField("https://www.youtube.com/feed/subscriptions", text: $pinnedURLText)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { submitPinned() }
                    Button(.追加) { submitPinned() }
                        .buttonStyle(.borderedProminent)
                }
                .padding(12)
                Text(.enterまたは追加ボタンでピン留めしますピン留めはタブバーの左にアイコンだけ表示されます)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
                if !viewModel.settings.pinnedURLs.isEmpty {
                    Divider().padding(.horizontal, 12)
                    ForEach(Array(viewModel.settings.pinnedURLs.enumerated()), id: \.element) { index, url in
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
                            .help(.ピン留めを解除)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        if index < viewModel.settings.pinnedURLs.count - 1 {
                            Divider().padding(.horizontal, 12)
                        }
                    }
                }
            }
        }
    }

    private var userCSSTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Spacer()
                Button(.追加) { viewModel.addUserCSSStyle() }
                    .buttonStyle(.borderedProminent)
            }
            if viewModel.userCSSStyles.isEmpty {
                Text(.ユーザーCssはまだありません)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            ForEach(viewModel.userCSSStyles) { style in
                let binding = Binding<UserCSSStyle>(
                    get: { viewModel.userCSSStyles.first(where: { $0.id == style.id }) ?? style },
                    set: { viewModel.updateUserCSSStyle($0) })
                liquidGlassCard {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            Toggle("", isOn: binding.enabled)
                                .labelsHidden()
                                .toggleStyle(.switch)
                            TextField("", text: binding.name, prompt: Text(.名前))
                                .textFieldStyle(.roundedBorder)
                                .accessibilityLabel(Text(.名前))
                            Button(.削除) { viewModel.removeUserCSSStyle(id: style.id) }
                                .foregroundStyle(.red)
                        }
                        TextField("", text: binding.urlRegex, prompt: Text(.対象Url（正規表現）))
                            .textFieldStyle(.roundedBorder)
                            .accessibilityLabel(Text(.対象Url（正規表現）))
                            .font(.system(.body, design: .monospaced))
                        if !style.isValidRegex {
                            Text(.正規表現が不正です)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                        TextEditor(text: binding.css)
                            .font(.system(.body, design: .monospaced))
                            .frame(height: 120)
                            .border(Color(nsColor: .separatorColor))
                    }
                    .padding(12)
                }
            }
        }
    }
    private var automationTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            liquidGlassCard {
                VStack(alignment: .leading, spacing: 0) {
                    settingsRow(label: .自動評価) {
                        Picker("", selection: Binding(
                            get: { viewModel.autoRatingSelection },
                            set: { viewModel.autoRatingSelection = $0 })) {
                            Text(.設定しない).tag(0)
                            Text(verbatim: "👍️").tag(1)
                            Text(verbatim: "👎️").tag(2)
                        }
                        .labelsHidden()
                        .pickerStyle(.radioGroup)
                        .horizontalRadioGroupLayout()
                    }
                    Divider().padding(.horizontal, 16)
                    monitorIntervalRow(minutes: Binding(
                        get: { viewModel.autoRatingIntervalMinutes },
                        set: { viewModel.autoRatingIntervalMinutes = $0 }))
                    .disabled(viewModel.autoRatingSelection == 0)
                    automationNote(.開いている全てのタブで自動的に評価をクリックします)
                    Divider().padding(.horizontal, 16)
                    settingsRow(label: .タブのサイズに応じて画質を自動調整) {
                        Toggle("", isOn: Binding(
                            get: { viewModel.youtubeAutoQualityEnabled },
                            set: { viewModel.youtubeAutoQualityEnabled = $0 }))
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                    AutoQualityBoundaryGrid(
                        tiers: viewModel.settings.autoQualityTiers,
                        maxWidthBinding: { index in viewModel.autoQualityTierMaxWidthBinding(at: index) },
                        qualityBinding: { index in viewModel.autoQualityTierQualityBinding(at: index) })
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    automationNote(.小さなタブでは画質を自動で下げ大きく表示すると自動に戻ります)
                    Divider().padding(.horizontal, 16)
                    settingsRow(label: LocalizedStringResource("非表示ペインを破棄するまで")) {
                        MinutesTextField(
                            value: Binding(
                                get: { viewModel.hiddenPaneDiscardMinutes },
                                set: { viewModel.hiddenPaneDiscardMinutes = $0 }),
                            range: 0...maxMemoryIntervalMinutes)
                    }
                    automationNote(LocalizedStringResource("0で無効です"))
                    Divider().padding(.horizontal, 16)
                    settingsRow(label: LocalizedStringResource("非表示ペインの定期パージ間隔")) {
                        MinutesTextField(
                            value: Binding(
                                get: { viewModel.periodicPurgeMinutes },
                                set: { viewModel.periodicPurgeMinutes = $0 }),
                            range: 0...maxMemoryIntervalMinutes)
                    }
                    automationNote(LocalizedStringResource("0で無効です"))
                }
            }
        }
    }

    /// 数字だけを入力できる分数のテキストボックス。範囲内の値だけを即時反映し、フォーカスを外すと現在値へ戻す。
    private struct MinutesTextField: View {
        @Binding var value: Int
        let range: ClosedRange<Int>
        @State private var text: String = ""
        @FocusState private var isFocused: Bool

        var body: some View {
            HStack(spacing: 6) {
                TextField("", text: $text)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 64)
                    .multilineTextAlignment(.trailing)
                    .focused($isFocused)
                    .onChange(of: text) { _, newValue in
                        let digits = String(newValue.filter { "0123456789".contains($0) })
                        if digits != newValue {
                            text = digits
                            return
                        }
                        if let number = Int(digits), range.contains(number), number != value {
                            value = number
                        }
                    }
                    .onChange(of: isFocused) { _, focused in
                        if !focused { text = String(value) }
                    }
                Text(LocalizedStringResource("分"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .onAppear { text = String(value) }
            .onChange(of: value) { _, newValue in
                if !isFocused { text = String(newValue) }
            }
        }
    }

    private func monitorIntervalRow(minutes: Binding<Int>) -> some View {
        let options = autoMonitorIntervalOptions
        let currentIndex = options.firstIndex(of: minutes.wrappedValue) ?? 0
        return settingsRow(label: .監視間隔) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Slider(value: Binding(
                        get: { Double(currentIndex) },
                        set: { index in
                            let position = Int(index.rounded())
                            if options.indices.contains(position) { minutes.wrappedValue = options[position] }
                        }), in: 0...Double(max(options.count - 1, 0)), step: 1)
                    .frame(width: 150)
                    Text(.分(minutes.wrappedValue))
                        .font(.callout.monospacedDigit())
                        .frame(width: 44, alignment: .trailing)
                }
                HStack {
                    Text(.分(options.first ?? 5))
                    Spacer()
                    Text(.分(options.last ?? 60))
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(width: 150)
            }
        }
    }

    /// 画質自動調整の段階を1行ずつ編集する試作。プルダウンを左端、数値欄を右端に置き、スライダーを残りの幅いっぱいに広げる。段階ごとの幅は持たず共有の境界値だけを編集するため、右に動かした境界が次段階の始まりと数値に連動し、順序の矛盾が起きない。
    private struct AutoQualityBoundaryGrid: View {
        let tiers: [AutoQualityTier]
        let maxWidthBinding: (Int) -> Binding<Int>
        let qualityBinding: (Int) -> Binding<String>

        /// ドラッグや数値入力で境界を動かせる最小間隔（px）。
        private let minGap = 50
        /// 区間バーの軸の右端。最後の境界より少し広く取る。
        private var axisMax: Int { max(1000, (tiers.last?.maxWidth ?? 800) + 200) }

        var body: some View {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(tiers.enumerated()), id: \.offset) { index, tier in
                    let hasNext = index + 1 < tiers.count
                    // 隣の境界と近すぎる場合は上限が下限を下回りうるため、現在の値を範囲に含めて反転を防ぐ。
                    let lower = min(index == 0 ? 100 : tiers[index - 1].maxWidth + minGap, tier.maxWidth)
                    let dragUpper = max(hasNext ? tiers[index + 1].maxWidth - minGap : axisMax - minGap, tier.maxWidth)
                    let fieldUpper = max(hasNext ? tiers[index + 1].maxWidth - minGap : 3000, tier.maxWidth)
                    HStack(spacing: 12) {
                        Picker("", selection: qualityBinding(index)) {
                            ForEach(AutoQualityTier.qualityOptions, id: \.self) { option in
                                Text(verbatim: AutoQualityTier.displayName(for: option)).tag(option)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 92)
                        AutoQualitySegmentBar(
                            minWidth: index == 0 ? 0 : tiers[index - 1].maxWidth,
                            maxWidthValue: tier.maxWidth,
                            axisMax: axisMax,
                            lowerLimit: lower,
                            upperLimit: dragUpper,
                            onBoundaryChange: { maxWidthBinding(index).wrappedValue = $0 })
                        .frame(maxWidth: .infinity)
                        AutoQualityBoundaryField(
                            value: maxWidthBinding(index),
                            lowerLimit: lower,
                            upperLimit: fieldUpper)
                    }
                }
                HStack(spacing: 12) {
                    Text(LocalizedStringResource("自動（制限なし）"))
                        .font(.callout)
                        .frame(width: 92, alignment: .leading)
                    AutoQualitySegmentBar(
                        minWidth: tiers.last?.maxWidth ?? 0,
                        maxWidthValue: axisMax,
                        axisMax: axisMax,
                        lowerLimit: 0,
                        upperLimit: 0,
                        onBoundaryChange: nil)
                    .frame(maxWidth: .infinity)
                    Text("\(tiers.last?.maxWidth ?? 0)px以上")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 76, alignment: .leading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// 1段階の表示幅区間を軸上の帯として描く試作。右端のハンドルをドラッグすると共有の境界値が変わり、次段階の始まりに連動する。
    private struct AutoQualitySegmentBar: View {
        let minWidth: Int
        let maxWidthValue: Int
        let axisMax: Int
        let lowerLimit: Int
        let upperLimit: Int
        var onBoundaryChange: ((Int) -> Void)?
        /// ドラッグ時の1ティック（px刻み）。
        private let tickStep = 10
        @State private var dragStartBoundary: Int?
        /// ドラッグ開始時の軸右端。最下段のドラッグ中に軸が伸びてハンドルが遅れないよう固定する。
        @State private var dragAxisMax: Int?

        var body: some View {
            GeometryReader { proxy in
                let barWidth = proxy.size.width
                let axis = dragAxisMax ?? axisMax
                let startX = CGFloat(minWidth) / CGFloat(axis) * barWidth
                let endX = CGFloat(maxWidthValue) / CGFloat(axis) * barWidth
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color.secondary.opacity(0.25))
                        .frame(width: max(0, endX - startX), height: 14)
                        .offset(x: startX)
                    if onBoundaryChange != nil {
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 14, height: 14)
                            .offset(x: endX - 7)
                            .gesture(dragGesture(barWidth: barWidth))
                            .help(LocalizedStringKey("ドラッグで境界を変更（10px刻み）"))
                    }
                }
            }
            .frame(height: 18)
        }

        private func dragGesture(barWidth: CGFloat) -> some Gesture {
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    guard let onBoundaryChange else { return }
                    if dragStartBoundary == nil { dragStartBoundary = maxWidthValue; dragAxisMax = axisMax }
                    let start = dragStartBoundary ?? maxWidthValue
                    let delta = Int(value.translation.width / max(barWidth, 1) * CGFloat(dragAxisMax ?? axisMax))
                    let rawCandidate = min(max(start + delta, lowerLimit), upperLimit)
                    let snapped = (rawCandidate + tickStep / 2) / tickStep * tickStep
                    let candidate = min(max(snapped, lowerLimit), upperLimit)
                    if candidate != maxWidthValue {
                        onBoundaryChange(candidate)
                    }
                }
                .onEnded { _ in dragStartBoundary = nil; dragAxisMax = nil }
        }
    }

    /// 共有の境界値を数値で編集する欄。隣の境界との最小間隔の内側だけを設定へ反映し、範囲外はフォーカスを外すと元の値に戻る。
    private struct AutoQualityBoundaryField: View {
        @Binding var value: Int
        let lowerLimit: Int
        let upperLimit: Int
        @State private var widthText: String = ""
        @FocusState private var isWidthFocused: Bool

        var body: some View {
            HStack(spacing: 4) {
                TextField("", text: $widthText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 56)
                    .focused($isWidthFocused)
                    .onChange(of: widthText) { _, newValue in
                        let digits = String(newValue.filter { "0123456789".contains($0) })
                        if digits != newValue {
                            widthText = digits
                            return
                        }
                        if let newValueInt = Int(digits), newValueInt >= lowerLimit, newValueInt <= upperLimit, newValueInt != value {
                            value = newValueInt
                        }
                    }
                    .onChange(of: isWidthFocused) { _, focused in
                        if !focused {
                            widthText = String(value)
                        }
                    }
                Text(verbatim: "px")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .onAppear { widthText = String(value) }
            .onChange(of: value) { _, newValue in
                if !isWidthFocused {
                    widthText = String(newValue)
                }
            }
        }
    }

    private func automationNote(_ text: LocalizedStringResource) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            .padding(.bottom, 10)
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
                viewModel.warningMessage = viewModel.localized(error.message)
            }
        case let .failure(error):
            viewModel.warningMessage = viewModel.localized(error.message)
        }
    }
}
/// Aboutの内容部分。単独ダイアログと設定画面のAboutタブで共有する。
public struct AboutContent: View {
    @ObservedObject public var viewModel: AppViewModel

    public init(viewModel: AppViewModel) { self.viewModel = viewModel }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            section(title: .アプリケーション) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 12) {
                        Image("TreeIcon")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 50, height: 50)
                        Text("TreeStreamViewer").font(.title3.weight(.semibold))
                    }
                    infoRow(label: .バージョン, value: AppInfo.version)
                    HStack(spacing: 12) {
                        Text("GitHub").frame(width: 112, alignment: .leading)
                        Link(AppInfo.repositoryURL, destination: URL(string: AppInfo.repositoryURL)!)
                    }
                    infoRow(label: "Copyright", value: "Copyright @2026 treetips")
                }
            }

            section(title: .アップデート) {
                VStack(alignment: .leading, spacing: 12) {
                    if let message = updateAlertText {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: updateAlertSymbol)
                            Text(message)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .background(updateAlertTint.opacity(0.12))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(updateAlertTint.opacity(0.4)))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                    updateButton
                }
            }
        }
    }

    private func section<Content: View>(title: LocalizedStringResource, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.callout.weight(.semibold))
            liquidGlassCard {
                content()
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func infoRow(label: LocalizedStringResource, value: String) -> some View {
        HStack(spacing: 12) {
            Text(label).frame(width: 112, alignment: .leading)
            Text(value)
        }
    }
    private var updateAlertText: String? {
        switch viewModel.updateController.state {
        case .idle: return nil
        case .checking: return viewModel.localized(.アプリの更新を確認しています)
        case .upToDate: return viewModel.localized(.アプリは最新です)
        case let .checkFailed(message): return viewModel.localized(.アプリの更新を確認できませんでした(message))
        case let .available(info): return viewModel.localized(.アプリをVにアップデートできます(info.version))
        case let .installing(phase): return viewModel.localized(.アプリをインストール中(phase.label(locale: viewModel.locale)))
        case .installed: return viewModel.localized(.アプリの更新が完了しました再起動すると適用されます)
        case let .failed(message): return viewModel.localized(.インストールに失敗しました(message))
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
            Button(.インストール) {
                viewModel.installUpdate()
            }
            .buttonStyle(.borderedProminent)
            .disabled(busy)
            .frame(maxWidth: .infinity)
        case .installed:
            if controller.isRelaunching {
                // 設定ウィンドウから押した場合も、メインウィンドウの待機オーバーレイに隠れずここで待つよう促す。
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(.再起動中ですしばらくお待ち下さい)
                }
                .foregroundStyle(.secondary)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity)
            } else {
                Button(.再起動) {
                    controller.relaunch()
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
                .disabled(busy)
                .frame(maxWidth: .infinity)
            }
        case .failed:
            Button(.再実行) {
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
                    Text(.アップデートを確認)
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(busy)
            .frame(maxWidth: .infinity)
        }
    }
}

/// 更新処理のエラー通知ダイアログ（シート）。更新の有無はピルとAbout画面へ反映する。
public struct UpdateAlertDialog: View {
    @ObservedObject public var viewModel: AppViewModel
    public var alert: UpdateAlert
    @Environment(\.dismiss) private var dismiss

    public init(viewModel: AppViewModel, alert: UpdateAlert) {
        self.viewModel = viewModel
        self.alert = alert
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch alert.kind {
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