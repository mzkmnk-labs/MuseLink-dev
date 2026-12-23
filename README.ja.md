# MuseLink

[English](README.md) · [セットアップと使い方](docs/setup.ja.md) · [安全設計と構成](docs/architecture.md) · [コントリビューション](CONTRIBUTING.md)

MuseLink は Mac 上で動作し、所有者が立ち会っている間だけ、MCP クライアントからペアリング済みの iPhone 1台を操作できます。Mac の開発者サービスを USB または Wi-Fi で使います。iPhone へのアプリ導入、署名、クラウド中継は不要です。

**実機対応は検証中です。** 対象は macOS 27、Xcode 27、縦向きの iOS 27 搭載 iPhone です。アクセシビリティと HID の通信形式は OS のバージョンによって変わる可能性があります。自動試験には開発者サービスの模擬端末を使います。実機での動作と、ケーブルを物理的に外した後の継続性は、所有者が立ち会って確認する必要があります。

## 最初のセッション

Xcode の初期設定を終え、検証専用の iPhone を1台だけ USB で接続し、ロックを解除して信頼操作を行います。[ペアリング手順](docs/setup.ja.md#iphone-をペアリングする)に沿ってデベロッパモードを有効にします。

```sh
make build
export PATH="$PWD/.build/release:$PATH"
muselink pair
muselink doctor
muselink daemon
```

このターミナルは起動したままにします。同じリポジトリで別のターミナルを開き、非公開のトークンファイルを作成して、操作を許可するアプリを指定します。Mac 上で本人認証を行います。

```sh
export PATH="$PWD/.build/release:$PATH"
muselink token issue desk --out "$HOME/.muselink/desk.token"
muselink start desk --allow com.apple.calculator,com.apple.mobiletimer,com.apple.Maps --seconds 600
```

MCP クライアントから `muselink stdio --token-file` にトークンファイルの絶対パスを渡します。[使い方](docs/setup.ja.md)では、ログイン時の常駐、プライベート HTTP、MCP の引数、10回の実機試験を説明しています。最初の操作は `launch_app` です。応答にマスク済み画像、要素ツリー、次の操作に使うフレーム ID が含まれます。

**ロックを解除した iPhone から離れないでください。** 送信、支払い、削除、スワイプ、用途不明の操作ごとに Mac での追加認証が必要です。文字入力は iPhone のクリップボードと選択中の入力欄を置き換えます。接続したクライアントには画面の情報が見えるため、検証専用データを使ってください。

```sh
muselink stop
muselink token revoke desk
```

トークンだけでセッションは始まりません。操作終了後もデーモンは常駐できます。信頼範囲と非公開の報告方法は[セキュリティ方針](SECURITY.md)に記載しています。

## オフライン検証

```sh
make verify
```

Mac の実行ファイルをビルドして、CLI、両 MCP 接続方式、承認、模擬端末、接続復旧を確認します。利用者のトークン、ペアリング、実機は不要です。[検証ガイド](.agents/skills/muselink-verification/SKILL.md)で対象範囲を確認できます。

[Apache License 2.0](LICENSE) に基づきます。
