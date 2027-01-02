// Blink（CEF）のブラウザを1ペイン分ホストする NSView。

#import <Cocoa/Cocoa.h>

@protocol TSVCefBrowserViewDelegate <NSObject>
- (void)cefView:(NSView *)view titleDidChange:(NSString *)title;
- (void)cefView:(NSView *)view urlDidChange:(NSString *)url isMainFrame:(BOOL)isMainFrame;
- (void)cefViewDidStartLoad:(NSView *)view;
- (void)cefViewDidFinishLoad:(NSView *)view;
- (void)cefView:(NSView *)view didFailLoadWithErrorText:(NSString *)errorText;
- (void)cefView:(NSView *)view receivedIpcMessage:(NSString *)message isMainFrame:(BOOL)isMainFrame;
- (void)cefViewDidTerminateRenderProcess:(NSView *)view;
/// ペイン内がクリックされた（選択状態にするための通知）。
- (void)cefViewDidActivate:(NSView *)view;
- (void)cefView:(NSView *)view fullscreenModeChanged:(BOOL)fullscreen;
- (void)cefView:(NSView *)view requestedNewTabForURL:(NSString *)url;
/// コンテキストメニューの表示文言を返す（同数の配列で返すこと）。
- (NSArray<NSString *> *)cefView:(NSView *)view localizedContextMenuLabels:(NSArray<NSString *> *)labels;
@end

/// 評価結果の完了通知。JSON の null は nil として渡す。
typedef void (^TSVCefEvalCompletion)(id _Nullable value);

@interface TSVCefBrowserView : NSView

@property (nullable, weak) id<TSVCefBrowserViewDelegate> delegate;

- (nonnull instancetype)initWithFrame:(NSRect)frame delegate:(id<TSVCefBrowserViewDelegate>)delegate;

- (void)loadURLString:(NSString *)urlString;
- (void)goBack;
- (void)goForward;
- (void)reload;
- (void)stopLoading;
- (void)setAudioMuted:(BOOL)muted;
/// 非表示になったペインのレンダラーを止める（WasHidden）。
- (void)setHostVisible:(BOOL)visible;
/// レンダラーへメモリ圧迫通知を送り、GC・キャッシュ解放を促す（level は moderate / critical）。
- (void)simulateMemoryPressureNotificationWithLevel:(NSString *)level;
/// レンダラーのJavaScriptヒープを強制的に解放する。
- (void)forciblyPurgeJavaScriptMemory;
/// ブラウザを強制終了する。ビュー破棄時にも同等の処理を行う。
- (void)closeBrowser;

/// メインフレームでスクリプトを評価する（結果は受け取らない）。
- (void)executeJavaScript:(NSString *)script;
/// 式形式のスクリプトを評価し、完了値（Promise の解決値も可）を返す。
- (void)evaluateJavaScript:(NSString *)script completion:(TSVCefEvalCompletion _Nullable)completion;
/// top-level await を含むスクリプトを async 関数で包んで評価し、解決値を返す。
- (void)evaluateAsyncJavaScript:(NSString *)script completion:(TSVCefEvalCompletion _Nullable)completion;

/// ドキュメント開始時に注入するスクリプト群をレンダラへ送る。
/// sources と mainFrameOnly は同数の配列で対応させる。
- (void)updateDocumentStartScripts:(NSArray<NSString *> *)sources
                    mainFrameOnly:(NSArray<NSNumber *> *)mainFrameOnly;

@property (readonly, copy, nonnull) NSString *currentURLString;
@property (readonly) BOOL isLoading;
/// CEF のホストビューへフォーカスを移す。
- (void)focusHostView;
/// 現在のファーストレスポンダがこのビューの配下か。
- (BOOL)containsFirstResponder;

@end
