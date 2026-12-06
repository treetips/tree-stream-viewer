//! JSONファイルによる設定の保管実装。

use std::path::PathBuf;

use crate::application::settings::SettingsStore;
use crate::domain::{pane::MAX_PANES, settings::AppSettings, url_policy};

/// 設定JSONのパスを持つ保管実装。
pub struct JsonSettingsStore {
    path: PathBuf,
}

impl JsonSettingsStore {
    pub fn new(path: PathBuf) -> Self {
        Self { path }
    }

    /// 既定の保存先（~/.config/tree-stream-viewer/settings.json）。
    pub fn default_store() -> Self {
        let root = std::env::var_os("HOME")
            .map(PathBuf::from)
            .unwrap_or_else(|| PathBuf::from("."));
        Self::new(root.join(".config/tree-stream-viewer/settings.json"))
    }
}

/// 読み込んだ設定を正規化する。無効なURLは落とし、範囲外の選択は既定へ戻す。
fn sanitize(settings: AppSettings) -> AppSettings {
    let mut pinned_urls: Vec<String> = Vec::new();
    for url in &settings.pinned_urls {
        if pinned_urls.len() >= MAX_PANES {
            break;
        }
        if let Ok(normalized) = url_policy::normalize_user_url(url)
            && !pinned_urls.contains(&normalized)
        {
            pinned_urls.push(normalized);
        }
    }
    AppSettings {
        pinned_urls,
        appearance_index: clamp_index(settings.appearance_index, 0),
        font_size_index: clamp_index(settings.font_size_index, 1),
        language_index: clamp_index(settings.language_index, 1),
    }
}

fn clamp_index(index: usize, default: usize) -> usize {
    if index <= 2 { index } else { default }
}

impl SettingsStore for JsonSettingsStore {
    fn load(&self) -> AppSettings {
        let Ok(text) = std::fs::read_to_string(&self.path) else {
            return AppSettings::default();
        };
        match serde_json::from_str::<AppSettings>(&text) {
            Ok(settings) => sanitize(settings),
            Err(error) => {
                eprintln!("[settings] 読み取れませんでした: {error}");
                AppSettings::default()
            }
        }
    }

    fn save(&self, settings: &AppSettings) {
        let settings = sanitize(settings.clone());
        let Ok(text) = serde_json::to_string_pretty(&settings) else {
            return;
        };
        if let Some(parent) = self.path.parent() {
            let _ = std::fs::create_dir_all(parent);
        }
        if let Err(error) = std::fs::write(&self.path, format!("{text}\n")) {
            eprintln!("[settings] 保存できませんでした: {error}");
        }
    }
}

#[cfg(test)]
mod tests {
    use super::JsonSettingsStore;
    use crate::application::settings::SettingsStore;
    use crate::domain::settings::AppSettings;

    fn temp_store(name: &str) -> JsonSettingsStore {
        JsonSettingsStore::new(std::env::temp_dir().join(format!(
            "tree-stream-viewer-settings-{name}-{}.json",
            std::process::id()
        )))
    }

    #[test]
    fn load_missing_file_returns_default() {
        let store = temp_store("missing");
        let _ = std::fs::remove_file(&store.path);
        assert_eq!(store.load(), AppSettings::default());
    }

    #[test]
    fn save_and_load_roundtrip_normalizes_urls() {
        let store = temp_store("roundtrip");
        let settings = AppSettings {
            pinned_urls: vec!["youtube.com/@example".to_string(), "not a url".to_string()],
            appearance_index: 9,
            ..Default::default()
        };
        store.save(&settings);

        let loaded = store.load();
        assert_eq!(loaded.pinned_urls, vec!["https://youtube.com/@example"]);
        assert_eq!(loaded.appearance_index, 0);
        assert_eq!(loaded.font_size_index, 1);
        let _ = std::fs::remove_file(&store.path);
    }
}
