# iPhoneでMuseMouseを使う

[English](setup.md) · [プロジェクト概要](../README.md)

自分で管理し、操作を見守れる開発用iPhoneで試してください。Macで2つのアプリをインストールし、Museに初回登録します。登録後はMacを切り離し、iPhoneの **MuseMouse**（Runner）を開いて始められます。署名の更新、アプリの更新、再登録にはMacが必要になることがあります。

**始める前に**、個人情報が見える画面を閉じ、通知プレビューを隠し、使うアプリの初回案内を済ませてください。Museが開いたアプリの画像には、入力した文字や通知が写る場合があります。Museは操作ごとに確認を求めずに入力することがあります。止めるにはホーム画面に戻ります。すでに実行したタップやスワイプ、送信は取り消せません。

## 1. MacとiPhoneを準備する

- iPhoneはiOS 27以降を使用します。MacにそのiOSに対応するXcode 27、[XcodeGen](https://github.com/yonaskolb/XcodeGen)、Python 3.9以降を用意し、コマンドラインツールの参照先にXcode本体を選びます。
- ロックを解除したiPhoneをXcodeに接続し、自分のMacへの信頼を許可します。[Appleのデベロッパモードの説明](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device)を読んでから有効にし、Xcodeで端末の準備が終わるまで待ちます。デベロッパモードは端末のセキュリティ設定に影響します。
- Museに依頼する場合はiPhoneのMuseにログインし、インターネット接続と本人の[Muse Gadget SDKトークン](https://gadgets.muse.ai/settings/sdk-tokens)を用意します。[SDK利用規約](https://gadgets.muse.ai/sdk-terms)も確認してください。端末内の動作確認だけならトークンは不要です。

リポジトリのルートでオフライン検証を行い、Xcodeプロジェクトを作成します。オフライン検証ではシミュレータの起動、実機への接続、Bluetoothでの登録、アプリへの署名は行いません。

```sh
bash Tests/Setup/run.sh
xcodegen generate --spec project.yml
open MuseMouse.xcodeproj
```

## 2. 開発署名を準備する

XcodeでApple Accountにサインインします。**Personal Team** では私物の端末向けの開発署名を無料で利用でき、定期的な再署名が必要です。有料チームの場合は対象端末と下記の各バンドルIDに対する署名権限を確認します。どちらも単独のUIテスト用Runnerを署名できるかは、実際のXcode環境で確認してください。[Appleのアカウントの説明](https://developer.apple.com/help/account/basics/about-your-developer-account)と[実機での準備手順](https://developer.apple.com/documentation/xcode/running-your-app-on-simulated-or-physical-devices)も参照してください。

標準構成では、MuseMouse Settingsに **MuseProgress** という拡張機能が組み込まれます。ライブアクティビティに「動作中」または「待機中」、残り時間と「停止」ボタンが表示されます。表示上の残り時間がなくなると「時間切れ」になります。前のセッションが中断された場合は、次に開始したときに結果を確認するよう案内します。自動では再開しません。インストールするアプリは2つです。

| ターゲット | 対象のiPhone用に開発プロファイルを準備するID |
| --- | --- |
| MuseMouse（MuseMouse Settings） | `<基本ID>` |
| MuseProgress | `<基本ID>.progress` |
| MusePilot（MuseMouse） | Runnerの `<基本ID>.pilot.xctrunner`（テストバンドル `<基本ID>.pilot` を内包） |

1. 自分で管理できる逆ドメイン形式の固有のバンドルIDを決めます。生成したプロジェクトの「Build Settings」で全構成の `MUSELINK_BUNDLE_ID` に指定します。既定値の `dev.muselink.ios` は開発用です。更新時も同じIDとチームを使います。
2. 各ターゲットの「Signing & Capabilities」で同じチームを選びます。Xcodeでプロファイルを作成・更新する場合は自動署名を有効にします。
3. 実機のiPhoneを実行先に選び、MuseMouseは **Product → Build**、MusePilotは **Product → Build For → Testing** を実行します。署名エラーが出た場合は先にXcode上で解決してください。ローカルの設定を共有する必要はありません。プロジェクトを再生成すると、生成したプロジェクト内の変更は置き換わります。

**MuseProgressのプロファイルを用意できない場合** はプロジェクトを閉じ、`xcodegen generate --spec project-core.yml` を実行します。`MuseMouse.xcodeproj` を開き直し、MuseMouseとMusePilotだけを対象に上記の署名手順を繰り返します。この構成では独自のライブアクティビティを省きます。アプリ内の操作方法は同じで、iOSがバックグラウンドタスクを実行する際のシステム標準の進捗表示も利用できます。

## 3. 両方のアプリをインストールする

Xcodeの「Devices and Simulators」でiPhoneの識別子全体を確認します。チームIDはビルド設定 `DEVELOPMENT_TEAM` に反映された10文字の値です。以下をまとめて実行し、順にiPhoneの識別子、チームID、基本のバンドルIDを入力します。ここではSDKトークンを入力しません。

**MuseProgressを省いた構成を使う場合** は、下のコマンドの `--install` の直後に `--without-activity` を追加してください。この構成で更新するたびに同じオプションを指定します。

```sh
(
  printf 'iPhone identifier > '
  read -r DEVICE_ID
  printf 'Apple development team ID > '
  read -r TEAM_ID
  printf 'Base bundle ID > '
  read -r BUNDLE_ID
  bash scripts/install-device.sh --install --device "$DEVICE_ID" \
    --team "$TEAM_ID" --bundle-id "$BUNDLE_ID"
)
```

インストーラはプロジェクトを再生成し、Macにある開発署名で両方をビルドします。両アプリと、標準構成ではMuseProgressについても、署名、バンドルID、プロファイルを確認します。その後、指定したiPhoneに **MuseMouse Settings** と **MuseMouse** を順にインストールまたは更新します。端末名による自動選択、Appleへのプロファイル更新要求、アプリの起動は行いません。`I14` が2回出たことを確認してください。片方だけ成功した場合はエラーを解消し、両方をそろえてから試してください。

### どちらのアプリを開くか

| 目的 | ビルドで指定した表示名とアイコン | 旧表示名とビルド製品 |
| --- | --- | --- |
| セッションを始める | **MuseMouse**・カーソル | MusePilot-Runner・`MusePilot-Runner.app` |
| 登録・モード変更・履歴の確認 | **MuseMouse Settings**・歯車とカーソル | MuseMouse・`MuseMouse.app` |

更新後は、起動前に両方を確認してください。今回のビルドではカーソルを起動用のRunnerに割り当てています。ホーム画面での実際の表示名とアイコンは開発署名した実機での確認が必要です。Runnerの名前には `-Runner` などが付く場合があります。見分けにくい場合は、タップする前にAppライブラリで名前を確認してください。

ホーム画面に起動用のアイコンだけを残すには、**MuseMouse Settings** を長押しし、「Appを削除」→「ホーム画面から取り除く」を選びます。両方のアプリをインストールしたままにしてください。設定を変えるときはホーム画面の最後のページからさらに左にスワイプし、Appライブラリで **MuseMouse Settings** を検索します。このアプリを開いても、登録ファイルを読み込んでも、セッションは始まりません。

**端末内での確認は任意です。** 登録前にMuseMouseを開くと、MuseMouse Settingsの「端末内で試す」が選ばれています。「時計」を選び、「ストップウォッチ → タイマー」の例を押して入力欄に反映し、MuseMouseを開いてから90秒以内に「開始」を押します。時計アプリの表示言語が異なる場合は画面上のタブ名を `→` で区切って入力します。ローカルネットワークの許可を求められたら、端末内の接続であることを確認して許可します。時計のタブが切り替われば、Museに画像を送らずに動作を確認できました。

## 4. 初回だけMuseに登録する

1. Macでほかの人から見えないターミナルを開き、`bash scripts/muse-pair.sh` を実行します。入力が非表示になるプロンプトで本人のSDKトークンを貼り付け、Returnを押します。コマンド、チャット、Issueにトークンを貼らないでください。リポジトリの外で安全に管理しているファイルがある場合は、`TOKEN_FILE` に絶対パスを設定して `bash scripts/muse-pair.sh --token-file "$TOKEN_FILE"` も使えます。自分が所有し、自分だけが読める権限（例 `0600`）で管理したファイルを使用します。シンボリックリンクや複数のハードリンクのあるファイルは使えません。
2. 今回の登録でBluetoothの許可を求められたら許可し、`READY` を待ちます。iPhoneのMuseで「設定 → デバイス → デベロッパーモード」からコミュニティ機器を許可します。「デバイスを追加 → MG-mac」を選んだら、すぐMacを見てください。
3. `P02` が出たら、**今、自分のiPhoneでMG-macを選んだ場合だけ**、90秒以内に「Allow connection」を押すかターミナルでReturnを押します。承認すると、接続先の端末にSDKトークンが送信されます。心当たりのない場合はControl-Cで中止します。
4. iPhoneにWi-Fiスキャンの画面が出ても、先にMacで承認します。`P09` の後もスキャンエラーが残る場合は「もう一度試す」を押し、「Use current connection」を選びます。パスワードは空欄のままです。この項目は現在の接続を使うための選択肢です。MuseMouseはWi-Fiの探索や既存VPNの設定変更を行いません。
5. `P00` が出たら、Finderの「移動 → フォルダへ移動」で `~/Library/Application Support/MuseLink` を開きます。転送用フォルダには引き続き旧アプリ名を使います。`muse-pairing.json` を自分のiPhoneへのAirDropなどで安全に転送し、「ファイル」の「このiPhone内」に保存します。認証情報を含むため、クラウド、共有フォルダ、リポジトリ、問い合わせには載せないでください。
6. **MuseMouse Settings** で「登録ファイルを読み込む」を選び、JSONファイルを指定します。MuseMouseを開いたときに自動で始める場合は「自動開始を有効にする」、毎回自分で操作対象を決める場合は「手動のままにする」を選びます。登録に成功したらMacとiPhoneの両方から転送用ファイルを削除し、ゴミ箱と「最近削除した項目」からも取り除きます。

## 5. 操作を依頼する

自動開始を有効にすると、**MuseMouseを開くことで、その回の画面共有と操作を許可します**。iPhoneを縦向きに保ってください。MuseMouse Settingsが一瞬表示された後、Museが開きます。すぐに短い依頼を送り、ほかのアプリに切り替えずに見守ります。先に時計を開いておく必要はありません。

> スマホ操作して。時計でストップウォッチを表示してからタイマーに移って。何も開始せずに、そこで止めて。

ホーム画面に戻ると停止します。MuseMouse Settingsやライブアクティビティの「停止」、iOSの進捗表示のキャンセルでも止められます。最長3分で、セッション全体の操作回数に上限はありません。支払い・削除・Walletなどと認識すると、本人の確認に委ねて終了します。見落としはあり得るため、必ず見守ってください。入力した文字は画面画像に写ることがあります。iOSがバックグラウンド処理を早く終了することがあるため、依頼は短くし、結果はご自身で確認してください。方式を変更するときはMuseMouse Settingsの「設定 → MuseMouseで自動開始」を使います。手動モードではMuseMouseを開き、MuseMouse Settingsで「Museに任せる」または「端末内で試す」を選び、90秒以内に「開始」を押します。

## 困ったとき

| 表示 | 確認すること |
| --- | --- |
| `I04` / `I06` | 手順2の各ターゲットの開発プロファイル、チーム、バンドルID、対象端末をXcodeで確認します。MuseProgressだけ用意できない場合は、上記の `project-core.yml` と `--without-activity` を使う手順を試してください。 |
| `I12` | インストールの完了を確認できていません。再試行前にiPhoneのロックを解除して確認してください。 |
| `P04` | 転送フォルダを確認します。既存の登録ファイルは上書きされません。 |
| `P07` / `P12` | 承認の時間切れまたはBluetoothの切断です。ツールが終了していれば再実行し、MG-macを選び直してMacを確認します。 |
| `P03` | アカウントを確認できず、登録ファイルが作成されませんでした。Museのログイン状態と接続を確認します。 |
| `U28` | 入力後の画面に変化を検出できませんでした。一覧での横スワイプは、画面が同じに見えても項目を操作している場合があります。同じ操作を繰り返す前に、今のページと対象の項目を確認してください。 |
| `U51` または `U65` / `M42` | 残り時間の不足、またはiOSによるバックグラウンド処理の終了です。途中まで操作済みの場合があるので、まずアプリの状態を確認してください。新たに依頼する場合は残りの手順だけを伝えます。同じアプリ内のタブ移動は、順番に名前を指定すると1回の呼び出しにまとめられます。 |
| Museが開かない、最初の画面で止まる | 先にMuseで依頼を下書きして、MuseMouseを開き直します。Museが開いたらすぐ送信します。MuseMouse Settingsの「履歴 → 直近のログをコピー」で経過を確認できます。 |

各コードの意味は[診断ガイド](architecture.md#useful-diagnostic-codes)で確認できます。不具合の報告には必要なイベントコードとバージョンだけを記載してください。識別子、時刻、個人情報が写った画面、登録ファイル、Xcodeの生ログは公開しないでください。MuseMouse Settingsの「設定 → 登録を解除」で端末内の登録を消せます。Muse側のガジェット登録はMuseのデバイス設定から削除します。トークンが漏れた場合は[SDKトークンの管理ページ](https://gadgets.muse.ai/settings/sdk-tokens)で失効させてください。
