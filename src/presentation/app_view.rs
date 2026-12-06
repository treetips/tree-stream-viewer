//! アプリのルートビュー。タブバーとアクティブタブ表示を組み立てる。

use std::{cell::Cell, rc::Rc, sync::Arc};

use gpui_kit::Focusable as _;
use gpui_kit::InteractiveElement as _;
use gpui_kit::assets::IconName;
use gpui_kit::component::{
    ActiveTheme as _, Disableable as _, Icon, IndexPath, Sizable as _, StyledExt as _, Theme,
    ThemeMode, WindowExt as _,
    alert::Alert,
    button::{Button, ButtonCustomVariant, ButtonVariant, ButtonVariants as _},
    h_flex,
    input::{Input, InputEvent, InputState, Textarea, TextareaState},
    link::Link,
    notification::Notification,
    progress::ProgressCircle,
    radio::Radio,
    select::{Select, SelectEvent, SelectState},
    v_flex,
};
use gpui_kit::prelude::FluentBuilder as _;
use gpui_kit::*;

use crate::application::{
    browser_surface::BrowserSurface, settings::SettingsStore, updates::AppUpdater,
};
use crate::domain::{
    app::APP_VERSION,
    grid,
    pane::{MAX_PANES, PaneId, TabPositionTarget, reorder_subtabs, tab_position_target},
    settings::AppSettings,
    url_policy,
};
use crate::presentation::flowing_light_button::{FLOWING_BLUE, FlowingLightButton};
use crate::presentation::pane_view::{PaneEvent, PaneView};
use crate::presentation::updates::controller::{
    InstallAvailableUpdates, UpdateController, UpdateState,
};

/// 言語選択肢。設定の言語インデックスと対応する。
const LANGUAGE_OPTIONS: [&str; 3] = ["自動", "日本語 (ja-JP)", "英語 (en-US)"];

/// 外観モードのインデックス（0=自動, 1=ライト, 2=ダーク）に対応するテーマモード。
///
/// 自動の場合は `None` を返し、OSの設定に従う。
fn appearance_theme_mode(index: usize) -> Option<ThemeMode> {
    match index {
        1 => Some(ThemeMode::Light),
        2 => Some(ThemeMode::Dark),
        _ => None,
    }
}

/// 文字の大きさのインデックス（0=小さい, 1=標準, 2=大きい）に対応するremサイズ（px）。
fn font_rem_size(index: usize) -> f32 {
    match index {
        0 => 14.,
        2 => 18.,
        _ => 16.,
    }
}

/// 指定した外観モードをテーマへ適用する。自動の場合はOSの設定に従う。
fn apply_appearance_index(index: usize, window: &mut Window, cx: &mut App) {
    match appearance_theme_mode(index) {
        Some(mode) => Theme::change(mode, Some(window), cx),
        None => Theme::sync_system_appearance(Some(window), cx),
    }
}

/// 指定した文字の大きさをウィンドウとテーマへ適用する。
fn apply_font_size_index(index: usize, window: &mut Window, cx: &mut App) {
    let rem = font_rem_size(index);
    window.set_rem_size(px(rem));
    Theme::update(cx, |theme| {
        theme.font_size = px(rem);
        theme.mono_font_size = px(rem * 13. / 16.);
    });
}

/// アプリのリポジトリURL。
const REPOSITORY_URL: &str = "https://github.com/treetips/tree-stream-viewer";

gpui_kit::actions!([
    QuitApp,
    CloseActiveTab,
    AddTab,
    FocusPreviousTab,
    FocusNextTab,
    SelectTab1,
    SelectTab2,
    SelectTab3,
    SelectTab4,
    SelectTab5,
    SelectTab6,
    SelectTab7,
    SelectTab8,
    SelectTab9,
    SelectTab10,
    CheckForUpdates
]);

/// メニューバーを組み立てる。
pub(crate) fn app_menus() -> [Menu; 2] {
    [
        Menu::new("TreeStreamViewer").items([
            MenuItem::action("アップデートを確認", CheckForUpdates),
            MenuItem::separator(),
            MenuItem::action("終了", QuitApp),
        ]),
        Menu::new("ファイル").items([
            MenuItem::action("URLからタブを一括追加", AddTab),
            MenuItem::action("タブを閉じる", CloseActiveTab),
        ]),
    ]
}

/// サブタブのドラッグ中に表示するドロップ位置。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct SubtabDropTarget {
    /// ドロップ先のサブタブ。
    pane_id: PaneId,
    /// その後ろへのドロップか。
    after: bool,
}

/// ドラッグ中のサブタブの見た目。
struct DraggedSubtabView {
    title: String,
}

impl Render for DraggedSubtabView {
    fn render(&mut self, _window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        div()
            .flex()
            .items_center()
            .w(px(160.))
            .h(px(24.))
            .px_2()
            .rounded(px(4.))
            .bg(cx.theme().primary)
            .text_color(cx.theme().primary_foreground)
            .child(
                div()
                    .flex_1()
                    .min_w_0()
                    .truncate()
                    .text_sm()
                    .child(self.title.clone()),
            )
    }
}

/// タブバーとアクティブタブを持つルートビュー。
pub struct AppView {
    browser: Rc<dyn BrowserSurface>,
    panes: Vec<Entity<PaneView>>,
    add_textarea: Entity<TextareaState>,
    active_pane: Option<PaneId>,
    subtabs: Vec<PaneId>,
    subtab_drop_target: Option<SubtabDropTarget>,
    next_pane_id: u64,
    settings: AppSettings,
    settings_store: Rc<dyn SettingsStore>,
    update_controller: Entity<UpdateController>,
    appearance_index: usize,
    font_size_index: usize,
    language_select: Entity<SelectState<Vec<&'static str>>>,
    pinned_url_input: Entity<InputState>,
    address_input: Entity<InputState>,
    _address_subscription: Option<Subscription>,
    _settings_subscription: Option<Subscription>,
    _language_subscription: Option<Subscription>,
    _appearance_subscription: Option<Subscription>,
    toolbar_drag_armed: bool,
    focus_handle: FocusHandle,
    _subscriptions: Vec<Subscription>,
}

impl AppView {
    pub fn new(
        window: &mut Window,
        cx: &mut Context<Self>,
        browser: Rc<dyn BrowserSurface>,
        settings_store: Rc<dyn SettingsStore>,
        app_updater: Arc<dyn AppUpdater>,
    ) -> Self {
        let settings = settings_store.load();
        let add_textarea = cx.new(|cx| {
            TextareaState::new(window, cx).placeholder(
                "https://www.youtube.com/watch?v=...\nhttps://www.youtube.com/@channel",
            )
        });
        let language_select = cx.new(|cx| {
            SelectState::new(
                vec!["自動", "日本語 (ja-JP)", "英語 (en-US)"],
                Some(IndexPath::default().row(settings.language_index)),
                window,
                cx,
            )
        });
        let pinned_url_input = cx.new(|cx| {
            InputState::new(window, cx).placeholder("https://www.youtube.com/feed/subscriptions")
        });
        let address_input = cx.new(|cx| InputState::new(window, cx).placeholder("https://..."));
        let focus_handle = cx.focus_handle();
        focus_handle.focus(window, cx);
        // 外観モードが自動のときは、OSの外観変更に追随する。
        let appearance_subscription = cx.observe_window_appearance(window, |this, window, cx| {
            if this.appearance_index == 0 {
                Theme::sync_system_appearance(Some(window), cx);
            }
        });
        let update_controller = cx.new(|_| UpdateController::new(app_updater));
        update_controller.update(cx, |controller, cx| controller.check_background(window, cx));
        let update_subscription = cx.observe(&update_controller, |_, _, cx| cx.notify());
        let mut view = Self {
            browser,
            panes: Vec::new(),
            add_textarea,
            active_pane: None,
            subtabs: Vec::new(),
            subtab_drop_target: None,
            next_pane_id: 1,
            settings,
            settings_store,
            update_controller,
            appearance_index: 0,
            font_size_index: 1,
            language_select,
            pinned_url_input,
            address_input,
            _address_subscription: None,
            _settings_subscription: None,
            _language_subscription: None,
            _appearance_subscription: Some(appearance_subscription),
            toolbar_drag_armed: false,
            focus_handle,
            _subscriptions: vec![update_subscription],
        };
        view.appearance_index = view.settings.appearance_index;
        view.font_size_index = view.settings.font_size_index;
        apply_appearance_index(view.appearance_index, window, cx);
        apply_font_size_index(view.font_size_index, window, cx);
        view.restore_pinned_panes(window, cx);
        view
    }

    /// テキストエリアの各行を開いているタブへ追加する。
    ///
    /// 各URLをグループタブのサブタブとして末尾へ追加し、
    /// 最後に追加したタブをアクティブにする。
    fn add_tabs_from_text(
        &mut self,
        text: &str,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> bool {
        let mut last_added: Option<PaneId> = None;
        for line in text.lines() {
            let trimmed = line.trim();
            if trimmed.is_empty() {
                continue;
            }
            match url_policy::normalize_user_url(trimmed) {
                Ok(url) => {
                    let created = self.create_subtab(window, cx, url);
                    if let Ok(id) = created {
                        last_added = Some(id);
                    }
                }
                Err(error) => {
                    eprintln!("[url] {error}");
                }
            }
        }
        if let Some(id) = last_added {
            self.activate_pane(id, window, cx);
            cx.notify();
            true
        } else {
            false
        }
    }

    /// 現在の設定を保存する。
    fn save_settings(&self) {
        self.settings_store.save(&self.settings);
    }
    /// メニューバー・Aboutから手動の更新確認を開始する。
    ///
    /// Aboutダイアログ表示中は先に閉じてから確認し、結果をダイアログで通知する。
    pub fn check_for_updates(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        if window.has_active_dialog(cx) {
            window.close_dialog(cx);
        }
        self.update_controller
            .update(cx, |controller, cx| controller.check_manually(window, cx));
    }

    /// 利用可能なアプリ更新の確認ダイアログを開く。
    fn open_update_dialog(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        self.update_controller.update(cx, |controller, cx| {
            controller.open_available_dialog(window, cx)
        });
    }

    /// 確認ダイアログで確定したアプリ更新を開始する。
    fn install_dialog_updates(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        self.update_controller.update(cx, |controller, cx| {
            controller.install_dialog_updates(window, cx)
        });
    }

    /// 失敗したアプリ更新をやり直す。
    fn retry_update(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        self.update_controller
            .update(cx, |controller, cx| controller.retry(window, cx));
    }

    /// ツールバー右端（設定アイコンの左）に置く更新通知（ステータスピル）。
    ///
    /// Superlogical Rex の更新通知を参考に、状態アイコン・本文・操作・閉じるを
    /// 固有サイズのカプセル内に分ける形にします。メイン領域はネイティブの
    /// WebView が覆うため、ピルはツールバー内にインラインで表示します。
    /// 表示する状態が無ければ `None` を返し、ツールバーの幅を占めません。
    fn render_update_area(&self, cx: &mut Context<Self>) -> Option<AnyElement> {
        let (state, available_label, no_update_visible, visible) = {
            let controller = self.update_controller.read(cx);
            (
                controller.state().clone(),
                controller.available_update_label(),
                controller.no_update_visible(),
                controller.is_notification_visible(),
            )
        };
        let state = if visible { state } else { UpdateState::Idle };

        let (tint, opacity, content): (Hsla, f32, AnyElement) = if state.is_checking() {
            let color = cx.theme().muted_foreground;
            (
                cx.theme().muted,
                0.12,
                h_flex()
                    .items_center()
                    .gap_2()
                    .child(
                        ProgressCircle::new("update-checking")
                            .loading(true)
                            .size_5()
                            .color(color)
                            .accessibility_label("アップデートを確認中"),
                    )
                    .child(div().text_sm().font_medium().child("アップデートを確認中"))
                    .into_any_element(),
            )
        } else if let UpdateState::Installing(phase) = &state {
            let color = cx.theme().blue;
            let percent = phase.percent();
            let mut row = h_flex()
                .items_center()
                .gap_2()
                .child(
                    ProgressCircle::new("update-install-progress")
                        .loading(percent.is_none())
                        .value(percent.unwrap_or(0.0))
                        .size_5()
                        .color(color)
                        .accessibility_label("アップデートのインストール進捗"),
                )
                .child(div().text_sm().font_medium().child(phase.status_label()));
            if let Some(percent) = percent {
                row = row.child(
                    div()
                        .min_w_10()
                        .text_right()
                        .text_sm()
                        .font_medium()
                        .text_color(cx.theme().foreground)
                        .child(format!("{percent:.0}%")),
                );
            }
            (color, 0.12, row.into_any_element())
        } else if matches!(&state, UpdateState::Failed(_)) {
            let color = cx.theme().danger;
            (
                color,
                0.12,
                h_flex()
                    .items_center()
                    .gap_2()
                    .child(Self::update_status_icon(IconName::CircleAlert, color))
                    .child(div().text_sm().font_medium().child("インストールに失敗"))
                    .child(
                        Self::update_action_button(
                            "retry-update-title",
                            "再実行",
                            ButtonVariant::Danger,
                        )
                        .on_click(cx.listener(|this, _, window, cx| {
                            this.retry_update(window, cx);
                        })),
                    )
                    .child(self.update_close_button(cx))
                    .into_any_element(),
            )
        } else if matches!(&state, UpdateState::Installed { .. }) {
            let color = cx.theme().success;
            (
                color,
                0.12,
                h_flex()
                    .items_center()
                    .gap_2()
                    .child(Self::update_status_icon(IconName::CircleCheck, color))
                    .child(
                        div()
                            .text_sm()
                            .font_medium()
                            .child("アップデートが完了しました"),
                    )
                    .child(
                        Self::update_action_button(
                            "relaunch-update-title",
                            "再起動",
                            ButtonVariant::Success,
                        )
                        .on_click(cx.listener(|this, _, window, cx| {
                            this.update_controller
                                .update(cx, |controller, cx| controller.relaunch(window, cx));
                        })),
                    )
                    .child(self.update_close_button(cx))
                    .into_any_element(),
            )
        } else if let Some(label) = available_label {
            let color = cx.theme().blue;
            (
                color,
                0.12,
                h_flex()
                    .items_center()
                    .gap_2()
                    .child(Self::update_status_icon(IconName::Download, color))
                    .child(div().text_sm().font_medium().child(label))
                    .child(
                        Self::update_action_button(
                            "update-area-install",
                            "インストール",
                            ButtonVariant::Primary,
                        )
                        .on_click(cx.listener(|this, _, window, cx| {
                            this.open_update_dialog(window, cx);
                        })),
                    )
                    .child(self.update_close_button(cx))
                    .into_any_element(),
            )
        } else if no_update_visible && visible {
            (
                cx.theme().muted,
                0.05,
                h_flex()
                    .items_center()
                    .gap_2()
                    .child(Self::update_status_icon(
                        IconName::CircleCheck,
                        cx.theme().success,
                    ))
                    .child(
                        div()
                            .text_sm()
                            .font_medium()
                            .child("アップデートは有りません"),
                    )
                    .child(self.update_close_button(cx))
                    .into_any_element(),
            )
        } else {
            return None;
        };

        Some(
            h_flex()
                .flex_shrink_0()
                .items_center()
                .gap_2()
                .px_2()
                .py_1()
                .min_h_9()
                .rounded_full()
                .border_1()
                .border_color(tint.opacity(0.35))
                .bg(tint.opacity(opacity))
                .text_color(cx.theme().foreground)
                .shadow_sm()
                .child(content)
                .into_any_element(),
        )
    }

    fn update_close_button(&self, cx: &mut Context<Self>) -> Button {
        Button::new("dismiss-update-notification")
            .small()
            .icon(IconName::Close)
            .custom(
                ButtonCustomVariant::new(cx)
                    .color(cx.theme().muted.opacity(0.6))
                    .foreground(cx.theme().foreground)
                    .hover(cx.theme().muted.opacity(0.25))
                    .active(cx.theme().muted.opacity(0.4)),
            )
            .rounded_full()
            .p_0()
            .tooltip("閉じる")
            .accessibility_label("閉じる")
            .on_click(cx.listener(|this, _, _, cx| {
                this.update_controller
                    .update(cx, |controller, cx| controller.dismiss_notification(cx));
            }))
    }

    fn update_status_icon(icon: IconName, color: Hsla) -> impl IntoElement {
        h_flex()
            .size_7()
            .flex_shrink_0()
            .justify_center()
            .rounded_full()
            .bg(color.opacity(0.18))
            .child(Icon::new(icon).text_color(color))
    }

    fn update_action_button(
        id: &'static str,
        label: &'static str,
        variant: ButtonVariant,
    ) -> Button {
        Button::new(id)
            .small()
            .with_variant(variant)
            .label(label)
            .font_semibold()
            .rounded_full()
            .shadow_none()
    }

    /// 起動時にピン留めタブを復元する。
    fn restore_pinned_panes(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        for url in self.settings.pinned_urls.clone() {
            let _ = self.add_pane_with(window, cx, url, true, true);
        }
    }

    /// ピン留めURLを追加してペインを開く。
    fn add_pinned_url(
        &mut self,
        url: String,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Result<(), String> {
        if self.settings.is_pinned(&url) {
            return Err("既にピン留めされています".to_string());
        }
        let activate = self.active_pane.is_none();
        self.add_pane_with(window, cx, url.clone(), true, activate)?;
        self.settings.pin_url(&url);
        self.save_settings();
        cx.notify();
        Ok(())
    }

    /// ピン留めURLを解除してペインを閉じる。
    fn remove_pinned_url(&mut self, url: &str, cx: &mut Context<Self>) {
        self.settings.unpin_url(url);
        self.save_settings();
        if let Some(pane) = self
            .panes
            .iter()
            .find(|pane| pane.read(cx).pinned_url() == Some(url))
            .cloned()
        {
            let id = pane.read(cx).id();
            self.close_pane_inner(id, cx, true);
        }
        cx.notify();
    }

    /// アクティブなペインを返す。
    fn active_pane_entity(&self, cx: &App) -> Option<Entity<PaneView>> {
        let active = self.active_pane?;
        self.panes
            .iter()
            .find(|pane| pane.read(cx).id() == active)
            .cloned()
    }

    /// ペインをアクティブにしてフォーカスする。
    fn activate_pane(&mut self, id: PaneId, window: &mut Window, cx: &mut Context<Self>) {
        if !self.panes.iter().any(|pane| pane.read(cx).id() == id) {
            return;
        }
        self.set_active_pane(Some(id), cx);
        if let Some(pane) = self
            .panes
            .iter()
            .find(|pane| pane.read(cx).id() == id)
            .cloned()
        {
            pane.update(cx, |view, cx| view.focus_surface(window, cx));
        }
    }

    /// タブ追加ボタンを組み立てる。強調しないときも透明な流光枠ぶんの大きさを確保する。
    ///
    /// ツールバー上のボタンは行の高さを揃えるため小さくし、
    /// 空状態の案内ボタンは大きくする。
    fn add_tab_button(
        id: &'static str,
        highlighted: bool,
        compact: bool,
        cx: &mut Context<Self>,
    ) -> FlowingLightButton {
        let mut button = Button::new(id).label("URLからタブを一括追加");

        // 流光で強調するときはプライマリの濃い塗りをやめ、淡い青の塗りにする。
        // 飽和した流光の枠が白い背景に対して際立つようにするため。
        button = if highlighted {
            let button = button
                .custom(
                    ButtonCustomVariant::new(cx)
                        .color(FLOWING_BLUE.opacity(0.18))
                        .foreground(cx.theme().foreground)
                        .hover(FLOWING_BLUE.opacity(0.28))
                        .active(FLOWING_BLUE.opacity(0.38)),
                )
                .font_semibold();
            if compact {
                button.small()
            } else {
                button.large()
            }
        } else if compact {
            button.primary().small()
        } else {
            button.primary()
        };

        FlowingLightButton::new(
            id,
            highlighted,
            button.on_click(cx.listener(|this, _event, window, cx| {
                this.show_add_tab_dialog(window, cx);
            })),
        )
    }

    /// URL入力ダイアログを表示する。確定時に各行のURLをタブとして追加する。
    pub(crate) fn show_add_tab_dialog(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let textarea = self.add_textarea.clone();
        let weak = cx.entity().downgrade();
        let focus_requested = Cell::new(false);

        window.open_dialog(cx, move |dialog, window, dialog_cx| {
            if !focus_requested.replace(true) {
                textarea.focus_handle(dialog_cx).focus(window, dialog_cx);
            }
            let confirm_textarea = textarea.clone();
            let confirm_weak = weak.clone();

            dialog
                .title("URLからタブを一括追加")
                .width(px(640.))
                .centered()
                .child(
                    v_flex()
                        .gap_2()
                        .child(
                            div()
                                .text_sm()
                                .child("URLを1行につき1つずつ入力してください"),
                        )
                        .child(Textarea::new(&textarea).h(px(140.))),
                )
                .footer(
                    h_flex()
                        .w_full()
                        .justify_end()
                        .gap_2()
                        .child(
                            Button::new("cancel-add-tab")
                                .label("キャンセル")
                                .on_click(|_, window, cx| window.close_dialog(cx)),
                        )
                        .child(
                            Button::new("confirm-add-tab")
                                .primary()
                                .label("追加")
                                .on_click(
                                    move |_: &ClickEvent, window: &mut Window, cx: &mut App| {
                                        let text = confirm_textarea.read(cx).value().to_string();
                                        let valid_count = text
                                            .lines()
                                            .filter(|line| !line.trim().is_empty())
                                            .filter(|line| {
                                                url_policy::normalize_user_url(line.trim()).is_ok()
                                            })
                                            .count();
                                        if valid_count == 0 {
                                            window.push_notification(
                                            Notification::warning(
                                                "https:// で始まるURLを1行に1件入力してください",
                                            ),
                                            cx,
                                        );
                                            return;
                                        }
                                        let confirm_weak = confirm_weak.clone();
                                        cx.defer(move |cx| {
                                            let _ =
                                                confirm_weak.update_in(cx, |this, window, cx| {
                                                    this.add_tabs_from_text(&text, window, cx);
                                                });
                                        });
                                        window.close_dialog(cx);
                                    },
                                ),
                        ),
                )
        });
    }

    /// 設定ダイアログで使う、枠で囲んだラジオ選択肢を組み立てる。
    fn settings_option<F>(
        id: &'static str,
        label: &'static str,
        icon: IconName,
        checked: bool,
        cx: &App,
        handler: F,
    ) -> impl IntoElement
    where
        F: Fn(&bool, &mut Window, &mut App) + 'static,
    {
        div()
            .flex()
            .items_center()
            .gap_1()
            .border_1()
            .border_color(cx.theme().border)
            .rounded(cx.theme().radius)
            .px_2()
            .py_1()
            .child(Icon::new(icon).size(px(16.)))
            .child(
                Radio::new(id)
                    .label(label)
                    .checked(checked)
                    .on_change(handler),
            )
    }

    /// faviconを表示する。取得できない場合は汎用アイコンへ重ねて代替する。
    fn favicon_element(
        favicon_url: Option<&str>,
        fallback_url: &str,
        cx: &App,
    ) -> impl IntoElement {
        let source = favicon_url
            .map(str::to_owned)
            .or_else(|| url_policy::favicon_url_for(fallback_url));
        div()
            .relative()
            .size(px(16.))
            .flex_shrink_0()
            .child(
                div()
                    .absolute()
                    .inset_0()
                    .flex()
                    .items_center()
                    .justify_center()
                    .text_color(cx.theme().muted_foreground)
                    .child(Icon::new(IconName::Globe).size(px(16.))),
            )
            .when_some(source, |this, source| {
                this.child(img(source).w(px(16.)).h(px(16.)))
            })
    }

    /// 設定ダイアログ内の入力に対する購読を初回表示時に用意する。
    fn ensure_settings_subscriptions(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        if self._settings_subscription.is_some() {
            return;
        }
        let pinned_input = self.pinned_url_input.clone();
        self._settings_subscription =
            Some(cx.subscribe(&pinned_input, |this, _input, event, cx| {
                if matches!(event, InputEvent::PressEnter { .. }) {
                    this.defer_add_pinned_url(cx);
                }
            }));
        let language_select = self.language_select.clone();
        self._language_subscription = Some(cx.subscribe_in(
            &language_select,
            window,
            |this, _state, event, _window, cx| {
                if let SelectEvent::Confirm(Some(value)) = event
                    && let Some(index) = LANGUAGE_OPTIONS.iter().position(|option| {
                        let selected: &str = value;
                        selected == *option
                    })
                {
                    this.settings.language_index = index;
                    this.save_settings();
                    cx.notify();
                }
            },
        ));
    }

    /// ピン留めURLの確定を、Window が必要な処理として遅延させる。
    fn defer_add_pinned_url(&mut self, cx: &mut Context<Self>) {
        let weak = cx.entity().downgrade();
        cx.defer(move |cx| {
            let _ = weak.update_in(cx, |this, window, cx| {
                this.submit_pinned_input(window, cx);
            });
        });
    }

    /// ピン留めURL入力を正規化して追加する。
    fn submit_pinned_input(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let raw = self.pinned_url_input.read(cx).value().to_string();
        if raw.trim().is_empty() {
            return;
        }
        match url_policy::normalize_user_url(&raw) {
            Ok(url) => match self.add_pinned_url(url, window, cx) {
                Ok(()) => {
                    self.pinned_url_input
                        .update(cx, |state, cx| state.set_value("", window, cx));
                }
                Err(error) => {
                    window.push_notification(Notification::warning(error), cx);
                }
            },
            Err(error) => {
                window.push_notification(Notification::warning(error), cx);
            }
        }
    }

    /// アドレスバーの購読を初回描画時に用意する。
    fn ensure_address_subscription(&mut self, cx: &mut Context<Self>) {
        if self._address_subscription.is_some() {
            return;
        }
        let address_input = self.address_input.clone();
        self._address_subscription =
            Some(cx.subscribe(&address_input, |this, _input, event, cx| {
                if matches!(event, InputEvent::PressEnter { .. }) {
                    this.defer_submit_address(cx);
                }
            }));
    }

    /// アドレスバーの確定を、Window が必要な処理として遅延させる。
    fn defer_submit_address(&mut self, cx: &mut Context<Self>) {
        let weak = cx.entity().downgrade();
        cx.defer(move |cx| {
            let _ = weak.update_in(cx, |this, window, cx| {
                this.submit_address(window, cx);
            });
        });
    }

    /// アドレスバーの入力を正規化してアクティブタブで遷移する。
    fn submit_address(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let Some(pane) = self.active_pane_entity(cx) else {
            return;
        };
        let raw = self.address_input.read(cx).value().to_string();
        match url_policy::normalize_user_url(&raw) {
            Ok(url) => {
                pane.update(cx, |view, cx| {
                    view.navigate(cx, &url.clone());
                    view.focus_surface(window, cx);
                });
                self.address_input
                    .update(cx, |state, cx| state.set_value(url, window, cx));
                cx.notify();
            }
            Err(error) => {
                window.push_notification(Notification::warning(error), cx);
            }
        }
    }

    /// 設定ダイアログを表示する。ピン留めと外観・文字の大きさは即時反映され、言語は保存のみ行う。
    pub(crate) fn show_settings_dialog(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        self.ensure_settings_subscriptions(window, cx);
        let weak = cx.entity().downgrade();
        let language_select = self.language_select.clone();
        let pinned_url_input = self.pinned_url_input.clone();

        window.open_dialog(cx, move |dialog, _window, dialog_cx| {
            let (appearance_index, font_size_index) = weak.upgrade().map_or((0, 1), |entity| {
                let view = entity.read(dialog_cx);
                (view.appearance_index, view.font_size_index)
            });
            let pinned_urls: Vec<String> = weak.upgrade().map_or_else(Vec::new, |entity| {
                entity.read(dialog_cx).settings.pinned_urls.clone()
            });

            let appearance_weak = weak.clone();
            let appearance_option = |id, label, icon, index| {
                let weak = appearance_weak.clone();
                Self::settings_option(
                    id,
                    label,
                    icon,
                    appearance_index == index,
                    dialog_cx,
                    move |checked, window, cx| {
                        if *checked {
                            let _ = weak.update(cx, |this, cx| {
                                this.appearance_index = index;
                                this.settings.appearance_index = index;
                                this.save_settings();
                                cx.notify();
                            });
                            apply_appearance_index(index, window, cx);
                        }
                    },
                )
            };
            let font_size_weak = weak.clone();
            let font_size_option = |id, label, icon, index| {
                let weak = font_size_weak.clone();
                Self::settings_option(
                    id,
                    label,
                    icon,
                    font_size_index == index,
                    dialog_cx,
                    move |checked, window, cx| {
                        if *checked {
                            let _ = weak.update(cx, |this, cx| {
                                this.font_size_index = index;
                                this.settings.font_size_index = index;
                                this.save_settings();
                                cx.notify();
                            });
                            apply_font_size_index(index, window, cx);
                        }
                    },
                )
            };

            let label = |text: &'static str| div().w(px(112.)).flex_shrink_0().text_sm().child(text);

            dialog
                .title("設定")
                .width(px(560.))
                .centered()
                .child(
                    v_flex()
                        .gap_2()
                        .child(div().font_semibold().child("ピン留め設定"))
                        .child(
                            div()
                                .border_1()
                                .border_color(dialog_cx.theme().border)
                                .rounded(dialog_cx.theme().radius)
                                .p_3()
                                .child(
                                    v_flex()
                                        .gap_2()
                                        .child(
                                            h_flex()
                                                .items_center()
                                                .gap_3()
                                                .child(
                                                    div()
                                                        .flex_1()
                                                        .min_w_0()
                                                        .child(Input::new(&pinned_url_input).small()),
                                                )
                                                .child({
                                                    let add_weak = weak.clone();
                                                    Button::new("add-pinned-url")
                                                        .primary()
                                                        .small()
                                                        .label("追加")
                                                        .on_click(move |_event, _window, cx| {
                                                            let weak = add_weak.clone();
                                                            cx.defer(move |cx| {
                                                                let _ = weak.update_in(
                                                                    cx,
                                                                    |this, window, cx| {
                                                                        this.submit_pinned_input(
                                                                            window, cx,
                                                                        );
                                                                    },
                                                                );
                                                            });
                                                        })
                                                }),
                                        )
                                        .child(
                                            div()
                                                .text_xs()
                                                .text_color(dialog_cx.theme().muted_foreground)
                                                .child(
                                                    "Enterまたは追加ボタンでピン留めします。ピン留めはタブバーの左にアイコンだけ表示されます。",
                                                ),
                                        )
                                        .children(pinned_urls.iter().map(|url| {
                                            let remove_weak = weak.clone();
                                            let url = url.clone();
                                            h_flex()
                                                .items_center()
                                                .gap_2()
                                                .child(Self::favicon_element(None, &url, dialog_cx))
                                                .child(
                                                    div()
                                                        .flex_1()
                                                        .min_w_0()
                                                        .text_sm()
                                                        .truncate()
                                                        .child(url.clone()),
                                                )
                                                .child(
                                                    Button::new(format!("remove-pinned-{url}"))
                                                        .ghost()
                                                        .small()
                                                        .icon(IconName::X)
                                                        .tooltip("ピン留めを解除")
                                                        .on_click(move |_event, _window, cx| {
                                                            let weak = remove_weak.clone();
                                                            let url = url.clone();
                                                            let _ = weak.update(cx, |this, cx| {
                                                                this.remove_pinned_url(&url, cx);
                                                            });
                                                        }),
                                                )
                                        })),
                                ),
                        )
                        .child(div().font_semibold().child("基本設定"))
                        .child(
                            div()
                                .border_1()
                                .border_color(dialog_cx.theme().border)
                                .rounded(dialog_cx.theme().radius)
                                .p_3()
                                .child(
                                    v_flex()
                                        .gap_3()
                                        .child(
                                            h_flex()
                                                .items_center()
                                                .gap_3()
                                                .child(label("外観モード"))
                                                .child(
                                                    h_flex()
                                                        .gap_2()
                                                        .child(appearance_option(
                                                            "appearance-auto",
                                                            "自動",
                                                            IconName::Monitor,
                                                            0,
                                                        ))
                                                        .child(appearance_option(
                                                            "appearance-light",
                                                            "ライト",
                                                            IconName::Sun,
                                                            1,
                                                        ))
                                                        .child(appearance_option(
                                                            "appearance-dark",
                                                            "ダーク",
                                                            IconName::Moon,
                                                            2,
                                                        )),
                                                ),
                                        )
                                        .child(
                                            h_flex()
                                                .items_center()
                                                .gap_3()
                                                .child(label("言語"))
                                                .child(
                                                    Select::new(&language_select)
                                                        .small()
                                                        .w(px(300.)),
                                                )
                                                .child(
                                                    Button::new("settings-language-info")
                                                        .ghost()
                                                        .small()
                                                        .icon(IconName::Info)
                                                        .tooltip(
                                                            "表示言語を選択します。未設定の場合はOSの言語設定に従います。",
                                                        ),
                                                ),
                                        )
                                        .child(
                                            h_flex()
                                                .items_center()
                                                .gap_3()
                                                .child(label("文字の大きさ"))
                                                .child(
                                                    h_flex()
                                                        .gap_2()
                                                        .child(font_size_option(
                                                            "font-size-small",
                                                            "小さい",
                                                            IconName::Minus,
                                                            0,
                                                        ))
                                                        .child(font_size_option(
                                                            "font-size-medium",
                                                            "標準",
                                                            IconName::Type,
                                                            1,
                                                        ))
                                                        .child(font_size_option(
                                                            "font-size-large",
                                                            "大きい",
                                                            IconName::Plus,
                                                            2,
                                                        )),
                                                ),
                                        ),
                                ),
                        ),
                )
                .footer(
                    h_flex()
                        .w_full()
                        .justify_end()
                        .gap_2()
                        .child(
                            Button::new("close-settings")
                                .label("閉じる")
                                .on_click(|_, window, cx| window.close_dialog(cx)),
                        ),
                )
        });
    }

    /// Aboutダイアログを表示する。アプリ更新の状態と操作もここから行う。
    pub(crate) fn show_about_dialog(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let weak = cx.entity().downgrade();
        window.open_dialog(cx, move |dialog, _window, dialog_cx| {
            let update_state = weak.upgrade().map_or(UpdateState::Idle, |entity| {
                entity
                    .read(dialog_cx)
                    .update_controller
                    .read(dialog_cx)
                    .state()
                    .clone()
            });
            let checking = update_state.is_checking();
            let installing = update_state.is_installing();
            let update_alert = match &update_state {
                UpdateState::Idle => None,
                UpdateState::Checking => Some(
                    Alert::info("about-app-update-alert", "アプリの更新を確認しています…").w_full(),
                ),
                UpdateState::UpToDate => {
                    Some(Alert::success("about-app-update-alert", "アプリは最新です。").w_full())
                }
                UpdateState::CheckFailed(message) => Some(
                    Alert::error(
                        "about-app-update-alert",
                        format!("アプリの更新を確認できませんでした。{message}"),
                    )
                    .w_full(),
                ),
                UpdateState::Available(info) => Some(
                    Alert::warning(
                        "about-app-update-alert",
                        app_update_available_message(&info.version),
                    )
                    .w_full(),
                ),
                UpdateState::Installing(phase) => Some(
                    Alert::info(
                        "about-app-update-alert",
                        format!("アプリをインストール中: {}", phase.label()),
                    )
                    .w_full(),
                ),
                UpdateState::Installed { .. } => Some(
                    Alert::success("about-app-update-alert", APP_UPDATE_COMPLETED_MESSAGE).w_full(),
                ),
                UpdateState::Failed(message) => Some(
                    Alert::error(
                        "about-app-update-alert",
                        format!("アプリのインストールに失敗しました。{message}"),
                    )
                    .w_full(),
                ),
            };
            let check_weak = weak.clone();
            let install_weak = weak.clone();
            let relaunch_weak = weak.clone();
            let retry_weak = weak.clone();
            let update_button = match &update_state {
                UpdateState::Available(_) => Button::new("install-app-update-about")
                    .primary()
                    .w_full()
                    .label("インストール")
                    .disabled(checking || installing)
                    .on_click(move |_, _window, cx| {
                        let _ = install_weak.update_in(cx, |this, window, cx| {
                            this.open_update_dialog(window, cx);
                        });
                    }),
                UpdateState::Installed { .. } => Button::new("relaunch-app-update-about")
                    .success()
                    .w_full()
                    .label("再起動")
                    .disabled(checking || installing)
                    .on_click(move |_, _window, cx| {
                        let _ = relaunch_weak.update_in(cx, |this, window, cx| {
                            this.update_controller
                                .update(cx, |controller, cx| controller.relaunch(window, cx));
                        });
                    }),
                UpdateState::Failed(_) => Button::new("retry-app-update-about")
                    .w_full()
                    .label("再実行")
                    .disabled(checking || installing)
                    .on_click(move |_, _window, cx| {
                        let _ = retry_weak.update_in(cx, |this, window, cx| {
                            this.retry_update(window, cx);
                        });
                    }),
                _ => Button::new("about-update-check")
                    .primary()
                    .w_full()
                    .label("アップデートを確認")
                    .loading(checking)
                    .disabled(checking || installing)
                    .on_click(move |_, _window, cx| {
                        let _ = check_weak.update_in(cx, |this, window, cx| {
                            this.check_for_updates(window, cx);
                        });
                    }),
            };

            let label =
                |text: &'static str| div().w(px(112.)).flex_shrink_0().text_sm().child(text);

            dialog
                .title("About")
                .width(px(560.))
                .centered()
                .child(
                    v_flex()
                        .gap_2()
                        .child(div().font_semibold().child("アプリケーション"))
                        .child(
                            div()
                                .border_1()
                                .border_color(dialog_cx.theme().border)
                                .rounded(dialog_cx.theme().radius)
                                .p_3()
                                .child(
                                    v_flex()
                                        .gap_3()
                                        .child(
                                            h_flex()
                                                .items_center()
                                                .gap_3()
                                                .child(
                                                    div()
                                                        .size(px(50.))
                                                        .rounded(dialog_cx.theme().radius)
                                                        .bg(dialog_cx.theme().muted)
                                                        .flex()
                                                        .items_center()
                                                        .justify_center()
                                                        .child(
                                                            Icon::new(IconName::TreePine)
                                                                .size(px(30.)),
                                                        ),
                                                )
                                                .child(
                                                    div()
                                                        .text_lg()
                                                        .font_semibold()
                                                        .child("TreeStreamViewer"),
                                                ),
                                        )
                                        .child(
                                            h_flex()
                                                .items_center()
                                                .gap_3()
                                                .child(label("バージョン"))
                                                .child(div().text_sm().child(APP_VERSION)),
                                        )
                                        .child(
                                            h_flex()
                                                .items_center()
                                                .gap_3()
                                                .child(label("GitHub"))
                                                .child(
                                                    Link::new("about-github")
                                                        .href(REPOSITORY_URL)
                                                        .child(REPOSITORY_URL),
                                                ),
                                        )
                                        .child(
                                            h_flex()
                                                .items_center()
                                                .gap_3()
                                                .child(label("Copyright"))
                                                .child(
                                                    div()
                                                        .text_sm()
                                                        .child("Copyright @2026 treetips"),
                                                ),
                                        ),
                                ),
                        )
                        .child(div().font_semibold().child("アップデート"))
                        .children(update_alert)
                        .child(update_button),
                )
                .footer(
                    h_flex().w_full().justify_end().child(
                        Button::new("close-about")
                            .label("閉じる")
                            .on_click(|_, window, cx| window.close_dialog(cx)),
                    ),
                )
        });
    }

    /// グループタブのサブタブを末尾に追加する。表示中のタブは切り替えない。
    fn create_subtab(
        &mut self,
        window: &mut Window,
        cx: &mut Context<Self>,
        url: String,
    ) -> Result<PaneId, String> {
        let id = self.add_pane_with(window, cx, url, false, false)?;
        self.subtabs.push(id);
        Ok(id)
    }

    /// Cmd+クリック等で開かれたページを、グループタブのサブタブとして末尾へ追加する。
    ///
    /// 表示中のタブは切り替えない。
    fn open_new_tab_background(
        &mut self,
        window: &mut Window,
        cx: &mut Context<Self>,
        url: String,
    ) {
        let _ = self.create_subtab(window, cx, url);
    }

    /// 表示順（ピン留め→サブタブ）のタブID一覧を返す。
    fn ordered_tab_ids(&self, cx: &App) -> Vec<PaneId> {
        let mut ids: Vec<PaneId> = self
            .panes
            .iter()
            .filter(|pane| pane.read(cx).is_pinned())
            .map(|pane| pane.read(cx).id())
            .collect();
        ids.extend(self.subtabs.iter().copied());
        ids
    }

    /// アクティブタブを失った場合の代替先を返す。
    fn fallback_active_id(&self, cx: &App) -> Option<PaneId> {
        self.subtabs
            .first()
            .copied()
            .or_else(|| self.panes.first().map(|pane| pane.read(cx).id()))
    }

    fn add_pane_with(
        &mut self,
        window: &mut Window,
        cx: &mut Context<Self>,
        url: String,
        pinned: bool,
        activate: bool,
    ) -> Result<PaneId, String> {
        if self.panes.len() >= MAX_PANES {
            return Err(format!("タブは最大{MAX_PANES}個までです"));
        }
        let id = PaneId(self.next_pane_id);
        self.next_pane_id += 1;
        let pane = PaneView::new_entity(id, url, self.browser.clone(), pinned, window, cx)?;
        let subscription = cx.subscribe(
            &pane,
            |this: &mut Self,
             _pane: Entity<PaneView>,
             event: &PaneEvent,
             cx: &mut Context<Self>| {
                match event {
                    PaneEvent::Activated(id) => this.set_active_pane(Some(*id), cx),
                    PaneEvent::TabMetadataChanged(_id) => {
                        cx.notify();
                    }
                    PaneEvent::NewTabRequested(url) => {
                        let url = url.clone();
                        let weak = cx.entity().downgrade();
                        cx.defer(move |cx| {
                            let _ = weak.update_in(cx, |this, window, cx| {
                                this.open_new_tab_background(window, cx, url.clone());
                            });
                        });
                    }
                }
            },
        );
        self._subscriptions.push(subscription);
        self.panes.push(pane);
        if activate {
            self.active_pane = Some(id);
        }
        self.apply_active(cx);
        cx.notify();
        Ok(id)
    }

    fn close_pane(&mut self, id: PaneId, cx: &mut Context<Self>) {
        self.close_pane_inner(id, cx, false);
    }

    fn close_pane_inner(&mut self, id: PaneId, cx: &mut Context<Self>, force: bool) {
        let mut was_active = false;
        if let Some(index) = self.panes.iter().position(|pane| pane.read(cx).id() == id) {
            if self.panes[index].read(cx).is_pinned() && !force {
                return;
            }
            was_active = self.active_pane == Some(id);
            let pane = self.panes[index].clone();
            pane.update(cx, |view, cx| view.teardown(cx));
            self.panes.remove(index);
            if index < self._subscriptions.len() {
                let _ = self._subscriptions.remove(index);
            }
            let mut fallback_hint: Option<PaneId> = None;
            if let Some(position) = self.subtabs.iter().position(|subtab| *subtab == id) {
                self.subtabs.remove(position);
                fallback_hint = self
                    .subtabs
                    .get(position)
                    .copied()
                    .or_else(|| self.subtabs.last().copied());
            }
            if was_active {
                self.active_pane = fallback_hint.or_else(|| self.fallback_active_id(cx));
            }
        }
        self.apply_active(cx);
        if was_active {
            // 閉じたタブがキーボードフォーカスを持っていた場合、フォーカスが
            // 失われてショートカットが効かなくなるため、次のアクティブタブへ
            // フォーカスを移す（タブが残っていなければルートへ戻す）。
            let active_id = self.active_pane;
            let weak = cx.entity().downgrade();
            cx.defer(move |cx| {
                let _ = weak.update_in(cx, |this, window, cx| {
                    if let Some(pane) = this
                        .panes
                        .iter()
                        .find(|pane| Some(pane.read(cx).id()) == active_id)
                    {
                        pane.update(cx, |view, cx| view.focus_surface(window, cx));
                    } else {
                        this.focus_handle.focus(window, cx);
                    }
                });
            });
        }
        cx.notify();
    }

    pub(crate) fn close_active_pane(&mut self, cx: &mut Context<Self>) {
        if let Some(id) = self.active_pane {
            self.close_pane(id, cx);
        }
    }

    /// Cmd+数字の位置からタブを選ぶ。ピン留めが先頭に並び、次がグループ、その後サブタブ順。
    pub(crate) fn select_tab_position(
        &mut self,
        position: usize,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let pinned_ids: Vec<PaneId> = self
            .panes
            .iter()
            .filter(|pane| pane.read(cx).is_pinned())
            .map(|pane| pane.read(cx).id())
            .collect();
        let target_id = match tab_position_target(position, pinned_ids.len(), self.subtabs.len()) {
            Some(TabPositionTarget::Pinned(index)) => pinned_ids.get(index).copied(),
            Some(TabPositionTarget::Group) => self
                .active_pane
                .filter(|id| self.subtabs.contains(id))
                .or_else(|| self.subtabs.first().copied()),
            Some(TabPositionTarget::Subtab(index)) => self.subtabs.get(index).copied(),
            None => None,
        };
        if let Some(id) = target_id {
            self.activate_pane(id, window, cx);
        }
    }

    pub(crate) fn focus_previous_tab(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        self.focus_adjacent_tab(window, cx, false);
    }

    pub(crate) fn focus_next_tab(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        self.focus_adjacent_tab(window, cx, true);
    }

    fn focus_adjacent_tab(&mut self, window: &mut Window, cx: &mut Context<Self>, forward: bool) {
        let ordered_ids = self.ordered_tab_ids(cx);
        let current = self
            .active_pane
            .and_then(|id| ordered_ids.iter().position(|ordered| *ordered == id));
        let Some(index) = crate::domain::pane::adjacent_index(current, ordered_ids.len(), forward)
        else {
            return;
        };
        let target_id = ordered_ids[index];
        self.activate_pane(target_id, window, cx);
    }

    fn set_active_pane(&mut self, id: Option<PaneId>, cx: &mut Context<Self>) {
        if let Some(id) = id
            && !self.panes.iter().any(|pane| pane.read(cx).id() == id)
        {
            return;
        }
        if self.active_pane != id {
            self.active_pane = id;
            self.apply_active(cx);
            cx.notify();
        }
    }

    fn apply_active(&mut self, cx: &mut Context<Self>) {
        let active = self.active_pane;
        let tile_mode = active.is_some_and(|id| self.subtabs.contains(&id))
            || (active.is_none() && !self.subtabs.is_empty());
        for pane in self.panes.clone() {
            let pane_id = pane.read(cx).id();
            let is_active = active == Some(pane_id);
            let visible = if tile_mode {
                !pane.read(cx).is_pinned()
            } else {
                is_active
            };
            pane.update(cx, |view, cx| {
                view.set_active(cx, is_active);
                view.set_visible(cx, visible);
            });
        }
    }
}

impl Focusable for AppView {
    fn focus_handle(&self, _cx: &App) -> FocusHandle {
        self.focus_handle.clone()
    }
}

impl Render for AppView {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        self.ensure_address_subscription(cx);

        let active_pane = self.active_pane_entity(cx);
        if let Some(pane) = &active_pane {
            pane.update(cx, |view, cx| view.refresh_url(cx));
            let url = pane.read(cx).current_url().to_string();
            let focused = self
                .address_input
                .read(cx)
                .focus_handle(cx)
                .is_focused(window);
            let current: String = self.address_input.read(cx).value().into();
            if !focused && current != url {
                self.address_input
                    .update(cx, |state, cx| state.set_value(url, window, cx));
            }
        }
        let active_id = active_pane.as_ref().map(|pane| pane.read(cx).id());
        let active_muted = active_pane
            .as_ref()
            .is_some_and(|pane| pane.read(cx).is_muted());
        let active_pinned = active_pane
            .as_ref()
            .is_some_and(|pane| pane.read(cx).is_pinned());
        let has_active = active_pane.is_some();
        let show_tiles = active_id.is_some_and(|id| self.subtabs.contains(&id))
            || (active_id.is_none() && !self.subtabs.is_empty());

        let grip = div()
            .id("toolbar-drag-grip")
            .flex_1()
            .min_w_0()
            .flex()
            .h(px(24.))
            .items_center()
            .justify_center()
            .on_mouse_down(
                MouseButton::Left,
                cx.listener(|this, _event, _window, _cx| {
                    this.toolbar_drag_armed = true;
                }),
            )
            .on_mouse_move(cx.listener(|this, event: &MouseMoveEvent, window, _cx| {
                if event.pressed_button == Some(MouseButton::Left) && this.toolbar_drag_armed {
                    this.toolbar_drag_armed = false;
                    window.start_window_move();
                }
            }))
            .on_mouse_up(
                MouseButton::Left,
                cx.listener(|this, _event, _window, _cx| {
                    this.toolbar_drag_armed = false;
                }),
            );

        let mut tab_row = h_flex().items_center().gap_1();
        for pane in self.panes.clone() {
            let view = pane.read(cx);
            if !view.is_pinned() {
                continue;
            }
            let pane_id = view.id();
            let is_active = Some(pane_id) == active_id;
            let tooltip = if view.title() == view.current_url() {
                view.pinned_url().unwrap_or(view.current_url()).to_string()
            } else {
                view.title().to_string()
            };
            let favicon = Self::favicon_element(
                view.favicon_url(),
                view.pinned_url().unwrap_or(view.current_url()),
                cx,
            );
            let button = Button::new(format!("pinned-tab-{pane_id}"))
                .ghost()
                .small()
                .child(favicon)
                .tooltip(tooltip);
            let button = if is_active { button.primary() } else { button };
            tab_row = tab_row.child(button.on_click(cx.listener(
                move |this, _event, window, cx| {
                    this.activate_pane(pane_id, window, cx);
                },
            )));
        }
        if !self.subtabs.is_empty()
            && let Some(represented_id) = active_id
                .filter(|id| self.subtabs.contains(id))
                .or_else(|| self.subtabs.first().copied())
            && let Some(pane) = self
                .panes
                .iter()
                .find(|pane| pane.read(cx).id() == represented_id)
                .cloned()
        {
            let view = pane.read(cx);
            let pane_id = view.id();
            let is_group_active = active_id.is_some_and(|id| self.subtabs.contains(&id));
            let favicon = Self::favicon_element(view.favicon_url(), view.current_url(), cx);
            let title = view.title().to_string();
            let muted = view.is_muted();
            let group_chip = div()
                .id("group-tab")
                .flex()
                .items_center()
                .gap_1()
                .w(px(200.))
                .min_w_0()
                .flex_shrink_1()
                .h(px(24.))
                .px_2()
                .rounded(px(4.))
                .cursor_pointer()
                .border_1()
                .border_color(if is_group_active {
                    cx.theme().primary
                } else {
                    cx.theme().transparent
                })
                .bg(cx.theme().muted)
                .hover(|this| this.bg(cx.theme().border))
                .child(favicon)
                .child(div().flex_1().min_w_0().truncate().text_sm().child(title))
                .child(
                    Icon::new(if muted {
                        IconName::VolumeX
                    } else {
                        IconName::Volume2
                    })
                    .size(px(14.)),
                )
                .child(
                    div()
                        .rounded(px(4.))
                        .px_1()
                        .bg(cx.theme().muted_foreground)
                        .text_color(cx.theme().background)
                        .text_xs()
                        .child(format!("{}", self.subtabs.len())),
                )
                .on_click(cx.listener(move |this, _event, window, cx| {
                    this.activate_pane(pane_id, window, cx);
                }));
            tab_row = tab_row.child(group_chip);
        }

        let mut subtab_row = h_flex().items_center().gap_1().on_drag_move(cx.listener(
            |this, event: &DragMoveEvent<PaneId>, _window, cx| {
                if !event.bounds.contains(&event.event.position)
                    && this.subtab_drop_target.take().is_some()
                {
                    cx.notify();
                }
            },
        ));
        for subtab_id in self.subtabs.clone() {
            let Some(pane) = self
                .panes
                .iter()
                .find(|pane| pane.read(cx).id() == subtab_id)
                .cloned()
            else {
                continue;
            };
            let view = pane.read(cx);
            let pane_id = view.id();
            let is_active = Some(pane_id) == active_id;
            let favicon = Self::favicon_element(view.favicon_url(), view.current_url(), cx);
            let title = view.title().to_string();
            let muted = view.is_muted();
            let drop_target = self.subtab_drop_target;
            if drop_target.is_some_and(|target| target.pane_id == pane_id && !target.after) {
                subtab_row = subtab_row.child(
                    div()
                        .w(px(2.))
                        .h(px(24.))
                        .rounded(px(1.))
                        .bg(cx.theme().primary),
                );
            }
            let chip = div()
                .id(format!("open-tab-{pane_id}"))
                .flex()
                .items_center()
                .gap_1()
                .w(px(160.))
                .min_w_0()
                .flex_shrink_1()
                .h(px(24.))
                .px_2()
                .rounded(px(4.))
                .cursor_pointer()
                .when(is_active, |this| {
                    this.bg(cx.theme().primary)
                        .text_color(cx.theme().primary_foreground)
                })
                .when(!is_active, |this| {
                    this.bg(cx.theme().muted)
                        .hover(|this| this.bg(cx.theme().border))
                })
                .child(favicon)
                .child(
                    div()
                        .flex_1()
                        .min_w_0()
                        .truncate()
                        .text_sm()
                        .child(title.clone()),
                )
                .child(
                    Icon::new(if muted {
                        IconName::VolumeX
                    } else {
                        IconName::Volume2
                    })
                    .size(px(14.)),
                )
                .child(
                    Button::new(format!("close-tab-{pane_id}"))
                        .ghost()
                        .xsmall()
                        .icon(IconName::X)
                        .tooltip("閉じる")
                        .on_click(cx.listener(move |this, _event, _window, cx| {
                            this.close_pane(pane_id, cx);
                        })),
                )
                .on_click(cx.listener(move |this, _event, window, cx| {
                    this.activate_pane(pane_id, window, cx);
                }))
                .on_drag(pane_id, {
                    let weak = cx.entity().downgrade();
                    let ghost_title = title.clone();
                    move |_dragged, _offset, _window, cx| {
                        let _ = weak.update(cx, |this, _cx| {
                            this.subtab_drop_target = None;
                        });
                        cx.new(|_| DraggedSubtabView {
                            title: ghost_title.clone(),
                        })
                    }
                })
                .on_drag_move(cx.listener(
                    move |this, event: &DragMoveEvent<PaneId>, _window, cx| {
                        if !event.bounds.contains(&event.event.position) {
                            return;
                        }
                        let dragged = *event.drag(cx);
                        let target = if dragged == pane_id {
                            None
                        } else {
                            Some(SubtabDropTarget {
                                pane_id,
                                after: event.event.position.x > event.bounds.center().x,
                            })
                        };
                        if this.subtab_drop_target != target {
                            this.subtab_drop_target = target;
                            cx.notify();
                        }
                    },
                ))
                .on_drop(cx.listener(move |this, dragged: &PaneId, _window, cx| {
                    let Some(target) = this.subtab_drop_target.take() else {
                        return;
                    };
                    if target.pane_id == pane_id
                        && reorder_subtabs(
                            &mut this.subtabs,
                            *dragged,
                            target.pane_id,
                            target.after,
                        )
                    {
                        cx.notify();
                    }
                }));
            subtab_row = subtab_row.child(chip);
            if drop_target.is_some_and(|target| target.pane_id == pane_id && target.after) {
                subtab_row = subtab_row.child(
                    div()
                        .w(px(2.))
                        .h(px(24.))
                        .rounded(px(1.))
                        .bg(cx.theme().primary),
                );
            }
        }
        let common_toolbar = h_flex()
            .items_center()
            .gap_1()
            .child(
                Button::new("common-back")
                    .ghost()
                    .small()
                    .disabled(!has_active)
                    .icon(IconName::ChevronLeft)
                    .tooltip("戻る")
                    .on_click(cx.listener(|this, _event, _window, cx| {
                        if let Some(pane) = this.active_pane_entity(cx) {
                            pane.update(cx, |view, cx| view.go_back(cx));
                        }
                    })),
            )
            .child(
                Button::new("common-forward")
                    .ghost()
                    .small()
                    .disabled(!has_active)
                    .icon(IconName::ChevronRight)
                    .tooltip("進む")
                    .on_click(cx.listener(|this, _event, _window, cx| {
                        if let Some(pane) = this.active_pane_entity(cx) {
                            pane.update(cx, |view, cx| view.go_forward(cx));
                        }
                    })),
            )
            .child(
                Button::new("common-reload")
                    .ghost()
                    .small()
                    .disabled(!has_active)
                    .icon(IconName::RotateCw)
                    .tooltip("再読込")
                    .on_click(cx.listener(|this, _event, _window, cx| {
                        if let Some(pane) = this.active_pane_entity(cx) {
                            pane.update(cx, |view, cx| view.reload(cx));
                        }
                    })),
            )
            .child(
                div()
                    .w(px(320.))
                    .min_w(px(160.))
                    .max_w(px(320.))
                    .flex_shrink_1()
                    .child(
                        Input::new(&self.address_input)
                            .small()
                            .aria_label("アドレスバー"),
                    ),
            )
            .child(
                Button::new("common-mute")
                    .ghost()
                    .small()
                    .disabled(!has_active)
                    .icon(if active_muted {
                        IconName::VolumeX
                    } else {
                        IconName::Volume2
                    })
                    .tooltip(if active_muted {
                        "音声ON"
                    } else {
                        "ミュート"
                    })
                    .on_click(cx.listener(|this, _event, _window, cx| {
                        if let Some(pane) = this.active_pane_entity(cx) {
                            let next = !pane.read(cx).is_muted();
                            pane.update(cx, |view, cx| view.set_muted(cx, next));
                        }
                        cx.notify();
                    })),
            )
            .child(
                Button::new("common-close")
                    .ghost()
                    .small()
                    .disabled(!has_active || active_pinned)
                    .icon(IconName::X)
                    .tooltip(if active_pinned {
                        "ピン留め中は閉じられません"
                    } else {
                        "閉じる"
                    })
                    .on_click(cx.listener(|this, _event, _window, cx| {
                        this.close_active_pane(cx);
                    })),
            );

        tab_row = tab_row
            .child(Self::add_tab_button(
                "add-tab",
                self.panes.is_empty(),
                true,
                cx,
            ))
            .child(common_toolbar)
            .child(grip)
            .children(self.render_update_area(cx))
            .child(
                Button::new("settings")
                    .ghost()
                    .small()
                    .icon(IconName::Settings)
                    .tooltip("設定")
                    .on_click(cx.listener(|this, _event, window, cx| {
                        this.show_settings_dialog(window, cx);
                    })),
            )
            .child(
                Button::new("about")
                    .ghost()
                    .small()
                    .icon(IconName::Info)
                    .tooltip("About")
                    .on_click(cx.listener(|this, _event, window, cx| {
                        this.show_about_dialog(window, cx);
                    })),
            );

        let mut tab_bar = v_flex()
            .px_2()
            .py_1()
            .pl(px(84.))
            .bg(cx.theme().background)
            .child(tab_row);
        if !self.subtabs.is_empty() {
            tab_bar = tab_bar.child(
                h_flex()
                    .items_center()
                    .gap_1()
                    .px_2()
                    .py_1()
                    .child(subtab_row)
                    .child(
                        Button::new("add-subtab")
                            .ghost()
                            .small()
                            .icon(IconName::Plus)
                            .tooltip("URLからタブを一括追加")
                            .on_click(cx.listener(|this, _event, window, cx| {
                                this.show_add_tab_dialog(window, cx);
                            })),
                    ),
            );
        }
        let tab_bar = tab_bar.child(div().h(px(1.)).bg(cx.theme().border));

        let main_area = if self.panes.is_empty() {
            div()
                .flex_1()
                .min_h_0()
                .flex()
                .items_center()
                .justify_center()
                .bg(cx.theme().muted)
                .child(Self::add_tab_button("add-tab-empty", true, false, cx))
        } else if show_tiles {
            let sub_panes: Vec<Entity<PaneView>> = self
                .subtabs
                .iter()
                .filter_map(|id| {
                    self.panes
                        .iter()
                        .find(|pane| pane.read(cx).id() == *id)
                        .cloned()
                })
                .collect();
            let mut columns_row = div().flex().flex_row().flex_1().min_h_0().gap_1();
            for column in grid::layout(sub_panes.len()) {
                let mut column_element =
                    div().flex().flex_col().flex_1().min_w_0().min_h_0().gap_1();
                for cell in column {
                    if let Some(pane) = sub_panes.get(cell.tab_index) {
                        let mut cell_element = div().flex_1().min_h_0();
                        if cell.row_span > 1 {
                            cell_element = cell_element.flex_grow(cell.row_span as f32);
                        }
                        column_element =
                            column_element.child(cell_element.min_w_0().child(pane.clone()));
                    }
                }
                columns_row = columns_row.child(column_element);
            }
            div()
                .flex()
                .flex_col()
                .flex_1()
                .min_h_0()
                .gap_1()
                .p_1()
                .bg(cx.theme().muted)
                .child(columns_row)
        } else if let Some(pane) = active_pane {
            div().flex_1().min_h_0().child(pane)
        } else {
            div().flex_1().min_h_0().bg(cx.theme().muted)
        };

        v_flex()
            .size_full()
            .track_focus(&self.focus_handle)
            .on_action(cx.listener(|this, _: &AddTab, window, cx| {
                this.show_add_tab_dialog(window, cx);
            }))
            .on_action(cx.listener(|this, _: &CloseActiveTab, _window, cx| {
                this.close_active_pane(cx);
            }))
            .on_action(cx.listener(|this, _: &FocusPreviousTab, window, cx| {
                this.focus_previous_tab(window, cx);
            }))
            .on_action(cx.listener(|this, _: &FocusNextTab, window, cx| {
                this.focus_next_tab(window, cx);
            }))
            .on_action(cx.listener(|this, _: &SelectTab1, window, cx| {
                this.select_tab_position(1, window, cx);
            }))
            .on_action(cx.listener(|this, _: &SelectTab2, window, cx| {
                this.select_tab_position(2, window, cx);
            }))
            .on_action(cx.listener(|this, _: &SelectTab3, window, cx| {
                this.select_tab_position(3, window, cx);
            }))
            .on_action(cx.listener(|this, _: &SelectTab4, window, cx| {
                this.select_tab_position(4, window, cx);
            }))
            .on_action(cx.listener(|this, _: &SelectTab5, window, cx| {
                this.select_tab_position(5, window, cx);
            }))
            .on_action(cx.listener(|this, _: &SelectTab6, window, cx| {
                this.select_tab_position(6, window, cx);
            }))
            .on_action(cx.listener(|this, _: &SelectTab7, window, cx| {
                this.select_tab_position(7, window, cx);
            }))
            .on_action(cx.listener(|this, _: &SelectTab8, window, cx| {
                this.select_tab_position(8, window, cx);
            }))
            .on_action(cx.listener(|this, _: &SelectTab9, window, cx| {
                this.select_tab_position(9, window, cx);
            }))
            .on_action(cx.listener(|this, _: &SelectTab10, window, cx| {
                this.select_tab_position(10, window, cx);
            }))
            .on_action(
                cx.listener(|this, _: &InstallAvailableUpdates, window, cx| {
                    this.install_dialog_updates(window, cx);
                }),
            )
            .child(tab_bar)
            .child(main_area)
    }
}

pub(crate) const APP_UPDATE_COMPLETED_MESSAGE: &str =
    "アプリの更新が完了しました。再起動すると適用されます。";

pub(crate) fn app_update_available_message(version: &str) -> String {
    format!("アプリを v{version} にアップデートできます。")
}

#[cfg(test)]
mod tests {
    use gpui_kit::component::ThemeMode;

    use super::{appearance_theme_mode, font_rem_size};

    #[test]
    fn appearance_index_maps_to_theme_mode() {
        assert_eq!(appearance_theme_mode(0), None);
        assert_eq!(appearance_theme_mode(1), Some(ThemeMode::Light));
        assert_eq!(appearance_theme_mode(2), Some(ThemeMode::Dark));
        assert_eq!(appearance_theme_mode(9), None);
    }

    #[test]
    fn font_size_index_maps_to_rem_size() {
        assert_eq!(font_rem_size(0), 14.);
        assert_eq!(font_rem_size(1), 16.);
        assert_eq!(font_rem_size(2), 18.);
        assert_eq!(font_rem_size(9), 16.);
    }
}
