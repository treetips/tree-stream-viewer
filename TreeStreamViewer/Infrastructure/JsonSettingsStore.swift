// JSONファイルによる設定の保管実装。

import Foundation

/// 設定JSONのパスを持つ保管実装。
nonisolated public final class JsonSettingsStore: SettingsStore {
    public let path: URL

    public init(path: URL) {
        self.path = path
    }

    /// 既定の保存先（~/.config/tree-stream-viewer/settings.json）。
    public convenience init() {
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        self.init(path: home.appendingPathComponent(".config/tree-stream-viewer/settings.json"))
    }

    /// 読み込んだ設定を正規化する。無効なURLは落とし、範囲外の選択は既定へ戻す。
    public static func sanitize(_ settings: AppSettings) -> AppSettings {
        var pinned: [String] = []
        for raw in settings.pinnedURLs {
            if case let .success(normalized) = normalizeUserURL(raw), !pinned.contains(normalized) {
                pinned.append(normalized)
            }
        }
        return AppSettings(
            pinnedURLs: pinned,
            appearanceIndex: clampIndex(settings.appearanceIndex, defaultValue: 0),
            fontSizeIndex: clampIndex(settings.fontSizeIndex, defaultValue: 1),
            languageIndex: clampIndex(settings.languageIndex, defaultValue: 1),
            windowBorderEnabled: settings.windowBorderEnabled,
            hoverPreviewEnabled: settings.hoverPreviewEnabled,
            hoverPreviewAudioEnabled: settings.hoverPreviewAudioEnabled,
            subtabColumns: clampedSubtabColumns(settings.subtabColumns),
            glassEnabled: settings.glassEnabled,
            glassStyleIndex: (0...3).contains(settings.glassStyleIndex) ? settings.glassStyleIndex : 1,
            glassTintOpacity: clampedTintOpacity(settings.glassTintOpacity),
            glassUseSeparateDarkTint: settings.glassUseSeparateDarkTint,
            glassLightTintOpacity: clampedTintOpacity(settings.glassLightTintOpacity),
            glassFollowsThemeColor: settings.glassFollowsThemeColor,
            windowGeometry: sanitizeGeometry(settings.windowGeometry),
            autoOpenScheduledEnabled: settings.autoOpenScheduledEnabled,
            autoOpenScheduledIntervalMinutes: normalizedAutoMonitorInterval(settings.autoOpenScheduledIntervalMinutes),
            autoCloseEndedEnabled: settings.autoCloseEndedEnabled,
            autoCloseEndedIntervalMinutes: normalizedAutoMonitorInterval(settings.autoCloseEndedIntervalMinutes),
            autoRatingEnabled: settings.autoRatingEnabled,
            autoRatingIntervalMinutes: normalizedAutoMonitorInterval(settings.autoRatingIntervalMinutes),
            autoRatingChoiceIndex: (0...1).contains(settings.autoRatingChoiceIndex) ? settings.autoRatingChoiceIndex : 0
        )
    }

    /// ガラスのティント不透明度を 0.0〜0.6 に収める。
    private static func clampedTintOpacity(_ value: Double) -> Double {
        guard value.isFinite else { return 0.30 }
        return min(max(value, 0.0), 0.6)
    }

    /// 有限な数値と最低サイズを満たすウィンドウ寸法だけを採用する。
    private static func sanitizeGeometry(_ geometry: WindowGeometry?) -> WindowGeometry? {
        guard let geometry,
              geometry.x.isFinite, geometry.y.isFinite,
              geometry.width.isFinite, geometry.height.isFinite,
              geometry.width >= 1000, geometry.height >= 700 else { return nil }
        return geometry
    }

    private static func clampIndex(_ index: Int, defaultValue: Int) -> Int {
        (0...2).contains(index) ? index : defaultValue
    }

    public func load() -> AppSettings {
        guard let data = try? Data(contentsOf: path) else { return AppSettings() }
        let decoder = JSONDecoder()
        guard let decoded = try? decoder.decode(AppSettings.self, from: data) else {
            NSLog("[settings] 読み取れませんでした: %@", path.path)
            return AppSettings()
        }
        return Self.sanitize(decoded)
    }

    public func save(_ settings: AppSettings) {
        let sanitized = Self.sanitize(settings)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(sanitized) else { return }
        do {
            try FileManager.default.createDirectory(
                at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            var out = data
            out.append(0x0A)
            try out.write(to: path, options: .atomic)
        } catch {
            NSLog("[settings] 保存できませんでした: %@", error.localizedDescription)
        }
    }
}