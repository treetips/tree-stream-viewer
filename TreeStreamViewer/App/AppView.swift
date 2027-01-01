// アプリのルートビュー。タブバーとアクティブタブ表示を組み立てる。

import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// ドラッグ中のサブタブの見た目。
private struct DraggedSubtabPreview: View {
    let title: String
    var body: some View {
        Text(title)
            .lineLimit(1)
            .frame(width: 160, height: 24, alignment: .leading)
            .padding(.horizontal, 8)
            .background(Color.accentColor)
            .foregroundStyle(.white)
            .clipShape(RoundedRectangle(cornerRadius: 4))
    }
}

/// ツールバー内のカプセル部品に、二重ガラスを避けたまま白い反射エッジを付ける修飾子。
/// グラデーションの外枠・内側ハイライト・面のツヤを重ね、平面的な単色枠線ののっぺり感を抑える。
struct ToolbarSpecularRimModifier: ViewModifier {
    var isEnabled: Bool = true
    var isHighlighted: Bool = false
    @Environment(\.colorScheme) private var colorScheme

    private var isDark: Bool { colorScheme == .dark }
    private var boost: Double { isHighlighted ? 0.15 : 0 }

    func body(content: Content) -> some View {
        content
            .background(
                Capsule().fill(
                    LinearGradient(
                        stops: [
                            .init(color: Color.white.opacity(isEnabled ? (isDark ? 0.10 : 0.26) : 0.02), location: 0),
                            .init(color: Color.primary.opacity(isEnabled ? 0.03 : 0.01), location: 0.55),
                            .init(color: Color.black.opacity(isEnabled ? (isDark ? 0.12 : 0.04) : 0.01), location: 1)
                        ],
                        startPoint: .top, endPoint: .bottom))
            )
            // 下地の細いヘアライン。ライトモードでも白いハイライトの輪郭が消えないようにする。
            .overlay(
                Capsule()
                    .strokeBorder(Color.primary.opacity(isEnabled ? (isDark ? 0.14 : 0.16) : 0.08), lineWidth: 1)
                    .allowsHitTesting(false)
            )
            // 外側のスペキュラ縁。左上の光が強く、下辺へ向かって弱まる反射を表現する。
            .overlay(
                Capsule()
                    .strokeBorder(
                        LinearGradient(
                            stops: [
                                .init(color: Color.white.opacity(isEnabled ? min(0.88, (isDark ? 0.62 : 0.90) + boost) : 0.18), location: 0),
                                .init(color: Color.white.opacity(isEnabled ? (isDark ? 0.42 : 0.65) : 0.12), location: 0.30),
                                .init(color: Color.white.opacity(isEnabled ? 0.12 : 0.06), location: 0.68),
                                .init(color: Color.white.opacity(isEnabled ? (isDark ? 0.26 : 0.40) : 0.12), location: 1)
                            ],
                            startPoint: .topLeading, endPoint: .bottomTrailing),
                        lineWidth: 1)
                    .allowsHitTesting(false)
            )
            // 外枠の1pt内側に置く内側ハイライト。透明な縁の厚みを表現する。
            .overlay(
                Capsule()
                    .strokeBorder(
                        LinearGradient(
                            stops: [
                                .init(color: Color.white.opacity(isEnabled ? (isDark ? 0.32 : 0.60) : 0.08), location: 0),
                                .init(color: Color.white.opacity(isEnabled ? (isDark ? 0.10 : 0.22) : 0.03), location: 0.55),
                                .init(color: Color.white.opacity(0), location: 1)
                            ],
                            startPoint: .top, endPoint: .bottom),
                        lineWidth: 1)
                    .padding(1)
                    .allowsHitTesting(false)
            )
    }
}

extension View {
    func toolbarSpecularRim(isEnabled: Bool = true, isHighlighted: Bool = false) -> some View {
        modifier(ToolbarSpecularRimModifier(isEnabled: isEnabled, isHighlighted: isHighlighted))
    }
}

/// タブ（ピン留め・グループ・サブタブ）の背景。OS標準のLiquid Glassまたは従来の塗りと枠を適用する。
struct TabChipGlassModifier: ViewModifier {
    var isActive: Bool
    var nativeGlass: Bool
    var showsInactiveBackground: Bool = true

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26, *), nativeGlass {
            if !isActive && !showsInactiveBackground {
                content
            } else {
                // タブが隣接して1つに結合しないよう、結合コンテナは使わず1枚ずつ独立したガラス面にする。
                let glass = isActive
                    ? Glass.regular.tint(Color.accentColor.opacity(0.30)).interactive()
                    : Glass.regular.interactive()
                content.glassEffect(glass, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        } else {
            content
                .background {
                    if isActive {
                        SelectedTabBackground()
                    } else if showsInactiveBackground {
                        Color(nsColor: .controlColor).opacity(0.15)
                    }
                }
                .clipShape(SelectedTabBackground.shape)
        }
    }
}

/// アドレスバーの背景。macOS 26のOS標準ガラスまたはフォールバックの光沢縁カプセルを適用する。
struct ToolbarAddressGlassModifier: ViewModifier {
    var nativeGlass: Bool
    var isFocused: Bool

    func body(content: Content) -> some View {
        if #available(macOS 26, *), nativeGlass {
            content.glassEffect(.regular, in: Capsule())
        } else {
            content.toolbarSpecularRim(isHighlighted: isFocused)
        }
    }
}

/// 選択中のタブに適用する背景。親バーの Liquid Glass 上で二重のガラス化を避けるため、塗りと枠のみにする。
private struct SelectedTabBackground: View {
    /// 選択背景とチップのクリップで共有する角丸形状。
    static let shape = RoundedRectangle(cornerRadius: 4)

    var body: some View {
        Self.shape
            .fill(Color.accentColor.opacity(0.18))
            .overlay(Self.shape.strokeBorder(Color.accentColor.opacity(0.35), lineWidth: 0.5))
    }
}

/// タブバー・ツールバー全体を1枚の Liquid Glass にする背景。設定値に従う。
private struct GlassTabBarBackdrop: View {
    let settings: AppSettings
    var themeColorHex: String? = nil

    var body: some View {
        ConfigurableGlassBackground(settings: settings, shape: Rectangle(), themeColorHex: themeColorHex)
    }
}

/// ドロップ位置の指標情報。
private struct SubtabDropTarget: Equatable {
    let paneID: PaneId
    let after: Bool
}

/// タイル境界のリサイズ対象。
private struct TileResizeBoundary: Equatable {
    enum Axis {
        case column
        case row
    }

    let axis: Axis
    let index: Int
    /// 行の境界だけ列ごとに持つ対象列。列の境界では使わない。
    var column: Int = 0
}

/// タイル間の境界をドラッグするための透明なハンドル。ホバーとドラッグ中に境界線とカーソルを示す。
private struct TileResizeHandleView: View {
    let isVertical: Bool
    let isActive: Bool
    /// ドラッグ開始時点の境界位置（タイル領域座標）。境界がカーソル位置へ追随するよう基準にする。
    let boundaryPosition: CGFloat
    let onDragChanged: (CGSize) -> Void
    let onDragEnded: () -> Void

    @State private var isHovering = false
    /// ドラッグ開始時に確定した境界位置。ドラッグ中に境界が動いて更新されても基準を変えない。
    @State private var dragStartBoundaryPosition: CGFloat?
    /// 押し込み中のカーソル。nilは無し、falseは開いた手、trueは閉じた手。
    @State private var pushedGrabbing: Bool?

    private var desiredGrabbing: Bool? {
        if isActive { return true }
        if isHovering { return false }
        return nil
    }

    var body: some View {
        ZStack {
            Color.clear
                .contentShape(Rectangle())
            if isVertical {
                Rectangle()
                    .fill(Color.accentColor.opacity(isActive || isHovering ? 0.85 : 0))
                    .frame(width: 2)
            } else {
                Rectangle()
                    .fill(Color.accentColor.opacity(isActive || isHovering ? 0.85 : 0))
                    .frame(height: 2)
            }
        }
        .gesture(
            // ハンドルはドラッグ中に境界と一緒に移動するため、タイル領域の絶対座標で測り、
            // 境界がクリック位置（カーソル）からずれないようにする。
            DragGesture(minimumDistance: 0, coordinateSpace: .named("tileResize"))
                .onChanged { value in
                    if dragStartBoundaryPosition == nil {
                        dragStartBoundaryPosition = boundaryPosition
                    }
                    guard let startBoundary = dragStartBoundaryPosition else { return }
                    let offset = (isVertical ? value.location.x : value.location.y) - startBoundary
                    onDragChanged(isVertical
                        ? CGSize(width: offset, height: value.translation.height)
                        : CGSize(width: value.translation.width, height: offset))
                }
                .onEnded { _ in
                    dragStartBoundaryPosition = nil
                    onDragEnded()
                    syncCursor()
                }
        )
        .onHover { hovering in
            isHovering = hovering
            syncCursor()
        }
        .onChange(of: isActive) { _, _ in syncCursor() }
        .onDisappear {
            if pushedGrabbing != nil {
                pushedGrabbing = nil
                NSCursor.pop()
            }
            isHovering = false
        }
    }

    /// ホバー中は開いた手、ドラッグ中は閉じた手のカーソルに切り替える。
    private func syncCursor() {
        let desired = desiredGrabbing
        guard desired != pushedGrabbing else { return }
        if pushedGrabbing != nil {
            pushedGrabbing = nil
            NSCursor.pop()
        }
        if let desired {
            pushedGrabbing = desired
            (desired ? NSCursor.closedHand : NSCursor.openHand).push()
        }
    }
}

public struct AppView: View {
    @ObservedObject public var viewModel: AppViewModel
    @State private var addressText: String = ""
    @FocusState private var addressFocused: Bool
    /// ⌘Lでフォーカスした際に、フォーカス付与後にアドレスを全選択するための保留フラグ。
    @State private var pendingAddressSelectAll = false
    @State private var subtabDropTarget: SubtabDropTarget?
    @State private var showingBulkActionMenu = false
    /// タイルの列ごとの幅の重み。件数が列数と合わない間は均等として扱う。
    @State private var tileColumnWeights: [Double] = []
    /// タイルの各列におけるセルごとの高さの重み（列ごとに独立）。列数やセル数と合わない間は均等として扱う。
    @State private var tileRowWeightsPerColumn: [[Double]] = []
    @State private var tileColumnDragStartWeights: [Double]?
    @State private var tileRowDragStartWeights: [Double]?
    /// 行ドラッグ中に調整している列。
    @State private var tileRowDragColumn: Int?
    @State private var activeTileResizeBoundary: TileResizeBoundary?
    /// 初期化ボタンにマウスが乗っているかと、禁止カーソルを押し込んでいるか。
    @State private var isTileResetButtonHovering = false
    @State private var tileResetButtonCursorPushed = false

    public init(viewModel: AppViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        ZStack {
            VStack(spacing: 0) {
                tabBar
                mainArea
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            // 配信の取得・追加中であることを、ツールバーのボタンだけでなく画面上でも分かるようにする。
            if viewModel.isStreamsBusy {
                VStack {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(.配信を処理中)
                            .font(.body)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .liquidGlassBackground(in: Capsule(), interactive: false)
                    .overlay(FlowingLightBorder(shape: Capsule()))
                    .padding(.top, 56)
                    .allowsHitTesting(false)
                    Spacer()
                }
                .transition(.opacity)
            }
            // ウィンドウ全体の境界線。前景色を半透明にした色で、黒い背景と白い背景のどちらでも境界が判る。
            if viewModel.settings.windowBorderEnabled {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.45), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            // 旧プロセスの終了待ちの間は画面全体を覆い、操作や再起動の二重クリックを防ぐ。
            if viewModel.updateController.isRelaunching {
                ZStack {
                    Color.black.opacity(0.45).ignoresSafeArea()
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(.再起動中ですしばらくお待ち下さい)
                            .font(.body)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .liquidGlassBackground(in: Capsule(), interactive: false)
                }
                .contentShape(Rectangle())
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .frame(minWidth: 1000, minHeight: 700)
        .animation(.easeInOut(duration: 0.15), value: viewModel.isStreamsBusy)
        // タイトルバー領域にもコンテンツを広げ、トラフィックライトとツールバーを同じ行にする
        .ignoresSafeArea(edges: [.top])
        .environment(\.dynamicTypeSize, dynamicTypeSize(for: viewModel.fontSizeIndex))
        .environment(\.locale, viewModel.locale)
        .preferredColorScheme(appearanceColorScheme(index: viewModel.settings.appearanceIndex))
        .onAppear { syncAddress(from: viewModel.activePane) }
        .onChange(of: viewModel.activePaneID) {
            syncAddress(from: viewModel.activePane)
        }
        // 並び替え・追加・閉じる・列数の変更では、変更したサイズを均等へ戻す。
        .onChange(of: viewModel.subtabs) { _, _ in resetTileSizes() }
        .onChange(of: viewModel.subtabColumns) { _, _ in resetTileSizes() }
        .onChange(of: viewModel.activePane?.currentURL) {
            if !addressFocused { syncAddress(from: viewModel.activePane) }
        }
        .onChange(of: viewModel.addressFocusToken) {
            focusAddressBarFromShortcut()
        }
        .onChange(of: addressFocused) {
            guard addressFocused, pendingAddressSelectAll else { return }
            pendingAddressSelectAll = false
            selectAllAddressText()
        }
        .sheet(item: Binding<UpdateAlert?>(
            get: { viewModel.updateController.alert },
            set: { viewModel.updateController.alert = $0 }
        )) { alert in
            UpdateAlertDialog(viewModel: viewModel, alert: alert)
                .environment(\.locale, viewModel.locale)
        }
        .alert(.注意, isPresented: Binding<Bool>(
            get: { viewModel.warningMessage != nil },
            set: { if !$0 { viewModel.warningMessage = nil } }
        )) {
            Button("OK") { viewModel.warningMessage = nil }
        } message: {
            Text(viewModel.warningMessage ?? "")
        }
        .sheet(isPresented: Binding<Bool>(
            get: { viewModel.streamSelectionRows != nil },
            set: { if !$0 { viewModel.streamSelectionRows = nil } }
        )) {
            StreamSelectionDialog(viewModel: viewModel, rows: viewModel.streamSelectionRows ?? [])
                .environment(\.locale, viewModel.locale)
        }
        .sheet(isPresented: $viewModel.showingAddTabDialog) {
            AddTabDialog(viewModel: viewModel)
                .environment(\.locale, viewModel.locale)
        }
    }

    private func dynamicTypeSize(for index: Int) -> DynamicTypeSize {
        switch index {
        case 0: return .small
        case 2: return .xLarge
        default: return .large
        }
    }

    private func syncAddress(from pane: TabPane?) {
        if addressText != pane?.currentURL {
            addressText = pane?.currentURL ?? ""
        }
    }

    /// ⌘Lによるアドレスバーのフォーカス要求。シート表示中は背後のフィールドへ移さない。
    private func focusAddressBarFromShortcut() {
        guard !viewModel.showingAddTabDialog,
              viewModel.streamSelectionRows == nil,
              viewModel.updateController.alert == nil,
              viewModel.warningMessage == nil else { return }
        if addressFocused {
            selectAllAddressText()
        } else {
            pendingAddressSelectAll = true
            addressFocused = true
        }
    }

    /// フィールドエディタの全テキストを選択する。フォーカス付与の反映を待ってから行う。
    private func selectAllAddressText() {
        DispatchQueue.main.async {
            guard addressFocused,
                  let editor = NSApp.keyWindow?.firstResponder as? NSTextView else { return }
            editor.selectAll(nil)
        }
    }

    // MARK: - タブバー

    private var tabBar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                pinnedChips
                groupChip
                bulkActionDropdown
                commonToolbar
                WindowDragRepresentable()
                    .frame(maxWidth: .infinity, maxHeight: 24)
                AutomationStatusStripView(viewModel: viewModel)
                updatePill
                iconButton(systemImage: "gearshape", help: .設定, nativeGlass: viewModel.settings.glassEnabled) { viewModel.openSettings(tab: 0) }
                iconButton(systemImage: "info.circle", help: "About", nativeGlass: viewModel.settings.glassEnabled) { viewModel.openSettings(tab: 2) }
            }
            .frame(height: 36)
            .padding(.leading, 84)
            .padding(.trailing, 8)

            if !viewModel.subtabs.isEmpty {
                HStack(spacing: 4) {
                    // チップ列の幅を残りの領域に抑え、増えても右端の操作要素を押し出さない。
                    ScrollViewReader { proxy in
                        GeometryReader { geometry in
                            ScrollView(.horizontal) {
                                subtabChips
                            }
                            .scrollIndicators(.hidden)
                            .onAppear { scheduleActiveSubtabScroll(proxy) }
                            .onChange(of: viewModel.activePaneID) { _, _ in scheduleActiveSubtabScroll(proxy) }
                            .onChange(of: viewModel.subtabs) { _, _ in scheduleActiveSubtabScroll(proxy) }
                            .onChange(of: geometry.size.width) { _, _ in scheduleActiveSubtabScroll(proxy) }
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 24)
                    }
                    subtabColumnSlider
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
            }
        }
        .background {
            // サブタブ行の下のペイン外周マージン(10pt)まで同じ1枚のガラスを伸ばし、
            // 透明ではなく屈折を伴う Liquid Glass として見せる。
            GlassTabBarBackdrop(
                settings: viewModel.settings,
                themeColorHex: viewModel.settings.glassFollowsThemeColor ? viewModel.activePane?.themeColorHex : nil
            )
            .padding(.bottom, -10)
        }
        // 開発ビルドと配布版を見分けられるようにする（レイアウトには影響させない）。
        .overlay(alignment: .bottomTrailing) {
            devBadge
                .padding(.trailing, 8)
                .padding(.bottom, 6)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private var devBadge: some View {
        #if DEBUG
        Text(.開発版)
            .font(.subheadline.weight(.bold))
            .foregroundStyle(Color.black.opacity(0.85))
            .padding(.horizontal, 20)
            .padding(.vertical, 4)
            .background(Color.orange)
            .clipShape(Capsule())
        #endif
    }

    @ViewBuilder
    private var pinnedChips: some View {
        ForEach(viewModel.panes.filter { $0.isPinned }) { pane in
            let isActive = pane.id == viewModel.activePaneID
            Button {
                viewModel.activatePane(pane.id, focus: true)
            } label: {
                FaviconView(faviconURL: pane.faviconURL, fallbackURL: pane.pinnedURL ?? pane.currentURL)
                    .frame(width: 24, height: 24)
                    .modifier(TabChipGlassModifier(isActive: isActive, nativeGlass: viewModel.settings.glassEnabled,
                                                   showsInactiveBackground: false))
            }
            .buttonStyle(.plain)
            .help(pane.title == pane.currentURL ? (pane.pinnedURL ?? pane.currentURL) : pane.title)
        }
    }

    @ViewBuilder
    private var groupChip: some View {
        if !viewModel.subtabs.isEmpty,
           let representedID = representedSubtabID,
           let pane = viewModel.pane(id: representedID) {
            let isGroupActive = viewModel.activePaneID.map { viewModel.subtabs.contains($0) } ?? false
            Button {
                viewModel.activatePane(pane.id, focus: true)
            } label: {
                HStack(spacing: 4) {
                    FaviconView(faviconURL: pane.faviconURL, fallbackURL: pane.currentURL)
                    Text(pane.title).lineLimit(1).truncationMode(.tail)
                    Image(systemName: pane.isMuted ? "speaker.slash" : "speaker.wave.2")
                        .font(.system(size: 11))
                    Text("\(viewModel.subtabs.count)")
                        .font(.caption2)
                        .padding(.horizontal, 4)
                        .background(Color.secondary)
                        .foregroundStyle(Color(nsColor: .controlBackgroundColor))
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                }
                .frame(width: 200, height: 24)
                .padding(.horizontal, 4)
                .modifier(TabChipGlassModifier(isActive: isGroupActive, nativeGlass: viewModel.settings.glassEnabled))
            }
            .buttonStyle(.plain)
        }
    }

    private var representedSubtabID: PaneId? {
        if let active = viewModel.activePaneID, viewModel.subtabs.contains(active) { return active }
        return viewModel.subtabs.first
    }

    @ViewBuilder
    private var subtabChips: some View {
        HStack(spacing: 4) {
            ForEach(viewModel.subtabs, id: \.self) { subtabID in
                if let pane = viewModel.pane(id: subtabID) {
                    subtabChip(pane)
                }
            }
        }
    }

    @ViewBuilder
    private func subtabChip(_ pane: TabPane) -> some View {
        let isActive = pane.id == viewModel.activePaneID
        HStack(spacing: 0) {
            if let target = subtabDropTarget, target.paneID == pane.id, !target.after {
                RoundedRectangle(cornerRadius: 1).fill(Color.accentColor).frame(width: 2, height: 24)
            }
            HStack(spacing: 4) {
                FaviconView(faviconURL: pane.faviconURL, fallbackURL: pane.currentURL)
                Text(pane.title).lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: pane.isMuted ? "speaker.slash" : "speaker.wave.2")
                    .font(.system(size: 11))
                Button {
                    viewModel.closePane(pane.id, force: false)
                } label: {
                    Image(systemName: "xmark").font(.system(size: 9))
                }
                .buttonStyle(.plain)
                .help(.閉じる)
            }
            .frame(width: 160, height: 24)
            .padding(.horizontal, 4)
            .modifier(TabChipGlassModifier(isActive: isActive, nativeGlass: viewModel.settings.glassEnabled))
            .foregroundStyle(Color.primary)
            .draggable(pane.id) {
                DraggedSubtabPreview(title: pane.title)
            }
            .dropDestination(for: PaneId.self) { items, location in
                guard let dragged = items.first else { return false }
                let after = location.x > 80
                let changed = viewModel.moveSubtab(dragged: dragged, target: pane.id, after: after)
                subtabDropTarget = nil
                return changed
            } isTargeted: { _ in }
            .simultaneousGesture(TapGesture().onEnded {
                viewModel.activatePane(pane.id, focus: true)
            })
            .onTapGesture {
                viewModel.activatePane(pane.id, focus: true)
            }
            if let target = subtabDropTarget, target.paneID == pane.id, target.after {
                RoundedRectangle(cornerRadius: 1).fill(Color.accentColor).frame(width: 2, height: 24)
            }
        }
        .id(pane.id)
    }

    /// レイアウト適用後に、表示範囲外へ隠れたアクティブタブだけをスクロールで戻す。
    /// anchor を指定しないため、すでに見えているチップは動かさない。
    private func scheduleActiveSubtabScroll(_ proxy: ScrollViewProxy) {
        DispatchQueue.main.async {
            guard let id = viewModel.activePaneID, viewModel.subtabs.contains(id) else { return }
            proxy.scrollTo(id, anchor: nil)
        }
    }

    private var addTabButton: some View {
        Button(.urlからタブを一括追加) {
            viewModel.showingAddTabDialog = true
        }
        .buttonStyle(.borderless)
        .font(.title3)
        .foregroundStyle(Color.primary)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .toolbarSpecularRim()
    }

    /// URLの一括追加、配信枠の一括オープン、並び替えをまとめたプルダウン。
    private var bulkActionDropdown: some View {
        let isBusy = viewModel.isStreamsBusy
        let isSortDisabled = viewModel.subtabs.count < 2 || viewModel.isSortingSubtabs || isBusy
        let enabled = !(isBusy || viewModel.isSortingSubtabs)
        let label = HStack(spacing: 4) {
            if isBusy || viewModel.isSortingSubtabs {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: "square.stack.3d.down.right")
            }
            Text(viewModel.localized(.一括操作))
            Image(systemName: "chevron.down")
                .font(.system(size: 9))
        }
        .font(.body)
        .foregroundStyle(enabled ? Color.primary : Color.primary.opacity(0.35))

        return Group {
            if #available(macOS 26, *), viewModel.settings.glassEnabled {
                Button { showingBulkActionMenu = true } label: { label }
                    .buttonStyle(.glass)
                    .disabled(!enabled)
            } else {
                Button { showingBulkActionMenu = true } label: {
                    label
                        .padding(.horizontal, 10)
                        .padding(.vertical, 3)
                }
                .buttonStyle(.borderless)
                .toolbarSpecularRim(isEnabled: enabled)
            }
        }
        .help(.一括操作)
        .popover(isPresented: $showingBulkActionMenu, arrowEdge: .bottom) {
            // ポップオーバー内は親のロケールが伝わらない場合があるため、明示的に設定する。
            VStack(alignment: .leading, spacing: 2) {
                menuSection(.枠)
                menuItem(.urlからタブを一括追加) {
                    showingBulkActionMenu = false
                    viewModel.showingAddTabDialog = true
                }
                menuDivider
                menuSection(.配信枠を一括で開く)
                streamHourMenuItem(hours: 1, title: .時間後までの枠を開く(1), disabled: isBusy || viewModel.isSortingSubtabs)
                streamHourMenuItem(hours: 2, title: .時間後までの枠を開く(2), disabled: isBusy || viewModel.isSortingSubtabs)
                streamHourMenuItem(hours: 4, title: .時間後までの枠を開く(4), disabled: isBusy || viewModel.isSortingSubtabs)
                streamHourMenuItem(hours: 8, title: .時間後までの枠を開く(8), disabled: isBusy || viewModel.isSortingSubtabs)
                streamHourMenuItem(hours: 12, title: .時間後までの枠を開く(12), disabled: isBusy || viewModel.isSortingSubtabs)
                menuDivider
                menuSection(.並び替え)
                sortMenuItem(.配信予定時間の降順で並び替え, ascending: false, disabled: isSortDisabled)
                sortMenuItem(.配信予定時間の昇順で並び替え, ascending: true, disabled: isSortDisabled)
            }
            .padding(8)
            .environment(\.locale, viewModel.locale)
        }
    }

    private var menuDivider: some View {
        Divider().padding(.vertical, 4)
    }

    private func menuSection(_ title: LocalizedStringResource) -> some View {
        Text(viewModel.localized(title))
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.top, 2)
    }

    private func menuItem(_ title: LocalizedStringResource, disabled: Bool = false,
                          action: @escaping () -> Void) -> some View {
        Button(action: action) {
            // 言語設定に合わせて明示的に解決する。幅は固定せず言語ごとの長さに追従させる。
            Text(viewModel.localized(title))
                .fixedSize(horizontal: true, vertical: false)
                .frame(maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(disabled ? Color.primary.opacity(0.35) : Color.primary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }

    private func streamHourMenuItem(hours: Int, title: LocalizedStringResource, disabled: Bool) -> some View {
        menuItem(title, disabled: disabled) {
            showingBulkActionMenu = false
            Task { await viewModel.prepareStreamSelection(withinHours: hours) }
        }
    }

    private func sortMenuItem(_ title: LocalizedStringResource, ascending: Bool, disabled: Bool) -> some View {
        menuItem(title, disabled: disabled) {
            showingBulkActionMenu = false
            Task { await viewModel.sortSubtabsByScheduledStart(ascending: ascending) }
        }
    }

    @ViewBuilder
    private var commonToolbar: some View {
        if #available(macOS 26, *), viewModel.settings.glassEnabled {
            GlassEffectContainer(spacing: 12) {
                commonToolbarButtons(spacing: 8, nativeGlass: true)
            }
        } else {
            commonToolbarButtons(spacing: 4, nativeGlass: false)
        }
    }

    private func commonToolbarButtons(spacing: CGFloat, nativeGlass: Bool) -> some View {
        let hasActive = viewModel.activePane != nil
        let activeMuted = viewModel.activePane?.isMuted ?? false
        let activePinned = viewModel.activePane?.isPinned ?? false
        return HStack(spacing: spacing) {
            iconButton(systemImage: "chevron.left", help: .戻る, disabled: !hasActive, nativeGlass: nativeGlass) {
                viewModel.activePane?.goBack()
            }
            iconButton(systemImage: "chevron.right", help: .進む, disabled: !hasActive, nativeGlass: nativeGlass) {
                viewModel.activePane?.goForward()
            }
            iconButton(systemImage: "arrow.clockwise", help: .再読込, disabled: !hasActive, nativeGlass: nativeGlass) {
                viewModel.activePane?.reload()
            }
            TextField("https://...", text: $addressText)
                .textFieldStyle(.plain)
                .padding(.horizontal, 12)
                .padding(.vertical, nativeGlass ? 7 : 4)
                .modifier(ToolbarAddressGlassModifier(nativeGlass: nativeGlass, isFocused: addressFocused))
                .frame(minWidth: 160, idealWidth: 320, maxWidth: 320)
                .focused($addressFocused)
                .onSubmit {
                    viewModel.submitAddress(addressText)
                    syncAddress(from: viewModel.activePane)
                }
                .accessibilityLabel(.アドレスバー)
            iconButton(systemImage: activeMuted ? "speaker.slash" : "speaker.wave.2",
                       help: activeMuted ? .音声On : .ミュート, disabled: !hasActive, nativeGlass: nativeGlass) {
                viewModel.toggleActiveMuted()
            }
            iconButton(systemImage: "xmark",
                       help: activePinned ? .ピン留め中は閉じられません : .閉じる,
                       disabled: !hasActive || activePinned, nativeGlass: nativeGlass) {
                viewModel.closeActivePane()
            }
        }
    }

    /// タイルサイズの初期化ボタン。一括操作プルダウンや各種タブと同じく本文サイズと前景色で視認性を保つ。
    /// サイズが初期状態のときは無効化し、ホバー時には禁止カーソルを示す。
    private var tileSizeResetButton: some View {
        let isEnabled = !tileSizesAreDefault
        let label = Text(.タイルの縦横サイズを初期化)
            .font(.body)
            .foregroundStyle(isEnabled ? Color.primary : Color.primary.opacity(0.35))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
        return Group {
            if #available(macOS 26, *), viewModel.settings.glassEnabled {
                Button { resetTileSizes() } label: { label }
                    .buttonStyle(.glass)
                    .disabled(tileSizesAreDefault)
            } else {
                Button { resetTileSizes() } label: {
                    label
                        .padding(.horizontal, 10)
                        .padding(.vertical, 3)
                }
                .buttonStyle(.borderless)
                .toolbarSpecularRim(isEnabled: isEnabled)
                .disabled(tileSizesAreDefault)
            }
        }
        .help(.タイルの縦横サイズを初期化)
        .onHover { hovering in
            isTileResetButtonHovering = hovering
            syncTileResetButtonCursor()
        }
        .onChange(of: tileSizesAreDefault) { _, _ in syncTileResetButtonCursor() }
        .onDisappear {
            if tileResetButtonCursorPushed {
                tileResetButtonCursorPushed = false
                NSCursor.pop()
            }
            isTileResetButtonHovering = false
        }
    }

    /// 無効な初期化ボタンにホバーしているときだけ、禁止カーソルを押し込む。
    private func syncTileResetButtonCursor() {
        let shouldPush = isTileResetButtonHovering && tileSizesAreDefault
        if shouldPush && !tileResetButtonCursorPushed {
            tileResetButtonCursorPushed = true
            NSCursor.operationNotAllowed.push()
        } else if !shouldPush && tileResetButtonCursorPushed {
            tileResetButtonCursorPushed = false
            NSCursor.pop()
        }
    }

    /// サブタブ行の右端に置くタブの列数スライダー。
    private var subtabColumnSlider: some View {
        HStack(spacing: 4) {
            tileSizeResetButton
            Image(systemName: "square.grid.3x3")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Slider(value: Binding(
                get: { Double(viewModel.subtabColumns) },
                set: { viewModel.subtabColumns = Int($0.rounded()) }
            ), in: Double(subtabColumnRange.lowerBound)...Double(subtabColumnRange.upperBound), step: 1)
            .frame(width: 140)
            .controlSize(.small)
            Text(.列(viewModel.subtabColumns))
                .font(.caption.monospacedDigit())
                .frame(width: 32, alignment: .trailing)
                .foregroundStyle(.secondary)
        }
        .help(.タブの列数)
    }

    @ViewBuilder
    private func iconButton(systemImage: String, help: LocalizedStringResource, disabled: Bool = false,
                            nativeGlass: Bool = false, action: @escaping () -> Void) -> some View {
        if #available(macOS 26, *), nativeGlass {
            Button(action: action) {
                Image(systemName: systemImage)
                    .font(.system(size: 13, weight: .medium))
            }
            .buttonStyle(.glass)
            .disabled(disabled)
            .help(help)
        } else {
            Button(action: action) {
                Image(systemName: systemImage)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(disabled ? Color.primary.opacity(0.35) : Color.primary)
                    .frame(width: 28, height: 24)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .toolbarSpecularRim(isEnabled: !disabled)
            .disabled(disabled)
            .help(help)
        }
    }

    // MARK: - 更新ピル

    /// 更新ピルの配色。Rexの更新UI（濃色ベースに状態色の文字・アイコン・ボタンを置く）に合わせる。
    private struct PillStyle {
        var background: Color
        var border: Color
        var foreground: Color
        var buttonBackground: Color
        var buttonForeground: Color

        static let neutral = PillStyle(
            background: Color(red: 0.106, green: 0.110, blue: 0.122),
            border: Color(red: 0.204, green: 0.212, blue: 0.239),
            foreground: .white,
            buttonBackground: Color(red: 0.204, green: 0.212, blue: 0.239),
            buttonForeground: .white)
        static let blue = PillStyle(
            background: Color(red: 0.133, green: 0.176, blue: 0.227),
            border: Color(red: 0.180, green: 0.290, blue: 0.431),
            foreground: Color(red: 0.369, green: 0.659, blue: 1.0),
            buttonBackground: Color(red: 0.149, green: 0.227, blue: 0.337),
            buttonForeground: Color(red: 0.369, green: 0.659, blue: 1.0))
        static let green = PillStyle(
            background: Color(red: 0.176, green: 0.239, blue: 0.192),
            border: Color(red: 0.239, green: 0.376, blue: 0.271),
            foreground: Color(red: 0.447, green: 0.839, blue: 0.518),
            buttonBackground: Color(red: 0.447, green: 0.839, blue: 0.518),
            buttonForeground: Color(red: 0.047, green: 0.078, blue: 0.055))
        static let red = PillStyle(
            background: Color(red: 0.200, green: 0.133, blue: 0.149),
            border: Color(red: 0.369, green: 0.169, blue: 0.188),
            foreground: Color(red: 1.0, green: 0.439, blue: 0.439),
            buttonBackground: Color(red: 0.369, green: 0.169, blue: 0.188),
            buttonForeground: Color(red: 1.0, green: 0.604, blue: 0.604))
    }

    @ViewBuilder
    private var updatePill: some View {
        let controller = viewModel.updateController
        if controller.isNotificationVisible {
            switch controller.state {
            case .checking:
                pill(style: .neutral) {
                    ProgressView().controlSize(.small).tint(.white)
                    pillText(.アップデートを確認中, style: .neutral)
                }
            case let .installing(phase):
                pill(style: .blue) {
                    downloadingIcon(percent: phase.percent, style: .blue)
                    if phase.percent != nil {
                        pillText(.アップデートをダウンロード中, style: .blue)
                        Text("\(Int(phase.percent ?? 0))%")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(PillStyle.blue.foreground)
                            .frame(minWidth: 36, alignment: .trailing)
                    } else {
                        pillTextVerbatim(phase.statusLabel(locale: viewModel.locale), style: .blue)
                    }
                }
            case .failed:
                pill(style: .red) {
                    pillIcon(systemImage: "exclamationmark", disc: Color(red: 1.0, green: 0.353, blue: 0.353), glyph: .white)
                    pillText(.インストールに失敗, style: .red)
                    pillActionButton(title: .再実行, style: .red) { viewModel.retryUpdate() }
                }
            case .available:
                pill(style: .blue) {
                    pillIcon(systemImage: "arrow.down", disc: Color(red: 0.216, green: 0.529, blue: 0.996), glyph: .white)
                    pillText(.アプリの更新が有ります, style: .blue)
                    pillActionButton(title: .ダウンロード, style: .blue) { controller.installAvailableUpdate() }
                }
                .overlay(FlowingLightBorder(shape: Capsule()))
            case .installed:
                pill(style: .green) {
                    pillIcon(systemImage: "checkmark", disc: PillStyle.green.foreground, glyph: Color(red: 0.047, green: 0.078, blue: 0.055))
                    pillText(.アップデートが完了しました, style: .green)
                    pillActionButton(title: .今すぐ再起動, style: .green) { controller.relaunch() }
                        .disabled(controller.isRelaunching)
                }
            case .upToDate:
                if controller.noUpdateVisible {
                    pill(style: .neutral) {
                        pillIcon(systemImage: "checkmark", disc: .white, glyph: Color(red: 0.09, green: 0.09, blue: 0.10))
                        pillText(.アプリは最新です, style: .neutral)
                    }
                }
            case .idle, .checkFailed:
                EmptyView()
            }
        }
    }

    private func pillText(_ text: LocalizedStringResource, style: PillStyle) -> some View {
        Text(text)
            .font(.callout.weight(.semibold))
            .foregroundStyle(style.foreground)
    }

    private func pillTextVerbatim(_ text: String, style: PillStyle) -> some View {
        Text(verbatim: text)
            .font(.callout.weight(.semibold))
            .foregroundStyle(style.foreground)
    }

    /// 円形ディスク＋グリフのアイコン（Rexの塗りアイコン）。
    private func pillIcon(systemImage: String, disc: Color, glyph: Color) -> some View {
        ZStack {
            Circle().fill(disc).frame(width: 18, height: 18)
            Image(systemName: systemImage)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(glyph)
        }
    }

    /// ダウンロード進捗のリング。率が未知のときはスピナー。
    @ViewBuilder
    private func downloadingIcon(percent: Double?, style: PillStyle) -> some View {
        if let percent {
            ZStack {
                Circle().stroke(style.foreground.opacity(0.25), lineWidth: 2.5)
                Circle()
                    .trim(from: 0, to: min(max(percent / 100, 0), 1))
                    .stroke(style.foreground, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 17, height: 17)
        } else {
            ProgressView().controlSize(.small).tint(style.foreground)
        }
    }

    private func pillActionButton(title: LocalizedStringResource, style: PillStyle, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.callout.weight(.semibold))
                .foregroundStyle(style.buttonForeground)
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .background(style.buttonBackground)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func pill<Content: View>(style: PillStyle, @ViewBuilder content: () -> Content) -> some View {
        let controller = viewModel.updateController
        return HStack(spacing: 8) {
            content()
            if !controller.isBusy {
                Button {
                    controller.dismissNotification()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(style.foreground.opacity(0.75))
                        .frame(width: 18, height: 18)
                        .background(Circle().fill(style.foreground.opacity(0.10)))
                        .overlay(Circle().stroke(style.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .padding(.vertical, 5)
        .background(style.background)
        .overlay(Capsule().stroke(style.border, lineWidth: 1))
        .clipShape(Capsule())
    }

    // MARK: - メイン領域

    /// メイン領域内のペイン配置。表示しないペインもビューを残したままWebView側で隠す。
    private struct PanePlacement {
        let frame: CGRect
        let isVisible: Bool
        let isActive: Bool
    }

    /// サブタブカードの角丸。全画面表示と全面表示では角丸なし。
    private func subtabCardCornerRadius(frame: CGRect, fullSize: CGSize, isFullscreen: Bool) -> CGFloat {
        (frame.size == fullSize || isFullscreen) ? 0 : 12
    }

    /// タイル配置の幾何情報。ペインのフレームとリサイズハンドルで共有する。
    private struct TileGeometry {
        let layout: [[GridCell]]
        let gap: CGFloat
        let contentWidth: CGFloat
        let contentHeight: CGFloat
        let columnAvailable: CGFloat
        let columnWidths: [CGFloat]
        /// 列ごとのセル高さとセル上端位置（行の高さは列ごとに独立）。
        let columnCellHeights: [[CGFloat]]
        let columnXs: [CGFloat]
        let columnCellYs: [[CGFloat]]
    }

    /// カード間の間隔と外周のマージン。
    private let tileGap: CGFloat = 10
    /// ドラッグで縮められるタイルの最小幅・最小高さ。
    private let tileMinimumColumnWidth: CGFloat = 100
    private let tileMinimumRowHeight: CGFloat = 70
    /// 境界ハンドルの厚み。間隔(10pt)を少し広げて掴みやすくする。
    private let tileResizeHandleThickness: CGFloat = 12

    private func tileGeometry(in size: CGSize) -> TileGeometry? {
        let subPaneCount = viewModel.subtabs.compactMap { viewModel.pane(id: $0) }.count
        let layout = gridLayout(count: subPaneCount, columns: viewModel.subtabColumns)
        guard !layout.isEmpty else { return nil }
        let gap = tileGap
        let columnCount = layout.count
        let contentWidth = max(size.width - gap * 2, 0)
        let contentHeight = max(size.height - gap * 2, 0)
        let columnAvailable = max(contentWidth - gap * CGFloat(columnCount - 1), 0)
        let columnWeights = normalizedGridWeights(tileColumnWeights, count: columnCount)
        let columnWidths = gridTrackSizes(available: Double(contentWidth), gap: Double(gap), weights: columnWeights)
            .map { CGFloat($0) }
        // 高さは列ごとに独立させる。統合されたセル（rowSpan）は1つのセルとして扱い、その内部には境界を作らない。
        let columnCellHeights: [[CGFloat]] = layout.enumerated().map { columnIndex, column in
            let weights = normalizedGridWeights(
                tileRowWeightsPerColumn.indices.contains(columnIndex) ? tileRowWeightsPerColumn[columnIndex] : [],
                count: column.count)
            return gridTrackSizes(available: Double(contentHeight), gap: Double(gap), weights: weights)
                .map { CGFloat($0) }
        }
        var columnXs: [CGFloat] = []
        var x = gap
        for width in columnWidths {
            columnXs.append(x)
            x += width + gap
        }
        let columnCellYs: [[CGFloat]] = columnCellHeights.map { heights in
            var ys: [CGFloat] = []
            var y = gap
            for height in heights {
                ys.append(y)
                y += height + gap
            }
            return ys
        }
        return TileGeometry(
            layout: layout, gap: gap, contentWidth: contentWidth, contentHeight: contentHeight,
            columnAvailable: columnAvailable,
            columnWidths: columnWidths, columnCellHeights: columnCellHeights,
            columnXs: columnXs, columnCellYs: columnCellYs)
    }

    private func panePlacements(in size: CGSize) -> [PaneId: PanePlacement] {
        let fullFrame = CGRect(origin: .zero, size: size)
        // 非表示中も各ペインの本来のフレームを保つ。全画面フレームで隠すと、
        // 再表示の瞬間に全画面で一瞬描画されて元のタイルへ戻るため。
        var naturalFrames: [PaneId: CGRect] = [:]
        for pane in viewModel.panes where pane.isPinned {
            naturalFrames[pane.id] = fullFrame
        }
        let subPanes = viewModel.subtabs.compactMap { viewModel.pane(id: $0) }
        if let geometry = tileGeometry(in: size) {
            for (columnIndex, column) in geometry.layout.enumerated() {
                for (cellIndex, cell) in column.enumerated() where subPanes.indices.contains(cell.tabIndex) {
                    guard geometry.columnCellYs.indices.contains(columnIndex),
                          geometry.columnCellYs[columnIndex].indices.contains(cellIndex),
                          geometry.columnCellHeights[columnIndex].indices.contains(cellIndex) else { continue }
                    let pane = subPanes[cell.tabIndex]
                    naturalFrames[pane.id] = CGRect(
                        x: geometry.columnXs[columnIndex],
                        y: geometry.columnCellYs[columnIndex][cellIndex],
                        width: geometry.columnWidths[columnIndex],
                        height: geometry.columnCellHeights[columnIndex][cellIndex]
                    )
                }
            }
        }
        var placements: [PaneId: PanePlacement] = [:]
        for pane in viewModel.panes {
            placements[pane.id] = PanePlacement(
                frame: naturalFrames[pane.id] ?? fullFrame, isVisible: false, isActive: false)
        }
        if viewModel.showsTiles {
            for id in viewModel.subtabs {
                guard let current = placements[id] else { continue }
                placements[id] = PanePlacement(
                    frame: current.frame, isVisible: true, isActive: id == viewModel.activePaneID)
            }
        } else if let active = viewModel.activePane, let current = placements[active.id] {
            placements[active.id] = PanePlacement(frame: current.frame, isVisible: true, isActive: true)
        }
        return placements
    }

    /// 列の境界と行の境界に置くリサイズハンドル。
    @ViewBuilder
    private func tileResizeHandles(geometry: TileGeometry) -> some View {
        ForEach(0..<max(geometry.columnWidths.count - 1, 0), id: \.self) { index in
            let boundaryX = geometry.columnXs[index] + geometry.columnWidths[index] + geometry.gap / 2
            TileResizeHandleView(
                isVertical: true,
                isActive: activeTileResizeBoundary == TileResizeBoundary(axis: .column, index: index),
                boundaryPosition: boundaryX,
                onDragChanged: { translation in
                    updateTileColumnWeights(
                        boundary: index, translationX: translation.width,
                        available: geometry.columnAvailable, columnCount: geometry.columnWidths.count)
                },
                onDragEnded: { endTileColumnDrag() }
            )
            .frame(width: tileResizeHandleThickness, height: geometry.contentHeight)
            .position(x: boundaryX, y: geometry.gap + geometry.contentHeight / 2)
        }
        // 行の境界は列ごとに独立させる。1行全体ではなく対象列のセル間だけを掴む。
        ForEach(Array(geometry.layout.enumerated()), id: \.offset) { columnIndex, column in
            let heights = geometry.columnCellHeights.indices.contains(columnIndex) ? geometry.columnCellHeights[columnIndex] : []
            let ys = geometry.columnCellYs.indices.contains(columnIndex) ? geometry.columnCellYs[columnIndex] : []
            let available = max(geometry.contentHeight - geometry.gap * CGFloat(max(column.count - 1, 0)), 0)
            ForEach(0..<max(heights.count - 1, 0), id: \.self) { index in
                let boundaryY = ys[index] + heights[index] + geometry.gap / 2
                TileResizeHandleView(
                    isVertical: false,
                    isActive: activeTileResizeBoundary == TileResizeBoundary(axis: .row, index: index, column: columnIndex),
                    boundaryPosition: boundaryY,
                    onDragChanged: { translation in
                        updateTileRowWeights(
                            column: columnIndex, boundary: index, translationY: translation.height,
                            available: available, cellCount: column.count)
                    },
                    onDragEnded: { endTileRowDrag(column: columnIndex) }
                )
                .frame(width: geometry.columnWidths[columnIndex], height: tileResizeHandleThickness)
                .position(x: geometry.columnXs[columnIndex] + geometry.columnWidths[columnIndex] / 2, y: boundaryY)
            }
        }
    }

    /// 列幅・行高がすべて均等かどうか。
    private var tileSizesAreDefault: Bool {
        func isEqualWeights(_ weights: [Double], count: Int) -> Bool {
            if count <= 1 { return true }
            let equal = 1.0 / Double(count)
            return normalizedGridWeights(weights, count: count).allSatisfy { abs($0 - equal) < 1e-9 }
        }
        let layout = gridLayout(count: viewModel.subtabs.count, columns: viewModel.subtabColumns)
        let columnsAreDefault = isEqualWeights(tileColumnWeights, count: layout.count)
        let rowsAreDefault = layout.enumerated().allSatisfy { columnIndex, column in
            isEqualWeights(
                tileRowWeightsPerColumn.indices.contains(columnIndex) ? tileRowWeightsPerColumn[columnIndex] : [],
                count: column.count)
        }
        return columnsAreDefault && rowsAreDefault
    }

    /// 列ごとの現在の行重み。範囲外や不足時は均等として扱う。
    private func tileRowWeightsColumn(_ column: Int, cellCount: Int) -> [Double] {
        normalizedGridWeights(
            tileRowWeightsPerColumn.indices.contains(column) ? tileRowWeightsPerColumn[column] : [],
            count: cellCount)
    }

    private func resetTileSizes() {
        tileColumnWeights = []
        tileRowWeightsPerColumn = []
        tileColumnDragStartWeights = nil
        tileRowDragStartWeights = nil
        tileRowDragColumn = nil
        activeTileResizeBoundary = nil
    }

    private func updateTileColumnWeights(boundary: Int, translationX: CGFloat, available: CGFloat, columnCount: Int) {
        guard available > 0, columnCount >= 2 else { return }
        if tileColumnDragStartWeights?.count != columnCount {
            tileColumnDragStartWeights = normalizedGridWeights(tileColumnWeights, count: columnCount)
        }
        guard let startWeights = tileColumnDragStartWeights else { return }
        tileColumnWeights = adjustedGridWeights(
            startWeights, boundary: boundary,
            deltaFraction: Double(translationX / available),
            minimumFraction: Double(tileMinimumColumnWidth / available))
        activeTileResizeBoundary = TileResizeBoundary(axis: .column, index: boundary)
    }

    private func endTileColumnDrag() {
        let changed = tileWeightsChanged(tileColumnWeights, from: tileColumnDragStartWeights)
        tileColumnDragStartWeights = nil
        if activeTileResizeBoundary?.axis == .column { activeTileResizeBoundary = nil }
        // 境界を動かしてタブの幅が変わったときだけ画質を再判断する。
        if changed { viewModel.applyAutoQualityToAllPanes() }
    }

    /// ドラッグ開始時の重みから現在の重みが変わったかどうか。
    private func tileWeightsChanged(_ weights: [Double], from startWeights: [Double]?) -> Bool {
        guard let startWeights, weights.count == startWeights.count else { return false }
        return zip(weights, startWeights).contains { abs($0 - $1) > 1e-9 }
    }

    private func updateTileRowWeights(column: Int, boundary: Int, translationY: CGFloat, available: CGFloat, cellCount: Int) {
        guard available > 0, cellCount >= 2 else { return }
        if tileRowDragColumn != column || tileRowDragStartWeights?.count != cellCount {
            tileRowDragStartWeights = tileRowWeightsColumn(column, cellCount: cellCount)
            tileRowDragColumn = column
        }
        guard let startWeights = tileRowDragStartWeights else { return }
        while tileRowWeightsPerColumn.count <= column {
            tileRowWeightsPerColumn.append([])
        }
        tileRowWeightsPerColumn[column] = adjustedGridWeights(
            startWeights, boundary: boundary,
            deltaFraction: Double(translationY / available),
            minimumFraction: Double(tileMinimumRowHeight / available))
        activeTileResizeBoundary = TileResizeBoundary(axis: .row, index: boundary, column: column)
    }

    private func endTileRowDrag(column: Int) {
        let current = tileRowWeightsPerColumn.indices.contains(column) ? tileRowWeightsPerColumn[column] : []
        let changed = tileRowDragColumn == column && tileWeightsChanged(current, from: tileRowDragStartWeights)
        tileRowDragStartWeights = nil
        tileRowDragColumn = nil
        if activeTileResizeBoundary?.axis == .row { activeTileResizeBoundary = nil }
        // 対象列の境界を動かしてタブの高さが変わったときだけ画質を再判断する。
        if changed { viewModel.applyAutoQualityToAllPanes() }
    }

    @ViewBuilder
    private var mainArea: some View {
        if viewModel.panes.isEmpty {
            ZStack {
                ConfigurableGlassBackground(
                    settings: viewModel.settings,
                    shape: Rectangle(),
                    themeColorHex: viewModel.settings.glassFollowsThemeColor
                        ? viewModel.activePane?.themeColorHex : nil
                )
                addTabButton
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            GeometryReader { geometry in
                let placements = panePlacements(in: geometry.size)
                ZStack(alignment: .topLeading) {
                    // タイル間の10ptの隙間や外周マージンが透明な素通しになるのを防ぎ、
                    // タブバーと同じ設定の Liquid Glass で背面を屈折させる。
                    ConfigurableGlassBackground(
                        settings: viewModel.settings,
                        shape: Rectangle(),
                        themeColorHex: viewModel.settings.glassFollowsThemeColor
                            ? viewModel.activePane?.themeColorHex : nil
                    )
                    // 全ペインを同じ階層に置き、WebView のモディファイアは状態によって変えない。
                    // 表示状態・位置・ヒット判定は WebView 側で NSView に対して適用する。
                    // 状態でモディファイアを変えると NSView が付け外しされ、ページが再描画される。
                    // カードの影は WebView より背面に置く。
                    ForEach(viewModel.panes) { pane in
                        let placement = placements[pane.id]
                            ?? PanePlacement(frame: CGRect(origin: .zero, size: geometry.size), isVisible: false, isActive: false)
                        let cornerRadius = subtabCardCornerRadius(frame: placement.frame, fullSize: geometry.size, isFullscreen: pane.isInFullscreen)
                        if placement.isVisible && cornerRadius > 0 {
                            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                .fill(Color(nsColor: .controlBackgroundColor))
                                .frame(width: placement.frame.width, height: placement.frame.height)
                                .shadow(color: Color.black.opacity(placement.isActive ? 0.32 : 0.2),
                                        radius: placement.isActive ? 9 : 6, x: 0, y: placement.isActive ? 4 : 3)
                                .position(x: placement.frame.midX, y: placement.frame.midY)
                                .allowsHitTesting(false)
                        }
                    }
                    ForEach(viewModel.panes) { pane in
                        let placement = placements[pane.id]
                            ?? PanePlacement(frame: CGRect(origin: .zero, size: geometry.size), isVisible: false, isActive: false)
                        CefPaneView(pane: pane, placement: BrowserPanePlacement(
                            frame: placement.frame, isVisible: placement.isVisible, isActive: placement.isActive,
                            cornerRadius: subtabCardCornerRadius(frame: placement.frame, fullSize: geometry.size, isFullscreen: pane.isInFullscreen)))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    // 枠線と検索バーは WebView とは別の階層に置く。
                    ForEach(viewModel.panes) { pane in
                        let placement = placements[pane.id]
                            ?? PanePlacement(frame: CGRect(origin: .zero, size: geometry.size), isVisible: false, isActive: false)
                        let cornerRadius = subtabCardCornerRadius(frame: placement.frame, fullSize: geometry.size, isFullscreen: pane.isInFullscreen)
                        if placement.isVisible {
                            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                .stroke(placement.isActive ? Color.accentColor : Color(nsColor: .separatorColor),
                                        lineWidth: placement.isActive ? 2 : 1)
                                .frame(width: placement.frame.width, height: placement.frame.height)
                                .position(x: placement.frame.midX, y: placement.frame.midY)
                                .allowsHitTesting(false)
                            // 上部ハイライトと下部シェードで縁に立体感を持たせる。
                            if cornerRadius > 0 {
                                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                    .strokeBorder(LinearGradient(
                                        stops: [
                                            Gradient.Stop(color: Color.white.opacity(0.35), location: 0),
                                            Gradient.Stop(color: Color.white.opacity(0.08), location: 0.18),
                                            Gradient.Stop(color: Color.clear, location: 0.3),
                                            Gradient.Stop(color: Color.black.opacity(0.1), location: 1),
                                        ],
                                        startPoint: .top, endPoint: .bottom), lineWidth: 1)
                                    .frame(width: placement.frame.width, height: placement.frame.height)
                                    .position(x: placement.frame.midX, y: placement.frame.midY)
                                    .allowsHitTesting(false)
                            }
                        }
                        if placement.isActive, pane.isFindBarVisible {
                            FindBar(pane: pane)
                                .padding(.top, 8)
                                .padding(.trailing, 8)
                                .frame(width: placement.frame.width, height: placement.frame.height, alignment: .topTrailing)
                                .position(x: placement.frame.midX, y: placement.frame.midY)
                        }
                    }
                    // タイル間の境界をドラッグして列幅・行高を変更するためのハンドル。
                    if viewModel.showsTiles, let tileGeometry = tileGeometry(in: geometry.size) {
                        tileResizeHandles(geometry: tileGeometry)
                    }
                }
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
                .coordinateSpace(name: "tileResize")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// 自動評価の次回時刻を2段で小さく並べる常時表示。実行中は2行目を「実行中」にして流光で囲む。
struct AutomationStatusStripView: View {
    @ObservedObject var viewModel: AppViewModel

    private struct StatusItem: Identifiable {
        let id: Int
        let title: String
        let nextDate: Date?
        let isRunning: Bool
    }

    private var items: [StatusItem] {
        [
            StatusItem(id: 2, title: viewModel.localized(.自動評価),
                       nextDate: viewModel.nextAutoRatingAt, isRunning: viewModel.isAutoRatingRunning)
        ]
    }

    var body: some View {
        HStack(spacing: 4) {
            ForEach(items) { item in
                cell(item)
            }
        }
    }

    private func cell(_ item: StatusItem) -> some View {
        let cellShape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        return VStack(spacing: 1) {
            Text(item.title)
                .font(.system(size: 10))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            if item.isRunning {
                Text(viewModel.localized(.実行中))
                    .font(.system(size: 10, weight: .semibold))
            } else if let nextDate = item.nextDate {
                Text(nextDate, style: .time)
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.secondary)
            } else {
                Text(verbatim: "—")
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 4)
        .frame(width: 104, height: 30)
        .background(cellShape.fill(Color.primary.opacity(item.isRunning ? 0.08 : 0.04)))
        .overlay {
            // ForEach の固有IDとセル内の .id の二重の識別により、兄弟セルと状態を共有せず個別に描画する。
            // 実行中のみ挿入することで、非実行時の無限アニメーションによる描画負荷も抑える。
            if item.isRunning {
                FlowingLightBorder(shape: cellShape, lineWidth: 2, period: 4)
                    .id(item.id)
            }
        }
        .help(item.title)
    }
}

/// WebView 上のページ内検索バー。
private struct FindBar: View {
    @ObservedObject var pane: TabPane
    @FocusState private var fieldFocused: Bool

    var body: some View {
        HStack(spacing: 6) {
            TextField("", text: Binding(
                get: { pane.findQuery },
                set: { pane.setFindQuery($0) }
            ), prompt: Text(.ページ内を検索))
            .accessibilityLabel(Text(.ページ内を検索))
            .textFieldStyle(.roundedBorder)
            .frame(width: 180)
            .focused($fieldFocused)
            .onSubmit {
                let backwards = NSEvent.modifierFlags.contains(.shift)
                pane.findNext(backwards: backwards)
            }
            .onExitCommand {
                pane.closeFindBar()
            }

            Group {
                if pane.findQuery.isEmpty {
                    Text(verbatim: "")
                } else if pane.findMatchCount == 0 {
                    Text(.一致なし)
                } else {
                    // 件数は翻訳対象外のため、そのまま表示する。
                    Text(verbatim: "\(pane.findCurrentMatch)/\(pane.findMatchCount)")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(minWidth: 44, alignment: .leading)

            Button {
                pane.findNext(backwards: true)
            } label: {
                Image(systemName: "chevron.up")
            }
            .buttonStyle(.borderless)
            .help(.前の一致)
            .disabled(pane.findMatchCount == 0)

            Button {
                pane.findNext(backwards: false)
            } label: {
                Image(systemName: "chevron.down")
            }
            .buttonStyle(.borderless)
            .help(.次の一致)
            .disabled(pane.findMatchCount == 0)

            Button {
                pane.closeFindBar()
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .help(.検索を閉じる)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        // WebView上に浮くオーバーレイのため Liquid Glass を適用する（旧OSでは Material）。
        .liquidGlassBackground(in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor), lineWidth: 1))
        .onAppear {
            fieldFocused = true
        }
        .onChange(of: pane.findBarFocusToken) {
            fieldFocused = true
        }
        .onChange(of: fieldFocused) {
            pane.isFindFieldFocused = fieldFocused
        }
    }
}
