// 設定の読み書きを表すアプリケーションポート。

import Foundation

/// 起動設定の保存先を表すポート。実装は Infrastructure 層が担う。
nonisolated public protocol SettingsStore: AnyObject {
    func load() -> AppSettings
    func save(_ settings: AppSettings)
}