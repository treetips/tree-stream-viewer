// ユーザーCSSの読み書きを表すアプリケーションポート。

import Foundation

/// ユーザーCSS一覧の保存先を表すポート。実装は Infrastructure 層が担う。
nonisolated public protocol UserCSSStore: AnyObject {
    func load() -> [UserCSSStyle]
    /// 正規化した一覧を保存し、実際に保存された内容を返す。
    @discardableResult func save(_ styles: [UserCSSStyle]) -> [UserCSSStyle]
}