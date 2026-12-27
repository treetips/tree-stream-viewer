// Liquid Glass の材質・ティントを設定から解決する共有ロジック。
// タブバーと設定シートの両方で同じ値を使うため、ここに集約する。

import AppKit
import SwiftUI

/// ガラスの厚みプリセット。インデックスは設定ファイルの保存値と対応する。
/// SwiftUI の `Glass` は公開プリセットが `.regular` / `.clear` のみのため、
/// ティントの強さを組み合わせて見かけの厚み（屈折の印象）を段階的に変える。
nonisolated public enum LiquidGlassStyle: Int, CaseIterable {
    case thin = 0
    case regular = 1
    case thick = 2
    case clear = 3

    @available(macOS 26, *)
    var material: Glass {
        switch self {
        case .thin, .thick, .regular: return .regular
        case .clear: return .clear
        }
    }

    /// スタイルに応じたティント不透明度の補正値。
    var tintOffset: Double {
        switch self {
        case .clear: return -0.15
        case .thin: return -0.08
        case .regular: return 0.0
        case .thick: return 0.10
        }
    }
}

/// 設定値から実際に使うガラスのティント色と材質を解決する。
public enum LiquidGlassStyleResolver {
    /// 外観と厚みプリセットに応じたティント不透明度。
    public static func tintOpacity(settings: AppSettings, colorScheme: ColorScheme) -> Double {
        let base = settings.glassUseSeparateDarkTint
            ? (colorScheme == .dark ? settings.glassTintOpacity : settings.glassLightTintOpacity)
            : settings.glassTintOpacity
        let style = LiquidGlassStyle(rawValue: settings.glassStyleIndex) ?? .regular
        return min(max(base + style.tintOffset, 0.0), 0.6)
    }

    /// theme-color 連動が有効な場合はページの色を薄く混ぜる。
    public static func tintColor(
        settings: AppSettings,
        colorScheme: ColorScheme,
        themeColorHex: String? = nil
    ) -> Color {
        let opacity = tintOpacity(settings: settings, colorScheme: colorScheme)
        guard settings.glassFollowsThemeColor,
              let hex = themeColorHex,
              let rgb = themeColorRGB(hex) else {
            return Color.black.opacity(opacity)
        }
        let isDark = colorScheme == .dark
        let blend = isDark ? 0.35 : 0.25
        return Color(
            red: rgb.red,
            green: rgb.green,
            blue: rgb.blue,
            opacity: opacity * blend
        )
    }

    /// 設定に従った `Glass` を返す。
    @available(macOS 26, *)
    public static func glass(settings: AppSettings, colorScheme: ColorScheme, themeColorHex: String? = nil) -> Glass {
        let style = LiquidGlassStyle(rawValue: settings.glassStyleIndex) ?? .regular
        return style.material.tint(tintColor(settings: settings, colorScheme: colorScheme, themeColorHex: themeColorHex))
    }
}

/// 設定に従った Liquid Glass の背景。無効時・macOS 26 未満では Material に落とす。
struct ConfigurableGlassBackground<S: Shape>: View {
    let settings: AppSettings
    let shape: S
    var themeColorHex: String? = nil

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if #available(macOS 26, *), settings.glassEnabled {
            Color.clear.glassEffect(
                LiquidGlassStyleResolver.glass(settings: settings, colorScheme: colorScheme, themeColorHex: themeColorHex),
                in: shape
            )
        } else {
            GlassFallbackBackdrop().clipShape(shape)
        }
    }
}

/// macOS 26 未満またはガラス無効時の下地。
struct GlassFallbackBackdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.blendingMode = .behindWindow
        view.material = .windowBackground
        view.state = .active
        return view
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}
