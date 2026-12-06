//! 1つのペイン（WebView）を表す表示要素。

use std::{
    cell::{Cell, RefCell},
    rc::Rc,
};

use gpui_kit::component::ActiveTheme as _;
use gpui_kit::*;
use gpui_webview::{WebView, WebViewHandle};

use crate::application::browser_surface::{
    ActivationNotifier, BrowserSurface, FaviconNotifier, NewTabNotifier, PaneSurfaceConfig,
    TitleNotifier, UrlNotifier,
};
use crate::domain::pane::PaneId;
use crate::presentation::flowing_light_button::{
    FLOWING_BORDER_WIDTH, FLOWING_DURATION, flowing_background,
};

/// ペインから親ビューへ通知するイベント。
#[derive(Clone, Debug)]
pub enum PaneEvent {
    Activated(PaneId),
    NewTabRequested(String),
    TabMetadataChanged(PaneId),
}

impl EventEmitter<PaneEvent> for PaneView {}

/// WebView を持つペイン。ツールバーは共通のものがアクティブタブに対して働く。
pub struct PaneView {
    id: PaneId,
    browser: Rc<dyn BrowserSurface>,
    surface: Entity<WebView>,
    current_url: String,
    title: String,
    favicon_url: Option<String>,
    muted: Rc<Cell<bool>>,
    handle_slot: Rc<RefCell<Option<WebViewHandle>>>,
    activation_notifier: ActivationNotifier,
    title_notifier: TitleNotifier,
    favicon_notifier: FaviconNotifier,
    url_notifier: UrlNotifier,
    new_tab_notifier: NewTabNotifier,
    active: bool,
    pinned: bool,
    pinned_url: Option<String>,
    _focus_subscription: Option<Subscription>,
}

impl PaneView {
    pub fn new_entity(
        id: PaneId,
        initial_url: String,
        browser: Rc<dyn BrowserSurface>,
        pinned: bool,
        window: &mut Window,
        cx: &mut App,
    ) -> Result<Entity<Self>, String> {
        let muted = Rc::new(Cell::new(false));
        let handle_slot: Rc<RefCell<Option<WebViewHandle>>> = Rc::new(RefCell::new(None));
        let activation_notifier: ActivationNotifier = Rc::new(RefCell::new(None));
        let title_notifier: TitleNotifier = Rc::new(RefCell::new(None));
        let favicon_notifier: FaviconNotifier = Rc::new(RefCell::new(None));
        let url_notifier: UrlNotifier = Rc::new(RefCell::new(None));
        let new_tab_notifier: NewTabNotifier = Rc::new(RefCell::new(None));
        let pinned_url = if pinned {
            Some(initial_url.clone())
        } else {
            None
        };
        let title = initial_url.clone();
        let surface = browser.create_pane(
            PaneSurfaceConfig {
                initial_url: initial_url.clone(),
                muted: muted.clone(),
                handle_slot: handle_slot.clone(),
                activation_notifier: activation_notifier.clone(),
                title_notifier: title_notifier.clone(),
                favicon_notifier: favicon_notifier.clone(),
                url_notifier: url_notifier.clone(),
                new_tab_notifier: new_tab_notifier.clone(),
            },
            window,
            cx,
        )?;
        let entity = cx.new(|_| Self {
            id,
            browser,
            surface,
            current_url: initial_url,
            title,
            favicon_url: None,
            muted,
            handle_slot,
            activation_notifier,
            title_notifier,
            favicon_notifier,
            url_notifier,
            new_tab_notifier,
            active: false,
            pinned,
            pinned_url,
            _focus_subscription: None,
        });
        // WebView 本体のクリックは GPUI のマウスイベントとして伝播しないため、
        // WebView へフォーカスが移ったことを検知してアクティブ化する。
        let focus_handle = entity.read(cx).surface_focus_handle(cx);
        let weak = entity.downgrade();
        let subscription = window.on_focus_in(&focus_handle, cx, move |_window, app_cx| {
            let _ = weak.update(app_cx, |_this, cx| cx.emit(PaneEvent::Activated(id)));
        });
        entity.update(cx, |this, _cx| {
            this._focus_subscription = Some(subscription);
        });
        // ページ内クリックの通知を受けてアクティブ化する。
        let weak = entity.downgrade();
        let async_cx = cx.to_async();
        *entity.read(cx).activation_notifier.borrow_mut() = Some(Rc::new(move || {
            let weak = weak.clone();
            async_cx.update(|app_cx| {
                let _ = weak.update(app_cx, |_this, cx| cx.emit(PaneEvent::Activated(id)));
            });
        }));
        // タイトル・URL・ファビコンの変化をタブバーへ反映する。
        let weak = entity.downgrade();
        let async_cx = cx.to_async();
        *entity.read(cx).title_notifier.borrow_mut() = Some(Rc::new(move |title: String| {
            let weak = weak.clone();
            async_cx.update(|app_cx| {
                let _ = weak.update(app_cx, |this, cx| {
                    if this.title != title {
                        this.title = title;
                        cx.emit(PaneEvent::TabMetadataChanged(id));
                        cx.notify();
                    }
                });
            });
        }));
        let weak = entity.downgrade();
        let async_cx = cx.to_async();
        *entity.read(cx).url_notifier.borrow_mut() = Some(Rc::new(move |url: String| {
            let weak = weak.clone();
            async_cx.update(|app_cx| {
                let _ = weak.update(app_cx, |this, cx| {
                    if this.current_url != url {
                        this.current_url = url;
                        cx.emit(PaneEvent::TabMetadataChanged(id));
                        cx.notify();
                    }
                });
            });
        }));
        let weak = entity.downgrade();
        let async_cx = cx.to_async();
        *entity.read(cx).favicon_notifier.borrow_mut() = Some(Rc::new(move |url: String| {
            let weak = weak.clone();
            async_cx.update(|app_cx| {
                let _ = weak.update(app_cx, |this, cx| {
                    if this.favicon_url.as_deref() != Some(url.as_str()) {
                        this.favicon_url = Some(url);
                        cx.emit(PaneEvent::TabMetadataChanged(id));
                        cx.notify();
                    }
                });
            });
        }));
        // 新規ウィンドウ要求を親へ転送し、新しいタブとして開いてもらう。
        let weak = entity.downgrade();
        let async_cx = cx.to_async();
        *entity.read(cx).new_tab_notifier.borrow_mut() = Some(Rc::new(move |url: String| {
            let weak = weak.clone();
            async_cx.update(|app_cx| {
                let _ = weak.update(app_cx, |_this, cx| {
                    cx.emit(PaneEvent::NewTabRequested(url.clone()));
                });
            });
        }));
        Ok(entity)
    }

    pub fn id(&self) -> PaneId {
        self.id
    }

    pub fn is_pinned(&self) -> bool {
        self.pinned
    }

    pub fn pinned_url(&self) -> Option<&str> {
        self.pinned_url.as_deref()
    }

    pub fn current_url(&self) -> &str {
        &self.current_url
    }

    pub fn title(&self) -> &str {
        &self.title
    }

    pub fn favicon_url(&self) -> Option<&str> {
        self.favicon_url.as_deref()
    }

    pub fn is_muted(&self) -> bool {
        self.muted.get()
    }

    fn surface_focus_handle(&self, cx: &App) -> FocusHandle {
        self.surface.read(cx).focus_handle(cx)
    }

    pub fn focus_surface(&self, window: &mut Window, cx: &mut App) {
        self.surface_focus_handle(cx).focus(window, cx);
    }

    pub fn set_muted(&mut self, cx: &mut Context<Self>, muted: bool) {
        self.muted.set(muted);
        self.browser.set_muted(&self.surface, cx, muted);
        cx.notify();
    }

    pub fn refresh_url(&mut self, cx: &mut App) {
        if let Some(url) = self.browser.current_url(&self.surface, cx) {
            self.current_url = url;
        }
    }

    pub fn navigate(&mut self, cx: &mut App, url: &str) {
        self.browser.navigate(&self.surface, cx, url);
        self.current_url = url.to_string();
    }

    pub fn go_back(&self, cx: &mut App) {
        self.browser.go_back(&self.surface, cx);
    }

    pub fn go_forward(&self, cx: &mut App) {
        self.browser.go_forward(&self.surface, cx);
    }

    pub fn reload(&self, cx: &mut App) {
        self.browser.reload(&self.surface, cx);
    }

    pub fn set_visible(&self, cx: &mut App, visible: bool) {
        self.browser.set_visible(&self.surface, cx, visible);
    }

    pub fn set_active(&mut self, cx: &mut Context<Self>, active: bool) {
        if self.active != active {
            self.active = active;
            cx.notify();
        }
    }

    /// タブを閉じる前に音声を止め、ネイティブビューのハンドルを破棄する。
    ///
    /// ページ側コールバックがハンドルを保持するため、そのままでは循環参照で
    /// WebView インスタンスが残り続け、音声が流れ続けてしまう。
    pub fn teardown(&mut self, cx: &mut App) {
        self.muted.set(true);
        self.browser.set_muted(&self.surface, cx, true);
        self.browser.set_visible(&self.surface, cx, false);
        let _ = self.handle_slot.borrow_mut().take();
    }
}

impl Render for PaneView {
    fn render(&mut self, _window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let surface = div().size_full().child(self.surface.clone());
        // アクティブなペインは流光ボーダーで示し、どれが操作対象か分かるようにする。
        let inner = if self.active {
            let radius = cx.theme().radius;
            div()
                .size_full()
                .p(FLOWING_BORDER_WIDTH)
                .rounded(radius + FLOWING_BORDER_WIDTH)
                .shadow_sm()
                .with_animation(
                    ElementId::from(format!("pane-flowing-{}", self.id.0)),
                    Animation::new(FLOWING_DURATION).repeat(),
                    |this, delta| this.bg(flowing_background(delta)),
                )
                .child(
                    div()
                        .size_full()
                        .rounded(radius)
                        .overflow_hidden()
                        .bg(cx.theme().background)
                        .child(surface),
                )
                .into_any_element()
        } else {
            div()
                .size_full()
                .border_2()
                .border_color(cx.theme().border)
                .child(surface)
                .into_any_element()
        };

        div()
            .id(format!("pane-{}", self.id.0))
            .relative()
            .size_full()
            .on_mouse_down(
                MouseButton::Left,
                cx.listener(|this, _event, _window, cx| {
                    cx.emit(PaneEvent::Activated(this.id));
                }),
            )
            .child(inner)
    }
}
