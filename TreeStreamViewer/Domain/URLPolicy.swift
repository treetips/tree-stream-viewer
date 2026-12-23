// ユーザー入力URLの正規化とナビゲーション可否のポリシー。

import Foundation

/// ユーザーが入力した文字列を https URL へ正規化する。
/// スキームが無い場合は https を補い、http は https へ引き上げる。
/// URL正規化の失敗理由。
nonisolated public struct URLPolicyError: Error, Equatable, CustomStringConvertible {
    /// 表示用メッセージ。
    public let message: LocalizedStringResource
    public init(_ message: LocalizedStringResource) { self.message = message }
    /// 説明は既定言語（日本語）で解決する。
    public var description: String {
        var resource = message
        resource.locale = Locale(identifier: "ja_JP")
        return String(localized: resource)
    }
}

nonisolated public func normalizeUserURL(_ input: String) -> Result<String, URLPolicyError> {
    let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return .failure(URLPolicyError(.urlを入力してください)) }
    if trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) != nil {
        return .failure(URLPolicyError(.urlに空白は含められません))
    }
    let hasExplicitScheme = hasScheme(trimmed)
    let candidate = hasExplicitScheme ? trimmed : "https://\(trimmed)"
    guard var components = URLComponents(string: candidate) else {
        return .failure(URLPolicyError(.urlを読み取れませんでした))
    }
    let httpAllowedHost = components.host.map { isHTTPAllowedHost($0) } ?? false
    // 例外ホストは、http の明示指定とスキーム省略のどちらでも http のまま扱う。
    if components.scheme == "http", !httpAllowedHost {
        components.scheme = "https"
    } else if components.scheme == "https", !hasExplicitScheme, httpAllowedHost {
        components.scheme = "http"
    }
    let schemeAllowed = components.scheme == "https" || (components.scheme == "http" && httpAllowedHost)
    guard schemeAllowed, let host = components.host, !host.isEmpty,
          let url = components.url else {
        return .failure(URLPolicyError(.httpsのUrlのみ開けます))
    }
    return .success(url.absoluteString)
}

/// 自己署名証明書の不良設定などでHTTPS接続できない特定ホストに限り、HTTPを許可する。
/// Info.plist（ATSのNSExceptionDomains）と同じホストを列挙する。
nonisolated public let httpAllowedHosts: Set<String> = ["blog.esuteru.com"]

nonisolated private func isHTTPAllowedHost(_ host: String) -> Bool {
    httpAllowedHosts.contains(host.lowercased())
}

/// ページのオリジン直下にある既定のファビコンURLを求める。
nonisolated public func faviconURL(for pageURL: String) -> String? {
    guard let url = URL(string: pageURL),
          let scheme = url.scheme, let host = url.host else { return nil }
    var components = URLComponents()
    components.scheme = scheme
    components.host = host
    components.port = url.port
    components.path = "/favicon.ico"
    return components.url?.absoluteString
}

/// アプリ内ナビゲーションを許可するURLかどうか。原則 https のみ許可し、about:blank と一部例外ホストの http を許可する。
nonisolated public func isAllowedNavigation(_ urlString: String) -> Bool {
    if urlString == "about:blank" { return true }
    guard let url = URL(string: urlString),
          let scheme = url.scheme,
          let host = url.host, !host.isEmpty else { return false }
    if scheme == "https" { return true }
    return scheme == "http" && isHTTPAllowedHost(host)
}

nonisolated private func hasScheme(_ value: String) -> Bool {
    guard let range = value.range(of: "://") else { return false }
    let scheme = value[..<range.lowerBound]
    if scheme.isEmpty { return false }
    return scheme.allSatisfy { $0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == "." }
}