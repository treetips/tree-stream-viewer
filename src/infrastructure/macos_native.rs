//! macOS の WebView 編集操作とコンテキストメニューの日本語化。

use std::{
    ffi::c_void,
    sync::{
        Once,
        atomic::{AtomicPtr, Ordering},
    },
};

use objc2::{
    MainThreadMarker,
    rc::Retained,
    runtime::{AnyClass, AnyObject, Imp, NSObjectProtocol, Sel},
    sel,
};
use objc2_app_kit::{NSApplication, NSEvent, NSMenu, NSResponder, NSView};
use objc2_foundation::NSString;

static INSTALL_MENU_LOCALIZER: Once = Once::new();
static ORIGINAL_WILL_OPEN_MENU: AtomicPtr<c_void> = AtomicPtr::new(std::ptr::null_mut());

/// WKWebView のコンテキストメニューが開く直前に、表示文言を日本語へ置き換える。
///
/// macOS の WKWebView には公開のコンテキストメニュー改変 API がないため、
/// AppKit の公開フックである willOpenMenu:withEvent: を差し替える。
/// メニュー項目のアクションやキー Equivalent は変更しない。
pub fn install_context_menu_localizer() {
    INSTALL_MENU_LOCALIZER.call_once(|| {
        // AppKit のメソッド差し替えはメインスレッドで行う。
        if MainThreadMarker::new().is_none() {
            return;
        }
        let Some(class) = AnyClass::get(c"WKWebView") else {
            return;
        };
        let Some(method) = class.instance_method(sel!(willOpenMenu:withEvent:)) else {
            return;
        };
        // SAFETY: willOpenMenu:withEvent: と置き換える関数の引数・戻り値は
        // どちらも (&AnyObject, Sel, &NSMenu, &NSEvent) -> () で一致する。
        let replacement: unsafe extern "C-unwind" fn(&AnyObject, Sel, &NSMenu, &NSEvent) =
            localized_will_open_menu;
        // SAFETY: 関数ポインタと Imp は同じ機械語ポインタ型。呼び出し規約も
        // Objective-C メソッドと同じ C-unwind で、引数・戻り値の型も一致する。
        let replacement =
            unsafe { std::mem::transmute::<*const (), Imp>(replacement as *const ()) };
        // SAFETY: 同一シグネチャのメソッド実装を WKWebView のクラスに設定する。
        let original = unsafe { method.set_implementation(replacement) };
        ORIGINAL_WILL_OPEN_MENU.store(original as *const () as *mut c_void, Ordering::Release);
    });
}

/// willOpenMenu:withEvent: の置き換え実装。
///
/// # Safety
/// Objective-C ランタイムが WKWebView のインスタンス、メニュー、イベントを
/// 対応する型で渡す。original には同一シグネチャの元実装を格納する。
unsafe extern "C-unwind" fn localized_will_open_menu(
    this: &AnyObject,
    selector: Sel,
    menu: &NSMenu,
    event: &NSEvent,
) {
    let original_ptr = ORIGINAL_WILL_OPEN_MENU.load(Ordering::Acquire);
    if !original_ptr.is_null() {
        // SAFETY: 元の willOpenMenu:withEvent: 実装を同じ引数で呼び出す。
        let original: unsafe extern "C-unwind" fn(&AnyObject, Sel, &NSMenu, &NSEvent) =
            unsafe { std::mem::transmute(original_ptr) };
        unsafe { original(this, selector, menu, event) };
    }
    localize_menu(menu);
}

fn localize_menu(menu: &NSMenu) {
    for item in menu.itemArray() {
        let action = item.action();
        let title = item.title().to_string();
        if let Some(localized) = localized_menu_title(&title, action) {
            item.setTitle(&NSString::from_str(localized));
        }
        if let Some(submenu) = item.submenu() {
            localize_menu(&submenu);
        }
    }
}

fn localized_menu_title(title: &str, action: Option<Sel>) -> Option<&'static str> {
    let action_name = action.map(|selector| selector.name().to_str().unwrap_or_default());
    match action_name {
        Some("copy:") => return Some("コピー"),
        Some("cut:") => return Some("切り取り"),
        Some("paste:") => return Some("ペースト"),
        Some("selectAll:") => return Some("すべて選択"),
        Some("undo:") => return Some("元に戻す"),
        Some("redo:") => return Some("やり直す"),
        Some("delete:") => return Some("削除"),
        _ => {}
    }
    match title {
        "Copy" => Some("コピー"),
        "Cut" => Some("切り取り"),
        "Paste" => Some("ペースト"),
        "Select All" => Some("すべて選択"),
        "Undo" => Some("元に戻す"),
        "Redo" => Some("やり直す"),
        "Delete" => Some("削除"),
        "Copy Link" | "Copy Link Address" => Some("リンクのアドレスをコピー"),
        "Open Link in New Window" => Some("新しいウィンドウでリンクを開く"),
        "Open Link in New Tab" => Some("新しいタブでリンクを開く"),
        "Open Frame in New Window" => Some("新しいウィンドウでフレームを開く"),
        "Open Frame in New Tab" => Some("新しいタブでフレームを開く"),
        "Open Image in New Window" => Some("新しいウィンドウで画像を開く"),
        "Open Image in New Tab" => Some("新しいタブで画像を開く"),
        "Open Media in New Window" => Some("新しいウィンドウで動画を開く"),
        "Open Media in New Tab" => Some("新しいタブで動画を開く"),
        "Copy Image" => Some("画像をコピー"),
        "Copy Image Address" => Some("画像のアドレスをコピー"),
        "Copy Video Address" | "Copy Media Address" => Some("動画のアドレスをコピー"),
        "Save Image As" | "Download Image" => Some("画像を保存"),
        "Download Linked File" => Some("リンク先を保存"),
        "Download Media" => Some("動画を保存"),
        "Add to Reading List" => Some("リーディングリストに追加"),
        "Reload" => Some("再読み込み"),
        "Go Back" => Some("戻る"),
        "Go Forward" => Some("進む"),
        "Inspect Element" => Some("要素を検証"),
        _ => None,
    }
}

/// WebView にフォーカスがあるとき、標準の編集ショートカットを実行する。
///
/// アプリのツールバーやアドレスバーにフォーカスがある場合は false を返し、
/// 元のイベント配送を維持する。
pub fn forward_web_editing_shortcut(chars: &str, alt: bool, shift: bool) -> bool {
    let Some(action) = web_editing_action(chars, alt, shift) else {
        return false;
    };
    let Some(marker) = MainThreadMarker::new() else {
        return false;
    };
    let app = NSApplication::sharedApplication(marker);
    let Some(responder) = app.keyWindow().and_then(|window| window.firstResponder()) else {
        return false;
    };
    if !responder_chain_contains_webview(&responder) {
        return false;
    }
    // ファーストレスポンダの WKWebView 側で編集処理を実行する。
    // SAFETY: メインスレッドから AppKit の標準アクション送信 API を呼び出す。
    unsafe { app.sendAction_to_from(action, None, None) }
}

fn web_editing_action(chars: &str, alt: bool, shift: bool) -> Option<Sel> {
    if alt {
        return None;
    }
    match (chars, shift) {
        ("v", false) => Some(sel!(paste:)),
        ("c", false) => Some(sel!(copy:)),
        ("x", false) => Some(sel!(cut:)),
        ("a", false) => Some(sel!(selectAll:)),
        ("z", false) => Some(sel!(undo:)),
        ("z" | "Z", true) => Some(sel!(redo:)),
        _ => None,
    }
}

fn responder_chain_contains_webview(responder: &NSResponder) -> bool {
    let Some(webview_class) = AnyClass::get(c"WKWebView") else {
        return false;
    };
    let mut current: Option<Retained<NSResponder>> = Some(Retained::from(responder));
    while let Some(candidate) = current {
        let object: &NSResponder = candidate.as_ref();
        if object.isKindOfClass(webview_class) {
            return true;
        }
        current = object.downcast_ref::<NSView>().and_then(|view| {
            // SAFETY: メインスレッドのレスポンダチェーンを走査しており、
            // superview が返すビューはこのスコープで Retained に保持される。
            unsafe { view.superview() }.and_then(|parent| parent.downcast::<NSResponder>().ok())
        });
    }
    false
}

#[cfg(test)]
mod tests {
    use objc2::sel;

    use super::{localized_menu_title, web_editing_action};

    #[test]
    fn editing_actions_are_localized_by_selector() {
        for (selector, expected) in [
            (sel!(copy:), "コピー"),
            (sel!(cut:), "切り取り"),
            (sel!(paste:), "ペースト"),
            (sel!(selectAll:), "すべて選択"),
            (sel!(undo:), "元に戻す"),
            (sel!(redo:), "やり直す"),
        ] {
            assert_eq!(
                localized_menu_title("Unknown", Some(selector)),
                Some(expected)
            );
        }
    }

    #[test]
    fn redo_shortcut_accepts_shifted_uppercase_character() {
        assert_eq!(web_editing_action("Z", false, true), Some(sel!(redo:)));
        assert_eq!(web_editing_action("z", false, true), Some(sel!(redo:)));
        assert_eq!(web_editing_action("Z", false, false), None);
        assert_eq!(web_editing_action("v", true, false), None);
    }

    #[test]
    fn webkit_menu_titles_are_localized() {
        for (title, expected) in [
            ("Open Link in New Window", "新しいウィンドウでリンクを開く"),
            ("Open Link in New Tab", "新しいタブでリンクを開く"),
            (
                "Open Frame in New Window",
                "新しいウィンドウでフレームを開く",
            ),
            ("Open Image in New Window", "新しいウィンドウで画像を開く"),
            ("Open Media in New Window", "新しいウィンドウで動画を開く"),
            ("Copy Image Address", "画像のアドレスをコピー"),
            ("Download Linked File", "リンク先を保存"),
        ] {
            assert_eq!(localized_menu_title(title, None), Some(expected));
        }
        assert_eq!(localized_menu_title("Unknown", None), None);
    }
}
