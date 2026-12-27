// 起動時に復元する設定の純粋ロジック。

import Foundation

/// 表示言語の選択。インデックスは設定ファイルの保存値と対応する。
nonisolated public enum AppLanguage: Equatable {
    case automatic
    case japanese
    case english

    public init(index: Int) {
        switch index {
        case 2: self = .english
        case 1: self = .japanese
        default: self = .automatic
        }
    }

    public var index: Int {
        switch self {
        case .automatic: return 0
        case .japanese: return 1
        case .english: return 2
        }
    }

    /// 明示指定時のロケール識別子。自動の場合は nil（OSの設定に従う）。
    public var localeIdentifier: String? {
        switch self {
        case .automatic: return nil
        case .japanese: return "ja_JP"
        case .english: return "en_US"
        }
    }

    /// 自動の場合にOSの優先言語から解決した言語。
    public var resolved: AppLanguage {
        switch self {
        case .automatic:
            let preferred = Locale.preferredLanguages.first?.lowercased() ?? ""
            return preferred.hasPrefix("en") ? .english : .japanese
        default: return self
        }
    }
}
/// 起動時に復元するウィンドウの位置と大きさ。座標は AppKit のグローバル座標（左下原点）。
nonisolated public struct WindowGeometry: Codable, Equatable, Sendable {
    /// 表示していたディスプレイの CGDirectDisplayID。
    public var displayID: UInt32?
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(displayID: UInt32?, x: Double, y: Double, width: Double, height: Double) {
        self.displayID = displayID
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// 保存する設定値。ピン留めURLを保持し、外観・文字・言語の選択範囲は 0〜2 を前提とする。
nonisolated public struct AppSettings: Codable, Equatable {
    public var pinnedURLs: [String]
    public var appearanceIndex: Int
    public var fontSizeIndex: Int
    public var languageIndex: Int
    /// ウィンドウの境界線を表示するか。
    public var windowBorderEnabled: Bool
    /// ホバー時の動画プレビューの再生可否。
    public var hoverPreviewEnabled: Bool
    /// ホバー時の動画プレビューで音声を再生するか。
    public var hoverPreviewAudioEnabled: Bool
    /// サブタブが横に何個並んだら改行するか。
    public var subtabColumns: Int
    /// Liquid Glass を有効にするか。無効時は macOS 26 未満と同じ Material に落とす。
    public var glassEnabled: Bool
    /// ガラスの厚み（0: thin, 1: regular, 2: thick, 3: clear）。屈折の強さに対応する。
    public var glassStyleIndex: Int
    /// ダークモード時のティント不透明度（0.0〜0.6）。
    public var glassTintOpacity: Double
    /// ライト／ダークでティント不透明度を分けるか。
    public var glassUseSeparateDarkTint: Bool
    /// ライトモード時のティント不透明度（0.0〜0.6）。
    public var glassLightTintOpacity: Double
    /// ページの theme-color をガラスのティントへ反映するか。
    public var glassFollowsThemeColor: Bool
    /// 前回終了時のウィンドウ位置・サイズとディスプレイ。
    public var windowGeometry: WindowGeometry?
    /// 配信予定枠を自動で開くか。
    public var autoOpenScheduledEnabled: Bool
    /// 配信予定枠の監視間隔（分）。
    public var autoOpenScheduledIntervalMinutes: Int
    /// 配信終了枠を自動で閉じるか。
    public var autoCloseEndedEnabled: Bool
    /// 配信終了枠の監視間隔（分）。
    public var autoCloseEndedIntervalMinutes: Int
    /// 自動で👍または👎を押すか。
    public var autoRatingEnabled: Bool
    /// 自動評価の監視間隔（分）。
    public var autoRatingIntervalMinutes: Int
    /// 自動評価で押すボタン（0: 👍, 1: 👎）。
    public var autoRatingChoiceIndex: Int

    public init(pinnedURLs: [String] = [], appearanceIndex: Int = 0, fontSizeIndex: Int = 1, languageIndex: Int = 1,
                windowBorderEnabled: Bool = true,
                hoverPreviewEnabled: Bool = true, hoverPreviewAudioEnabled: Bool = false,
                subtabColumns: Int = defaultSubtabColumns,
                glassEnabled: Bool = true,
                glassStyleIndex: Int = 1,
                glassTintOpacity: Double = 0.30,
                glassUseSeparateDarkTint: Bool = false,
                glassLightTintOpacity: Double = 0.15,
                glassFollowsThemeColor: Bool = false,
                windowGeometry: WindowGeometry? = nil,
                autoOpenScheduledEnabled: Bool = false,
                autoOpenScheduledIntervalMinutes: Int = defaultAutoMonitorIntervalMinutes,
                autoCloseEndedEnabled: Bool = false,
                autoCloseEndedIntervalMinutes: Int = defaultAutoMonitorIntervalMinutes,
                autoRatingEnabled: Bool = false,
                autoRatingIntervalMinutes: Int = defaultAutoMonitorIntervalMinutes,
                autoRatingChoiceIndex: Int = 0) {
        self.pinnedURLs = pinnedURLs
        self.appearanceIndex = appearanceIndex
        self.fontSizeIndex = fontSizeIndex
        self.languageIndex = languageIndex
        self.windowBorderEnabled = windowBorderEnabled
        self.hoverPreviewEnabled = hoverPreviewEnabled
        self.hoverPreviewAudioEnabled = hoverPreviewAudioEnabled
        self.subtabColumns = subtabColumns
        self.glassEnabled = glassEnabled
        self.glassStyleIndex = glassStyleIndex
        self.glassTintOpacity = glassTintOpacity
        self.glassUseSeparateDarkTint = glassUseSeparateDarkTint
        self.glassLightTintOpacity = glassLightTintOpacity
        self.glassFollowsThemeColor = glassFollowsThemeColor
        self.windowGeometry = windowGeometry
        self.autoOpenScheduledEnabled = autoOpenScheduledEnabled
        self.autoOpenScheduledIntervalMinutes = normalizedAutoMonitorInterval(autoOpenScheduledIntervalMinutes)
        self.autoCloseEndedEnabled = autoCloseEndedEnabled
        self.autoCloseEndedIntervalMinutes = normalizedAutoMonitorInterval(autoCloseEndedIntervalMinutes)
        self.autoRatingEnabled = autoRatingEnabled
        self.autoRatingIntervalMinutes = normalizedAutoMonitorInterval(autoRatingIntervalMinutes)
        self.autoRatingChoiceIndex = (0...1).contains(autoRatingChoiceIndex) ? autoRatingChoiceIndex : 0
    }

    /// 表示言語の選択。
    public var language: AppLanguage { AppLanguage(index: languageIndex) }

    private enum CodingKeys: String, CodingKey {
        case pinnedURLs = "pinned_urls"
        case appearanceIndex = "appearance_index"
        case fontSizeIndex = "font_size_index"
        case languageIndex = "language_index"
        case windowBorderEnabled = "window_border_enabled"
        case hoverPreviewEnabled = "hover_preview_enabled"
        case hoverPreviewAudioEnabled = "hover_preview_audio_enabled"
        case subtabColumns = "subtab_columns"
        case glassEnabled = "glass_enabled"
        case glassStyleIndex = "glass_style_index"
        case glassTintOpacity = "glass_tint_opacity"
        case glassUseSeparateDarkTint = "glass_use_separate_dark_tint"
        case glassLightTintOpacity = "glass_light_tint_opacity"
        case glassFollowsThemeColor = "glass_follows_theme_color"
        case windowGeometry = "window_geometry"
        case autoOpenScheduledEnabled = "auto_open_scheduled_enabled"
        case autoOpenScheduledIntervalMinutes = "auto_open_scheduled_interval_minutes"
        case autoCloseEndedEnabled = "auto_close_ended_enabled"
        case autoCloseEndedIntervalMinutes = "auto_close_ended_interval_minutes"
        case autoRatingEnabled = "auto_rating_enabled"
        case autoRatingIntervalMinutes = "auto_rating_interval_minutes"
        case autoRatingChoiceIndex = "auto_rating_choice_index"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pinnedURLs = try c.decodeIfPresent([String].self, forKey: .pinnedURLs) ?? []
        appearanceIndex = try c.decodeIfPresent(Int.self, forKey: .appearanceIndex) ?? 0
        fontSizeIndex = try c.decodeIfPresent(Int.self, forKey: .fontSizeIndex) ?? 1
        languageIndex = try c.decodeIfPresent(Int.self, forKey: .languageIndex) ?? 1
        windowBorderEnabled = try c.decodeIfPresent(Bool.self, forKey: .windowBorderEnabled) ?? true
        hoverPreviewEnabled = try c.decodeIfPresent(Bool.self, forKey: .hoverPreviewEnabled) ?? true
        hoverPreviewAudioEnabled = try c.decodeIfPresent(Bool.self, forKey: .hoverPreviewAudioEnabled) ?? false
        subtabColumns = try c.decodeIfPresent(Int.self, forKey: .subtabColumns) ?? defaultSubtabColumns
        glassEnabled = try c.decodeIfPresent(Bool.self, forKey: .glassEnabled) ?? true
        glassStyleIndex = try c.decodeIfPresent(Int.self, forKey: .glassStyleIndex) ?? 1
        glassTintOpacity = try c.decodeIfPresent(Double.self, forKey: .glassTintOpacity) ?? 0.30
        glassUseSeparateDarkTint = try c.decodeIfPresent(Bool.self, forKey: .glassUseSeparateDarkTint) ?? false
        glassLightTintOpacity = try c.decodeIfPresent(Double.self, forKey: .glassLightTintOpacity) ?? 0.15
        glassFollowsThemeColor = try c.decodeIfPresent(Bool.self, forKey: .glassFollowsThemeColor) ?? false
        windowGeometry = try c.decodeIfPresent(WindowGeometry.self, forKey: .windowGeometry)
        autoOpenScheduledEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoOpenScheduledEnabled) ?? false
        autoOpenScheduledIntervalMinutes = normalizedAutoMonitorInterval(try c.decodeIfPresent(Int.self, forKey: .autoOpenScheduledIntervalMinutes) ?? defaultAutoMonitorIntervalMinutes)
        autoCloseEndedEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoCloseEndedEnabled) ?? false
        autoCloseEndedIntervalMinutes = normalizedAutoMonitorInterval(try c.decodeIfPresent(Int.self, forKey: .autoCloseEndedIntervalMinutes) ?? defaultAutoMonitorIntervalMinutes)
        autoRatingEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoRatingEnabled) ?? false
        autoRatingIntervalMinutes = normalizedAutoMonitorInterval(try c.decodeIfPresent(Int.self, forKey: .autoRatingIntervalMinutes) ?? defaultAutoMonitorIntervalMinutes)
        let decodedRatingChoice = try c.decodeIfPresent(Int.self, forKey: .autoRatingChoiceIndex) ?? 0
        autoRatingChoiceIndex = (0...1).contains(decodedRatingChoice) ? decodedRatingChoice : 0
    }

    /// URLをピン留め一覧へ追加する。重複は無視する。
    public mutating func pinURL(_ url: String) {
        if !pinnedURLs.contains(url) { pinnedURLs.append(url) }
    }

    /// URLをピン留め一覧から取り除く。
    public mutating func unpinURL(_ url: String) {
        pinnedURLs.removeAll { $0 == url }
    }

    public func isPinned(_ url: String) -> Bool {
        pinnedURLs.contains(url)
    }
}