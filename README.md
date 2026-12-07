# AppGrid

macOS Tahoe でなくなった Launchpad の代わりに、インストール済みのアプリを全画面のグリッドで並べて起動する macOS アプリ。

## 主な機能

- `/Applications`・`/System/Applications`・`~/Applications`(サブフォルダも含む)のアプリを、Finder と同じ日本語名で並べる。最初は名前順
- アイコンをドラッグして並べ替えられる。画面の左右の端で止めると隣のページへ移る。並び順は保存され、新しく入れたアプリは最後に足される。設定画面で名前順に戻せる
- アプリをまとめるフォルダを作れる
  - アイコンを別のアイコンの真ん中に重ねて少し待つ(枠が光る)と、離したときにフォルダにまとまる。フォルダに重ねるとその中に入る
  - アイコンを右クリックして「新しいフォルダに入れる」「フォルダへ移動」「フォルダから出す」、フォルダを右クリックして「名前を変更」「フォルダを解除」もできる
  - フォルダはクリックか Return で開き、Esc か外側のクリックで閉じる。開いたフォルダの名前をクリックすると名前を変えられる
  - 開いたフォルダの中もドラッグで並べ替えられ、フォルダの外へドラッグして離すとフォルダから出る。中のアプリがなくなったフォルダは消える
  - フォルダの中に並べる横と縦の数は設定画面で変えられる(標準は横6×縦4)。検索ではフォルダの中のアプリも探す
- 横と縦の数・並び順・フォルダは、設定画面の「書き出す…」で JSON に保存し、「読み込む…」で戻せる。`~/Applications` の下のアプリは `~/` で書くので、ユーザー名の違う Mac にも持っていける
- 1ページに横12×縦7 で並べ、ページを切り替えて見る(縦長の画面では横と縦を入れ替える)。トラックパッドのスワイプ・マウスホイール・⌘← / ⌘→・下のドットで移る
- 1ページの横と縦の数は設定画面で変えられる。Dock の AppGrid のアイコンを右クリックして「設定…」、またはグリッドを開いて ⌘, を押すか、背景を右クリックして「設定…」
- 開くと検索欄に入力できる状態になり、打つとすぐに絞り込む。「term」で「ターミナル」が出るように英語名(ファイル名)でも探せ、ひらがなとカタカナは区別しない
- 矢印キーで選び、Return で起動。Esc は検索語を消し、空なら閉じる。背景をクリックしても閉じる
- 開くたびにアプリの一覧を読み直すので、アプリの追加・削除がそのまま反映される
- Dock のアイコン・⌘Tab・Spotlight から開く。ショートカットキーやジェスチャーは割り当てていない

## Launchpad と同じジェスチャーで開くには

BetterTouchTool などで、トラックパッドのジェスチャーに「AppGrid を起動」を割り当てる。
すでに起動していても、起動の操作でグリッドが開く。

BetterTouchTool なら、UI を使わずに AppleScript で足せる。純正の Launchpad と同じ「親指と3本の指でピンチ」は種類 194
(「親指と4本の指でピンチ」は 200)、「アプリケーションを起動」は動作 49。

```sh
osascript -e 'tell application "BetterTouchTool" to add_new_trigger "{\"BTTTriggerClass\":\"BTTTriggerTypeTouchpadAll\",\"BTTTriggerType\":194,\"BTTPredefinedActionType\":49,\"BTTLaunchPath\":\"'"$HOME"'/Applications/AppGrid.app\"}"'
```

親指を使うピンチは、BetterTouchTool の既定では純正より反応しにくい。手のひらをトラックパッドの縁に置いたまま操作すると、
手のひらの接触が指として数えられて成立しないことがある。次の設定で反応しやすくなる。

| 設定 | 値 | 理由 |
|---|---|---|
| 手のひらの見分け(`BTTEnablePalmRecognition`) | 1(オン) | 縁に置いた手のひらを指から除く |
| 5本指のピンチに必要な距離(`BTT5FPinchRequiredDistance`) | 0.1 | ピンチを短い動きで成立させる |
| 古い親指の判定方式(`BTTLegacyThumbRecognition`) | 0(オフ) | 今の方式のほうが反応した |

```sh
osascript -e 'tell application "BetterTouchTool" to set_user_defaults key "BTTEnablePalmRecognition" numberValue 1' \
          -e 'tell application "BetterTouchTool" to set_user_defaults key "BTT5FPinchRequiredDistance" numberValue 0.1'
```

システム設定のトラックパッドの「Launchpad」(macOS 26 では「デスクトップを表示」)のジェスチャーは、オフにしておく。

## 必要なもの

- macOS 14 以降(Apple Silicon)
- Xcode と `rsvg-convert`(`brew install librsvg`)。macOS 27 の SDK では、Command Line Tools だけではビルドできない

## インストール

```sh
./setup.sh            # 何をするかを表示するだけ
./setup.sh --apply    # ビルドして ~/Applications/AppGrid.app に入れ、ログイン時の起動を登録する
./setup.sh --build    # build/AppGrid.app を作るだけ
```

`--apply` のあと、Finder で `~/Applications/AppGrid.app` を Dock へドラッグする。
ログイン時には裏で起動しておき(グリッドは出さない)、Dock のアイコンを押したときにすぐ開く。

## アンインストール

```sh
./setup.sh --uninstall --apply
```

Dock に置いたアイコンは手で外す。

## ライセンス

MIT
