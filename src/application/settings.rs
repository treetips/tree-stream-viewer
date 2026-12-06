//! 設定の読み書きを表すアプリケーションポート。

use crate::domain::settings::AppSettings;

/// 起動設定の保存先を表すポート。実装は Infrastructure 層が担う。
pub trait SettingsStore {
    fn load(&self) -> AppSettings;
    fn save(&self, settings: &AppSettings);
}
