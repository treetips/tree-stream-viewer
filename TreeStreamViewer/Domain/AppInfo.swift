// アプリの表示名とバージョン。

import Foundation

nonisolated public enum AppInfo {
    public static let name = "TreeStreamViewer"
    /// バンドルID。更新で配置する新しいアプリの検証に使う。
    public static let bundleID = "com.treetips.tree-stream-viewer"
    /// 実行中アプリ（.app）の表示バージョン。取得できないときは開発用バージョンを使う。
    public static var version: String {
        if let value = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
           !value.isEmpty {
            return value
        }
        return "0.1.0"
    }
    public static let repositoryURL = "https://github.com/treetips/tree-stream-viewer"
}