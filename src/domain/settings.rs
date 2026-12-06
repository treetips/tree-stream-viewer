//! 起動時に復元する設定の純粋ロジック。

use serde::{Deserialize, Serialize};

use crate::domain::pane::MAX_PANES;

fn default_font_size_index() -> usize {
    1
}

fn default_language_index() -> usize {
    1
}

/// 保存する設定値。
///
/// ピン留めURLを保持する。外観・文字・言語の
/// 選択範囲は表示側の選択肢と合わせ、0〜2に丸める前提で扱う。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct AppSettings {
    #[serde(default)]
    pub pinned_urls: Vec<String>,
    #[serde(default)]
    pub appearance_index: usize,
    #[serde(default = "default_font_size_index")]
    pub font_size_index: usize,
    #[serde(default = "default_language_index")]
    pub language_index: usize,
}

impl Default for AppSettings {
    fn default() -> Self {
        Self {
            pinned_urls: Vec::new(),
            appearance_index: 0,
            font_size_index: default_font_size_index(),
            language_index: default_language_index(),
        }
    }
}

impl AppSettings {
    /// URLをピン留め一覧へ追加する。重複と上限は無視する。
    pub fn pin_url(&mut self, url: &str) {
        if self.pinned_urls.len() >= MAX_PANES {
            return;
        }
        if !self.pinned_urls.iter().any(|pinned| pinned == url) {
            self.pinned_urls.push(url.to_string());
        }
    }

    /// URLをピン留め一覧から取り除く。
    pub fn unpin_url(&mut self, url: &str) {
        self.pinned_urls.retain(|pinned| pinned != url);
    }

    pub fn is_pinned(&self, url: &str) -> bool {
        self.pinned_urls.iter().any(|pinned| pinned == url)
    }
}

#[cfg(test)]
mod tests {
    use super::AppSettings;

    #[test]
    fn pin_url_dedupes() {
        let mut settings = AppSettings::default();
        settings.pin_url("https://example.com/live");
        settings.pin_url("https://example.com/live");
        assert_eq!(settings.pinned_urls.len(), 1);
        assert!(settings.is_pinned("https://example.com/live"));
    }

    #[test]
    fn unpin_url_removes_entry() {
        let mut settings = AppSettings::default();
        settings.pin_url("https://example.com/live");
        settings.unpin_url("https://example.com/live");
        assert!(settings.pinned_urls.is_empty());
        assert!(!settings.is_pinned("https://example.com/live"));
    }

    #[test]
    fn defaults_match_initial_selection() {
        let settings = AppSettings::default();
        assert_eq!(settings.appearance_index, 0);
        assert_eq!(settings.font_size_index, 1);
        assert_eq!(settings.language_index, 1);
    }
}
