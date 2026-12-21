// ユーザーCSSの1エントリ。対象URLへの正規表現一致で適用する。

import Foundation

/// ユーザーが定義したCSSの適用単位。
nonisolated public struct UserCSSStyle: Codable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    /// 対象URLへの正規表現（フルURLにマッチさせる）。
    public var urlRegex: String
    public var css: String
    public var enabled: Bool

    public init(id: UUID = UUID(), name: String = "", urlRegex: String = "",
                css: String = "", enabled: Bool = true) {
        self.id = id
        self.name = name
        self.urlRegex = urlRegex
        self.css = css
        self.enabled = enabled
    }

    /// 正規表現として使えるか。空文字列は全URLに一致する有効なパターンとして扱う。
    public var isValidRegex: Bool {
        urlRegex.isEmpty || (try? NSRegularExpression(pattern: urlRegex)) != nil
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case urlRegex = "url_regex"
        case css
        case enabled
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        urlRegex = try c.decodeIfPresent(String.self, forKey: .urlRegex) ?? ""
        css = try c.decodeIfPresent(String.self, forKey: .css) ?? ""
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    }
}