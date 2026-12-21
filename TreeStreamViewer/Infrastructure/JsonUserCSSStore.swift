// JSONファイルによるユーザーCSSの保管実装。

import Foundation

/// ユーザーCSS JSONのパスを持つ保管実装。
nonisolated public final class JsonUserCSSStore: UserCSSStore {
    public let path: URL

    /// 保存できるエントリ数の上限。
    public static let maxStyles = 50
    /// 1エントリあたりのCSS本文の上限文字数。
    public static let maxCSSLength = 100_000

    public init(path: URL) {
        self.path = path
    }

    /// 既定の保存先（~/.config/tree-stream-viewer/usercss.json）。
    public convenience init() {
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        self.init(path: home.appendingPathComponent(".config/tree-stream-viewer/usercss.json"))
    }

    /// 読み込んだ一覧を正規化する。IDの重複を落とし、件数と本文長を上限に収める。
    /// 不正な正規表現のエントリは保持する（画面上で警告して直してもらうため。適用時にスキップされる）。
    public static func sanitize(_ styles: [UserCSSStyle]) -> [UserCSSStyle] {
        var result: [UserCSSStyle] = []
        var seenIDs = Set<UUID>()
        for style in styles {
            if result.count >= maxStyles { break }
            guard !seenIDs.contains(style.id) else { continue }
            seenIDs.insert(style.id)
            var copy = style
            if copy.css.count > maxCSSLength {
                copy.css = String(copy.css.prefix(maxCSSLength))
            }
            result.append(copy)
        }
        return result
    }

    public func load() -> [UserCSSStyle] {
        guard let data = try? Data(contentsOf: path) else { return [] }
        let decoder = JSONDecoder()
        guard let decoded = try? decoder.decode([UserCSSStyle].self, from: data) else {
            // 破損したファイルを退避してから空で開始し、次回保存で元の定義を上書きしない。
            let backup = path.appendingPathExtension("broken")
            try? FileManager.default.removeItem(at: backup)
            try? FileManager.default.moveItem(at: path, to: backup)
            NSLog("[usercss] 読み取れませんでした（退避しました）: %@", path.path)
            return []
        }
        return Self.sanitize(decoded)
    }

    @discardableResult
    public func save(_ styles: [UserCSSStyle]) -> [UserCSSStyle] {
        let sanitized = Self.sanitize(styles)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(sanitized) else { return sanitized }
        do {
            try FileManager.default.createDirectory(
                at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            var out = data
            out.append(0x0A)
            try out.write(to: path, options: .atomic)
        } catch {
            NSLog("[usercss] 保存できませんでした: %@", error.localizedDescription)
        }
        return sanitized
    }
}