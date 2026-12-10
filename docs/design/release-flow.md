# アプリケーションのリリースフロー

## 目的

アプリ本体を GitHub Releases で配布します。更新の確認とインストールの仕組みは [アプリ更新](./feature/update-application.md) を参照してください。

本プロジェクトには GitHub Releases へ配布する外部ライブラリがありません（WebView は OS 標準のコンポーネントを利用し、外部ツール同梱・取得はしません）。このため、push するものが無い `Release Tools` ワークフローは導入しません。将来配布するライブラリが生じた場合に限り、更新が無ければ何もせずに終了し、更新がある場合だけ配布物を公開する形で追加します。

## CI

`.github/workflows/ci.yml` が `main` への push と Pull Request で次を確認します。

- Xcode プロジェクトのテスト実行（ビルドも兼ねます）

対象は Swift ソース・Xcode プロジェクト・Xcode バージョン固定ファイル・CI と Release のワークフローです。

Xcode のバージョンは `.xcode-version` に固定し、CI と Release で同じ Xcode を選択します。DerivedData は GitHub Actions のキャッシュに保存し、CI と Release で同一のキー・配置で共有します。これにより、前回のビルド成果物を復元して変更箇所だけを再ビルドします。

## アプリ本体のリリースフロー

アプリ本体は `.github/workflows/release.yml` でリリースします。

1. GitHub の **Actions** タブで **Release** を選ぶ。
2. **Run workflow** を押し、`bump`（`major` / `minor` / `patch`）を選ぶ。
   - 初回リリース（`v*` タグが無い場合）は Xcode プロジェクトのバージョンをそのまま使います。
3. 最新の `v*` タグと `bump` から次のバージョンを算出し、同じタグが無いことを確認します。
4. テストと Release ビルドを実行し、表示バージョンはビルド設定として注入します。
5. `TreeStreamViewer.app` を配布用に組み立てます。
6. ad-hoc 署名して `.app` を ZIP 化し、SHA-256 を計算します。
7. `update-info.json` を生成し、ZIP・チェックサム・ライセンスと一緒に添付します。
8. Git タグ（`vX.Y.Z`）を作成・push し、GitHub Release を作成します。

アプリ更新では配置先を `TreeStreamViewer.app` にします。異なるバンドル名のアプリから起動していた場合も移行します。新しいアプリを配置後に旧バンドルを退避して起動し、起動失敗時は旧バンドルを復元します。退避した旧バンドルは次回以降の起動時に60秒以上経過したものだけ削除します。既存設定を引き継ぎます。表示名とバンドル名は `TreeStreamViewer` です。

### アプリ本体の配布物

- `Tree-Stream-Viewer-v<version>-macos.zip`（`.app` を格納）
- `update-info.json`（`version` / `url` / `sha256`）
- `SHA256SUMS.txt`
- `LICENSE`

## 失敗時の対応

- タグ作成後に失敗した場合は、タグと Release を確認してから再実行します。
- 公開済みのアセットはワークフローから再生成します。
- アプリ側の更新確認が失敗しても、保持していた更新状態は About 画面で確認できます。

## 注意事項

- 配布バイナリは `macos-latest` のネイティブアーキテクチャのみで、Intel 向け Universal Binary は未対応です。
- 配布は ad-hoc 署名です。初回起動時に Gatekeeper の警告が出ます。
- アプリのアプリアイコンは同梱していないため、既定のアイコンで表示されます。
