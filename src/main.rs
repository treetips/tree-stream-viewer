//! TreeStreamViewer — 配信を同時閲覧する副窓ツール。

mod application;
#[cfg(test)]
mod architecture;
mod composition;
mod domain;
mod infrastructure;
mod presentation;

use gpui_kit::component::TitleBar;
use gpui_kit::*;

use crate::composition::{build_app_updater, build_browser_surface, build_settings_store};
#[cfg(target_os = "macos")]
use crate::infrastructure::macos_native::{
    forward_web_editing_shortcut, install_context_menu_localizer,
};
use crate::presentation::app_view::{
    AddTab, AppView, CheckForUpdates, CloseActiveTab, FocusNextTab, FocusPreviousTab, QuitApp,
    SelectTab1, SelectTab2, SelectTab3, SelectTab4, SelectTab5, SelectTab6, SelectTab7, SelectTab8,
    SelectTab9, SelectTab10, app_menus,
};

/// Cmd+文字系のショートカットを WebView のフォーカス時にも効かせるための
/// AppKit ローカルイベントモニタを登録する。
///
/// WKWebView がキーボードフォーカスを持つと Cmd+T や Cmd+W は WebView 側に
/// 消費されて GPUI のキーバインドに届かないため、イベント配送前に横取りする。
#[cfg(target_os = "macos")]
fn install_shortcut_monitor(window: &mut Window, cx: &mut App) {
    use std::ptr::NonNull;

    use objc2_app_kit::{NSEvent, NSEventMask, NSEventModifierFlags};

    let async_cx = cx.to_async();
    let window_handle = Window::window_handle(window);
    let block = block2::RcBlock::new(move |event_ptr: NonNull<NSEvent>| -> *mut NSEvent {
        let event = unsafe { event_ptr.as_ref() };
        let flags = event.modifierFlags();
        if !flags.contains(NSEventModifierFlags::Command)
            || flags.contains(NSEventModifierFlags::Control)
        {
            return event_ptr.as_ptr();
        }
        let alt = flags.contains(NSEventModifierFlags::Option);
        let shift = flags.contains(NSEventModifierFlags::Shift);
        let chars = event
            .charactersIgnoringModifiers()
            .map(|value| value.to_string())
            .unwrap_or_default();
        if forward_web_editing_shortcut(&chars, alt, shift) {
            return std::ptr::null_mut();
        }
        let action: Option<Box<dyn Action>> = match chars.as_str() {
            "t" if !alt && !shift => Some(AddTab.boxed_clone()),
            "w" if !alt && !shift => Some(CloseActiveTab.boxed_clone()),
            "[" if alt || shift => Some(FocusPreviousTab.boxed_clone()),
            "{" if !alt => Some(FocusPreviousTab.boxed_clone()),
            "]" if alt || shift => Some(FocusNextTab.boxed_clone()),
            "}" if !alt => Some(FocusNextTab.boxed_clone()),
            "\u{F702}" if alt => Some(FocusPreviousTab.boxed_clone()),
            "\u{F703}" if alt => Some(FocusNextTab.boxed_clone()),
            "1" if !alt && !shift => Some(SelectTab1.boxed_clone()),
            "2" if !alt && !shift => Some(SelectTab2.boxed_clone()),
            "3" if !alt && !shift => Some(SelectTab3.boxed_clone()),
            "4" if !alt && !shift => Some(SelectTab4.boxed_clone()),
            "5" if !alt && !shift => Some(SelectTab5.boxed_clone()),
            "6" if !alt && !shift => Some(SelectTab6.boxed_clone()),
            "7" if !alt && !shift => Some(SelectTab7.boxed_clone()),
            "8" if !alt && !shift => Some(SelectTab8.boxed_clone()),
            "9" if !alt && !shift => Some(SelectTab9.boxed_clone()),
            "0" if !alt && !shift => Some(SelectTab10.boxed_clone()),
            _ => None,
        };
        let Some(action) = action else {
            return event_ptr.as_ptr();
        };
        async_cx.update(|cx| {
            let _ = window_handle.update(cx, |_root, window, cx| {
                window.dispatch_action(action, cx);
            });
        });
        std::ptr::null_mut()
    });
    let monitor = unsafe {
        NSEvent::addLocalMonitorForEventsMatchingMask_handler(NSEventMask::KeyDown, &block)
    };
    if let Some(monitor) = monitor {
        // アプリの寿命いっぱい登録し続けるため意図的にリークする。
        std::mem::forget(monitor);
    }
}

#[cfg(not(target_os = "macos"))]
fn install_shortcut_monitor(_window: &mut Window, _cx: &mut App) {}

fn main() {
    let browser = build_browser_surface();
    let settings_store = build_settings_store();
    let app_updater = build_app_updater();
    let updater_for_cleanup = app_updater.clone();
    std::thread::spawn(move || updater_for_cleanup.cleanup_backups());
    gpui_kit::application()
        .with_assets(gpui_kit::assets::AllAssets)
        .run(move |cx| {
            gpui_kit::init(cx);
            #[cfg(target_os = "macos")]
            install_context_menu_localizer();

            cx.on_action(|_: &QuitApp, cx| cx.quit());
            cx.on_action(|_: &CheckForUpdates, cx| {
                let Some(window) = cx.active_window() else {
                    return;
                };
                let _ = window.update(cx, |root, window, cx| {
                    let Ok(view) = root.downcast::<AppView>() else {
                        return;
                    };
                    view.update(cx, |view, cx| view.check_for_updates(window, cx));
                });
            });
            cx.bind_keys([
                KeyBinding::new("cmd-q", QuitApp, None),
                KeyBinding::new("cmd-t", AddTab, None),
                KeyBinding::new("cmd-w", CloseActiveTab, None),
                KeyBinding::new("cmd-alt-left", FocusPreviousTab, None),
                KeyBinding::new("cmd-shift-[", FocusPreviousTab, None),
                KeyBinding::new("cmd-shift-{", FocusPreviousTab, None),
                KeyBinding::new("cmd-[", FocusPreviousTab, None),
                KeyBinding::new("cmd-{", FocusPreviousTab, None),
                KeyBinding::new("cmd-alt-right", FocusNextTab, None),
                KeyBinding::new("cmd-shift-]", FocusNextTab, None),
                KeyBinding::new("cmd-shift-}", FocusNextTab, None),
                KeyBinding::new("cmd-]", FocusNextTab, None),
                KeyBinding::new("cmd-}", FocusNextTab, None),
                KeyBinding::new("cmd-1", SelectTab1, None),
                KeyBinding::new("cmd-2", SelectTab2, None),
                KeyBinding::new("cmd-3", SelectTab3, None),
                KeyBinding::new("cmd-4", SelectTab4, None),
                KeyBinding::new("cmd-5", SelectTab5, None),
                KeyBinding::new("cmd-6", SelectTab6, None),
                KeyBinding::new("cmd-7", SelectTab7, None),
                KeyBinding::new("cmd-8", SelectTab8, None),
                KeyBinding::new("cmd-9", SelectTab9, None),
                KeyBinding::new("cmd-0", SelectTab10, None),
            ]);
            cx.set_menus(app_menus());

            let browser = browser.clone();
            let settings_store = settings_store.clone();
            let app_updater = app_updater.clone();
            let options = WindowOptions {
                window_bounds: Some(WindowBounds::Windowed(Bounds::new(
                    point(px(100.), px(80.)),
                    size(px(1600.), px(1000.)),
                ))),
                window_min_size: Some(size(px(1000.), px(700.))),
                ..TitleBar::window_options()
            };

            gpui_kit::open_window(options, cx, |window, cx| {
                install_shortcut_monitor(window, cx);
                cx.new(|cx| AppView::new(window, cx, browser, settings_store, app_updater))
            })
            .expect("failed to open window");
        });
}
