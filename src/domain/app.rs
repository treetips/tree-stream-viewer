//! アプリの表示名とバージョン。

pub const APP_NAME: &str = "TreeStreamViewer";
pub const APP_VERSION: &str = match option_env!("TSV_APP_VERSION") {
    Some(version) => version,
    None => env!("CARGO_PKG_VERSION"),
};
