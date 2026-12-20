// セッション（前回のタブ状態）の読み書きを表すアプリケーションポート。

import Foundation

/// 前回のタブ状態の保存先を表すポート。実装は Infrastructure 層が担う。
nonisolated public protocol SessionStore: AnyObject {
    func load() -> TabSession
    func save(_ session: TabSession)
}