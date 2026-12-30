// CEF（Blink）のブートストラップ。エントリの初期化・外部メッセージポンプ・
// レンダラ側ドキュメント開始スクリプト注入と、ページからの通知の振り分けを担う。

#import "TSVCefBootstrap.h"
#import <objc/runtime.h>
#import <unistd.h>
#import <libproc.h>
#import "TSVCefBrowserView.h"

#include <time.h>
#include <map>
#include <string>
#include <vector>

#include "include/cef_app.h"
#include "include/cef_version.h"
#include "include/cef_application_mac.h"
#include "include/cef_browser.h"
#include "include/cef_browser_process_handler.h"
#include "include/cef_command_line.h"
#include "include/cef_frame.h"
#include "include/cef_process_message.h"
#include "include/cef_render_process_handler.h"
#include "include/cef_v8.h"
#include "include/wrapper/cef_library_loader.h"

@interface TSVCefBrowserView (TSVCefInternal)
- (void)tsv_handleIpcMessage:(NSString *)message isMainFrame:(BOOL)isMainFrame;
- (void)tsv_handleRenderProcessTerminated;
@end

namespace {

NSMapTable<NSNumber *, TSVCefBrowserView *> *TSVBrowserViews() {
  static NSMapTable<NSNumber *, TSVCefBrowserView *> *table =
      [[NSMapTable alloc] initWithKeyOptions:NSPointerFunctionsStrongMemory
                                valueOptions:NSPointerFunctionsWeakMemory
                                    capacity:0];
  return table;
}

NSArray<NSString *> *TSVAdBlockPatternsStorage = nil;

std::string TSVString(NSString *value) {
  return value ? std::string(value.UTF8String) : std::string();
}

NSString *TSVNSString(const CefString &value) {
  return [NSString stringWithUTF8String:value.ToString().c_str()];
}

bool TSVHasPrefix(const std::string &value, const char *prefix) {
  size_t length = std::char_traits<char>::length(prefix);
  return value.size() >= length && value.compare(0, length, prefix) == 0;
}

const char *kIpcPrefix = "__tsv_ipc__:";
const char *kEvalPrefix = "__tsv_eval__:";

// 既存スクリプトが使う window.webkit.messageHandlers.ipc をホスト通知関数へ接続する。
const char *kIpcShimScript =
    "if (!window.__tsvIpcShim && window.__tsvPostMessage) {"
    " window.__tsvIpcShim = true;"
    " if (!window.webkit) { window.webkit = {}; }"
    " if (!window.webkit.messageHandlers) { window.webkit.messageHandlers = {}; }"
    " window.webkit.messageHandlers.ipc = {"
    "  postMessage: function (m) {"
    "   try { window.__tsvPostMessage('__tsv_ipc__:' + String(m)); } catch (e) {}"
    "  }"
    " };"
    "}";

class TSVPostMessageHandler : public CefV8Handler {
 public:
  explicit TSVPostMessageHandler(CefRefPtr<CefFrame> frame) : frame_(frame) {}

  bool Execute(const CefString & /*name*/,
               CefRefPtr<CefV8Value> /*object*/,
               const CefV8ValueList &arguments,
               CefRefPtr<CefV8Value> &retval,
               CefString & /*exception*/) override {
    if (!arguments.empty() && arguments[0]->IsString()) {
      CefRefPtr<CefProcessMessage> message = CefProcessMessage::Create("TsvPostMessage");
      message->GetArgumentList()->SetString(0, arguments[0]->GetStringValue());
      frame_->SendProcessMessage(PID_BROWSER, message);
    }
    retval = CefV8Value::CreateUndefined();
    return true;
  }

 private:
  CefRefPtr<CefFrame> frame_;

  IMPLEMENT_REFCOUNTING(TSVPostMessageHandler);
};

struct TSVScriptEntry {
  std::string source;
  bool mainFrameOnly = false;
};

class TSVRenderProcessHandler : public CefRenderProcessHandler {
 public:
  static TSVRenderProcessHandler *Instance() {
    static TSVRenderProcessHandler *handler = new TSVRenderProcessHandler();
    // CEF 側の参照が全て返っても破棄されないよう、1つ多く参照を保持する（意図的なリーク）。
    // ハンドラはプロセス終了まで生存する前提のシングルトンである。
    static bool leaked = false;
    if (!leaked) {
      leaked = true;
      handler->AddRef();
    }
    return handler;
  }

  void OnContextCreated(CefRefPtr<CefBrowser> browser,
                        CefRefPtr<CefFrame> frame,
                        CefRefPtr<CefV8Context> context) override {
    CefRefPtr<CefV8Handler> postHandler = new TSVPostMessageHandler(frame);
    bool setOk = context->GetGlobal()->SetValue(
        "__tsvPostMessage",
        CefV8Value::CreateFunction("__tsvPostMessage", postHandler),
        V8_PROPERTY_ATTRIBUTE_NONE);
    (void)setOk;
    Eval(context, kIpcShimScript);
    auto found = scripts_.find(browser->GetIdentifier());
    if (found == scripts_.end()) {
      return;
    }
    for (const auto &entry : found->second) {
      if (entry.mainFrameOnly && !frame->IsMain()) {
        continue;
      }
      Eval(context, entry.source);
    }
  }

  void OnBrowserDestroyed(CefRefPtr<CefBrowser> browser) override {
    scripts_.erase(browser->GetIdentifier());
  }

  void OnContextReleased(CefRefPtr<CefBrowser> /*browser*/,
                         CefRefPtr<CefFrame> /*frame*/,
                         CefRefPtr<CefV8Context> /*context*/) override {}

  bool OnProcessMessageReceived(CefRefPtr<CefBrowser> browser,
                                CefRefPtr<CefFrame> frame,
                                CefProcessId /*source_process*/,
                                CefRefPtr<CefProcessMessage> message) override {
    if (message->GetName() == "TsvUpdateScripts") {
      CefRefPtr<CefListValue> args = message->GetArgumentList();
      CefRefPtr<CefListValue> sources = args->GetList(0);
      CefRefPtr<CefListValue> flags = args->GetList(1);
      std::vector<TSVScriptEntry> entries;
      if (sources && flags) {
        for (size_t i = 0; i < sources->GetSize() && i < flags->GetSize(); ++i) {
          entries.push_back({sources->GetString(i).ToString(), flags->GetBool(i)});
        }
      }
      scripts_[browser->GetIdentifier()] = entries;
      return true;
    }
    return false;
  }

 private:
  void Eval(const CefRefPtr<CefV8Context> &context, const std::string &source) {
    CefRefPtr<CefV8Value> result;
    CefRefPtr<CefV8Exception> exception;
    bool ok = context->Eval(CefString(source), CefString(), 0, result, exception);
    if (!ok && exception) {
      NSLog(@"[cef] eval failed: %s", exception->GetMessage().ToString().c_str());
    }
  }

  std::map<int, std::vector<TSVScriptEntry>> scripts_;

  IMPLEMENT_REFCOUNTING(TSVRenderProcessHandler);
};

NSTimer *TSVPumpTimer = nil;

BOOL TSVStarted = NO;
BOOL TSVShuttingDown = NO;
std::string TSVLocale;
bool TSVPumpActive = false;
bool TSVPumpAgain = false;

void TSVDoPumpWork() {
  if (!TSVStarted || TSVShuttingDown || TSVPumpActive) {
    TSVPumpAgain = true;
    return;
  }
  TSVPumpActive = true;
  CefDoMessageLoopWork();
  TSVPumpActive = false;
  if (TSVPumpAgain) {
    TSVPumpAgain = false;
    dispatch_async(dispatch_get_main_queue(), ^{
      TSVDoPumpWork();
    });
  }
}

class TSVApp : public CefApp, public CefBrowserProcessHandler {
 public:
  CefRefPtr<CefBrowserProcessHandler> GetBrowserProcessHandler() override {
    return this;
  }

  CefRefPtr<CefRenderProcessHandler> GetRenderProcessHandler() override {
    return TSVRenderProcessHandler::Instance();
  }

  void OnBeforeCommandLineProcessing(
      const CefString &process_type,
      CefRefPtr<CefCommandLine> command_line) override {
    // macOS のキーチェーン確認ダイアログを出さない（CEF 公式サンプルの方式）。
    // 移行方針: 既存プロファイルは旧キーチェーン鍵で暗号化されているため復号できず、初回起動時に
    // ログインセッション等は無効化される（意図的な仕様。ユーザーは再ログインが必要）。
    // 代わりに Cookie 等は固定鍵で暗号化されるため保存時に実質無保護になる（プロファイル自体の保護に委ねる）。
    if (process_type.empty()) {
      command_line->AppendSwitch("use-mock-keychain");
    }
    // 従来方針に合わせ、ユーザー操作なしの再生（ミュート解除時の再開など）を許可する。
    command_line->AppendSwitchWithValue("autoplay-policy", "no-user-gesture-required");
    command_line->AppendSwitch("disable-background-timer-throttling");
    command_line->AppendSwitch("disable-backgrounding-occluded-windows");
    command_line->AppendSwitch("disable-renderer-backgrounding");
    // ネットワークサービスの QUIC 経路での異常終了を避ける（HTTPS/TCP で十分動作する）。
    command_line->AppendSwitch("disable-quic");
    // パスワードマネージャのキーチェーン項目へのアクセスを避ける（埋め込み用途では不要）。
    command_line->AppendSwitchWithValue("password-store", "basic");
    if (!TSVLocale.empty()) {
      command_line->AppendSwitchWithValue("lang", TSVLocale);
    }
  }

  void OnScheduleMessagePumpWork(int64_t delay_ms) override {
    // 参照実装（cefclient の external pump）に倣い、遅延なしは即時、遅延ありはその遅延後に実行する。
    // さらにブートストラップのポーリングタイマが定期的に CefDoMessageLoopWork を呼ぶため、
    // スケジュール通知を取りこぼしても処理は進む。
    if (delay_ms <= 0) {
      dispatch_async(dispatch_get_main_queue(), ^{
        TSVDoPumpWork();
      });
    } else {
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, delay_ms * NSEC_PER_MSEC),
                     dispatch_get_main_queue(), ^{
                       TSVDoPumpWork();
                     });
    }
  }

 private:
  IMPLEMENT_REFCOUNTING(TSVApp);
};

CefRefPtr<TSVApp> TSVAppInstance;

}  // namespace

@implementation TSVCefApplication {
  BOOL _handlingSendEvent;
}

- (BOOL)isHandlingSendEvent {
  return _handlingSendEvent;
}

- (void)setHandlingSendEvent:(BOOL)handlingSendEvent {
  _handlingSendEvent = handlingSendEvent;
}

// Chrome の before-unload ダイアログが「ページに留まる」選択時に送るアクション。
// 対応するメソッドがないと CEF 側から直接呼ばれて異常終了するため、無効な実装を置く（上流 CEF の修正と同趣旨）。
- (void)cancelTerminate:(id)sender {
  (void)sender;
}

- (void)sendEvent:(NSEvent *)event {
  CefScopedSendingEvent sendingEventScoper;
  [super sendEvent:event];
}

@end

@implementation TSVCefBootstrap

namespace {

const void *kTSVHandlingSendEventKey = &kTSVHandlingSendEventKey;

BOOL TSVIsHandlingSendEvent(id self, SEL _cmd) {
  (void)_cmd;
  NSNumber *value = objc_getAssociatedObject(self, kTSVHandlingSendEventKey);
  return value.boolValue;
}

void TSVSetHandlingSendEvent(id self, SEL _cmd, BOOL handling) {
  (void)_cmd;
  objc_setAssociatedObject(self, kTSVHandlingSendEventKey, @(handling), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

void TSVCancelTerminate(id self, SEL _cmd) {
  // Chrome の before-unload ダイアログが「留まる」選択時に送るアクション。ここでは何もしない。
  (void)self;
  (void)_cmd;
}

// SwiftUI は起動時に NSApplication のクラスを自身のサブクラスへ差し替えるため、
// CefAppProtocol のメソッドが実行時クラスに存在しない。そのためブートストラップで
// 実行時クラスへ必要なメソッドを追加する（CEF が isHandlingSendEvent を参照するため）。
void TSVInstallAppHandlingMethods() {
  Class appClass = [NSApp class];
  if (![appClass instancesRespondToSelector:@selector(isHandlingSendEvent)]) {
    class_addMethod(appClass, @selector(isHandlingSendEvent), (IMP)TSVIsHandlingSendEvent, "B@:");
  }
  if (![appClass instancesRespondToSelector:@selector(setHandlingSendEvent:)]) {
    class_addMethod(appClass, @selector(setHandlingSendEvent:), (IMP)TSVSetHandlingSendEvent, "v@:B");
  }
  if (![appClass instancesRespondToSelector:@selector(cancelTerminate:)]) {
    class_addMethod(appClass, @selector(cancelTerminate:), (IMP)TSVCancelTerminate, "v@:@");
  }
}

}  // namespace

+ (BOOL)startWithLocale:(NSString *)locale acceptLanguage:(NSString *)acceptLanguage {
  if (TSVStarted) {
    return YES;
  }
  TSVLocale = TSVString(locale);
  if (NSProcessInfo.processInfo.environment[@"XCTestConfigurationFilePath"] != nil) {
    return NO;
  }

  TSVInstallAppHandlingMethods();

  // フレームワークは差し込み済みのものを使う。ローダはアプリの寿命の間保持する。
  static CefScopedLibraryLoader *loader = new CefScopedLibraryLoader();
  if (!loader->LoadInMain()) {
    NSLog(@"[cef] framework load failed");
    return NO;
  }

  NSString *rootCache = NSProcessInfo.processInfo.environment[@"TSV_CEF_ROOT_CACHE"];
  if (!rootCache || !rootCache.length) {
    NSString *support = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES) firstObject];
    rootCache = [support stringByAppendingPathComponent:@"TreeStreamViewer/CEF"];
  }
  [[NSFileManager defaultManager] createDirectoryAtPath:rootCache
                            withIntermediateDirectories:YES
                                             attributes:@{NSFilePosixPermissions: @0o700}
                                                  error:nil];
  // 既存ディレクトリにも所有者専用の権限を適用する（モックキーチェーンの固定鍵と合わせた保護）。
  [[NSFileManager defaultManager] setAttributes:@{NSFilePosixPermissions: @0o700}
                                   ofItemAtPath:rootCache
                                          error:nil];

  // 既定プロファイルが使用中（別インスタンス起動中）の場合は、別プロファイルで起動する。
  // CEF は同一 root_cache_path に対する単一インスタンスを前提とし、2つ目は初期化に失敗するため。
  if (!NSProcessInfo.processInfo.environment[@"TSV_CEF_ROOT_CACHE"]) {
    // 使用中の候補を順に避け、空いているプロファイル（既定→-secondary→-secondary-2…）を選ぶ。
    for (int attempt = 0; attempt < 16; attempt++) {
      NSString *candidate = attempt == 0
          ? rootCache
          : [rootCache stringByAppendingFormat:@"-secondary-%d", attempt];
      NSString *lockPath = [candidate stringByAppendingPathComponent:@"SingletonLock"];
      NSString *lockTarget =
          [[NSFileManager defaultManager] destinationOfSymbolicLinkAtPath:lockPath error:nil];
      int ownerPid = [lockTarget componentsSeparatedByString:@"-"].lastObject.intValue;
      BOOL inUse = NO;
      if (ownerPid > 0 && ownerPid != (int)getpid() && kill(ownerPid, 0) == 0) {
        // PID 再利用の誤判定を避けるため、所有者が本アプリであることも確認する。
        char ownerPath[PROC_PIDPATHINFO_MAXSIZE];
        int pathLen = proc_pidpath(ownerPid, ownerPath, sizeof(ownerPath));
        inUse = pathLen > 0 &&
            [[NSString stringWithUTF8String:ownerPath] hasPrefix:NSBundle.mainBundle.bundlePath];
      }
      if (!inUse) {
        if (attempt > 0) {
          [[NSFileManager defaultManager] createDirectoryAtPath:candidate
                                    withIntermediateDirectories:YES
                                                     attributes:@{NSFilePosixPermissions: @0o700}
                                                          error:nil];
          NSLog(@"[cef] default profile in use; using secondary profile %@", candidate.lastPathComponent);
          rootCache = candidate;
        }
        break;
      }
    }
  }

  NSString *frameworksPath = [[NSBundle mainBundle].bundlePath stringByAppendingPathComponent:@"Contents/Frameworks"];
  NSString *helperPath = [frameworksPath stringByAppendingPathComponent:
      @"TreeStreamViewer Helper.app/Contents/MacOS/TreeStreamViewer Helper"];

  CefSettings settings;
  // レンダラーサンドボックスは当面無効（ad-hoc配布では Chromium の Seatbelt 分離を有効化できず、
  // ヘルパーのサンドボックス初期化も未導入のため。ADR 0001 の既知の制約として記録）。
  settings.no_sandbox = true;
  settings.external_message_pump = true;
  settings.log_severity = LOGSEVERITY_WARNING;
  CefString(&settings.root_cache_path) = TSVString(rootCache);
  CefString(&settings.framework_dir_path) =
      TSVString([frameworksPath stringByAppendingPathComponent:@"Chromium Embedded Framework.framework"]);
  CefString(&settings.browser_subprocess_path) = TSVString(helperPath);
  CefString(&settings.locale) = TSVString(locale);
  CefString(&settings.accept_language_list) = TSVString(acceptLanguage);
  // ユーザーエージェントは Google Chrome 形式に固定する（エンジン版数に合わせる）。
  CefString(&settings.user_agent) =
      TSVString([NSString stringWithFormat:
          @"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/%d.0.0.0 Safari/537.36",
          CHROME_VERSION_MAJOR]);

  TSVAppInstance = new TSVApp();
  CefMainArgs mainArgs;
  if (!CefInitialize(mainArgs, settings, TSVAppInstance.get(), nullptr)) {
    NSLog(@"[cef] initialize failed");
    TSVAppInstance = nullptr;
    return NO;
  }
  TSVStarted = YES;
  TSVPumpTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 / 30.0
                                                   repeats:YES
                                                     block:^(NSTimer *timer) {
                                                       (void)timer;
                                                       if (TSVStarted) {
                                                         TSVDoPumpWork();
                                                       }
                                                     }];
  [[NSRunLoop mainRunLoop] addTimer:TSVPumpTimer forMode:NSRunLoopCommonModes];
  return YES;
}

+ (void)setAdBlockURLPatterns:(NSArray<NSString *> *)patterns {
  TSVAdBlockPatternsStorage = [patterns copy];
}

+ (void)shutdown {
  [TSVPumpTimer invalidate];
  TSVPumpTimer = nil;
  if (!TSVStarted) {
    return;
  }
  // 終了処理中はポンプの再入を止める（保留中の dispatch が CefShutdown と競合しないため）。
  TSVShuttingDown = YES;
  @try {
    for (TSVCefBrowserView *view in [TSVBrowserViews() objectEnumerator].allObjects) {
      [view closeBrowser];
    }
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:10.0];
    while ([TSVBrowserViews() count] > 0 && [[NSDate date] compare:deadline] == NSOrderedAscending) {
      CefDoMessageLoopWork();
      CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.005, true);
    }
    if ([TSVBrowserViews() count] > 0) {
      NSLog(@"[cef] shutdown timed out with %d browser(s) still open", (int)[TSVBrowserViews() count]);
    }
    // CefShutdown は macOS 27 で内部から未認識セレクタを送って異常終了するため呼ばない。
    // ブラウザのクローズをポンプし切ったうえでプロセスを正常終了させる（終了コード 0）。
    // タイムアウトでブラウザが残る場合も、クラッシュダイアログを避けるため同様に終了する。
    // ヘルパープロセスは親プロセスの終了を検知して終了する。
    fflush(stdout);
    fflush(stderr);
    _Exit(0);
  } @catch (NSException *exception) {
    // CEF 終了処理中の例外でアプリごと落ちないようにする（次回起動時のクラッシュ確認ダイアログ防止）。
    NSLog(@"[cef] exception during shutdown: %@", exception.reason ?: exception.name);
    fflush(stdout);
    fflush(stderr);
    _Exit(0);
  }
  TSVStarted = NO;
  TSVShuttingDown = NO;
  TSVAppInstance = nullptr;
}

+ (BOOL)isStarted {
  return TSVStarted;
}

@end

TSVCefBrowserView *TSVCefBrowserViewForID(int browserID) {
  return [TSVBrowserViews() objectForKey:@(browserID)];
}

void TSVCefRegisterBrowserView(int browserID, TSVCefBrowserView *view) {
  [TSVBrowserViews() setObject:view forKey:@(browserID)];
}

void TSVCefUnregisterBrowserView(int browserID) {
  [TSVBrowserViews() removeObjectForKey:@(browserID)];
}

NSArray<NSString *> *TSVCefAdBlockURLPatterns(void) {
  return TSVAdBlockPatternsStorage ?: @[];
}

void *TSVCefCreateApp(void) {
  return new TSVApp();
}
