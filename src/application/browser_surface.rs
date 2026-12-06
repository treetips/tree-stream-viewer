//! ブラウザサーフェスの生成と操作を表すアプリケーションポート。

use std::{cell::Cell, cell::RefCell, rc::Rc};

use gpui_kit::*;
use gpui_webview::{WebView, WebViewHandle};

/// ページ内クリック通知のコールバックを保持するスロット。
pub type ActivationNotifier = Rc<RefCell<Option<Rc<dyn Fn()>>>>;

/// ページタイトル通知のコールバックを保持するスロット。
pub type TitleNotifier = Rc<RefCell<Option<Rc<dyn Fn(String)>>>>;

/// ページURL通知のコールバックを保持するスロット。
pub type UrlNotifier = Rc<RefCell<Option<Rc<dyn Fn(String)>>>>;

/// ページファビコンURL通知のコールバックを保持するスロット。
pub type FaviconNotifier = Rc<RefCell<Option<Rc<dyn Fn(String)>>>>;

/// 新規ウィンドウ要求を所有者へ通知するコールバックを保持するスロット。
pub type NewTabNotifier = Rc<RefCell<Option<Rc<dyn Fn(String)>>>>;

/// ペイン生成時に渡す設定。
///
/// ミュート状態は共有参照で持ち、ページ側コールバックから更新できるものとする。
pub struct PaneSurfaceConfig {
    pub initial_url: String,
    pub muted: Rc<Cell<bool>>,
    /// ページ側コールバックが保持するネイティブビューへのハンドル。
    ///
    /// コールバックがハンドルを保持する関係で循環参照になるため、
    /// 所有側がタブを閉じる際に取り出して破棄して参照を断つ。
    pub handle_slot: Rc<RefCell<Option<WebViewHandle>>>,
    /// ページ内でマウスダウンがあったことを所有者へ通知するコールバックのスロット。
    ///
    /// ネイティブビュー本体のクリックは GPUI のマウスイベントとして伝播しないため、
    /// ページ内スクリプトからの通知でアクティブ化を検知する。生成後に所有者が設定する。
    pub activation_notifier: ActivationNotifier,
    /// ページタイトル変化を所有者へ通知するコールバックのスロット。
    pub title_notifier: TitleNotifier,
    /// ページファビコンURLを所有者へ通知するコールバックのスロット。
    pub favicon_notifier: FaviconNotifier,
    /// ページ読み込み完了時のURLを所有者へ通知するコールバックのスロット。
    pub url_notifier: UrlNotifier,
    /// 新規ウィンドウ要求（target=_blank や window.open）を所有者へ通知する
    /// コールバックのスロット。未設定の場合は同じペインで遷移する。
    pub new_tab_notifier: NewTabNotifier,
}

/// GPUI ウィンドウ内にネイティブブラウザビューを配置するポート。
///
/// 実装は Infrastructure 層が担い、Presentation は具体的な WebView ライブラリに依存しない。
pub trait BrowserSurface {
    fn create_pane(
        &self,
        config: PaneSurfaceConfig,
        window: &mut Window,
        cx: &mut App,
    ) -> Result<Entity<WebView>, String>;

    fn reload(&self, surface: &Entity<WebView>, cx: &mut App);
    fn navigate(&self, surface: &Entity<WebView>, cx: &mut App, url: &str);
    fn current_url(&self, surface: &Entity<WebView>, cx: &mut App) -> Option<String>;
    fn go_back(&self, surface: &Entity<WebView>, cx: &mut App);
    fn go_forward(&self, surface: &Entity<WebView>, cx: &mut App);
    fn set_muted(&self, surface: &Entity<WebView>, cx: &mut App, muted: bool);
    fn set_visible(&self, surface: &Entity<WebView>, cx: &mut App, visible: bool);
}
