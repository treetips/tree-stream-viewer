// CEF サブプロセス（Renderer/GPU/Plugin/Alerts ヘルパー）のエントリ。
// ヘルパーアプリはこのファイル単体でビルドされ、アプリ本体へ同梱する。
// レンダラ側のカスタムハンドラ（ドキュメント開始スクリプト注入）を効かせるため、
// アプリ本体と同じ CefApp 実装を生成して CefExecuteProcess へ渡す。

#import <Cocoa/Cocoa.h>

#include "include/cef_app.h"
#include "include/wrapper/cef_library_loader.h"

#import "TSVCefBootstrap.h"

int main(int argc, char *argv[]) {
  CefScopedLibraryLoader libraryLoader;
  if (!libraryLoader.LoadInHelper()) {
    return 1;
  }
  CefMainArgs mainArgs(argc, argv);
  int exitCode = 0;
  {
    CefRefPtr<CefApp> app(static_cast<CefApp *>(TSVCefCreateApp()));
    exitCode = CefExecuteProcess(mainArgs, app, nullptr);
  }
  return exitCode;
}
