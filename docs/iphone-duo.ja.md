# iPhone Duoのレイアウトと検証

[English](iphone-duo.md) | **日本語**

Xcode 27.1以降のiOS SDKでビルドします。iOS 27.1の予約領域とArrangementViewのAPIは、iOS専用の実装と可用性チェックで限定し、iOS 27.0では通常のレイアウトへ戻します。macOSのネイティブ操作とデッキの寸法は維持します。

## 画面の選択

機種名、`UIDevice`のidiom、物理ピクセル数から表示を判定しません。シーンのhorizontal size classがcompactならiPhoneのタブとデッキ、regularなら広い画面用のライブラリを使います。size classを取得できない場合だけ、現在のViewの幅600ptを境界にします。

展開したDuoでは、`reservedRegions(kind: .division, options: [.includeInactive])`から画面の分割領域も取得できます。rootでこの機能の有無を確認し、`usesDividedDisplay`で共有するため、ヒンジ領域がinactiveなOpenでもDuo用の表示を選べます。分割領域が縦に延びるときは横向きのNavigationSplitViewと下部パネル、横に延びるときは縦向きの再生画面を表示します。画面を回すとその時点の分割領域から表示が決まり、検索キーボードで一覧が低くなっても向きの判定は変わりません。iPadは広い画面用のライブラリ、macOSはネイティブ操作と既存のデッキ寸法を使います。

広いiOS画面のサイドバーは180〜240pt、基準200ptです。一覧と詳細を含む領域の高さが300pt以上あり、幅から240ptの詳細を引いても一覧に480pt以上残るとき、詳細を一覧の横に置きます。一覧が480ptより狭いと、Artist以降の列が詳細の下に隠れるためです。DuoのOpen縦向き（幅669pt）など領域が狭い場合や、アクセシビリティ用の文字サイズでは、Detailsボタンからシートで表示します。EQも一覧の高さが430pt未満になる場合はシートに移します。これらの数値は部品の配置に必要な幅と高さであり、Duoの画面解像度ではありません。

iPadの広いライブラリと、広いレイアウトで横向きのiPhone・Duoでは、検索フィールドを詳細列のタイトルの下に表示します。`.navigationBarDrawer(displayMode: .always)`を使い、詳細列のナビゲーションバーが検索フィールドの幅を決めます。iOS 27.1のiPhone・Duoの横向きでは、縦に並ぶナビゲーションバーが一覧の右側の安全領域になります。一覧を右端まで横スクロールすると、最後の列はバーの手前で止まります。Duoの縦向きのライブラリではサイドバー列を隠し、詳細列の`.toolbar`に検索フィールドを置きます。一覧の下端に安全領域を設けるため、最下行を検索フィールドとCloseより上までスクロールできます。

## 再生パネルと半折り表示

Duoの横向きでは、再生パネルの右半分をLED領域、左半分をコンパクトな操作領域に割り当てます。音量調整は高さ44ptの横一列にまとめ、ミュートと出力先のボタンを除いた残りの幅いっぱいにバーを伸ばします。再生・音量・調整ボタンは44pt以上のタッチ領域を保ち、狭い領域では段組を変え、さらに不足する場合は操作部をスクロールできます。展開した操作部のミュート／ミュート解除と出力先（AirPlay）にも、再生ボタンと同じ四角い背景・輪郭・影を使います。

Duoの縦向きでは、再生画面の上部を幅いっぱいの上下2段に分け、上段にLED、下段にメーターとランプを置きます。画面の下半分には、シーク・再生・音量・調整と画面移動の操作を置きます。LED板・シーク・操作行・画面移動の左右端は、iPhoneのデッキと同じく16ptの1本のカラムにそろえます。操作部は上下中央ではなく、シークを上端から16ptに置き、行間8ptで詰めます。平らに開いた状態では、操作部が使わない下半分の高さをLEDとメーターに渡します。半折りの状態では、LEDとメーターを折り目より上に残すため、上下の半分に分けたままにします。画面移動のLibrary・Equalizer・Details・Settings（ビデオではShow Videoを追加）は、アイコンと短い文字を持つ角丸3ptの等分セルで、縦向き・横向きとも1行に並べます。アクセシビリティ用の文字サイズでは、文字が収まるように縦に並べます。音量の行は−／＋を置かず、iPhoneのデッキと同じくミュート｜スライダー｜出力先の1行にします。Libraryボタンで同じView内のライブラリを開き、Closeで再生画面へ戻ります。半折りの縦向きでは、ライブラリを有効な横方向の分割領域より下に、上端の角を丸めたシートの形で表示し、上半分のLEDとメーターを隠しません。キーボードなどで分割領域より下の高さが280pt未満になる場合は、従来どおり画面全体に表示します。どちらの配置でも同じViewを使うため、検索や閲覧の状態は保たれます。同じ姿勢では、再生画面の設定・イコライザー・詳細のシートも`.medium`の高さで開き、引き上げると`.large`に広がります。この配置はOpenとBookの両方で使います。展開したDuoでは保存済みのClassicやLED左配置よりこのデザインを優先し、iPadとmacOSでは保存済みの設定を使います。縦向きのLEDは画面の角に接しないため、LED板の角がアダプティブの場合も、OpenとBookの両方でLEDの4つの角すべてに同じ小さな固定の半径を使います。角丸を選んだ場合の表示は変わりません。

縦向きの再生画面は、BookでもOpenと同じく現在のViewの中央で上下に分け、折り目のdivisionによる空白を追加しません。シークバーもdivisionを避けず、折り目をまたいで配置できます。カメラなどのactiveなocclusionは引き続き各部品のローカル座標で避けます。横向きの再生パネルとライブラリの標準コンテナは、従来どおり折り目に適応します。

ClosedでNow Playingを開いてから展開した場合も、デッキのDisplayページを同じ縦向き・横向きのデザインに切り替えます。横向きでは、左の操作列の左端を16ptにし、ページ切り替えの左右端を操作列の左端とLED板の右端に合わせます。全画面表示の提示元、選択中のページ、編集シートの所有者は維持します。通常のcompact表示では既存の縦スクロールを使います。ほかのデッキ配置に使うArrangementViewは、NavigationStackの内側、各ScrollViewの外側に置きます。標準ツールバーに属する表示切り替え・設定・フィルターには、iOS 27.1の縦配置の優先設定を適用します。

フルスクリーン動画は、縦向きで半折りの場合、有効な横方向の画面分割領域とそのマージンより上の領域に収めます。再生／一時停止・閉じるボタンは分割領域より下に置き、動画と重ならず、カメラなどのactiveなocclusionも避けます。完全に開くか横向きにすると、動画は画面全体へ、操作ボタンは右上へ戻ります。配置変更中も同じAVPlayerを使用し、再生・一時停止・閉じる操作を維持します。開いたDuo、通常のiPhone、iPad、macOSでは従来どおり中央に表示します。

iPhoneのデッキの再生操作・ランプ・ミュート・出力先・ページ切り替えは、macOSと同じ角丸3ptの輪郭と影を持つ高さ44ptの行です。横の安全領域がある縦に短いcompactデッキでは、LEDを254ptまで縮め、LEDの情報とステレオスペクトラムを残したまま、Closedの初期表示に再生操作と音量を収めます。さらに狭い領域ではスクロールできるようにします。Closedの横向き（678×466pt）のように、compactの横向きで操作部332ptとLED 220ptと左右の余白が入る幅があれば、操作部を左、LEDを右に並べ、スクロールせずに再生操作を表示します。LEDが狭い場合は、時刻の文字を小さくして隣の補助情報と同じ行に収めます。通常のiPhoneの縦向きでは、余る高さをLEDに渡し（上限340pt）、アクセシビリティ文字サイズでは300ptの表示と縦スクロールを維持します。曲一覧の複数選択バーは、背景の拡張を下の安全領域だけに限り、縦のタブバーの下へ広がらないようにします。再生ドックの上に置く既存の配置は維持します。

## ツールバーとキーボードコマンド

iOS 27.1のClosedの外側画面では、ナビゲーションバーとタブバーを右端に縦に並べます。ツールバーの項目は縦に並べられる標準の`ToolbarItem`のままにし、`HStack`でまとめず、ボタンに固定の寸法やアイコンだけのラベルスタイルを指定しません。ライブラリのルート、曲一覧、デッキの補助的な操作は`ToolbarOverflowMenu`に置き、省略記号のボタンはシステムのoverflowボタンだけにします。Filters、Add Tracks、Done、Close、Edit Lyricsには`visibilityPriority(.high)`を指定し、ほかの項目より表示を優先します。Add Tracksにはさらに`topBarPinnedTrailing`を指定し、検索中に領域が足りない場合を除いて表示を保ちます。ほかの項目は既定の順序に従います。Doneは文字だけの項目なので横に残る場合があります。ツールバーの項目がCloseだけのシート（設定、再生の調整、イコライザー）は、iOS 27.1で`toolbarVerticalBehavior(.disabled)`を指定して横のバーを保ちます。狭い画面でボタン1つのために縦の列を使わないためです。

Closedの横向きのプレイリストでは、戻る・Add Tracks・overflowを表示するため、タブが現在のPlaylistsのアイコン1つにまとまることがあります。そのアイコンから標準の選択メニューを開き、Searchなどへ移動できます。

再生のキーボードコマンドは、端末のidiomではなく、フォーカス中のシーンにある操作の提供元で判断します。compactと展開の各レイアウトは`AppMenuActions`を提供します。Duoの縦向き再生画面のように、iOSの再生シーンにレイアウト固有の提供元がない場合は、SpaceとCommand+左右矢印キーでplayerを直接操作します。macOSでは提供元がなければ、これらのコマンドは無効のままです。

compactのレイアウトでデッキを表示していない間は、Command+Option+Eでライブラリのイコライザーのシートを開閉します。デッキの表示中は、シーンが提供するデッキ専用のイコライザーコマンドを優先します。ClosedからOpenの横向き・縦向きやBookへ切り替えても、同じデッキのシートを開閉し、メニューのShow Equalizer／Hide Equalizerもデッキの表示状態に従います。ライブラリのイコライザーのシートと、保存済みのインラインパネルの設定は変更しません（[#146](https://github.com/log5r/simple-media-player/issues/146)）。

デッキでほかのシート、ポップオーバー、全画面の動画を表示している間は、イコライザーを開く要求を破棄して何もしません。デッキを閉じた後に、閉じる前のコマンドがライブラリの状態を変更することも防ぎます。

## 状態と処理の所有者

LibraryBrowsingStateはレイアウトの分岐より上で保持します。分類・グループ・プレイリストの経路、検索・フィルター・並び順、選択、複数編集と閲覧位置を共有し、縦向きの再生画面とライブラリの切り替えでも引き継ぎます。iOSの設定、情報・歌詞編集、複数編集、アートワーク拡大、書き出しの命名シートも、分岐で消えない提示元から開きます。デッキのページと編集シート、動画の全画面表示は、それぞれの安定した親Viewが保持します。デッキのイコライザーのシートはキーボードコマンドからも開くため、表示状態をLibraryBrowsingStateが保持し、デッキを閉じると閉じた状態に戻します。

一覧の更新を行うLibraryListUpdatesは、縦向き・横向きの分岐より上の親に1つ置きます。各枝に付けると、新しい枝が更新した後に古い枝の`onDisappear`が共通の一覧をキャンセルし、入力と表示項目を消す場合があります。共通の親に置くことで、回転中も更新元の寿命を維持します。

PlayerViewModelを作り直したり、開閉を理由に停止・再読み込みしたりしません。シーク操作は開始時の項目IDと再生世代を記録し、停止・切り替え・同じ曲の再読み込み・エンジンリセット・失敗のあとに届く古い完了を拒否します。一時停止・再開・レイアウト変更では世代を変更しません。

画面の開閉や回転で同じ共有シートを作り直すときは、`SharedExportSession`が書き出し済みの一時ファイルを保持します。古いコントローラーからの完了通知は提示IDで識別して無視します。

共有が中断した後に「書き出す…」を選ぶと、前回の共有をキャンセルし、現在のリストからファイルを作り直します。共有の完了、キャンセル、セッションの解放時に、そのセッションの一時ファイルを削除します。

## 確認方法

IPhoneDeckLayoutTestsと、ClosedのDuo・通常の縦向きiPhone上のIPhoneDeckLayoutUITestsで、スペクトラムと再生操作の同時表示、LED内容の見切れ、通常iPhoneの表示高、アクセシビリティ文字サイズのスクロールを確認します。ClosedのDuo上のClosedDuoEqualizerUITestsで、ライブラリとデッキでのCommand+Option+Eによるイコライザーの開閉、横のツールバー、再生の調整やアートワークの拡大表示の上では開かないことを確認します。CompactSelectionToolbarUITestsは、再生ドック表示中の選択と編集を英語・日本語で確認し、最大アクセシビリティ文字サイズも使います。OpenのSplit Viewの左右でも繰り返します。XCTestのキャプチャが非表示の画面を指す場合、選択テストはskipするためDevice Hubで直接確認します。Duoの撮影では`simctl io <device> enumerate`で画面IDを調べ、`simctl io <device> screenshot --display=<screen-ID> <path>`で表示中の画面を明示します。

Xcodeの全体設定を切り替えず、コマンドごとに`DEVELOPER_DIR`を指定します。

```sh
DEVELOPER_DIR=/Applications/Xcode-27.1.0-Release.Candidate.app/Contents/Developer \
xcodebuild -project SimpleMediaPlayer.xcodeproj -scheme SimpleMediaPlayer \
  -destination 'platform=iOS Simulator,name=iPhone Duo' \
  -derivedDataPath .build/DuoDerivedData \
  -clonedSourcePackagesDirPath .build/SourcePackages \
  -skipPackagePluginValidation CODE_SIGNING_ALLOWED=NO build
```

`DuoDeckEqualizerTransitionUITests`は、Closedで開いたデッキのイコライザーを表示したまま、Openの横向き・Openの縦向き・Bookの縦向きへ切り替える3件のテストです。次の例では、姿勢変更とキー入力をDevice Hubで行います。`TEST_RUNNER_`を付けた環境変数は、テストrunner内では`DUO_INTERACTIVE_POSE_TESTS`と`DUO_INTERACTIVE_KEYBOARD_TESTS`として渡されます。XCTestのキー入力が届く環境では、キーボード用の変数を省略できます。合成入力では、入力の準備として各Command+Option+Eの直前に未割り当てのF19を1回送ります。Command+Option+E自体は1回だけ送ります。

```sh
TEST_RUNNER_DUO_INTERACTIVE_POSE_TESTS=1 \
TEST_RUNNER_DUO_INTERACTIVE_KEYBOARD_TESTS=1 \
./scripts/ci-xcodebuild.sh duo-deck-equalizer-transitions \
  -project SimpleMediaPlayer.xcodeproj -scheme SimpleMediaPlayer \
  -destination 'platform=iOS Simulator,name=iPhone Duo' \
  -derivedDataPath .build/DerivedData-ios \
  -clonedSourcePackagesDirPath .build/SourcePackages \
  -skipPackagePluginValidation -parallel-testing-enabled NO \
  -only-testing:SimpleMediaPlayerUITests/DuoDeckEqualizerTransitionUITests \
  CODE_SIGNING_ALLOWED=NO test
```

実行前にDevice HubのGeneral設定で「Send keyboard shortcuts to device」を有効にし、実行中も有効のままにします。Command+Option+Eをアプリへ送るために必要です。「Capture Keyboard」は端末へのキー入力時に有効にし、姿勢や向きの変更時には無効にします。各テストで、ログに`DuoPostureStep Closed portrait`が出たらClosedの縦向きを選びます。テストがデッキを開き、`DuoKeyboardStep`が出るたびに「Capture Keyboard」を有効にしてF19を1回、続けてCommand+Option+Eを1回押します。続く`DuoPostureStep`では「Capture Keyboard」を無効にし、シートを開いたまま指定の姿勢へ切り替えます。

向きはDevice HubのRotate Rightボタンで変えるか、`Device > Orientation`から`Portrait`または目的の`Landscape`項目を選んで合わせます。ショートカットの転送が有効な間はCommand+Right Arrowがアプリへ届くため、Device Hubの回転操作には使えません。現在の向きが不明な場合はOrientationから明示的に選び、実際の画面と診断値でも確認します。表示の接続を選び直す必要がある場合は、Device Hubでいったん別の端末を選んでからDuoへ戻します。アプリや開いているシートは維持します。

実画面を回転した後は、キーを送る前にホストのキーボードフォーカスをSimulatorの表示へ戻します。「Capture Keyboard」を有効にし、表示中のアプリ内で操作部のない余白（イコライザーのシートの空いた背景など）をクリックします。その後、F19を1回、続けてCommand+Option+Eを1回押します。これはDevice Hub側のキーボードフォーカスを戻す操作であり、アプリ内の`FocusedValue`とは区別します。Openの縦向きでは「Capture Keyboard」とショートカットの転送が有効でもキーを繰り返すだけでは反応せず、このクリックでフォーカスを戻すと入力できました。

CUAなどの制御プログラムでDevice Hubを操作する場合は、上のコマンドに`TEST_RUNNER_DUO_INTERACTIVE_GATE_TOKEN=issue146-validation`を任意で追加できます。姿勢の各段階と、展開後のHide／Showを確認する段階で、runnerの一時ディレクトリに属する固有の絶対パスを`DuoInteractiveGate <absolute path>`として出力します。待機中はファイルの有無だけを調べ、Simulatorのアクセシビリティ（AX）には問い合わせません。メニュー確認の段階は`DuoMenuStep`で示します。テストはメニュー確認用ゲートの前後に、`AppMenuCommands`と同じ`EqualizerMenuCommand.current`で`FocusedValue`から解決した文言と、実際のシートの状態を照合します。

制御プログラムは、指定の実姿勢への変更、必要な表示接続の選び直し、またはコマンドの表示名の確認を終えてから、ホスト側で`touch '<printed absolute path>'`を実行して進行を許可します。手動でメニューを表示した場合は、Commandを放してメニューを閉じてから許可します。各段階で新しく出力されたパスを使い、600秒以内にファイルが作られなければテストは失敗します。許可後も、実際のシートの状態と姿勢を通常どおり検証します。この変数を指定しなければ、従来の手動操作と待機の手順を使います。

テストはシートの維持と開閉、`FocusedValue`から解決したShow／Hideの文言、ライブラリのシートが非表示のままであること、保存済みのパネル設定が変わらないことを確認します。パネルの設定は`--ui-testing-inline-equalizer`で保存値を有効にしてから確認し、起動引数による値の固定や強制compact表示は使いません。文言の診断はアプリ内のコマンド解決を確認するもので、UIKitに登録されたキーコマンドやシステムが描画したメニューは取得しません。Commandの長押しで実メニューを表示できる環境では、各姿勢の開閉前後にShow／Hideを目視で確認し、その結果を別途記録します。

長いメニュー確認中にfixtureの曲が終わって次の曲へ進まないよう、デッキを開いた後に実際の一時停止ボタンを押します。姿勢の切り替え前に項目ID・キュー・再生世代・一時停止状態を記録し、切り替え後、イコライザーの各開閉後、メニュー確認後、デッキ終了後に同じ値が保たれることを確認します。

- 単体テスト: LibraryLayoutPolicyTests、DuoPortraitPlayerLayoutTests、LibraryBrowsingStateTests、AdaptiveBottomPanelTests、PlayerPlaybackGenerationTests、SharedExportSessionTests、iOSのIPhoneShareSheetTests。境界サイズ、縦向きの表示部の段組、予約領域、削除、曲の再読み込み、共有コントローラーの再生成を確認します。
- `ClosedDuoLandscapeUITests` は、Device Hub で Closed の横向き（678 × 466pt）を選んでから実行します。4件のケースで、日英のツールバー、検索キーボード表示中の Filters、左の操作部と右の LED がスクロールなしで収まることを確認します。割り当てた LED の枠だけでなく、描画した板の寸法、情報とスペクトラムが板の内側に収まること、操作部との重なりも調べます。検索のケースではハードウェアキーボード接続を無効にし、必要なら Device > Keyboard > Toggle Software Keyboard でソフトウェアキーボードを表示します。合成回転や `--ui-testing-compact-layout` は使わず、実際の姿勢と寸法が合わない場合は skip します。
- DuoPlayerDesignUITestsは、各ケースの実際の姿勢と向きをDevice Hubで選んでから実行します。`testLandscapeLEDConsumesRightHalf`はOpenの横向き、`testPortraitVisualsStayAboveControlsAndLibraryReturns`はOpenまたはBookの縦向きで実行します。LEDと操作部の配分、44ptの操作領域、Library・Settingsの表示と終了を挟んだ再生継続を確認します。領域の配分はGeometryReaderの診断値を使い、rootの寸法・安全領域を画面座標に対応付けて、Bookでも表示部と操作部が中央で隙間なく接することを確認します。向きや座標の条件が合わない場合、またはactiveなocclusionがある場合はskipします。`testPartiallyFoldedPortraitDoesNotReserveACenterGap`は半折りの縦向き専用で、中央の配分とシークバーの操作可否を確認します。`testPartiallyFoldedPortraitLibraryAndSettingsStayBelowTheFold`も半折りの縦向き専用で、ライブラリが分割領域の下端から画面の下端までを占め、LEDがその上に残ること、設定シートのCloseが分割領域より下にあることを確認します。`XCUIDevice.orientation`は変更しません。向きの通知だけではDuoの実画面が回転しない場合があるためです。起動時にClassicとLED左配置を指定し、展開したDuoのデザインが優先されることも確認します。
- `DuoPlayerDesignUITests/testLibrarySurvivesRealRotationFromPortrait`はOpenまたはBookの縦向きから起動し、xcodebuildの環境に`TEST_RUNNER_DUO_INTERACTIVE_ORIENTATION_TESTS=1`を指定して実行します。ログの`DuoOrientationStep`に従い、Device Hubで実画面を縦向き→横向き→縦向きに回転します。横向きのライブラリと、縦向きに戻ってLibraryを開いた後の一覧にfixtureの曲が表示され、再生中の項目・キュー・世代が変わらないことを確認します。対話式の回転を有効にしない場合はskipします。
- `DuoPlayerDesignUITests/testPortraitPlayerSpaceTogglesPlayback` は Open または Book の縦向きで実行します。Xcode 27.2・iOS 27.2 の Duo Simulator では、XCTest の `typeKey` で送った Space が再生画面に届かなかったため、Device Hub から入力します。`xcodebuild` の環境に `TEST_RUNNER_DUO_INTERACTIVE_KEYBOARD_TESTS=1` を指定し、`-parallel-testing-enabled NO` で選んだ端末を使います。Device Hub に縦向きの再生画面が見えていることを確かめ、「Capture Keyboard」を有効にします。ログに `DuoKeyboardStep` が出るたびに、修飾キーなしの Space を1回押します。テストは同じ曲が一時停止してから再開することを確認します。
- DuoLibraryOverlapUITestsは、Device HubでOpenを選び、縦向きと横向きでそれぞれ実行します。30曲を追加したfixtureで、縦向きでは詳細を一覧の横に置かないこと、最下行が検索フィールドより上まで、検索フィールドがCloseより上にあることを確認します。横向きでは、検索フィールドがサイドバーの行と縦のナビゲーションバーに重ならないこと、右端まで横スクロールしたGenreとTimeの列がバーの手前で終わることを確認します。Duoの横向きでは要素のタップ位置がずれる場合があるため、最下行はウインドウ座標でタップします。向きが合わない場合はskipします。
- DuoのOpenをDevice Hubで選び、DuoLayoutUITestsとDuoBrowsingUITestsを実行します。回転、再生、設定、分類、プレイリスト、歌詞と書き出し名の草稿を確認します。Xcode 27.1 Betaでは、XCTestが回転を通知しても実際の画面が回転しない場合があります。その場合は`TEST_RUNNER_DUO_INTERACTIVE_ORIENTATION_TESTS=1`を指定し、ログの`DuoOrientationStep`に従ってDevice Hubで回転します。テストは実際のシーン寸法が変わったことを待ち、通知だけでは成功にしません。
- 実際の開閉はDuoFoldTransitionUITestsを使います。`TEST_RUNNER_DUO_INTERACTIVE_POSE_TESTS=1`をxcodebuildの環境に指定し、ログの`DuoPostureStep`に従ってDevice HubでClosed→Book→Openを選びます。XCTestの公開APIに折り姿勢の操作がないため、このテストには操作者が必要です。
- `--ui-testing-duo-layout`のDEBUG診断では、Viewの寸法、size class、安全領域、予約領域、再生状態を記録します。各パネルの`<regionID>Metrics`は、割り当てた領域のグローバル座標`x/y/width/height`を返します。アクセシビリティのグループ矩形は子要素の範囲まで含む場合があるため、パネルの配分を測る用途には使いません。`--ui-testing-compact-layout`は従来iPhoneのテスト用強制指定であり、Duoの実開閉の代わりには使いません。
- UI runnerの入力に制約がある場合は、`--ui-testing-phone-layout --ui-testing-duo-layout --ui-testing-duo-autoplay-probe --ui-testing-audible-layout --ui-testing-duo-long-playback`でDEBUG版を起動します。fixtureの先頭曲を一度だけ再生し、毎秒の`DuoPlaybackMetrics`をstdoutに出します。Device Hubで実際に開閉し、同一項目・キュー・世代、時刻の進行、左右RMSを確認します。UIからの再生開始や編集操作の検証とは区別します。
- macOSとiPad、iOS 27.0のiPhoneもビルドし、関連する操作テストを実行します。`scripts/lint.sh`と`git diff --check`も実行します。

実行結果、観測した寸法と残る未検証条件は[GitHub Wikiの実装記録](https://github.com/log5r/simple-media-player/wiki/iPhone-Duo-Implementation-Plan)に記録します。

FullScreenVideoLayoutTestsで動画の上側配置と操作部の下側配置、分割領域のマージンとローカル座標、完全に開いた状態、横向き、画面を分割しない領域を確認します。縦向きの半折りでDuoFullScreenVideoUITestsを実行すると、生成した動画で実際の分割領域と配置を比較し、両ボタンが分割領域より下にあり、動画と重ならず44pt以上の操作領域を持つことを確認できます。一時停止・再開、ダブルタップで閉じる操作、閉じるボタンも確認します。xcodebuildの環境に`TEST_RUNNER_DUO_FULL_SCREEN_TEST_LANGUAGE=ja`を指定すると、日本語のラベルで同じ検証を実行します。既定は英語です。姿勢や画面座標が一致しない場合はskipします。フルスクリーン再生中に完全に開く・回転する遷移は手動で確認します。`--ui-testing-duo-layout`では`fullScreenVideoMetrics`が動画の配置領域を返すため、有効な分割領域と比較できます。

## App Store 用スクリーンショットの撮影

Device Hub で iPhone Duo の姿勢を選んでから向きを設定します。外側画面は Closed、内側画面は Open で、縦向きと横向きを各1枚撮影します。開閉の直後は、撮影する画面の向きを確認し直します。

`xcrun simctl io 'iPhone Duo' enumerate` で外側の `LCD` と内側の `LCD-1` を確認し、撮影時は両方とも `--display` で指定します。Xcode 27.2 では、指定を省略すると画面を選べず撮影に失敗する場合があります。次は、外側の画面 ID が `1` の場合の縦向きの例です。

```sh
xcrun simctl io 'iPhone Duo' screenshot --display=1 --type=jpeg --mask=ignored outer-portrait.jpg
xcrun simctl io 'iPhone Duo' screenshot --display=LCD-1 --type=jpeg --mask=ignored inner-portrait.jpg
```

撮影後は、4枚の画素数を仕様と照合し、`hasAlpha: no` を確認します。Xcode 27.2 で撮影した PNG には `--mask=ignored` を付けてもアルファチャンネルが含まれたため、この手順では JPEG を指定します。画素数と確認結果は [Wiki の TestFlight 配布準備](https://github.com/log5r/simple-media-player/wiki/TestFlight-Distribution-Preparation) を参照してください。

```sh
sips -g pixelWidth -g pixelHeight -g hasAlpha \
  outer-portrait.jpg outer-landscape.jpg inner-portrait.jpg inner-landscape.jpg
```

## Appleの資料

[Preparing your app for iPhone Duo](https://developer.apple.com/documentation/technologyoverviews/preparing-your-app-for-iphone-duo)、[Prepare your app for iPhone Duo](https://developer.apple.com/iphone-duo/prepare/)、[Designing for iPhone Duo](https://developer.apple.com/design/human-interface-guidelines/designing-for-iphone-duo)と、Tech Talkの[Prepare your app for iPhone Duo](https://developer.apple.com/videos/play/tech-talks/111461/)、[Adapt tab bars and toolbars](https://developer.apple.com/videos/play/tech-talks/111462/)、[Adapt custom layouts](https://developer.apple.com/videos/play/tech-talks/111463/)、[Displays and scenes](https://developer.apple.com/videos/play/tech-talks/111464/)に従います。App Storeのスクリーンショットの要件は、Wikiの[TestFlight配布準備](https://github.com/log5r/simple-media-player/wiki/TestFlight-Distribution-Preparation)に記録します。
