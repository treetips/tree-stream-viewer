// CEF（Blink）の初期化と終了。SwiftUI のライフサイクルに合わせて外部メッセージポンプで動かす。

#import <Cocoa/Cocoa.h>

@class TSVCefBrowserView;

/// CEF が要求する NSApplication サブクラス（CefAppProtocol）。
/// Info.plist の NSPrincipalClass から生成される。
@interface TSVCefApplication : NSApplication
@end

@interface TSVCefBootstrap : NSObject

/// CEF を初期化する。テストホスト内など初期化できない環境では NO を返して何もしない。
+ (BOOL)startWithLocale:(NSString *)locale acceptLanguage:(NSString *)acceptLanguage;

/// 広告遮断に使う URL パターンを登録する（PaneScripts の AdBlockRules が正）。
+ (void)setAdBlockURLPatterns:(NSArray<NSString *> *)patterns;

/// 全ブラウザを閉じて CEF を終了する。メインスレッドからのみ呼ぶ。
+ (void)shutdown;

+ (BOOL)isStarted;

@end

/// ブラウザ識別子からビューを引く（ブラウザプロセス側コールバックの振り分け用）。
TSVCefBrowserView *_Nullable TSVCefBrowserViewForID(int browserID);
void TSVCefRegisterBrowserView(int browserID, TSVCefBrowserView *view);
void TSVCefUnregisterBrowserView(int browserID);

/// 登録済みの広告遮断パターン（ビュー側のリソース遮断で使う）。
NSArray<NSString *> *TSVCefAdBlockURLPatterns(void);

/// CEF アプリ本体を生成する（サブプロセスヘルパーからの利用。参照は呼び出し側で保持する）。
void *_Nullable TSVCefCreateApp(void);
