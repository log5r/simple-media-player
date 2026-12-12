# SimpleMediaPlayer の開発指針

## 作業範囲

- **調査・レビューのみ**なら編集せず、指摘には該当箇所・発生条件・影響を示す。
- **文書のみ**なら差分・リンク先・実装との整合性を確認する。ビルド・テスト・lint は省く。ただし PR 向けの push 前は iOS テストを行う。
- **コード変更**では実装・呼び出し元・関連テストを調べ、既存の設計に沿って変更を最小限にする。レビュー指摘はコードと仕様で確かめ、妥当なものを修正する。

## アプリの実装と検証

- [開発要件](README.ja.md#必要な環境)に従い、アプリは Swift 6 で実装する。macOS・iOS・iPadOS ごとに影響と API の可用性を確認する。
- 機能追加では利用操作を洗い出し、完了条件ごとに検証方法を決める。メディア形式の追加では取り込み・再生・解析・情報表示・編集・書き出し・削除を確認する。
- [ローカライズ方針](README.ja.md#ローカライズ)に従い、UI は英語と日本語でそろえる。LED などの共通表記でもアクセシビリティ用の説明は翻訳する。
- 不具合の発生条件（競合時の完了順序やロック保持、境界入力の処理経路など）を再現し、可能なら修正前の失敗と修正後の成功を確認する。
- 提出前に差分と呼び出し元を見直し、別の呼び出し元・状態遷移・処理経路にも同じ原因の不具合がないか調べる。検証結果と未検証の条件を報告する。
- 再利用できる調査結果、設計判断、不具合の原因と検証方法は GitHub Wiki に記録する。

## Code Review Rules

実装・レビューでは該当する項目をすべて確認する。

- **非同期処理**では要求と結果を対象項目・読み込み世代にひも付ける。切り替え・停止・一時停止・クリア・削除を区別し、キャンセル要求の有無を問わず、結果の適用時と保留中の操作の実行時に現在の状態で有効かを再判定する。
- **MainActor の応答性**を調べるときは UI から同期 I/O・メディア解析・ロック待ちまでたどる。`async` や一部をバックグラウンドに移した処理も、呼び出し元のアクターとロック保持範囲を確認する。応答性とキャンセルは値の取得とは別に検証する。
- **デコーダーなどの逐次処理**では初期化・検証を経路間でそろえ、通常処理・終端の排出・失敗・キャンセルを確認する。終端で初めて出力される場合も扱い、終端までの結果を確認してから成功判定とキャッシュの確定を行う。
- **外部形式・依存ライブラリ**は採用バージョンの仕様・実装と入力例で単位・戻り値・有効なタグ配置を確かめる。単純な生成例以外の有効入力と異常入力も変更に応じて試す。
- **複数箇所で保持する値**は項目ごとに保存先と読み込みの優先順位を決める（原本・ライブラリ・編集用データ・キャッシュ）。編集後に再読み込みし、原本に残る値で意図的な削除や空値が上書きされないことを確認する。

## ビルド・テスト・lint

リポジトリのルートで実行する。関連テストから始め、影響範囲に応じて検証を広げる。

- Xcode のビルド・テストには `./scripts/ci-xcodebuild.sh <ログ名> <xcodebuild の引数>` を使う。実行前に `command -v xcsift` で確認し、未導入なら報告する。整形出力で詳細が足りないときだけ保存ログを検索し、該当箇所を読む。
- 別スクリプトでも `set -o pipefail` を使う。標準出力・標準エラーは `tee` で実行ごとに別ファイルへ保存し（`.build-logs/`）、`xcsift -f toon -w` で整形する。失敗時も保存先を表示し、パイプラインの終了コードを返す。
- [SwiftLint](.swiftlint.yml) はビルド対象で自動実行される。[全ターゲットの lint](docs/swiftlint.ja.md#lintの実行) には `./scripts/lint.sh` を使う。ベースラインへの追加は違反ごとに妥当性を確認する。

### macOS

[既定のテストプラン](SimpleMediaPlayer.xctestplan)には UI テストも含まれる。手元では単体テストに絞る。

```sh
./scripts/ci-xcodebuild.sh macOS-unit-tests \
  -project SimpleMediaPlayer.xcodeproj -scheme SimpleMediaPlayer \
  -destination 'platform=macOS' -derivedDataPath .build/DerivedData \
  -only-testing:SimpleMediaPlayerTests test
```

- スイートを絞るには `-only-testing:SimpleMediaPlayerTests/<スイート名>` を使う。ビルドだけなら最終行を `build` に替える。
- 手元の入力ソース設定を保つため、UI テストは GitHub Actions の [macOS UI Tests](.github/workflows/macos-ui.yml) で対象ブランチを指定して実行する。ログと `.xcresult` は `ci-logs-test-results-macos-ui` に保存される。

## PR への push とマージ

- `./scripts/test-ios-simulator.sh` の成功を確認してから **push** する。PR の「確認」に結果を記載し、実行できなかった場合は理由を明記する。
- [Swift CI](.github/workflows/swift.yml) は `main` 向けの PR と `main` への push では iOS Simulator 用のビルドまで行い、iOS の単体テストは夜間・手動実行時のみ行う。CI に合わせる場合は [Xcode 設定](.github/actions/setup-xcode-build/action.yml)を参照し、使用したバージョンを記載する。
- **マージ前**にドラフトを Ready for review にし、GitHub の「Codex Review Summary」でマージ対象コミットの Code Review 完了を確認する。修正を push したら新しいコミットのレビュー完了を待つ。
