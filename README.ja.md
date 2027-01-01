# SimpleMediaPlayer

[English](README.md) | **日本語**

自分の好みを詰め込んだメディアプレイヤーです。
音声・動画ファイルの取り込み、ローカルライブラリの閲覧、プレイリスト管理、再生操作、歌詞表示、音声のビジュアライザーに対応しています。

## 必要な環境

- Xcode 27.1以降（Swift 6以降とMusic UnderstandingのSDKを含む。Xcode 27.1 Betaにも対応）
- Xcodeプロジェクトが対応するAppleプラットフォームのSDK
- macOS 27以降、iOS 27以降、またはiPadOS 27以降（音楽解析には[Music Understanding](https://developer.apple.com/documentation/musicunderstanding)を使用）

埋め込みタグの形式別・項目別の対応範囲は[音声メタデータの対応表](docs/embedded-audio-metadata.ja.md)（[English](docs/embedded-audio-metadata.md)）を参照してください。
[追加の音声形式](docs/extended-audio-formats.ja.md)（[English](docs/extended-audio-formats.md)）には、WMA・WavPack・Monkey's Audio・Musepackの再生、キャッシュ、制限事項を記載しています。

## 再生順、歌詞、動画の続き再生

曲のメニューで「次に再生」か「最後に再生」を選ぶと、同じ曲を何度でもキューに追加できます。MacとiPadではツールバー、iPhoneでは再生デッキの「次に再生」を開きます。これから再生する曲の「…」で順序を変えたり、キューから取り除いたりしても、ライブラリと保存済みプレイリストは変わりません。「キューをクリア」は再生を停止し、現在の曲もキューから外します。

シャッフルは再生中の曲より後ろを並べ替えます。全曲リピート中にオンにすると、先頭に戻ってから再生する曲も並べ替えます。オフにすると、追加と削除を反映した元の順序に戻ります。リピートボタンを押すたびに、オフ、全曲、1曲の順で切り替わります。1曲リピート中も「次へ」で次の曲に移れます。

サンプルレートとチャンネル構成が同じ曲を並べると、次の曲の先読みが間に合った場合に自動でギャップレス再生します。録音に含まれる無音はそのまま残ります。圧縮音源では、デコーダーが識別できない余白が残ることがあります。形式が異なる場合や先読みできない場合は、現在の曲を最後まで再生してから次の曲を読み込みます。

時刻付き歌詞の行を選ぶと、その位置に移動します。一時停止中は再生を始めません。手動で歌詞をスクロールしたあとに「現在の行に戻る」を選ぶと、再生位置への追従を再開します。

途中まで見た動画をライブラリから選び直すと、前回の位置から再生するか、先頭から再生するかを選べます。最後まで再生した動画や、ライブラリから削除した動画の視聴位置は消去します。

## 練習と選曲

「次に再生」から「練習」を開き、再生位置をA点とB点に指定して「リピート開始」を選ぶと、0.5秒以上の区間を繰り返せます。解析結果があれば、拍に合わせたり、1・2・4・8小節や現在のセクションを選んだりできます。区間外へ移動するとリピートが解除されます。ライブラリの曲には名前付きのキューポイントを保存でき、一時停止のまま移動することもできます。

LEDパネルの「音楽解析」でボーカル、ドラム、ベース、その他の楽器を選ぶと、追加解析を行い、音が鳴っている区間と現在の状態を表示します。「曲構成と勢い」を選ぶと元の表示に戻ります。

「すべての曲」の「詳細検索」では、原曲のBPMの範囲、主音、長調・短調を指定できます。再生速度やキーを変えても検索結果は変わりません。名前を入力して「スマートプレイリストとして保存」を選ぶと、検索条件と並び順を保存し、ライブラリの変更に合わせて曲目が更新されます。

「次に再生」の「似ている曲」では、解析済みの候補から選んだ曲だけをキューに追加します。「スマートシャッフル」は最近聴いた曲を後ろに回しやすくします。10秒以上再生したライブラリの曲を直近100曲まで端末に記録します。「設定」の「再生操作」で「再生履歴を消去」を選ぶと消せます。

## システムの再生操作と動画

コントロールセンターやロック画面の「再生中」から、再生・一時停止、前後の曲への移動、シークができます。対応するイヤホンと Mac のメディアキーでも操作できます。音声を停止すると先頭から再開でき、キューをクリアすると再生情報も消えます。

iPhone と iPad では、ほかのアプリに切り替えたり画面をロックしたりしても音声を再生できます。通話などの中断後は、システムが再開を勧め、同じ項目の再生を続ける場合だけ自動で再開します。イヤホンを外すと一時停止します。

動画の通常表示とフルスクリーンでは、「音声と字幕」で選択できるトラックを切り替えられます。対応する環境では「ピクチャ・イン・ピクチャを開始」で動画を小窓に移せます。シークバーをドラッグすると移動先の画像と時刻が表示され、離すとその位置に移動します。画像を取得できない場合も時刻で操作できます。

アートワークのない動画には、端末上で選んだ代表画像を一覧に表示します。原本や書き出し用のタグは変わりません。自分でアートワークを削除した動画には代表画像を表示しません。

## iPhone Duo

開いた内側の画面では、サイドバー・メディア一覧・詳細・LED再生パネルを表示します。幅の狭いウィンドウと閉じた外側の画面では、iPhone向けのタブとデッキを使います。レイアウトが変わっても、再生とライブラリの閲覧状態を引き継ぎます。対応する表示とSimulatorでの確認方法は[レイアウトと検証](docs/iphone-duo.ja.md)を参照してください。

## ローカライズ

アプリは英語と日本語に対応し、システムの言語設定に従って表示します。
画面の文言は `SimpleMediaPlayer/Localizable.xcstrings`、Musicへのアクセス権限の説明は `SimpleMediaPlayer/InfoPlist.xcstrings` で管理しています。
LEDパネルの表記（`EQ`、`KEY`、`SPEED`、`VOLUME`、`ON`／`OFF`）、`BPM`、数値表示は、どちらの言語でも同じ表記を使います。アクセシビリティ用の説明は別途翻訳します。
翻訳不要のカタログ項目には `shouldTranslate: false` を設定します。

## ビルドとテスト

ビルド時にSwiftLintが自動実行されます。Xcode、`start.sh`、`install.sh`、`install-ios.sh` のいずれを使う場合も、初回ビルドの前にXcodeでプロジェクトを開いてパッケージを解決し、プラグインの **Trust & Enable** を選択してください。
lintの実行方法や設定は[SwiftLintガイド](docs/swiftlint.ja.md)を参照してください。

```sh
xcodebuild -project SimpleMediaPlayer.xcodeproj -scheme SimpleMediaPlayer build
xcodebuild -project SimpleMediaPlayer.xcodeproj -scheme SimpleMediaPlayer test
```

macOSで `./scripts/benchmark-library.py` を実行すると、実際のライブラリと分離したインメモリストアで、1万・5万・10万曲の一覧表示、検索、並べ替え、プレイリスト追加候補、500件追加中のスクロールを各3回計測します。結果は `.build/library-*/` に保存されます。対象コミットや曲数の指定方法は `./scripts/benchmark-library.py --help` で確認できます。

## Xcodeのデバッガーを使わずに起動する

リポジトリ内の起動スクリプトを使うと、Xcodeからデバッグ実行せずに、通常のmacOSアプリとしてビルド・起動できます。

```sh
./start.sh
```

引数を指定しない場合は、既存のReleaseビルドを起動します。ビルド済みのアプリがなければ、先にビルドします。
ビルド成果物は、リポジトリ内のGit管理対象外ディレクトリ `.build/` に保存されます。次のオプションも指定でき、組み合わせて使えます。

```sh
./start.sh rebuild       # Release版をクリーンビルドし、~/Applications にインストールして起動
./start.sh debug         # Debug版をビルドして起動
./start.sh rebuild debug # Debug版をクリーンビルドし、同じ場所にインストールして起動
```

アプリバンドル内の実行ファイルは、次の場所にあります。

```text
.build/DerivedData/Build/Products/Release/SimpleMediaPlayer.app/Contents/MacOS/SimpleMediaPlayer
```

配布用のmacOSアプリを作成するには、Xcodeで `SimpleMediaPlayer` スキームを選び、**Product > Archive** からアーカイブを作成して、アプリを書き出してください。
iPhone・iPad向けのビルドは署名が必要で、Xcode、Finder、Apple Configuratorなどを通じてインストールします。macOSアプリのように、単体の実行ファイルとして起動することはできません。

## macOSアプリをインストールする

リポジトリのルートで次のコマンドを実行すると、Release版をアドホック署名でビルドし、`~/Applications` にインストールします。

```sh
./install.sh --scheme SimpleMediaPlayer
```

`./start.sh` でRelease版をビルド済みなら、そのアプリを直接インストールできます。

```sh
./install.sh --app .build/DerivedData/Build/Products/Release/SimpleMediaPlayer.app
```

インストール直前に、スクリプトは同じバンドルIDで起動中のアプリをすべて強制終了します。インストール後は `~/Applications` から手動で起動してください。
インストール先は `--destination DIR` で変更できます。すべてのオプションは `./install.sh --help` で確認できます。

## iPhone実機にインストールする

[コード署名](#コード署名)を設定し、`xcsift` をインストールしてください。開発者モードを有効にしたiPhoneをUSBまたはWi-Fiで接続し、Xcodeで利用できる状態にしてから実行します。

```sh
./install-ios.sh
```

スクリプトはiPhone向けのRelease版を署名付きでビルドし、インストールします。利用可能なiPhoneが複数台ある場合は、表示されたUDIDを `./install-ios.sh --device UDID` に指定してください。インストール後はiPhoneのホーム画面から起動できます。

## iPhone・iPadでのMusicライブラリ

iPhone・iPadでは、ライブラリのメニューに **Musicから再生…** と **Musicから取り込み…** があります。どちらもシステムのメディアピッカーを開き、端末にダウンロード済みでDRMのない曲だけを選べます。Apple Musicのサブスクリプション楽曲、保護された曲、クラウドにしかない曲は対象外です。

- **Musicから再生…** は、選んだ1曲を一時的なコピーとして書き出し、アプリ自身のプレーヤーで再生します。イコライザー、キー・速度の調整、ビジュアライザー、音楽解析は通常どおり使えます。ライブラリには追加せず、キューを置き換えるかクリアして、その曲がキューから外れると一時コピーを削除します。この曲に対する情報編集、調整済みコピーの保存、AAC版の作成は無効になります。
- **Musicから取り込み…** は、選んだ曲をアプリのメディアディレクトリへ書き出し、通常のライブラリ項目として登録します。AAC、Apple Lossless、MP3、AIFF、WAVは元の符号化を維持し、それ以外の符号化はAACに変換して結果メッセージで知らせます。Music側のメタデータとアートワークを、ファイルに埋め込まれたタグより優先します。すでにMusicから取り込んだ曲は飛ばします。Musicライブラリの原本は変更しません。

この機能にはMusicライブラリへのアクセス権限（`NSAppleMusicUsageDescription`）が必要です。拒否された場合はアプリが理由を示し、設定を開くボタンを表示します。

## メディアの保存場所

取り込んだメディアファイルは、元の場所を直接参照せず、アプリ専用のメディアディレクトリにコピーして管理します。

サンドボックス化されたmacOSアプリでは、バンドルIDに基づく次の場所に保存します。

```text
~/Library/Containers/<Bundle ID>/Data/Library/Application Support/<Bundle ID>/Media
```

ファイル名はUUIDを使って生成し、元の拡張子を維持します。例：`2E3102B4-4359-4180-A481-C7EAB1DE9E49.mp3`。

## コード署名

シミュレーター向けのビルドは、そのまま実行できます。macOSで既定の署名チームを利用できない場合や、iPhone・iPad実機向けにビルドする場合は、Git管理対象外の `Configs/Signing.local.xcconfig` を作成し、自分のApple Developer Team IDを設定してください。

```
DEVELOPMENT_TEAM = XXXXXXXXXX
```

この設定は、Debug・Releaseともにアプリ、単体テスト、UIテストのすべてに適用されます。Xcodeでターゲットごとに別のチームを指定すると、macOSでアプリがテストバンドルを読み込めなくなることがあります。

## ライセンス

ソースコードは[MITライセンス](LICENSE)で公開しています。

同梱フォントには、MITライセンスではなくSIL Open Font License（OFL）が適用されます。

- DSEG7 Classic Mini — [OFL-DSEG.txt](SimpleMediaPlayer/Resources/Fonts/OFL-DSEG.txt)
- DotGothic16 — [OFL-DotGothic16.txt](SimpleMediaPlayer/Resources/Fonts/OFL-DotGothic16.txt)
- Dotrice — [OFL-Dotrice.txt](SimpleMediaPlayer/Resources/Fonts/OFL-Dotrice.txt)
