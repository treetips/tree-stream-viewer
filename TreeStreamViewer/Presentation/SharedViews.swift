// 次の操作を案内するボタン等の流光枠。

import SwiftUI

/// 流光枠の太さ。
public let flowingBorderWidth: CGFloat = 3

public extension Color {
    /// グラデーションの始点色。#217bfe
    static let flowingBlue = Color(red: 0x21 / 255.0, green: 0x7b / 255.0, blue: 0xfe / 255.0)
    /// 中間色。#078efb
    static let flowingSky = Color(red: 0x07 / 255.0, green: 0x8e / 255.0, blue: 0xfb / 255.0)
    /// 終点色。#ac87eb
    static let flowingPurple = Color(red: 0xac / 255.0, green: 0x87 / 255.0, blue: 0xeb / 255.0)
}

/// ボタンを流光枠で囲むラッパー。
/// 強調しないときは透明な枠だけを確保し、ボタンの大きさを変えない。
public struct FlowingLightButton<Content: View>: View {
    public var highlighted: Bool
    @ViewBuilder public var content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase: Double = 0

    public init(highlighted: Bool, @ViewBuilder content: @escaping () -> Content) {
        self.highlighted = highlighted
        self.content = content
    }

    public var body: some View {
        if highlighted {
            content()
                .background(Color(nsColor: .controlBackgroundColor))
                .padding(flowingBorderWidth)
                .background(
                    flowingGradient
                        .hueRotation(.degrees(phase * 360))
                        .animation(reduceMotion ? nil : .linear(duration: 4).repeatForever(autoreverses: false), value: phase)
                )
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
                .onAppear { if !reduceMotion { phase = 1 } }
        } else {
            content()
                .padding(flowingBorderWidth)
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Color.clear, lineWidth: flowingBorderWidth)
                )
        }
    }

    private var flowingGradient: LinearGradient {
        LinearGradient(
            gradient: Gradient(colors: [.flowingBlue, .flowingSky, .flowingPurple]),
            startPoint: .topLeading,
            endPoint: .bottomTrailing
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