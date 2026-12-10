// ユーザー入力URLの正規化とナビゲーション可否のポリシー。

import Foundation

/// ユーザーが入力した文字列を https URL へ正規化する。
/// スキームが無い場合は https を補い、http は https へ引き上げる。
/// URL正規化の失敗理由。
public struct URLPolicyError: Error, Equatable, CustomStringConvertible {
    /// 表示用メッセージ。既定言語（日本語）の文言であり、ローカライズ時のキーも兼ねる。
    public let message: String
    public init(_ message: String) { self.message = message }
    /// ローカライズ用キー（日本語の文言そのもの）。
    public var messageKey: String { message }
    public var description: String { message }
}

public func normalizeUserURL(_ input: String) -> Result<String, URLPolicyError> {
    let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return .failure(URLPolicyError("URLを入力してください")) }
    if trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) != nil {
        return .failure(URLPolicyError("URLに空白は含められません"))
    }
    let candidate = hasScheme(trimmed) ? trimmed : "https://\(trimmed)"
    guard var components = URLComponents(string: candidate) else {
        return .failure(URLPolicyError("URLを読み取れませんでした"))
    }
    if components.scheme == "http" { components.scheme = "https" }
    guard components.scheme == "https", let host = components.host, !host.isEmpty,
          let url = components.url else {
        return .failure(URLPolicyError("https のURLのみ開けます"))
    }
    return .success(url.absoluteString)
}

/// ページのオリジン直下にある既定のファビコンURLを求める。
public func faviconURL(for pageURL: String) -> String? {
    guard let url = URL(string: pageURL),
          let scheme = url.scheme, let host = url.host else { return nil }
    var components = URLComponents()
    components.scheme = scheme
    components.host = host
    components.port = url.port
    components.path = "/favicon.ico"
    return components.url?.absoluteString
}

/// アプリ内ナビゲーションを許可するURLかどうか。https のみ許可し、about:blank も許可する。
public func isAllowedNavigation(_ urlString: String) -> Bool {
    if urlString == "about:blank" { return true }
    guard let url = URL(string: urlString),
          let scheme = url.scheme, scheme == "https",
          let host = url.host, !host.isEmpty else { return false }
    return true
}

private func hasScheme(_ value: String) -> Bool {
    guard let range = value.range(of: "://") else { return false }
    let scheme = value[..<range.lowerBound]
    if scheme.isEmpty { return false }
    return scheme.allSatisfy { $0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == "." }
}