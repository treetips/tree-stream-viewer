//! Composition Root。具象実装を組み立てて Presentation へ渡す。

use std::{rc::Rc, sync::Arc};

use crate::application::{
    browser_surface::BrowserSurface, settings::SettingsStore, updates::AppUpdater,
};
use crate::infrastructure::{
    browser_surface::WryBrowserSurface, settings::JsonSettingsStore, updater::GitHubAppUpdater,
};

pub fn build_browser_surface() -> Rc<dyn BrowserSurface> {
    Rc::new(WryBrowserSurface)
}

pub fn build_settings_store() -> Rc<dyn SettingsStore> {
    Rc::new(JsonSettingsStore::default_store())
}

pub fn build_app_updater() -> Arc<dyn AppUpdater> {
    Arc::new(GitHubAppUpdater::new())
}
