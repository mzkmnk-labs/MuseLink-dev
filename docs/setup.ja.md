# セットアップと使い方

[English](setup.md) · [概要](../README.ja.md) · [安全設計と構成](architecture.md)

検証データだけが入った専用の iPhone を使い、ロックを解除して手元に置きます。許可したアプリの画面はクライアントに渡り、利用するサービスに送信される可能性があります。パスワード、決済情報、私的なメッセージを入力しないでください。

## Mac の準備

macOS 27、Xcode 27、Swift 6 を使います。Xcode を一度開いて追加コンポーネントの導入を完了します。Touch ID やログインパスワードなど、Mac で本人認証ができる状態にしてください。通常のユーザーで GUI にログインして使用します。root では実行しないでください。

```sh
make build
export PATH="$PWD/.build/release:$PATH"
```

以下では現在のシェルから `muselink` を実行できることを前提にします。別の場所から起動するクライアントには実行ファイルの絶対パスを指定します。デーモンと CLI は `~/.muselink` を共有します。自分の所有するディレクトリを権限 `0700` で使用し、認証情報ファイルは権限 `0600` にします。

## iPhone をペアリングする

1. 対象の iOS 27 搭載 iPhone だけを USB で接続します。ロックを解除し、「信頼」を選択します。必要なら [Device Hub](https://developer.apple.com/documentation/xcode/managing-your-simulated-and-physical-devices-in-device-hub) でペアリングを完了します。
2. `muselink pair` で有線接続を確認します。必要な場合はペアリングを要求し、選んだ CoreDevice 識別子のハッシュだけを保存します。ペアリング情報は macOS が管理します。対象を変更する場合は、セッションを止めてから再度ペアリングします。
3. iPhone の「設定」→「プライバシーとセキュリティ」で[デベロッパモード](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device)を有効にします。再起動と確認を済ませ、手動でロックを解除して縦向きにします。
4. 診断コマンドで開発ツール、デーモン、Mac の本人認証、有線接続台数、対象端末の接続経路、ロック状態を確認します。端末 ID は出力しません。ここではデーモンが未起動でも構いません。アクセシビリティと HID はセッション承認後に初めて接続します。

```sh
muselink pair
muselink doctor
```

Wi-Fi を使う場合は Mac と iPhone を同じ信頼できる IPv6 対応 Wi-Fi に接続し、ケーブルを外しても Device Hub に表示されることを確認します。ネットワーク探索とペアリング済みの接続は macOS が管理し、MuseLink は選択済みの端末だけに再接続します。後述の HTTP 待受設定は、Mac と iPhone の接続経路とは独立しています。

## デーモンを1つ起動する

次のいずれかを選びます。フォアグラウンドで使う場合はプロセスを起動したまま、別のターミナルで所有者用コマンドを実行します。標準では同じユーザーだけが接続できる Unix ソケットを開きます。

```sh
muselink daemon
```

ログイン時に常駐させる場合は、フォアグラウンドで動かしているデーモンを終了し、リポジトリのルートで次を実行します。リリース版の実行ファイルをコピーし、ユーザー単位のログインジョブを登録します。再インストールするとジョブが置き換わり、操作中のセッションも終了します。プロセスの再起動時に操作権限は引き継ぎません。

```sh
bash scripts/service.sh install
export PATH="$HOME/.muselink/bin:$PATH"
muselink doctor
```

`render` は登録を行わず、設定ファイルの内容だけを表示します。`bash scripts/service.sh remove` で常駐を解除し、導入した実行ファイルを削除できます。対象端末の設定、トークンの登録情報とファイル、監査記録は残ります。削除前にトークンを失効させてください。

## 操作の許可と停止

個人情報を含まない名前を付けてトークンを発行します。出力先には新しいファイルを指定します。サーバー側にはハッシュだけを保存します。クライアントごとに専用のトークンを使い、安全な認証情報管理機能で渡します。

```sh
muselink token issue desk --out "$HOME/.muselink/desk.token"
muselink token list
muselink start desk --allow com.apple.calculator,com.apple.mobiletimer,com.apple.Maps --seconds 600
```

Mac の認証画面で名前、アプリ、時間を確認し、自分が要求した場合だけ承認します。セッションは10〜1800秒、既定は600秒です。1つのトークンと、完全一致する最大12個のバンドル ID に限定されます。同時に有効なセッションは1つです。開始は Mac のローカルコマンドからのみ可能です。MCP の接続やアプリの起動で操作権限は付与されません。

承認する前に iPhone のアプリと操作位置を確認します。予期しない要求、画面変更、画面を隠すよう求められた場合は停止してください。すぐに止めるにはローカルで停止コマンドを実行するか、iPhone をロックします。トークンを失効させると、そのトークンの接続、承認待ち、セッションが終了します。保存済みのトークンファイルは別途削除します。

```sh
muselink stop
muselink token revoke desk
```

## MCP の接続

**stdio** ではビルドまたはインストールした `muselink` の絶対パスをクライアントに設定します。引数は `stdio`、`--token-file`、トークンファイルの絶対パスを別々に渡します。クライアントの設定欄ではシェルによる展開を前提にしないでください。ファイル指定がない場合に限り、安全に設定した環境変数 `MUSELINK_TOKEN` も使えます。トークン本体を引数、URL、チャットに書かないでください。

```sh
muselink stdio --token-file "$HOME/.muselink/desk.token"
```

**Streamable HTTP** を使う場合はデーモンの起動コマンドを次のいずれかに置き換えます。常駐登録の場合も `install` の後に同じオプションを指定できます。既定のポートは 8765 です。

```sh
muselink daemon --http 127.0.0.1 --port 8765
```

クライアントの接続先は `http://127.0.0.1:8765/mcp` です。毎回 Authorization ヘッダーで Bearer トークンを送ります。HTTP/1.1 の JSON POST に Content-Length、ポートまで一致する Host を指定し、ブラウザーの Origin やプロキシの転送ヘッダーを含めないでください。要求ごとに JSON 応答を1つ、通知には 202 を返します。GET ストリーミングは無効です。2025-11-25 までの MCP 初期化方式と 2026-07-28 のリクエスト単位のメタデータに対応しています。

**プライベート LAN** では Mac に割り当てられた RFC 1918 の IPv4 または IPv6 ULA を直接指定します。秘密鍵と、その IP アドレスに有効でクライアントが信頼する証明書を含むサーバー用識別情報を、所有者のキーチェーンに一意の名前で登録します。ラベルを指定して HTTPS で接続します。証明書検証は無効化しないでください。次の変数には手元の設定を使います。

```sh
muselink daemon --http "$LAN_IP" --port 8765 --identity "$IDENTITY_LABEL"
```

待受アドレスと接続元の両方を確認します。平文を許可するのはループバックのみです。ワイルドカード、ホスト名、公開アドレス、リンクローカル、共有アドレス空間は使えません。ポート転送、トンネル、リバースプロキシで外部に公開しないでください。

## ツールの使い方

`device_status` で接続経路、残り時間、セッションを確認します。最初に `launch_app` を実行します。画面取得に成功すると、マスク済み JPEG と構造化データが返ります。`app`、`frame`、画面寸法、`can_type`、`elements` が含まれます。ツリーは配列で表し、各要素には1から始まる `element`、親を示す `parent`、左上を原点とするポイント単位の中心座標があります。`parent` が null の場合は表示範囲のルートです。要素番号はそのフレーム内でのみ有効です。

| ツール | 引数 | 動作 |
| --- | --- | --- |
| `device_status` | なし | 接続可否と `usb`、`wifi`、`offline` を返す |
| `launch_app` | `app`、2回目以降は `frame` も必要 | 許可されたバンドル ID のアプリを起動 |
| `screen` | なし | 対象アプリの最新画面を取得 |
| `tap_element` | `frame`、`element` | 位置を再確認して中心をタップ |
| `tap` | `frame`、`x`、`y` | 安全確認後に指定座標をタップ |
| `swipe` | `frame`、`x`、`y`、`to_x`、`to_y`、任意で `duration_ms` | 100〜1200ミリ秒の直線スワイプを要求 |
| `type_text` | `frame`、`text` | フォーカスのある通常入力欄を置き換えて読み戻す |
| `wait` | `milliseconds` | 1〜10000ミリ秒待って新しい画面を取得 |

最新の `frame` は40秒以内に1度だけ入力に使えます。通信経路が変わったら接続可能になるまで待って `screen` で再取得します。`stale` のときは新しい画面を見て判断してください。成否が不明な操作を繰り返してはいけません。

マップでは `com.apple.Maps` を起動し、表示された検索欄の要素番号をタップして `can_type` を確認します。必要ならフォーカスを待ちます。`type_text` に `東京駅` を渡します。**iPhone のクリップボードが上書きされます。** 入力欄を全選択し、256文字かつ UTF-8 で1024バイト以内の1行を貼り付けます。他のアプリや同期先のクリップボードから参照される可能性があります。改行キーは送りません。`verification` が `matched` であることを確認します。`different` または `unavailable` の場合は `isError` が立ちます。すでに入力された可能性があるため、欄を直接確認してください。貼り付け許可の確認が出た場合は所有者が対応します。

## 立ち会いでの10回試験

上記3アプリを許可した新しいセッションと非公開のトークンファイルを使います。計算機の表示をクリアし、マップの検索欄が使える状態にしてください。初回説明や権限の確認は事前に所有者が済ませます。時間が必要なら `--seconds 1800` で開始します。端末のロックに注意し、接続の切り替えを試す場合は USB から始めます。

```sh
python3 -B scripts/exercise.py --binary "$(command -v muselink)" --token-file "$HOME/.muselink/desk.token" --handoff
```

5周目の後に案内が出たらケーブルを抜いて Return を押します。単一経路で試す場合は `--handoff` を外します。計算機の表示変化、時計の選択タブ、マップのフォーカスと、最後が `東京駅` になる2回の読み戻しを確認します。要素タップと座標タップを交互に使い、各工程を10回中の成功数で集計します。同じセッションで9周以上の完走が合格条件です。各工程の回数と Wi-Fi 継続の成否を記録してください。セッションの変更、入力結果不明、経路切り替え失敗時は中止します。出力は進捗と集計のみです。スクリプトはセッションを開始・延長しません。

## トラブルシューティング

| 結果 | 対処 |
| --- | --- |
| `developer_tools_unavailable`、初期設定の警告 | Xcode の追加コンポーネントを導入し、[コマンドラインツール](https://developer.apple.com/documentation/xcode/interacting-with-devices-using-the-command-line)を確認します。 |
| `pairing_required`、`connect_one_usb_iphone` | 対象の iPhone だけを USB で接続し、信頼操作の後に `pair` を実行します。 |
| `locked`、`lock_unknown`、`owner_required` | 手動でロックを解除し、Mac の本人認証を確認します。準備ができてから開始し直します。 |
| `disconnected` | Device Hub を確認します。期限内なら同じセッションで再接続できます。復帰後は画面を再取得します。 |
| `service_unavailable`、`protocol_mismatch`、`accessibility`、`hid` | デベロッパモード、開発者コンポーネント、OS のバージョンを確認します。サービスが使用不可または非互換の場合は入力を停止します。 |
| `foreground`、`protected_screen`、`outcome_unknown` | セッションが終了します。端末の状態を確認し、直前の操作を繰り返さないでください。 |
| `unauthorized`、`session_required` | トークン名、期限、Mac での承認を確認します。失効済みトークンは再利用できません。 |
| `tls_identity`、`network` | IP アドレス、識別情報のラベル、秘密鍵へのアクセス、ポートを確認します。 |
