# WKWebView でのパスキー（1Password）利用可否

## 調査日・対象

- 調査日: 2026-12-10
- 対象: 本プロジェクト（WKWebView で配信ページを表示する macOS アプリ）での 1Password パスキーによる YouTube ログイン可否
- 比較対象: Orion Browser（WebKit レンダリングエンジン）で 1Password の「パスキーを使用する」プロンプトが表示され、パスキーが利用できた

## 結論

- 現状の配布形態（ad-hoc 署名・プロビジョニングプロファイルなし）では、本プロジェクトで 1Password パスキーは利用できない。
- WebAuthn の基盤は WKWebView 内で有効であるが、macOS の WebKit が要求するブラウザ用パスキーエンタイトルメントが無いため、プラットフォーム認証器が利用不可と判定される。
- Orion で表示されるプロンプトは、1Password 拡張機能がページの資格情報 API をフックしたもので、WebKit 本体の WebAuthn とは別経路である。WKWebView は拡張機能をホストできない。

## 検証結果

実 WebView（`https://example.com`、`https://www.youtube.com`）で JavaScript を実行して確認した。

| 項目                                              | 結果                                       |
| ------------------------------------------------- | ------------------------------------------ |
| `PublicKeyCredential` の型                        | `function`（存在する）                     |
| `navigator.credentials.get` の型                  | `function`（存在する）                     |
| `isSecureContext`                                 | `1`（セキュアコンテキスト）                |
| `isUserVerifyingPlatformAuthenticatorAvailable()` | `false`                                    |
| `navigator.credentials.get()`（ダミーチャレンジ） | 即座に `NotAllowedError`（プロンプトなし） |

## 原因

- macOS の WebKit はパスキー判定の前に `getCanCurrentProcessAccessPasskeysForRelyingParty` というチェックを行う。
- このチェックは `com.apple.developer.web-browser.public-key-credential` エンタイトルメント（Apple がアプリIDごとに付与する managed capability）を要求する。
- このエンタイトルメントはプロビジョニングプロファイル経由でしか付与できず、ad-hoc 署名や Debug ビルドでは付与されない。
- そのため、WebAuthn の基盤が有効でも、プラットフォーム認証器は利用不可と判定される。

## Orion で表示されるプロンプトとの違い

- Orion のプロンプトは 1Password 拡張機能がページの資格情報 API（`navigator.credentials`）をフックして割り込んだものである。
- WebKit 本体の WebAuthn（プラットフォーム認証器）を通る経路ではない。
- WKWebView は Safari 拡張機能をホストできないため、同じプロンプトは表示されない。

## 利用可能にする条件

1. Apple Developer Program に登録する。
2. アプリIDに `com.apple.developer.web-browser.public-key-credential` をリクエストして承認を得る。
3. プロビジョニングプロファイルにその capability を含めて署名する。
4. 拡張機能方式（Orion のように Safari 拡張を読み込む）は WKWebView では不可能である。

## 参考

- WebKit の全画面化に関する調査で `isElementFullscreenEnabled`（既定 NO）が原因だったことから、パスキーについても `WKPreferences`・`WKWebViewConfiguration`・`WKUIDelegate` の公開 API 有無を SDK ヘッダーで確認した。パスキー用の設定・デリゲートは存在しなかった。
- エンタイトルメントの要求方法は Chromium・Firefox・Electron 等の他ブラウザ実装でも同じであり、プロビジョニングプロファイルなしでは付与されないことが広く報告されている。
