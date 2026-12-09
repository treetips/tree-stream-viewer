//! wry と gpui-webview によるブラウザサーフェスの実装。

use std::{path::PathBuf, sync::OnceLock};

use gpui_kit::*;
use gpui_webview::WebView;
use wry::{PageLoadEvent, WebContext};

use crate::application::browser_surface::{BrowserSurface, PaneSurfaceConfig};
use crate::domain::url_policy;

/// wry の WebView を使うブラウザサーフェス実装。
pub struct WryBrowserSurface;

/// リークした共有コンテキストへのポインタを保持するラッパー。
struct SharedContextPtr(*mut WebContext);

// SAFETY: ポインタは OnceLock により一度だけ初期化され、メインスレッドの
// ペイン生成時にのみ参照される。
unsafe impl Send for SharedContextPtr {}
unsafe impl Sync for SharedContextPtr {}

static SHARED_CONTEXT: OnceLock<SharedContextPtr> = OnceLock::new();

/// 全ペインで共有する WebContext をアプリ寿命で一度だけ生成する。
///
/// WebContext の寿命は生成される全 WebView より長くなければならないため、
/// アプリ全体で単一の共有コンテキストをリークして保持する。
fn shared_context() -> &'static mut WebContext {
    let pointer = SHARED_CONTEXT
        .get_or_init(|| {
            SharedContextPtr(
                Box::leak(Box::new(WebContext::new(Some(webview_data_dir())))) as *mut WebContext,
            )
        })
        .0;
    // SAFETY: ポインタはリークされた単一コンテキストを指し、ペイン生成時
    // （メインスレッド）にのみ &mut として wry ビルダーへ渡される。
    unsafe { &mut *pointer }
}

/// ログイン情報などを含む WebView プロファイルの保存先。
fn webview_data_dir() -> PathBuf {
    let root = std::env::var_os("HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("."));
    root.join("Library/Application Support/TreeStreamViewer/webview-data")
}

/// ページ内クリックをホストへ通知する IPC メッセージ。
const ACTIVATION_MESSAGE: &str = "__tsv_activated";

/// ページファビコンURLを通知する IPC メッセージの接頭辞。
const FAVICON_MESSAGE_PREFIX: &str = "__tsv_favicon:";

/// Cmd+クリックや中ボタンでのリンク操作を通知する IPC メッセージの接頭辞。
/// 接頭辞の後にリンク先の絶対URLが続く。
const OPEN_TAB_MESSAGE_PREFIX: &str = "__tsv_open_tab:";

/// WebView へ設定するユーザーエージェント。
///
/// WKWebView の既定のユーザーエージェントには Version と Safari の
/// トークンが無く、Google のログインでは埋め込みブラウザとみなされて
/// 「このブラウザまたはアプリは安全でない可能性があります」と拒否される。
/// Chrome の表記に偽装しても、実際のエンジンである WebKit の JavaScript
/// 環境と不一致になるため同様に拒否される。
/// そのため、エンジンと一致する Safari の表記を使い、通常の Safari
/// ブラウザとして扱われるようにする。あわせて、トークンの無い既定の
/// 表記では旧ブラウザとみなされる YouTube のライブチャット判定も避ける。
/// 版数は定期的に見直す。
const USER_AGENT: &str = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/27.2 Safari/605.1.15";

/// 全フレームへ注入し、マウスダウンとファビコンをホストへ通知する初期化スクリプト。
const UI_SCRIPT: &str = "(() => { if (!window.__tsvUiGuard) { window.__tsvUiGuard = true; const post = (m) => { try { if (window.ipc) { window.ipc.postMessage(m); } else if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.ipc) { window.webkit.messageHandlers.ipc.postMessage(m); } } catch (e) {} }; document.addEventListener('mousedown', () => post('__tsv_activated'), true); document.addEventListener('click', (e) => { if (e.metaKey || e.button === 1) { const a = e.target && e.target.closest ? e.target.closest('a[href]') : null; if (a) { e.preventDefault(); e.stopPropagation(); post('__tsv_open_tab:' + a.href); } } }, true); const sendFavicon = () => { try { const l = document.querySelector('link[rel~=\"icon\"]') || document.querySelector('link[rel=\"apple-touch-icon\"]'); if (l && l.href) post('__tsv_favicon:' + l.href); } catch (e) {} }; document.addEventListener('DOMContentLoaded', sendFavicon); window.addEventListener('load', sendFavicon); } })();";

/// ページ内の video 要素へミュート状態を適用するスクリプトを組み立てる。
///
/// 適用対象はメインの video 要素（表示面積が最大のもの）のみとし、
/// プレビューやミニプレイヤーなど他の video 要素は常にミュートに保つ。
/// 状態が既に一致している場合はプロパティを書き換えない。
/// SPA で video 要素が後から差し替わる場合に備え、定期再適用も行う。
fn mute_script(muted: bool) -> String {
    format!(
        "{{ const muted = {muted}; \
         const apply = () => {{ const videos = Array.from(document.querySelectorAll('video')); if (!videos.length) return; const area = (v) => v.clientWidth * v.clientHeight; const main = videos.reduce((a, b) => area(b) > area(a) ? b : a); videos.forEach((v) => {{ try {{ const targetMuted = v === main && area(v) > 0 ? muted : true; if (v.muted !== targetMuted) v.muted = targetMuted; if (!targetMuted && v.volume !== 1) v.volume = 1; }} catch (e) {{}} }}); }}; \
         apply(); \
         if (!window.__tsvMuteGuard) {{ window.__tsvMuteGuard = true; setInterval(apply, 2000); }} }}"
    )
}

impl WryBrowserSurface {
    fn new_pane(
        &self,
        config: PaneSurfaceConfig,
        window: &mut Window,
        cx: &mut App,
    ) -> Result<Entity<WebView>, String> {
        let handle_slot = config.handle_slot.clone();
        let page_load_handle = handle_slot.clone();
        let new_window_handle = handle_slot.clone();
        let page_load_muted = config.muted.clone();
        let activation_notifier = config.activation_notifier.clone();
        let title_notifier = config.title_notifier.clone();
        let favicon_notifier = config.favicon_notifier.clone();
        let url_notifier = config.url_notifier.clone();
        let new_tab_notifier = config.new_tab_notifier.clone();
        let ipc_new_tab_notifier = new_tab_notifier.clone();

        if let Some(parent) = webview_data_dir().parent() {
            let _ = std::fs::create_dir_all(parent);
        }
        let _ = std::fs::create_dir_all(webview_data_dir());

        let builder = wry::WebViewBuilder::new_with_web_context(shared_context())
            .with_initialization_script_for_main_only(UI_SCRIPT, false)
            .with_user_agent(USER_AGENT)
            .with_ipc_handler(move |request| match request.body().as_str() {
                ACTIVATION_MESSAGE => {
                    if let Some(notifier) = activation_notifier.borrow().as_ref() {
                        notifier();
                    }
                }
                message if message.starts_with(FAVICON_MESSAGE_PREFIX) => {
                    let url = &message[FAVICON_MESSAGE_PREFIX.len()..];
                    if url.starts_with("https://")
                        && let Some(notifier) = favicon_notifier.borrow().as_ref()
                    {
                        notifier(url.to_string());
                    }
                }
                message if message.starts_with(OPEN_TAB_MESSAGE_PREFIX) => {
                    let url = &message[OPEN_TAB_MESSAGE_PREFIX.len()..];
                    if url_policy::is_allowed_navigation(url)
                        && let Some(notifier) = ipc_new_tab_notifier.borrow().as_ref()
                    {
                        notifier(url.to_string());
                    }
                }
                _ => {}
            })
            .with_document_title_changed_handler(move |title| {
                if let Some(notifier) = title_notifier.borrow().as_ref() {
                    notifier(title);
                }
            })
            .with_url(&config.initial_url)
            .with_devtools(cfg!(debug_assertions))
            .with_navigation_handler(|url| url_policy::is_allowed_navigation(&url))
            .with_new_window_req_handler(move |url, _features| {
                if url_policy::is_allowed_navigation(&url) {
                    // 新規ウィンドウ要求は新しいタブとして開くよう所有者へ通知する。
                    if let Some(notifier) = new_tab_notifier.borrow().as_ref() {
                        notifier(url.clone());
                        return wry::NewWindowResponse::Deny;
                    }
                    if let Some(handle) = new_window_handle.borrow().as_ref() {
                        let _ = handle.raw().load_url(&url);
                    }
                }
                wry::NewWindowResponse::Deny
            })
            .with_on_page_load_handler({
                let url_notifier = url_notifier.clone();
                move |event, url| {
                    if matches!(event, PageLoadEvent::Finished) {
                        if let Some(notifier) = url_notifier.borrow().as_ref() {
                            notifier(url.clone());
                        }
                        if let Some(handle) = page_load_handle.borrow().as_ref() {
                            let _ = handle
                                .raw()
                                .evaluate_script(&mute_script(page_load_muted.get()));
                        }
                        eprintln!("[webview] finished: {url}");
                    }
                }
            })
            .with_download_started_handler(|_url, _path| false);

        let surface = WebView::build(builder, window, cx).map_err(|error| error.to_string())?;
        let entity = cx.new(|_| surface);
        *handle_slot.borrow_mut() = Some(entity.read(cx).handle());
        Ok(entity)
    }
}

impl BrowserSurface for WryBrowserSurface {
    fn create_pane(
        &self,
        config: PaneSurfaceConfig,
        window: &mut Window,
        cx: &mut App,
    ) -> Result<Entity<WebView>, String> {
        self.new_pane(config, window, cx)
    }

    fn reload(&self, surface: &Entity<WebView>, cx: &mut App) {
        surface.update(cx, |view, _| {
            let _ = view.raw().reload();
        });
    }

    fn navigate(&self, surface: &Entity<WebView>, cx: &mut App, url: &str) {
        surface.update(cx, |view, _| {
            view.load_url(url);
        });
    }

    fn go_back(&self, surface: &Entity<WebView>, cx: &mut App) {
        surface.update(cx, |view, _| {
            let _ = view.back();
        });
    }

    fn go_forward(&self, surface: &Entity<WebView>, cx: &mut App) {
        surface.update(cx, |view, _| {
            let _ = view.forward();
        });
    }

    fn current_url(&self, surface: &Entity<WebView>, cx: &mut App) -> Option<String> {
        surface.read(cx).raw().url().ok()
    }

    fn set_muted(&self, surface: &Entity<WebView>, cx: &mut App, muted: bool) {
        let script = mute_script(muted);
        surface.update(cx, |view, _| {
            let _ = view.raw().evaluate_script(&script);
        });
    }

    fn set_visible(&self, surface: &Entity<WebView>, cx: &mut App, visible: bool) {
        surface.update(cx, |view, _| {
            if visible {
                view.show();
            } else {
                view.hide();
            }
        });
    }
}

#[cfg(test)]
mod tests {
    use super::{UI_SCRIPT, USER_AGENT, mute_script};

    #[test]
    fn user_agent_is_safari_shaped() {
        assert!(USER_AGENT.starts_with("Mozilla/5.0 (Macintosh; Intel Mac OS X"));
        assert!(USER_AGENT.contains("AppleWebKit/605.1.15"));
        assert!(USER_AGENT.contains("Version/"));
        assert!(USER_AGENT.contains("Safari/605.1.15"));
        assert!(!USER_AGENT.contains("Chrome/"));
    }

    #[test]
    fn ui_script_only_modifier_clicks_open_new_tab() {
        assert!(UI_SCRIPT.contains("e.metaKey || e.button === 1"));
        assert!(!UI_SCRIPT.contains("e.button === 0"));
        assert!(UI_SCRIPT.contains("__tsv_favicon:"));
    }

    #[test]
    fn mute_script_reflects_state() {
        assert!(mute_script(true).contains("const muted = true"));
        assert!(mute_script(false).contains("const muted = false"));
        // メインの video 要素以外は常にミュートし、状態が一致する場合は書き換えない。
        assert!(mute_script(false).contains("targetMuted"));
        assert!(mute_script(false).contains("v.muted !== targetMuted"));
        assert!(mute_script(false).contains("v.volume !== 1"));
    }
}
