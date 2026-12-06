//! アプリ本体の更新状態とダイアログ。
//!
//! 通信とファイル操作は Application の port が担い、ここではアプリ本体の
//! 確認・インストール・再起動の状態を保持し、通知・About・確認ダイアログへ反映する。

use std::{path::PathBuf, sync::Arc, time::Duration};

use gpui_kit::assets::IconName;
use gpui_kit::component::{
    ActiveTheme as _, Icon, Sizable as _, WindowExt as _,
    button::{Button, ButtonVariants},
    h_flex,
    notification::Notification,
    v_flex,
};
use gpui_kit::*;

use crate::application::updates::{AppPlacement, AppUpdater, InstallEvent, UpdateInfo};
use crate::domain::app::APP_VERSION;

gpui_kit::actions!([InstallAvailableUpdates]);

/// アプリ本体のインストール処理の段階。
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum InstallPhase {
    Downloading { received: u64, total: Option<u64> },
    Verifying,
    Extracting,
    Placing,
}

impl InstallPhase {
    pub fn label(&self) -> String {
        match self {
            Self::Downloading { received, total } => match total.filter(|total| *total > 0) {
                Some(total) => format!(
                    "ダウンロード {}%",
                    ((*received as f32 / total as f32) * 100.0).clamp(0.0, 100.0) as u32
                ),
                None => "ダウンロード中".to_string(),
            },
            Self::Verifying => "ダウンロードを検証中".to_string(),
            Self::Extracting => "展開中".to_string(),
            Self::Placing => "アプリを配置中".to_string(),
        }
    }

    pub fn status_label(&self) -> &'static str {
        match self {
            Self::Downloading { .. } => "ダウンロード中",
            Self::Verifying => "ダウンロードを検証中",
            Self::Extracting => "展開中",
            Self::Placing => "アプリを配置中",
        }
    }

    pub fn percent(&self) -> Option<f32> {
        match self {
            Self::Downloading { received, total } => total
                .filter(|total| *total > 0)
                .map(|total| ((*received as f32 / total as f32) * 100.0).clamp(0.0, 100.0)),
            _ => None,
        }
    }
}

/// アプリ本体の更新確認・インストールの状態。
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum UpdateState {
    Idle,
    Checking,
    UpToDate,
    CheckFailed(String),
    Available(UpdateInfo),
    Installing(InstallPhase),
    Installed {
        app: PathBuf,
        rollback: AppPlacement,
    },
    Failed(String),
}

impl UpdateState {
    pub fn is_checking(&self) -> bool {
        matches!(self, Self::Checking)
    }

    pub fn is_installing(&self) -> bool {
        matches!(self, Self::Installing(_))
    }
}

/// 更新状態を保持し、アプリ本体の確認・インストールを調整する。
pub struct UpdateController {
    app_updater: Arc<dyn AppUpdater>,
    state: UpdateState,
    available: Option<UpdateInfo>,
    no_update_visible: bool,
    notification_dismissed: bool,
    hide_task: Option<Task<()>>,
    dialog_info: Option<UpdateInfo>,
}

impl UpdateController {
    pub fn new(app_updater: Arc<dyn AppUpdater>) -> Self {
        Self {
            app_updater,
            state: UpdateState::Idle,
            available: None,
            no_update_visible: false,
            notification_dismissed: false,
            hide_task: None,
            dialog_info: None,
        }
    }

    pub fn state(&self) -> &UpdateState {
        &self.state
    }

    pub fn is_checking(&self) -> bool {
        self.state.is_checking()
    }

    pub fn is_installing(&self) -> bool {
        self.state.is_installing()
    }

    pub fn is_busy(&self) -> bool {
        self.is_checking() || self.is_installing()
    }

    pub fn has_app_update(&self) -> bool {
        matches!(self.state, UpdateState::Available(_))
    }

    /// 更新通知を表示できるか。閉じても更新自体の状態は保持する。
    pub fn is_notification_visible(&self) -> bool {
        !self.notification_dismissed
    }

    /// 更新通知に表示する、更新ありの文案。
    pub fn available_update_label(&self) -> Option<&'static str> {
        if matches!(self.state, UpdateState::CheckFailed(_)) {
            return None;
        }
        (self.has_app_update() && self.is_notification_visible())
            .then_some("アプリの更新が有ります")
    }

    /// 更新なしの通知を出しているか。
    pub fn no_update_visible(&self) -> bool {
        self.no_update_visible
    }

    /// 起動時のアプリ更新確認。ダイアログは表示しない。
    pub fn check_background(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        if matches!(self.state, UpdateState::Idle) {
            self.spawn_app_check(window, cx);
        }
    }

    /// メニュー・Aboutからの手動確認。結果をダイアログで通知する。
    pub fn check_manually(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        if self.is_busy() || window.has_active_dialog(cx) {
            return;
        }
        if matches!(self.state, UpdateState::Installed { .. }) {
            window.push_notification(
                Notification::info("アプリの更新が完了しています。再起動してください。"),
                cx,
            );
            return;
        }

        let previous = self.state.clone();
        self.state = UpdateState::Checking;
        self.no_update_visible = false;
        self.notification_dismissed = false;
        self.cancel_hide();
        cx.notify();

        let app_updater = self.app_updater.clone();
        let (sender, receiver) = smol::channel::unbounded();
        std::thread::spawn(move || {
            let _ = sender.send_blocking(app_updater.check_for_update());
        });

        cx.spawn_in(window, async move |this, cx| {
            let result = receiver
                .recv()
                .await
                .unwrap_or_else(|error| Err(format!("更新確認を中断しました: {error}")));
            this.update_in(cx, |this, window, cx| {
                this.finish_manual_check(result, previous, window, cx);
            })
            .ok();
        })
        .detach();
    }

    fn spawn_app_check(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        self.state = UpdateState::Checking;
        self.notification_dismissed = false;
        cx.notify();

        let app_updater = self.app_updater.clone();
        let (sender, receiver) = smol::channel::unbounded();
        std::thread::spawn(move || {
            let _ = sender.send_blocking(app_updater.check_for_update());
        });

        cx.spawn_in(window, async move |this, cx| {
            let result = receiver
                .recv()
                .await
                .unwrap_or_else(|error| Err(format!("更新確認を中断しました: {error}")));
            this.update_in(cx, |this, _, cx| {
                this.finish_app_background_check(result, cx);
            })
            .ok();
        })
        .detach();
    }

    fn finish_app_background_check(
        &mut self,
        result: Result<Option<UpdateInfo>, String>,
        cx: &mut Context<Self>,
    ) {
        match result {
            Ok(Some(info)) => {
                self.available = Some(info.clone());
                self.state = UpdateState::Available(info);
            }
            Ok(None) => {
                self.available = None;
                self.state = UpdateState::UpToDate;
            }
            Err(message) => self.state = UpdateState::CheckFailed(message),
        }
        cx.notify();
    }

    fn finish_manual_check(
        &mut self,
        result: Result<Option<UpdateInfo>, String>,
        previous: UpdateState,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let error = match result {
            Ok(Some(info)) => {
                self.available = Some(info.clone());
                self.state = UpdateState::Available(info);
                None
            }
            Ok(None) => {
                self.available = None;
                self.state = UpdateState::UpToDate;
                None
            }
            Err(message) => {
                self.state = previous;
                Some(message)
            }
        };

        if let Some(message) = error {
            self.hide_notifications_after_failed_check();
            self.open_error_dialog("アップデートを確認できませんでした", &message, window, cx);
        } else if self.available_update_label().is_none() {
            self.no_update_visible = true;
            self.schedule_hide(cx);
            self.open_up_to_date_dialog(window, cx);
        } else {
            self.open_available_dialog(window, cx);
        }
        cx.notify();
    }

    /// 利用可能な更新を確認ダイアログで表示する。
    pub fn open_available_dialog(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        if self.available_update_label().is_none() || window.has_active_dialog(cx) {
            return;
        }
        let Some(info) = self.available.clone() else {
            return;
        };
        self.dialog_info = Some(info.clone());

        window.open_dialog(cx, move |dialog, _, dialog_cx| {
            dialog
                .title("アップデートが有ります")
                .width(px(520.))
                .centered()
                .child(
                    v_flex()
                        .gap_2()
                        .child(
                            div()
                                .text_sm()
                                .child(format!("アプリ: v{APP_VERSION} → v{}", info.version)),
                        )
                        .child(
                            div()
                                .text_xs()
                                .text_color(dialog_cx.theme().muted_foreground)
                                .child(
                                    "ダウンロード後にアプリを置き換えます。完了後は任意のタイミングで再起動できます。",
                                ),
                        ),
                )
                .footer(
                    h_flex()
                        .w_full()
                        .justify_end()
                        .gap_2()
                        .child(
                            Button::new("later-update")
                                .label("後で")
                                .on_click(|_, window, cx| window.close_dialog(cx)),
                        )
                        .child(
                            Button::new("install-available-updates")
                                .primary()
                                .label("インストール")
                                .on_click(|_, window, cx| {
                                    window.close_dialog(cx);
                                    window.dispatch_action(
                                        InstallAvailableUpdates.boxed_clone(),
                                        cx,
                                    );
                                }),
                        ),
                )
        });
    }

    fn open_up_to_date_dialog(&self, window: &mut Window, cx: &mut Context<Self>) {
        window.open_alert_dialog(cx, move |alert, _, _| {
            alert
                .title("お使いのアプリは最新です")
                .description(format!("現在のアプリバージョンは v{APP_VERSION} です。"))
                .show_cancel(false)
                .ok_text("閉じる")
                .on_ok(|_, _, _| true)
        });
    }

    fn open_error_dialog(
        &self,
        title: &'static str,
        message: &str,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let message = message.to_string();
        window.open_alert_dialog(cx, move |alert, _, dialog_cx| {
            alert
                .icon(
                    Icon::new(IconName::CircleAlert)
                        .small()
                        .text_color(dialog_cx.theme().danger),
                )
                .title(title)
                .description(message.clone())
                .show_cancel(false)
                .ok_text("閉じる")
                .on_ok(|_, _, _| true)
        });
    }

    /// 確認ダイアログから表示時点の更新対象を実行する。
    /// 対象が変わっていれば再確認せず、現在の更新を改めてダイアログで示す。
    pub fn install_dialog_updates(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let Some(info) = self.dialog_info.take() else {
            return;
        };
        if self.available.as_ref() != Some(&info) {
            self.open_available_dialog(window, cx);
            return;
        }
        self.start_app_install(window, cx);
    }

    fn start_app_install(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        if self.is_installing() {
            return;
        }
        let Some(info) = self.available.clone() else {
            return;
        };
        self.cancel_hide();
        self.notification_dismissed = false;
        self.state = UpdateState::Installing(InstallPhase::Downloading {
            received: 0,
            total: None,
        });
        cx.notify();

        let app_updater = self.app_updater.clone();
        let (sender, receiver) = smol::channel::unbounded();
        std::thread::spawn(move || app_updater.install_update(info, sender));

        cx.spawn_in(window, async move |this, cx| {
            let mut terminal_received = false;
            while let Ok(event) = receiver.recv().await {
                terminal_received = matches!(
                    event,
                    InstallEvent::Installed { .. }
                        | InstallEvent::Revealed { .. }
                        | InstallEvent::Failed(_)
                );
                this.update_in(cx, |this, window, cx| {
                    this.finish_app_install(event, window, cx);
                })
                .ok();
                if terminal_received {
                    break;
                }
            }
            if !terminal_received {
                this.update_in(cx, |this, window, cx| {
                    this.finish_app_install(
                        InstallEvent::Failed("アプリの更新処理が途中で終了しました。".to_string()),
                        window,
                        cx,
                    );
                })
                .ok();
            }
        })
        .detach();
    }

    /// 配置済みの新しいアプリを起動し、現在のプロセスを終了する。
    pub fn relaunch(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let UpdateState::Installed { app, rollback } = self.state.clone() else {
            return;
        };
        if let Err(message) = self.app_updater.launch_app(&app) {
            let message = match self.app_updater.restore(&rollback) {
                Ok(()) => format!("{message}（旧アプリを復元しました）"),
                Err(restore_error) => {
                    format!("{message}（旧アプリの復元に失敗しました: {restore_error}）")
                }
            };
            self.state = UpdateState::Failed(message.clone());
            self.notification_dismissed = false;
            self.open_error_dialog("再起動できませんでした", &message, window, cx);
            cx.notify();
        } else {
            cx.quit();
        }
    }

    /// 失敗した更新をやり直す。
    pub fn retry_app(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        if self.is_busy() || !matches!(self.state, UpdateState::Failed(_)) {
            return;
        }
        self.start_app_install(window, cx);
    }

    /// 失敗した更新をやり直す。
    pub fn retry(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        self.retry_app(window, cx);
    }

    fn hide_notifications_after_failed_check(&mut self) {
        self.no_update_visible = false;
        self.notification_dismissed = true;
        self.cancel_hide();
    }

    /// 更新通知を閉じる。確認中・インストール中は、進捗を失わないよう無視する。
    pub fn dismiss_notification(&mut self, cx: &mut Context<Self>) {
        if self.dismiss_notification_state() {
            cx.notify();
        }
    }

    fn dismiss_notification_state(&mut self) -> bool {
        if self.is_busy() {
            return false;
        }

        let mut changed = false;
        if matches!(self.state, UpdateState::Failed(_)) {
            self.notification_dismissed = true;
            changed = true;
        } else if matches!(self.state, UpdateState::Installed { .. }) {
            self.notification_dismissed = true;
            self.no_update_visible = false;
            self.cancel_hide();
            changed = true;
        } else if self.has_app_update() {
            self.notification_dismissed = true;
            changed = true;
        } else if self.no_update_visible && matches!(self.state, UpdateState::UpToDate) {
            self.no_update_visible = false;
            self.cancel_hide();
            changed = true;
        }

        if changed && !matches!(self.state, UpdateState::UpToDate) {
            self.no_update_visible = false;
            self.cancel_hide();
        }

        changed
    }

    fn finish_app_install(
        &mut self,
        event: InstallEvent,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        match event {
            InstallEvent::Downloading { received, total } => {
                self.state = UpdateState::Installing(InstallPhase::Downloading { received, total });
            }
            InstallEvent::Verifying => {
                self.state = UpdateState::Installing(InstallPhase::Verifying);
            }
            InstallEvent::Extracting => {
                self.state = UpdateState::Installing(InstallPhase::Extracting);
            }
            InstallEvent::Placing => {
                self.state = UpdateState::Installing(InstallPhase::Placing);
            }
            InstallEvent::Installed { app, rollback } => {
                self.state = UpdateState::Installed { app, rollback };
            }
            InstallEvent::Revealed { app } => {
                self.state = UpdateState::Idle;
                cx.reveal_path(&app);
                window.push_notification(
                    Notification::info(
                        "開発ビルドのため自動更新できません。Finderで表示したアプリを確認してください。",
                    ),
                    cx,
                );
            }
            InstallEvent::Failed(message) => {
                self.state = UpdateState::Failed(message.clone());
                self.open_error_dialog("インストールに失敗しました", &message, window, cx);
            }
        }
        cx.notify();
    }

    fn schedule_hide(&mut self, cx: &mut Context<Self>) {
        self.hide_task = Some(cx.spawn(async move |this, cx| {
            smol::Timer::after(Duration::from_secs(10)).await;
            this.update(cx, |this, cx| {
                if matches!(this.state, UpdateState::UpToDate) {
                    this.no_update_visible = false;
                    cx.notify();
                }
            })
            .ok();
        }));
    }

    fn cancel_hide(&mut self) {
        self.hide_task = None;
    }
}

#[cfg(test)]
mod tests {
    use std::path::{Path, PathBuf};
    use std::sync::Arc;

    use super::{InstallPhase, UpdateController, UpdateState};
    use crate::application::updates::{AppPlacement, AppUpdater, InstallEvent, UpdateInfo};

    struct StubUpdater;

    impl AppUpdater for StubUpdater {
        fn check_for_update(&self) -> Result<Option<UpdateInfo>, String> {
            Ok(None)
        }

        fn install_update(&self, _info: UpdateInfo, events: smol::channel::Sender<InstallEvent>) {
            let _ = events.send_blocking(InstallEvent::Failed("stub".to_string()));
        }

        fn launch_app(&self, _app: &Path) -> Result<(), String> {
            Ok(())
        }

        fn restore(&self, _placement: &AppPlacement) -> Result<(), String> {
            Ok(())
        }

        fn cleanup_backups(&self) {}
    }

    fn controller() -> UpdateController {
        UpdateController::new(Arc::new(StubUpdater))
    }

    fn info() -> UpdateInfo {
        UpdateInfo {
            version: "0.2.0".to_string(),
            url: "https://example.com/app.zip".to_string(),
            sha256: "a".repeat(64),
        }
    }

    fn installed_state() -> UpdateState {
        let app = PathBuf::from("/Applications/TreeStreamViewer.app");
        UpdateState::Installed {
            app: app.clone(),
            rollback: AppPlacement::test_for_relaunch(app),
        }
    }

    #[test]
    fn formats_download_phase() {
        let phase = InstallPhase::Downloading {
            received: 50,
            total: Some(100),
        };
        assert_eq!(phase.label(), "ダウンロード 50%");
        assert_eq!(phase.percent(), Some(50.0));

        let phase = InstallPhase::Downloading {
            received: 50,
            total: None,
        };
        assert_eq!(phase.label(), "ダウンロード中");
        assert_eq!(phase.percent(), None);
    }

    #[test]
    fn separates_download_status_from_percentage() {
        let phase = InstallPhase::Downloading {
            received: 50,
            total: Some(100),
        };
        assert_eq!(phase.status_label(), "ダウンロード中");
        assert_eq!(phase.percent(), Some(50.0));
    }

    #[test]
    fn dismisses_available_notification_without_losing_update_state() {
        let mut controller = controller();
        controller.state = UpdateState::Available(info());
        controller.available = Some(info());

        assert!(controller.dismiss_notification_state());
        assert_eq!(controller.available_update_label(), None);
        assert!(controller.has_app_update());
        assert!(matches!(controller.state, UpdateState::Available(_)));
    }

    #[test]
    fn failed_check_hides_notification_without_losing_update_state() {
        let mut controller = controller();
        controller.state = UpdateState::Available(info());
        controller.available = Some(info());
        controller.no_update_visible = true;

        controller.hide_notifications_after_failed_check();

        assert_eq!(controller.available_update_label(), None);
        assert!(!controller.no_update_visible);
        assert!(!controller.is_notification_visible());
        assert!(controller.has_app_update());
    }

    #[test]
    fn keeps_notifications_visible_while_installing() {
        let mut controller = controller();
        controller.state = UpdateState::Installing(InstallPhase::Verifying);

        assert!(!controller.dismiss_notification_state());
        assert!(controller.is_notification_visible());
    }

    #[test]
    fn dismisses_the_no_update_notification() {
        let mut controller = controller();
        controller.state = UpdateState::UpToDate;
        controller.no_update_visible = true;

        assert!(controller.dismiss_notification_state());
        assert!(!controller.no_update_visible);
    }

    #[test]
    fn dismissing_failure_does_not_reveal_a_stale_no_update_notification() {
        let mut controller = controller();
        controller.state = UpdateState::Failed("offline".to_string());
        controller.no_update_visible = true;

        assert!(controller.dismiss_notification_state());
        assert!(!controller.no_update_visible);
        assert!(!controller.is_notification_visible());
    }

    #[test]
    fn reports_installing_only_for_the_install_state() {
        let mut controller = controller();
        assert!(!controller.is_installing());
        controller.state = UpdateState::Installing(InstallPhase::Verifying);
        assert!(controller.is_installing());
    }

    #[test]
    fn installed_update_waits_for_relaunch() {
        let mut controller = controller();
        controller.state = installed_state();

        assert!(!controller.is_busy());
        assert!(!controller.is_installing());
        assert!(!controller.has_app_update());
        assert_eq!(controller.state, installed_state());
        assert!(crate::presentation::app_view::APP_UPDATE_COMPLETED_MESSAGE.contains("再起動"));
    }

    #[test]
    fn dismisses_installed_notification_without_losing_relaunch_state() {
        let mut controller = controller();
        controller.state = installed_state();

        assert!(controller.dismiss_notification_state());
        assert!(!controller.is_notification_visible());
        assert!(matches!(controller.state, UpdateState::Installed { .. }));
    }

    #[test]
    fn keeps_the_available_version() {
        let mut controller = controller();
        controller.state = UpdateState::Available(info());
        controller.available = Some(info());
        assert!(controller.has_app_update());
        assert_eq!(
            controller
                .available
                .as_ref()
                .map(|info| info.version.as_str()),
            Some("0.2.0")
        );
        assert!(
            crate::presentation::app_view::app_update_available_message("0.2.0").contains("0.2.0")
        );
    }

    #[test]
    fn labels_the_available_app_update() {
        let mut controller = controller();
        controller.state = UpdateState::Available(info());
        controller.available = Some(info());

        assert_eq!(
            controller.available_update_label(),
            Some("アプリの更新が有ります")
        );
    }
}
