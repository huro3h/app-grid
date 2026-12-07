---
name: app-grid
description: Launchpad の代わりにアプリを全画面のグリッドで並べて起動する macOS アプリ AppGrid の改修・ビルド・インストール。AppKit の非アクティブ化パネル + SwiftUI のグリッド、ドラッグでの並べ替え、列数・行数の設定、アプリの走査と日本語名、キーとスクロールの扱い、swiftc で .app を組み立てる setup.sh、表示の確認方法を扱うときに参照。
---

# `app-grid` — Launchpad の代わり

実体: `~/projects/app-grid/`。macOS Tahoe で Launchpad がなくなったため、その代わりとして作った。
Xcode のプロジェクトを使わず、`setup.sh` が `swiftc` で `.app` を組み立てる(ツールチェーンは Xcode のものを使う。「ビルドと署名」を参照)。

## 構成

| 部品 | 役割 |
|---|---|
| `app-grid.swift` | 本体。1ファイルで完結する。`--background` 付きで起動するとグリッドを出さずに待機する |
| `resources/Info.plist` | `{{VERSION}}` を `setup.sh` が置き換える。識別子は `local.app-grid` |
| `resources/icon.svg` | Dock のアイコン。`setup.sh` が `rsvg-convert` + `iconutil` で `.icns` にする |
| `local.app-grid.plist.template` | ログイン時に `open -g -a … --args --background` で起動する LaunchAgent |
| `setup.sh` | 既定はドライラン。`--build` でビルドだけ、`--apply` でビルド → `~/Applications` へ配置 → LaunchAgent 登録 |

バージョンは `setup.sh` の `VERSION` が正。リリース時はここを上げる。

## 作りの要点

- **ウィンドウ**: `NSPanel` のサブクラスで、`.borderless` + `.nonactivatingPanel`、`canBecomeKey` を true にしている。
  ボーダーレスは既定でキーウィンドウになれず、検索欄に入力できないため。非アクティブ化パネルにしているのは、
  macOS 14 以降は裏のアプリが自分をアクティブにする要求(`NSApp.activate()`)を断られることがあり、
  アクティブ化の成否に関係なくキー入力を受けられるようにするため(Spotlight や Alfred と同じ)。`hidesOnDeactivate` は NSPanel の既定が true なので false にしている。
  レベルは `.mainMenu + 1` で、メニューバーと Dock の上に全画面で被せる(Launchpad と同じ見た目)。
  背景は `NSVisualEffectView`(`.fullScreenUI`・`.behindWindow`・ダーク固定)で、その上に `NSHostingView` を重ねる。
  出す画面はマウスカーソルのある画面
- **開く・閉じる**: Dock を押したとき(`applicationShouldHandleReopen`)と、⌘Tab や BetterTouchTool の
  「アプリを起動」などでアクティブになったとき(`applicationDidBecomeActive`)に開く。ただし設定画面が出ているときは開かない。reopen でトグルにしないのは、隠れているアプリの Dock を押すと
  アクティブ化が先に来て開いた直後に reopen が届き、すぐ閉じてしまうため。
  閉じるのは Esc・背景クリック・起動したとき・パネルがキーでなくなったとき(`windowDidResignKey`。
  他のアプリへ移ったときもこれで閉じる)。
  閉じるときに `NSApp.hide` するので、フォーカスは直前のアプリに戻る
- **常駐**: 終了せずに待機し、次に開くときは一覧の読み直しだけで済ませる。ログイン時の起動を
  `open -g` 経由にしているのは、LaunchServices を通して起動させ、Dock のアイコンと同じプロセスとして扱わせるため
- **アプリの走査**: 3つのルートを `FileManager.enumerator` で深さ3まで。`.skipsPackageDescendants` で
  `.app` の中には入らない。シンボリックリンクを解決し、バンドル識別子で重複を除く(自分自身も除く)。
  開くたびにバックグラウンドで読み直し、変化があったときだけ差し替える。アイコンは `IconCache` でパスごとに保持する
- **日本語名**: `URLResourceKey.localizedNameKey` で取る。プロセスのローカライズが日本語でないと英語名になるため、
  `Info.plist` に `CFBundleLocalizations = [ja]` を入れている。`FileManager.displayName` は Finder の
  「すべてのファイル名拡張子を表示」がオンだと `.app` が付くので、末尾の `.app` は自前で落とす
- **検索**: 日本語名とファイル名(英語)の両方に `localizedStandardContains`。ひらがな⇄カタカナの変換も試す。
  前方一致したものを先に並べる。漢字の読み(「けいさん」で「計算機」)には対応していない
- **キーとスクロール**: `NSEvent.addLocalMonitorForEvents` で、検索欄より先に矢印・Return・Esc を取る。
  そのため検索欄の中で←→によるカーソル移動はできない(Launchpad と同じ)。
  スクロールはトラックパッド(`phase` あり)なら1ジェスチャーで1ページ、慣性(`momentumPhase`)は捨てる。
  マウスホイール(`phase` なし)は0.3秒に1ページ。向きはシステムのナチュラルスクロールの設定に従う
- **キーの代わりの編集操作**: アプリがアクティブでないとメニューのキー割り当てが効かないことがあるので、
  ⌘X / ⌘C / ⌘V / ⌘A / ⌘Z / ⌘Q もローカルモニタで拾って `NSApp.sendAction` に流している
- **ショートカットキー・ジェスチャー**: 自前では割り当てない。Launchpad のピンチ操作は、BetterTouchTool の
  ジェスチャーに「AppGrid を起動」を割り当てて代わりにする

## 並べ替えとフォルダ

グリッドに並ぶのは `GridEntry`(`.app(AppItem)` か `.folder(FolderItem)`)の配列 `GridModel.entries`。
`UserDefaults` には次の2つで持つ。

- `order`: 一番上の階層の並び。アプリはパス(`AppItem.id`)、フォルダは `folder:<UUID>` の文字列の配列
- `folders`: フォルダの ID → `{name, apps: [パス]}` の辞書

`GridModel.arranged` が走査結果をこの順に組み立てる。フォルダの中にあるアプリは一番上の階層に出さない。
中のアプリがすべてなくなったフォルダは出さない(次の保存で消える)。`order` にないフォルダは後ろに、
どこにも書いていないアプリ(新しく入れたもの)は名前順のまま最後に足す。保存は `saveOrder` が `entries` から両方を書き直す。
設定画面の「名前順に戻す」は `order` と `folders` を両方消す。フォルダだけ残すと、並び順のない中で置き場所が決まらないため。

フォルダの操作は `GridModel` にまとめてある(`merge`・`makeFolder`・`moveToFolder`・`removeFromFolder`・`dissolve`・`rename`)。
どれも `takeApp` でアプリを今の場所から抜き、抜いた場所の位置を返す(一番上ならその位置、フォルダの中ならフォルダの直後。
空になったフォルダはその場で消し、その位置を返す)。そのため、フォルダから出したアプリはフォルダの直後に入る。
フォルダの中に入れられるのはアプリだけで、フォルダの入れ子はない。1個だけのフォルダは許す(右クリックの「新しいフォルダに入れる」で作れるようにするため)。
検索中はフォルダを展開し、アプリだけを並べる。

グリッドはページごとの `LazyVGrid` ではなく、全ページのアイコンを1つの `ZStack` に `.position` で置き
(`GridMetrics.center(of:)` が通し番号から座標を出す)、`offset` でページを送る。ページをまたいで動かしても
ビューの同一性が変わらず、ドラッグのジェスチャーが途切れないようにするため。
ドラッグ中の動きは `DragAction` で決める。指が別のマスの中央(セルの幅・高さの ±32%)にあり、動かしているのがアプリなら
0.4 秒待って `.merge`(重ねる先の枠を光らせる)、それ以外は 0.1 秒待って `.move`(`GridModel.move` で入れ替え)。
入れ替えをすぐに行わないのは、マスに入った瞬間に入れ替えると相手が逃げて、真ん中に重ねられないため。
離したときに `.merge` が成立していればフォルダにまとめる。待ち中の `.move` があればそれを行い、まだ枠が光る前の `.merge` なら
重ねようとしていた相手の位置へ入れ替える(真ん中に置いてすぐ離したときに何も起きないのを防ぐため)。そのあと `saveOrder` で保存する。
左右の余白(幅の5%)の8割より外で止めると、0.6秒ごとに `Task` でページを送る(マウスを止めるとイベントが来ないため)。
ドラッグ中は `isDragging` で読み直しの差し替えを止める。検索中は並べ替えない。
タップは `.onTapGesture`、ドラッグは `minimumDistance: 6` の `DragGesture` で、動かさなければ起動になる。

## フォルダを開いた画面

`activeFolderID` があると、グリッドの上に暗い背景とフォルダのパネルを重ねる。パネルの大きさは、メインのグリッドと同じセルの大きさ ×
フォルダの横と縦の数で、左右に 40pt のページ送り用の余白を持つ。フォルダの中もメインと同じく全ページを1つの `ZStack` に置いて
`offset` でページを送るが、`.clipped()` はしない。フォルダの外へドラッグしたアイコンが見えるようにするため。
代わりに、今のページ以外のアイコンは不透明度 0 にしてクリックを受けないようにしている。
フォルダの中のドラッグはすぐに入れ替える(重ねてまとめる操作がないため)。パネルの外(上下は名前欄・ドットの外)で離すと
`removeFromFolder` してフォルダを閉じる。

名前はパネル上部の `TextField` で、打つたびに `rename` で保存する。この `TextField` の `get` は閉じたあとも
そのフォルダの名前を返し、`set` は開いているフォルダが自分のときだけ書く。閉じる瞬間に入力欄が空の値を書き戻して名前が消えるのを防ぐため。
名前の編集中(`renamingFolder`)は、キーのモニタが矢印キーを入力欄へ通し、Return と Esc では `makeFirstResponder(nil)` で編集だけを終える。
編集していないときの Esc はフォルダを閉じ、矢印・Return・⌘← / ⌘→・スクロールはフォルダの中に効く。
閉じたときに名前が空なら「フォルダ」に戻す。

## 設定ファイル(JSON)

設定画面の「書き出す…/読み込む…」で、`columns`・`rows`・`folderColumns`・`folderRows`・`order`・`folders` を JSON にする(`SettingsFile`)。
数は既定値のままでも今の値を書く。`order` と `folders` の中のパスは、ホームの下を `~/` に縮めて書き、読むときに戻す。
`order` があって `folders` がない JSON(フォルダを入れる前の形式)を読むと、フォルダは消える。
並び順をパスで持つため、ユーザー名の違う Mac で `~/Applications` のアプリが最後に回るのを防ぐため。
読み込みは各キーが省略可で、数は範囲へ丸める。`@AppStorage` が `UserDefaults` の変更を拾うので画面はそのまま更新され、
並び順は次にグリッドを開いたときの読み直しで反映される。

## 列数・行数の設定

`UserDefaults`(ドメイン `local.app-grid`)の `columns`・`rows` に持つ。既定は横12・縦7で、`GridSettings.register()` が
起動時に既定値を登録する。範囲は横 4〜20・縦 3〜12 で、読むときに範囲へ丸める。
グリッドを開くたび(`show()`)に読み直すので、設定を変えたら次に開いたときから反映される。
縦長の画面では横と縦を入れ替えて使う。

フォルダの中の数は `folderColumns`・`folderRows` に持つ。既定は横6・縦4、範囲は横 2〜12・縦 1〜8。
`show()` で、メインのグリッドの横と縦の数(縦長の画面なら入れ替えた後の数)を超えないように丸める。パネルが画面からはみ出さないようにするため。

設定画面は SwiftUI の `SettingsView`(`@AppStorage` で同じキーを読み書き)を普通の `NSWindow` に載せたもの。
Dock のアイコンの右クリックメニュー(`applicationDockMenu`)・グリッドの ⌘,・背景の右クリックの「設定…」・アプリメニューから開く。
アイコンの右クリックはフォルダの操作のメニューで、背景の右クリックだけが「設定…」を出す。グリッドは全画面でメニューバーを覆っているので、
グリッドからも開けるようにしている。開くときはグリッドを `orderOut` してから `NSApp.activate()` する
(キー操作・クリックの直後なので、アクティブ化は断られない)。

## 採らなかった案: ピンチの自前検出

非公開の `MultitouchSupport.framework` を `dlopen` で読み、トラックパッドの生のタッチから親指と3本指のピンチを
自前で判定する案を実装したが、取り除いた。システムの「Launchpad」ジェスチャーをオフにすると4本指のピンチは
どのアプリにもイベントとして届かず、公開 API では検出できないため、この方法しかなかった。
取り除いた理由は、BetterTouchTool に任せれば済むことと、判定を安定させるのに実機での調整が何度も要ったこと。
実機で測ると、親指と3本指の操作でも触れている数は 4→5→4→3 のように何度も行き来し、本数が変わるたびに基準を
取り直すと反応しない。1回の操作は 0.15〜0.3 秒、広がり(重心からの平均距離)は約 0.5 倍・約 2 倍と大きく変わる。
同じことをまた試すなら、この測定値を出発点にする

## ビルドと署名

`xcrun swiftc -O -target arm64-apple-macos14.0` で `Contents/MacOS/AppGrid` を作り、`Info.plist` と `.icns` を置いてから、
`.app` ごと自己署名証明書 `Local Code Signing`・識別子 `local.app-grid` で署名する
(証明書がなければアドホック署名)。今は許可(TCC)を使う機能がないが、足したときにビルドのたびに許可が外れないようにするため。
ビルドは `/Applications/Xcode.app` があればそのツールチェーンで行う(`DEVELOPER_DIR` が設定済みならそれに従う)。
SDK 27 では SwiftUI の `@State` などがマクロになっていて、その実装の `libSwiftUIMacros.dylib` は Xcode の
`Platforms/MacOSX.platform` にしか入っておらず、Command Line Tools だけでは
「plugin for module 'SwiftUIMacros' not found」でビルドできないため。
`xcode-select` は Command Line Tools を向けたままにしておくので、`setup.sh` の中で切り替えている。
`--apply` は `ditto` で `~/Applications` へ入れ替えたあと `lsregister -f` で LaunchServices に登録し直す。

## 表示の確認方法

`screencapture` は画面収録の許可がないと壁紙とメニューバーしか写らず、ウィンドウの確認に使えない。
本体を写すには、スクラッチパッドに複製したデバッグ版で、表示から少し待って
`contentView.cacheDisplay(in:to:)` で PNG に書き出してから終了させる。
ぼかし(`NSVisualEffectView`)は写らないが、グリッド・検索・選択の枠は確認できる。
ページを送った直後はアニメーション中の位置で写ることがあるので、`Transaction` の `disablesAnimations` で送ってから写す。
デバッグ版は `.app` に入れて動かす(素のバイナリだと `CFBundleLocalizations` が効かず英語名になる)。
識別子を `local.app-grid-dbg` などに変えておくと、インストール済みの AppGrid と混ざらない。
設定画面のように普通のウィンドウは、`contentView` だけだと背景が写らず白い文字が見えないので、
`contentView.superview`(タイトルバーを含む枠)を書き出す。
ログは `open -W --stderr <ファイル> <デバッグ版.app>` で取る。
クリック・スワイプ・Dock からの開閉は、この方法では確かめられないので実機で触って確認する。
