// Blink（CEF）のブラウザを1ペイン分ホストする NSView の実装。
// ナビゲーション・ミュート・スクリプト評価・ページ通知を Swift 側へ橋渡しする。

#import "TSVCefBrowserView.h"
#import "TSVCefBootstrap.h"

#include <string>
#include <vector>

#include "include/cef_browser.h"
#include "include/cef_client.h"
#include "include/cef_display_handler.h"
#include "include/cef_download_handler.h"
#include "include/cef_frame.h"
#include "include/cef_life_span_handler.h"
#include "include/cef_load_handler.h"
#include "include/cef_process_message.h"
#include "include/cef_request.h"
#include "include/cef_request_handler.h"
#include "include/cef_resource_request_handler.h"
#include "include/cef_command_ids.h"
#include "include/cef_context_menu_handler.h"
#include "include/cef_devtools_message_observer.h"
#include "include/cef_menu_model.h"
#include "include/cef_registration.h"
#include "include/cef_v8.h"

@interface TSVCefBrowserView (TSVCefInternal)
- (void)tsv_handleIpcMessage:(NSString *)message isMainFrame:(BOOL)isMainFrame;
- (BOOL)tsv_isIntentionallyClosed;
- (void)tsv_handleRenderProcessTerminated;
- (void)tsv_sendPendingScriptsIfNeeded;
- (void)tsv_executeLateDocumentStartScripts;
- (void)tsv_handleDevToolsMessage:(NSString *)message;
- (void)tsv_handleBrowserCreated:(CefRefPtr<CefBrowser>)browser;
- (void)tsv_handleBrowserClosed:(int)browserID;
@end

namespace {

std::string TSVStdString(NSString *value) {
  return value ? std::string(value.UTF8String) : std::string();
}

NSString *TSVNSString(const CefString &value) {
  return [NSString stringWithUTF8String:value.ToString().c_str()];
}

NSMutableSet<TSVCefBrowserView *> *TSVRetainedClosingViews() {
  static NSMutableSet<TSVCefBrowserView *> *views;
  static dispatch_once_t onceToken;
  dispatch_once(&onceToken, ^{
    views = [NSMutableSet set];
  });
  return views;
}

NSString *TSVHostOfURLString(NSString *urlString) {
  NSURLComponents *components = [NSURLComponents componentsWithString:urlString];
  return components.host.lowercaseString;
}

NSArray<NSRegularExpression *> *TSVAdBlockRegexes() {
  static NSArray<NSRegularExpression *> *regexes;
  static dispatch_once_t onceToken;
  dispatch_once(&onceToken, ^{
    NSMutableArray<NSRegularExpression *> *list = [NSMutableArray array];
    for (NSString *pattern in TSVCefAdBlockURLPatterns()) {
      NSRegularExpression *regex = [NSRegularExpression regularExpressionWithPattern:pattern options:0 error:nil];
      if (regex) {
        [list addObject:regex];
      }
    }
    regexes = [list copy];
  });
  return regexes;
}

bool TSVIsAllowedURL(const std::string &url) {
  if (url == "about:blank") {
    return true;
  }
  // https のみ許可する（Domain の URLPolicy.isAllowedNavigation と同期する）。
  size_t schemeEnd = url.find("://");
  if (schemeEnd == std::string::npos || schemeEnd == 0) {
    return false;
  }
  std::string scheme = url.substr(0, schemeEnd);
  for (char &c : scheme) {
    c = static_cast<char>(tolower(static_cast<unsigned char>(c)));
  }
  if (scheme != "https") {
    return false;
  }
  size_t hostStart = schemeEnd + 3;
  size_t hostEnd = url.find('/', hostStart);
  std::string host = url.substr(hostStart, hostEnd == std::string::npos
                                                ? std::string::npos
                                                : hostEnd - hostStart);
  return !host.empty();
}


class TSVResourceRequestHandler : public CefResourceRequestHandler {
 public:
  ReturnValue OnBeforeResourceLoad(CefRefPtr<CefBrowser> /*browser*/,
                                   CefRefPtr<CefFrame> /*frame*/,
                                   CefRefPtr<CefRequest> request,
                                   CefRefPtr<CefCallback> /*callback*/) override {
    if (request->GetResourceType() == RT_MAIN_FRAME) {
      return RV_CONTINUE;
    }
    NSString *urlString = TSVNSString(request->GetURL());
    NSString *firstParty = TSVNSString(request->GetFirstPartyForCookies());
    NSString *host = TSVHostOfURLString(urlString);
    NSString *firstPartyHost = TSVHostOfURLString(firstParty);
    BOOL thirdParty = !firstPartyHost.length || ![host isEqualToString:firstPartyHost];
    if (!thirdParty) {
      return RV_CONTINUE;
    }
    for (NSRegularExpression *regex in TSVAdBlockRegexes()) {
      if ([regex firstMatchInString:urlString options:0 range:NSMakeRange(0, urlString.length)]) {
        return RV_CANCEL;
      }
    }
    return RV_CONTINUE;
  }

 private:
  IMPLEMENT_REFCOUNTING(TSVResourceRequestHandler);
};

class TSVClient;
struct TSVImpl {
  CefRefPtr<CefBrowser> browser;
  CefRefPtr<TSVClient> client;
  CefRefPtr<CefRegistration> devToolsRegistration;
  __strong NSMutableDictionary<NSNumber *, TSVCefEvalCompletion> *pending;
  int64_t nextEvalID = 1;
  BOOL closed = NO;
  BOOL creationRequested = NO;
  __strong NSString *pendingURL;
  __strong NSArray<NSString *> *pendingSources;
  BOOL didExecuteLateScripts;
  __strong id mouseMonitor;
  __strong NSArray<NSNumber *> *pendingFlags;
  BOOL hasPendingScripts = NO;
};

constexpr int kOpenLinkInNewTabCommandId = MENU_ID_USER_FIRST;
constexpr int kCopyLinkURLCommandId = MENU_ID_USER_FIRST + 1;

class TSVClient : public CefClient,
                  public CefLifeSpanHandler,
                  public CefDisplayHandler,
                  public CefLoadHandler,
                  public CefRequestHandler,
                  public CefDownloadHandler,
                  public CefDevToolsMessageObserver,
                  public CefContextMenuHandler {
 public:
  explicit TSVClient(TSVCefBrowserView *view) : view_(view) {}

  CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
  CefRefPtr<CefDisplayHandler> GetDisplayHandler() override { return this; }
  CefRefPtr<CefLoadHandler> GetLoadHandler() override { return this; }
  CefRefPtr<CefRequestHandler> GetRequestHandler() override { return this; }
  CefRefPtr<CefDownloadHandler> GetDownloadHandler() override { return this; }
  CefRefPtr<CefContextMenuHandler> GetContextMenuHandler() override { return this; }

  // CefLifeSpanHandler
  void OnAfterCreated(CefRefPtr<CefBrowser> browser) override {
    if (view_) {
      [view_ tsv_handleBrowserCreated:browser];
    } else {
      // 作成前にビューが閉じられた場合は、孤児化させず即座に閉じる。
      browser->GetHost()->CloseBrowser(true);
    }
  }

  bool DoClose(CefRefPtr<CefBrowser> browser) override {
    // 意図的なクローズ（closeBrowser 経由）のときだけここで閉じる。Alloy の子ビューとして
    // 埋め込んでいるため false を返すと CEF が親のトップレベルウィンドウへ close 通知を送ってしまう。
    // 意図的でないクローズ（JS の window.close 等）は従来どおり false で親へ通知する。
    if (!view_ || ![view_ tsv_isIntentionallyClosed]) {
      return false;
    }
    if (NSView *hostView = (__bridge NSView *)browser->GetHost()->GetWindowHandle()) {
      [hostView removeFromSuperview];
    }
    return true;
  }

  void OnBeforeClose(CefRefPtr<CefBrowser> browser) override {
    // Detach していないため view_ は有効。クローズ完了はここで確定させる。
    TSVCefBrowserView *view = view_ ? view_ : TSVCefBrowserViewForID(browser->GetIdentifier());
    TSVCefUnregisterBrowserView(browser->GetIdentifier());
    if (view) {
      [view tsv_handleBrowserClosed:browser->GetIdentifier()];
    }
  }

  bool OnBeforePopup(CefRefPtr<CefBrowser> /*browser*/,
                     CefRefPtr<CefFrame> /*frame*/,
                     int /*popup_id*/,
                     const CefString &target_url,
                     const CefString & /*target_frame_name*/,
                     WindowOpenDisposition /*target_disposition*/,
                     bool /*user_gesture*/,
                     const CefPopupFeatures & /*popupFeatures*/,
                     CefWindowInfo & /*windowInfo*/,
                     CefRefPtr<CefClient> & /*client*/,
                     CefBrowserSettings & /*settings*/,
                     CefRefPtr<CefDictionaryValue> & /*extra_info*/,
                     bool * /*no_javascript_access*/) override {
    if (view_) {
      [view_.delegate cefView:view_ requestedNewTabForURL:TSVNSString(target_url)];
    }
    return true;
  }

  // CefDisplayHandler
  void OnTitleChange(CefRefPtr<CefBrowser> /*browser*/,
                     const CefString &title) override {
    if (view_) {
      [view_.delegate cefView:view_ titleDidChange:TSVNSString(title)];
    }
  }

  void OnAddressChange(CefRefPtr<CefBrowser> /*browser*/,
                       CefRefPtr<CefFrame> frame,
                       const CefString &url) override {
    if (view_) {
      [view_.delegate cefView:view_ urlDidChange:TSVNSString(url) isMainFrame:frame->IsMain()];
    }
  }

  void OnFullscreenModeChange(CefRefPtr<CefBrowser> /*browser*/, bool fullscreen) override {
    if (view_) {
      [view_.delegate cefView:view_ fullscreenModeChanged:fullscreen];
    }
  }

  // CefLoadHandler
  void OnLoadStart(CefRefPtr<CefBrowser> /*browser*/,
                   CefRefPtr<CefFrame> frame,
                   TransitionType /*transition_type*/) override {
    if (view_ && frame->IsMain()) {
      // サイトごとにレンダラが差し替わるため、開始のたびに開始時スクリプトを再送する。
      [view_ tsv_sendPendingScriptsIfNeeded];
      [view_.delegate cefViewDidStartLoad:view_];
    }
  }

  void OnLoadEnd(CefRefPtr<CefBrowser> /*browser*/,
                 CefRefPtr<CefFrame> frame,
                 int /*httpStatusCode*/) override {
    if (view_ && frame->IsMain()) {
      [view_ tsv_executeLateDocumentStartScripts];
      [view_.delegate cefViewDidFinishLoad:view_];
    }
  }

  void OnLoadError(CefRefPtr<CefBrowser> /*browser*/,
                   CefRefPtr<CefFrame> frame,
                   ErrorCode errorCode,
                   const CefString &errorText,
                   const CefString & /*failedUrl*/) override {
    if (!view_ || !frame->IsMain()) {
      return;
    }
    // ERR_ABORTED はキャンセルされた遷移の通知であり、失敗としては扱わない。
    if (errorCode == ERR_ABORTED) {
      return;
    }
    [view_.delegate cefView:view_ didFailLoadWithErrorText:TSVNSString(errorText)];
  }

  bool OnOpenURLFromTab(CefRefPtr<CefBrowser> /*browser*/,
                        CefRefPtr<CefFrame> /*frame*/,
                        const CefString &target_url,
                        WindowOpenDisposition target_disposition,
                        bool /*user_gesture*/) override {
    switch (target_disposition) {
      case CEF_WOD_NEW_FOREGROUND_TAB:
      case CEF_WOD_NEW_BACKGROUND_TAB:
      case CEF_WOD_NEW_POPUP:
      case CEF_WOD_NEW_WINDOW:
      case CEF_WOD_SINGLETON_TAB:
      case CEF_WOD_OFF_THE_RECORD:
        // Cmd+クリック・中クリック・コンテキストメニューの新規タブ要求は新しいタブで開き、
        // 現在のページでの遷移は取り消す。
        if (view_ && TSVIsAllowedURL(target_url.ToString())) {
          [view_.delegate cefView:view_ requestedNewTabForURL:TSVNSString(target_url)];
        }
        return true;
      default:
        return false;
    }
  }

  // CefRequestHandler
  bool OnBeforeBrowse(CefRefPtr<CefBrowser> /*browser*/,
                      CefRefPtr<CefFrame> frame,
                      CefRefPtr<CefRequest> request,
                      bool /*user_gesture*/,
                      bool /*is_redirect*/) override {
    return !TSVIsAllowedURL(request->GetURL().ToString());
  }

  void OnRenderProcessTerminated(CefRefPtr<CefBrowser> /*browser*/,
                                 TerminationStatus /*status*/,
                                 int /*error_code*/,
                                 const CefString & /*error_string*/) override {
    if (view_) {
      [view_ tsv_handleRenderProcessTerminated];
    }
  }

  CefRefPtr<CefResourceRequestHandler> GetResourceRequestHandler(
      CefRefPtr<CefBrowser> /*browser*/,
      CefRefPtr<CefFrame> /*frame*/,
      CefRefPtr<CefRequest> /*request*/,
      bool /*is_navigation*/,
      bool /*is_download*/,
      const CefString & /*request_initiator*/,
      bool & /*disable_default_handling*/) override {
    return new TSVResourceRequestHandler();
  }

  // CefDevToolsMessageObserver
  bool OnDevToolsMessage(CefRefPtr<CefBrowser> /*browser*/,
                         const void *message,
                         size_t message_size) override {
    if (!view_) {
      return false;
    }
    NSString *json = [[NSString alloc] initWithBytes:message length:message_size encoding:NSUTF8StringEncoding];
    [view_ tsv_handleDevToolsMessage:json];
    return true;
  }

  // CefClient（ブラウザプロセス側でレンダラからの通知を受ける）
  bool OnProcessMessageReceived(CefRefPtr<CefBrowser> browser,
                                CefRefPtr<CefFrame> frame,
                                CefProcessId /*source_process*/,
                                CefRefPtr<CefProcessMessage> message) override {
    if (message->GetName() != "TsvPostMessage" || !view_) {
      return false;
    }
    std::string text = message->GetArgumentList()->GetString(0).ToString();
    const std::string prefix = "__tsv_ipc__:";
    if (text.rfind(prefix, 0) != 0) {
      return true;
    }
    NSString *payload = [NSString stringWithUTF8String:text.substr(prefix.size()).c_str()];
    [view_ tsv_handleIpcMessage:payload isMainFrame:frame->IsMain()];
    return true;
  }

  bool OnContextMenuCommand(CefRefPtr<CefBrowser> /*browser*/,
                            CefRefPtr<CefFrame> /*frame*/,
                            CefRefPtr<CefContextMenuParams> params,
                            int command_id,
                            EventFlags /*event_flags*/) override {
    if (command_id == kOpenLinkInNewTabCommandId && view_) {
      [view_.delegate cefView:view_ requestedNewTabForURL:TSVNSString(params->GetLinkUrl())];
      return true;
    }
    if (command_id == kCopyLinkURLCommandId) {
      NSString *urlString = TSVNSString(params->GetLinkUrl());
      if (urlString.length > 0) {
        NSPasteboard *pasteboard = [NSPasteboard generalPasteboard];
        [pasteboard clearContents];
        [pasteboard setString:urlString forType:NSPasteboardTypeString];
      }
      return true;
    }
    return false;
  }

  // CefContextMenuHandler
  void OnBeforeContextMenu(CefRefPtr<CefBrowser> /*browser*/,
                           CefRefPtr<CefFrame> /*frame*/,
                           CefRefPtr<CefContextMenuParams> params,
                           CefRefPtr<CefMenuModel> model) override {
    // リンク上では「新しいタブで開く」と「リンクのURLをコピー」を保証する
    // （既定メニューに無い場合は先頭に追加する）。
    if (TSVIsAllowedURL(params->GetLinkUrl().ToString())) {
      bool hasOpenNewTab = false;
      bool hasCopyLinkURL = false;
      for (size_t i = 0; i < model->GetCount(); ++i) {
        if (model->GetCommandIdAt(i) == IDC_CONTENT_CONTEXT_OPENLINKNEWTAB) {
          hasOpenNewTab = true;
        }
        if (model->GetCommandIdAt(i) == IDC_CONTENT_CONTEXT_COPYLINKLOCATION ||
            model->GetCommandIdAt(i) == kCopyLinkURLCommandId) {
          hasCopyLinkURL = true;
        }
      }
      // 英語ラベルで挿入し、後段の統一ローカライズ処理に翻訳を委ねる。
      if (!hasCopyLinkURL) {
        model->InsertItemAt(0, kCopyLinkURLCommandId, CefString("Copy link URL"));
      }
      if (!hasOpenNewTab) {
        model->InsertItemAt(0, kOpenLinkInNewTabCommandId, CefString("Open link in new tab"));
      }
    }
    if (!view_ || ![view_.delegate respondsToSelector:@selector(cefView:localizedContextMenuLabels:)]) {
      return;
    }
    NSMutableArray<NSString *> *labels = [NSMutableArray array];
    NSMutableArray<NSNumber *> *indexes = [NSMutableArray array];
    for (size_t i = 0; i < model->GetCount(); ++i) {
      if (model->GetTypeAt(i) == MENUITEMTYPE_SEPARATOR) {
        continue;
      }
      [labels addObject:TSVNSString(model->GetLabelAt(i))];
      [indexes addObject:@(i)];
    }
    NSArray<NSString *> *localized =
        [view_.delegate cefView:view_ localizedContextMenuLabels:[labels copy]];
    if (localized.count != labels.count) {
      return;
    }
    for (NSUInteger i = 0; i < indexes.count; ++i) {
      model->SetLabelAt([indexes[i] unsignedIntegerValue], CefString(TSVStdString(localized[i])));
    }
  }

  // CefDownloadHandler
  bool OnBeforeDownload(CefRefPtr<CefBrowser> /*browser*/,
                        CefRefPtr<CefDownloadItem> /*download_item*/,
                        const CefString & /*suggested_name*/,
                        CefRefPtr<CefBeforeDownloadCallback> /*callback*/) override {
    return false;
  }

 private:
  TSVCefBrowserView *view_;

  IMPLEMENT_REFCOUNTING(TSVClient);
};

}  // namespace

@implementation TSVCefBrowserView {
  TSVImpl *_impl;
}

- (instancetype)initWithFrame:(NSRect)frame {
  return [self initWithFrame:frame delegate:nil];
}

- (instancetype)initWithCoder:(NSCoder *)coder {
  (void)coder;
  return [self initWithFrame:NSZeroRect delegate:nil];
}

- (instancetype)initWithFrame:(NSRect)frame delegate:(id<TSVCefBrowserViewDelegate>)delegate {
  if (self = [super initWithFrame:frame]) {
    _impl = new TSVImpl();
    _impl->pending = [NSMutableDictionary dictionary];
    self.delegate = delegate;
    self.wantsLayer = YES;
    // ペイン内クリックで選択状態にする。ページ側スクリプト（__tsv_activated）だけに頼ると、
    // スクリプト未注入の復元ページ等でクリックが届かず選択できないため、ネイティブでも検出する。
    __weak TSVCefBrowserView *weakSelf = self;
    _impl->mouseMonitor = [NSEvent
        addLocalMonitorForEventsMatchingMask:NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown |
                                           NSEventMaskOtherMouseDown
                                     handler:^NSEvent *(NSEvent *event) {
                                       TSVCefBrowserView *selfView = weakSelf;
                                       if (selfView && event.window == selfView.window &&
                                           !selfView.isHiddenOrHasHiddenAncestor) {
                                         NSPoint pointInView =
                                             [selfView convertPoint:event.locationInWindow fromView:nil];
                                         if (NSPointInRect(pointInView, selfView.bounds)) {
                                           [selfView.delegate cefViewDidActivate:selfView];
                                         }
                                       }
                                       return event;
                                     }];
    // 生成はウィンドウに入りサイズが決まってから行う（[[tsv_ensureBrowserCreated]] 参照）。
  }
  return self;
}

- (void)tsv_ensureBrowserCreated {
  if (!_impl || _impl->closed || _impl->creationRequested) {
    return;
  }
  if (!self.window || self.bounds.size.width <= 0 || self.bounds.size.height <= 0) {
    return;
  }
  if (![TSVCefBootstrap isStarted]) {
    NSLog(@"[cef] browser view in window before bootstrap; staying blank");
    return;
  }
  CefRefPtr<TSVClient> client = new TSVClient(self);
  _impl->client = client;
  CefWindowInfo windowInfo;
  windowInfo.SetAsChild((__bridge CefWindowHandle)self,
                        CefRect(0, 0, self.bounds.size.width, self.bounds.size.height));
  windowInfo.runtime_style = CEF_RUNTIME_STYLE_ALLOY;
  CefBrowserSettings settings;
  if (!CefBrowserHost::CreateBrowser(windowInfo, client.get(), CefString("about:blank"), settings, nullptr, nullptr)) {
    NSLog(@"[cef] CreateBrowser failed");
    _impl->client = nullptr;
    return;
  }
  _impl->creationRequested = YES;
}

- (void)viewDidMoveToWindow {
  [super viewDidMoveToWindow];
  [self tsv_ensureBrowserCreated];
}

- (void)dealloc {
  if (_impl && _impl->mouseMonitor) {
    [NSEvent removeMonitor:_impl->mouseMonitor];
    _impl->mouseMonitor = nil;
  }
  BOOL wasRetained = [TSVRetainedClosingViews() containsObject:self];
  [self closeBrowser];
  if (!wasRetained && [TSVRetainedClosingViews() containsObject:self]) {
    // クローズ完了まで生存させる（初回の dealloc では _impl を解放しない）。
    return;
  }
  delete _impl;
  _impl = nullptr;
}

- (BOOL)acceptsFirstResponder {
  return YES;
}

- (BOOL)becomeFirstResponder {
  NSView *hostView = [self tsv_hostView];
  if (hostView && self.window) {
    [self.window makeFirstResponder:hostView];
    return YES;
  }
  return [super becomeFirstResponder];
}

- (void)setFrameSize:(NSSize)newSize {
  [super setFrameSize:newSize];
  [self tsv_ensureBrowserCreated];
  NSView *hostView = [self tsv_hostView];
  if (hostView) {
    // フレーム変更通知を有効にし、CEFの描画面サイズが生成時のまま固定されないようにする。
    hostView.postsFrameChangedNotifications = YES;
    hostView.frame = self.bounds;
  }
}

- (NSView *)tsv_hostView {
  if (!_impl || !_impl->browser) {
    return nil;
  }
  return (__bridge NSView *)(_impl->browser->GetHost()->GetWindowHandle());
}

- (void)tsv_sendPendingScriptsIfNeeded {
  if (!_impl->browser || !_impl->hasPendingScripts) {
    return;
  }
  CefRefPtr<CefProcessMessage> message = CefProcessMessage::Create("TsvUpdateScripts");
  CefRefPtr<CefListValue> args = message->GetArgumentList();
  CefRefPtr<CefListValue> sources = CefListValue::Create();
  CefRefPtr<CefListValue> flags = CefListValue::Create();
  for (NSUInteger i = 0; i < _impl->pendingSources.count && i < _impl->pendingFlags.count; ++i) {
    sources->SetString(i, CefString(TSVStdString(_impl->pendingSources[i])));
    flags->SetBool(i, _impl->pendingFlags[i].boolValue);
  }
  args->SetList(0, sources);
  args->SetList(1, flags);
  _impl->browser->GetMainFrame()->SendProcessMessage(PID_RENDERER, message);
}

- (void)loadURLString:(NSString *)urlString {
  if (_impl->closed) {
    return;
  }
  if (_impl->browser) {
    _impl->browser->GetMainFrame()->LoadURL(CefString(TSVStdString(urlString)));
  } else {
    _impl->pendingURL = [urlString copy];
  }
}

- (void)goBack {
  if (_impl->browser) {
    _impl->browser->GoBack();
  }
}

- (void)goForward {
  if (_impl->browser) {
    _impl->browser->GoForward();
  }
}

- (void)reload {
  if (_impl->browser) {
    _impl->browser->Reload();
  }
}

- (void)stopLoading {
  if (_impl->browser) {
    _impl->browser->StopLoad();
  }
}

- (void)setAudioMuted:(BOOL)muted {
  if (_impl->browser) {
    _impl->browser->GetHost()->SetAudioMuted(muted);
  }
}

- (void)setHostVisible:(BOOL)visible {
  (void)visible;
  // Alloy のウィンドウレンダリングでは WasHidden が未対応（DCHECK で異常終了する）ため呼ばない。
  // 非表示ペインの停止は NSView の hidden 化と JS 側の再生停止で担保する。
}

- (void)tsv_sendDevToolsCommand:(NSString *)method params:(NSDictionary *)params {
  if (!_impl || !_impl->browser) {
    return;
  }
  int64_t commandID = _impl->nextEvalID++;
  NSDictionary *request = @{
    @"id": @(commandID),
    @"method": method,
    @"params": params ?: @{},
  };
  NSData *data = [NSJSONSerialization dataWithJSONObject:request options:0 error:nil];
  if (!data) {
    return;
  }
  _impl->browser->GetHost()->SendDevToolsMessage(data.bytes, data.length);
}

- (void)simulateMemoryPressureNotificationWithLevel:(NSString *)level {
  [self tsv_sendDevToolsCommand:@"Memory.simulatePressureNotification"
                         params:@{@"level": level ?: @"moderate"}];
}

- (void)forciblyPurgeJavaScriptMemory {
  [self tsv_sendDevToolsCommand:@"Memory.forciblyPurgeJavaScriptMemory" params:@{}];
}

- (BOOL)tsv_isIntentionallyClosed {
  return _impl && _impl->closed;
}

- (void)closeBrowser {
  if (!_impl || _impl->closed) {
    return;
  }
  _impl->closed = YES;
  if (_impl->mouseMonitor) {
    [NSEvent removeMonitor:_impl->mouseMonitor];
    _impl->mouseMonitor = nil;
  }
  if (_impl->browser || _impl->creationRequested) {
    [TSVRetainedClosingViews() addObject:self];
  }
  NSArray<TSVCefEvalCompletion> *completions = [_impl->pending.allValues copy];
  [_impl->pending removeAllObjects];
  for (TSVCefEvalCompletion completion in completions) {
    completion(nil);
  }
  _impl->devToolsRegistration = nullptr;
  if (_impl->browser) {
    // 登録解除は OnBeforeClose で行う（終了時の待ち合わせを実効にするため）。
    _impl->browser->GetHost()->CloseBrowser(true);
    _impl->browser = nullptr;
  }
}

- (void)executeJavaScript:(NSString *)script {
  [self tsv_evaluateScript:script completion:nil isAsync:NO];
}

- (void)tsv_evaluateScript:(NSString *)script completion:(TSVCefEvalCompletion)completion isAsync:(BOOL)isAsync {
  if (!_impl->browser) {
    if (completion) {
      completion(nil);
    }
    return;
  }
  // ページの CSP を介さず確実に評価できるよう DevTools プロトコル（Runtime.evaluate）を使う。
  int64_t evalID = _impl->nextEvalID++;
  NSString *expression = isAsync
      ? [NSString stringWithFormat:@"(async function(){%@})()", script]
      : script;
  NSDictionary *request = @{
    @"id": @(evalID),
    @"method": @"Runtime.evaluate",
    @"params": @{
      @"expression": expression,
      @"returnByValue": @YES,
      @"awaitPromise": @YES,
    }
  };
  NSData *data = [NSJSONSerialization dataWithJSONObject:request options:0 error:nil];
  if (completion) {
    _impl->pending[@(evalID)] = [completion copy];
    __weak TSVCefBrowserView *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      TSVCefBrowserView *strongSelf = weakSelf;
      if (!strongSelf) {
        return;
      }
      TSVCefEvalCompletion timedOut = strongSelf->_impl->pending[@(evalID)];
      if (timedOut) {
        [strongSelf->_impl->pending removeObjectForKey:@(evalID)];
        timedOut(nil);
      }
    });
  }
  bool sent = _impl->browser->GetHost()->SendDevToolsMessage(data.bytes, data.length);
  if (!sent && completion) {
    TSVCefEvalCompletion stored = _impl->pending[@(evalID)];
    [_impl->pending removeObjectForKey:@(evalID)];
    if (stored) {
      stored(nil);
    }
  }
}

- (void)tsv_handleDevToolsMessage:(NSString *)message {
  NSData *data = [message dataUsingEncoding:NSUTF8StringEncoding];
  id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
  if (![parsed isKindOfClass:[NSDictionary class]]) {
    return;
  }
  NSDictionary *response = parsed;
  NSNumber *identifier = [response[@"id"] isKindOfClass:[NSNumber class]] ? response[@"id"] : nil;
  if (!identifier) {
    return;
  }
  TSVCefEvalCompletion completion = _impl->pending[identifier];
  if (!completion) {
    return;
  }
  [_impl->pending removeObjectForKey:identifier];
  NSDictionary *result = [response[@"result"] isKindOfClass:[NSDictionary class]] ? response[@"result"] : nil;
  if (!result || result[@"exceptionDetails"]) {
    completion(nil);
    return;
  }
  NSDictionary *remote = [result[@"result"] isKindOfClass:[NSDictionary class]] ? result[@"result"] : nil;
  id value = remote[@"value"];
  completion(value == [NSNull null] ? nil : value);
}

- (void)evaluateJavaScript:(NSString *)script completion:(TSVCefEvalCompletion)completion {
  [self tsv_evaluateScript:script completion:completion isAsync:NO];
}

- (void)evaluateAsyncJavaScript:(NSString *)script completion:(TSVCefEvalCompletion)completion {
  [self tsv_evaluateScript:script completion:completion isAsync:YES];
}

- (void)updateDocumentStartScripts:(NSArray<NSString *> *)sources
                    mainFrameOnly:(NSArray<NSNumber *> *)mainFrameOnly {
  _impl->pendingSources = [sources copy];
  _impl->pendingFlags = [mainFrameOnly copy];
  _impl->hasPendingScripts = YES;
  [self tsv_sendPendingScriptsIfNeeded];
}

- (NSString *)currentURLString {
  if (_impl->browser) {
    return TSVNSString(_impl->browser->GetMainFrame()->GetURL());
  }
  return _impl->pendingURL ?: @"";
}

- (BOOL)isLoading {
  return _impl->browser ? _impl->browser->IsLoading() : NO;
}

- (void)focusHostView {
  NSView *hostView = [self tsv_hostView];
  if (hostView && self.window && self.window.firstResponder != hostView) {
    [self.window makeFirstResponder:hostView];
  }
}

- (BOOL)containsFirstResponder {
  // ファーストレスポンダがウィンドウ自身の場合もあるため、NSView の範囲でのみ辿る。
  NSResponder *responder = self.window.firstResponder;
  NSView *view = [responder isKindOfClass:[NSView class]] ? (NSView *)responder : nil;
  while (view) {
    if (view == self) {
      return YES;
    }
    view = view.superview;
  }
  return NO;
}

// MARK: - Internal callbacks

- (void)tsv_handleIpcMessage:(NSString *)message isMainFrame:(BOOL)isMainFrame {
  [self.delegate cefView:self receivedIpcMessage:message isMainFrame:isMainFrame];
}


- (void)tsv_handleRenderProcessTerminated {
  NSArray<TSVCefEvalCompletion> *completions = [_impl->pending.allValues copy];
  [_impl->pending removeAllObjects];
  for (TSVCefEvalCompletion completion in completions) {
    completion(nil);
  }
  [self.delegate cefViewDidTerminateRenderProcess:self];
}

- (void)tsv_executeLateDocumentStartScripts {
  // 初回ロードでは開始時スクリプトが新しいレンダラーに届かない場合があるため、
  // 読み込み完了時に冪等なスクリプト（UI・ミュート方針・ユーザーCSS）を補完する。
  // インデックスは呼び出し側（TabPane）の配列順に依存するため、順序変更時はここも合わせる。
  if (!_impl || _impl->didExecuteLateScripts || _impl->pendingSources.count < 5) {
    return;
  }
  _impl->didExecuteLateScripts = YES;
  for (NSNumber *indexValue in @[@0, @1, @4]) {
    [self executeJavaScript:_impl->pendingSources[indexValue.unsignedIntegerValue]];
  }
}

- (void)tsv_handleBrowserCreated:(CefRefPtr<CefBrowser>)browser {
  _impl->didExecuteLateScripts = NO;
  _impl->browser = browser;
  if (_impl->client) {
    _impl->devToolsRegistration = browser->GetHost()->AddDevToolsMessageObserver(_impl->client.get());
  }
  TSVCefRegisterBrowserView(browser->GetIdentifier(), self);
  NSView *hostView = (__bridge NSView *)(browser->GetHost()->GetWindowHandle());
  if (hostView) {
    if (hostView.superview != self) {
      [hostView removeFromSuperview];
      [self addSubview:hostView];
    }
    // 生成直後のフレーム反映も通知でCEFへ届け、描画面サイズを現在の大きさに合わせる。
    hostView.postsFrameChangedNotifications = YES;
    hostView.frame = self.bounds;
    hostView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  }
  [self tsv_sendPendingScriptsIfNeeded];
  if (_impl->pendingURL) {
    NSString *pendingURL = _impl->pendingURL;
    _impl->pendingURL = nil;
    [self loadURLString:pendingURL];
  }
}

- (void)tsv_handleBrowserClosed:(int)browserID {
  TSVCefUnregisterBrowserView(browserID);
  if (_impl->browser && _impl->browser->GetIdentifier() == browserID) {
    _impl->browser = nullptr;
  }
  [TSVRetainedClosingViews() removeObject:self];
}

@end
