# コードレビュー結果

- 実施日時: レビュー実行時（PR作成前）
- 実行方法: `scripts/ocr-review` がこのリポジトリに存在しないため、`ocr review --effort high`（ワークスペースの未コミット差分）を直接実行した。
- 対象: Swift／ワークフロー関連の差分（Rust版からSwiftUI版への移行、CI最適化、設定の言語・外観・文字サイズ実装）

## 指摘と対応

### 1. タブ一括追加で失敗してもダイアログが閉じる（bug / medium）

- 判定: 採用
- 理由: 最大タブ数などで `addTabsFromText` が失敗しても無条件に `dismiss()` しており、ユーザーへの通知がなかった。
- 対応: 戻り値を確認し、失敗時は警告を表示してダイアログを開いたままにするよう修正した（文言を `Localizable.xcstrings` に追加）。

### 2. CIジョブにタイムアウトが無い（other / medium）

- 判定: 採用
- 対応: `.github/workflows/ci.yml` の `verify` ジョブに `timeout-minutes: 30` を設定した。

### 3. Releaseジョブにタイムアウトが無い（other / medium）

- 判定: 採用
- 対応: `.github/workflows/release.yml` の `release` ジョブに `timeout-minutes: 60` を設定した。

### 4. 更新通知を閉じるとAboutからのインストールが無反応になる（bug / medium）

- 判定: 採用
- 理由: `openAvailableDialog()` が通知表示可否に依存する `availableUpdateLabel` を条件にしており、ピルを閉じた後は状態が `.available` でもダイアログが開かなかった。手動確認の完了判定でも同じ条件を使っていたため、更新があるのに「最新です」と表示される経路もあった。
- 対応: ダイアログ表示の条件を `hasAppUpdate` に、手動確認完了時の分岐条件を `available == nil` に変更した。通知を閉じた後にダイアログを開けることをテストで確認した。

### 5. 署名検証がad-hoc署名でも通過する（security / medium）

- 判定: 部分採用
- 採用した範囲: `verifyApp` で新しいアプリのバンドルIDが `AppInfo.bundleID` と一致することを検証するよう追加した。
- 却下した範囲と理由: Team IDや署名Requirementの固定は行わない。本アプリはDeveloper IDなしのad-hoc署名で配布する現行仕様（リリースフロー参照）であり、固定できるTeam IDが存在しない。バンドルID照合後も同一IDでのad-hoc再署名は防げない残余リスクがあるため、根本対策はDeveloper ID取得と公証であり、将来課題とする。

### 6. アドレスバー遷移でWebViewが二重に読み込まれる（performance / medium）

- 判定: 採用
- 理由: `TabPane.navigate(to:)` が既に `load` しつつ保留URLも設定するため、次回の `updateNSView` で同一URLが再読み込みされていた。
- 対応: WebViewが存在する場合は保留を設定せず直接読み込むよう修正した。

### 7. `GitHubAppUpdater.language` のデータ競合（bug / medium および high の重複2件）

- 判定: 採用（重複指摘を1件に統合）
- 理由: メインスレッドから書き換え、detachedタスクからも読む可変プロパティが `@unchecked Sendable` クラス上に無保護で存在していた。
- 対応: `NSLock` で保護したアクセサに変更した。

### 8. ダウンロード一時ファイルの移動タイミングによるレース（bug / high）

- 判定: 採用
- 理由: `didFinishDownloadingTo` の `location` はデリゲート復帰後に削除されるため、継続処理で移動する従来実装では失敗し得た。
- 対応: デリゲート内で同期的に宛先へ移動し、結果だけを継続処理で返す構造に変更した。

### 9. UpdateControllerの変更が画面へ転送されない（bug / high）

- 判定: 採用
- 理由: `AppView` は `AppViewModel` のみを監視しており、更新ダイアログや進捗表示が再評価されない可能性があった。
- 対応: `AppViewModel` が `updateController.objectWillChange` を転送するよう購読を追加し、転送されることをテストで確認した。

### 10. ダウンロード途中で切断されると恒久エラーになる（bug / high）

- 判定: 採用
- 理由: HTTPステータスを見ずに例外をHTTPエラーとして扱っていたため、一時的な通信エラーが「HTTP 200」として恒久エラー分類され、再試行されなかった。
- 対応: ステータスコードが非2xxの場合のみHTTPエラーとして扱うよう修正した。

### 11. ミュートが2秒後に元へ戻る（bug / high）

- 判定: 採用
- 理由: 注入スクリプトの定期適用が初回のミュート状態をクロージャで固定して保持していた。
- 対応: 状態を `window.__tsvMuted` に持たせ、定期適用が毎回最新値を読むよう修正した（テストの文字列判定も更新）。
