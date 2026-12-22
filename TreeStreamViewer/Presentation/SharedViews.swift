// 共有ビュー。

import SwiftUI

extension View {
    /// Liquid Glass 背景。macOS 26 未満では Material に落とす。
    @ViewBuilder
    func liquidGlassBackground<S: Shape>(
        in shape: S,
        tint: Color? = nil,
        interactive: Bool = false,
        fallback: Material = .regularMaterial
    ) -> some View {
        if #available(macOS 26, *) {
            glassEffect(Glass.regular.tint(tint).interactive(interactive), in: shape)
        } else {
            // Material には tint を適用できないため、背景レイヤ内で Material の上に tint を重ねる。
            background {
                shape
                    .fill(tint ?? Color.clear)
                    .background(fallback, in: shape)
            }
        }
    }

}

/// 既存の背景の上に流光の縁と外側の滲みだけを重ねる装飾。
/// 背景・文字・サイズには触れないため、レイアウトシフトを起こさずに状態を強調できる。
/// 動きを弱める設定では回転させず、静止したグラデーションの縁を表示する。
public struct FlowingLightBorder<S: InsettableShape>: View {
    public var shape: S
    public var lineWidth: CGFloat = 2
    public var period: Double = 7
    @State private var rotating = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(shape: S, lineWidth: CGFloat = 2, period: Double = 7) {
        self.shape = shape
        self.lineWidth = lineWidth
        self.period = period
    }

    /// Google / Gemini 風のスペクトラム。端と端を青で揃え、回転しても継ぎ目が目立たないようにする。
    private var spectrum: [Color] {
        [
            Color(red: 0.26, green: 0.52, blue: 0.96),
            Color(red: 0.20, green: 0.80, blue: 0.85),
            Color(red: 0.35, green: 0.85, blue: 0.45),
            Color(red: 0.98, green: 0.85, blue: 0.35),
            Color(red: 0.98, green: 0.60, blue: 0.35),
            Color(red: 0.95, green: 0.45, blue: 0.60),
            Color(red: 0.65, green: 0.45, blue: 0.95),
            Color(red: 0.26, green: 0.52, blue: 0.96)
        ]
    }

    private var startAngle: Angle {
        .degrees(rotating || reduceMotion ? 360 : 0)
    }

    public var body: some View {
        ZStack {
            // 外側の滲み。縁の光をぼかして周囲へ広げる。
            shape.strokeBorder(gradient, lineWidth: lineWidth + 1)
                .blur(radius: 6)
                .opacity(0.85)
            // 縁の光。角度グラデーションを回転させ、虹色が縁を巡る。
            shape.strokeBorder(gradient, lineWidth: lineWidth)
        }
        .allowsHitTesting(false)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.linear(duration: period).repeatForever(autoreverses: false)) {
                rotating = true
            }
        }
    }

    private var gradient: AngularGradient {
        AngularGradient(
            gradient: Gradient(colors: spectrum),
            center: .center,
            startAngle: startAngle,
            endAngle: startAngle + .degrees(360)
        )
    }
}

/// favicon を表示する。取得できない場合は汎用アイコンへ重ねて代替する。
public struct FaviconView: View {
    public var faviconURL: String?
    public var fallbackURL: String
    public var size: CGFloat = 16

    public init(faviconURL: String?, fallbackURL: String, size: CGFloat = 16) {
        self.faviconURL = faviconURL
        self.fallbackURL = fallbackURL
        self.size = size
    }

    private var source: String? {
        faviconURL ?? Self.fallbackFavicon(for: fallbackURL)
    }

    static func fallbackFavicon(for pageURL: String) -> String? {
        guard let url = URL(string: pageURL), let scheme = url.scheme, let host = url.host else { return nil }
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.port = url.port
        components.path = "/favicon.ico"
        return components.url?.absoluteString
    }

    public var body: some View {
        ZStack {
            Image(systemName: "globe")
                .font(.system(size: size))
                .foregroundStyle(.secondary)
            if let source, let url = URL(string: source) {
                AsyncImage(url: url) { image in
                    image.resizable().scaledToFit()
                } placeholder: {
                    Color.clear
                }
                .frame(width: size, height: size)
            }
        }
        .frame(width: size, height: size)
    }
}