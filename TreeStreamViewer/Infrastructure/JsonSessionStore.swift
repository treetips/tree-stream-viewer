// JSONファイルによるセッションの保管実装。

import Foundation

/// セッションJSONのパスを持つ保管実装。
public final class JsonSessionStore: SessionStore {
    public let path: URL

    public init(path: URL) {
        self.path = path
    }

    /// 既定の保存先（~/.config/tree-stream-viewer/session.json）。
    public convenience init() {
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        self.init(path: home.appendingPathComponent(".config/tree-stream-viewer/session.json"))
    }

    /// 読み込んだセッションを正規化する。無効なURLは落とし、件数は上限に収める。重複するURLは許容する。
    public static func sanitize(_ session: TabSession) -> TabSession {
        var urls: [String] = []
        for raw in session.subtabURLs {
            if urls.count >= maxPanes { break }
            if case let .success(normalized) = normalizeUserURL(raw) {
                urls.append(normalized)
            }
        }
        return TabSession(subtabURLs: urls, activeIndex: max(session.activeIndex, -1))
    }

    public func load() -> TabSession {
        guard let data = try? Data(contentsOf: path) else { return TabSession() }
        let decoder = JSONDecoder()
        guard let decoded = try? decoder.decode(TabSession.self, from: data) else {
            NSLog("[session] 読み取れませんでした: %@", path.path)
            return TabSession()
        }
        return Self.sanitize(decoded)
    }

    public func save(_ session: TabSession) {
        let sanitized = Self.sanitize(session)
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
            NSLog("[session] 保存できませんでした: %@", error.localizedDescription)
        }
    }
}