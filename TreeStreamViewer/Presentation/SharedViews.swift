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