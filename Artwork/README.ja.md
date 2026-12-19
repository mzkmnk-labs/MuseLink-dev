# MuseMouseのカーソル

[English](README.md) · [開発に参加する](../CONTRIBUTING.md)

編集用の原本は[Pointer.usda](Pointer.usda)です。閉じたメッシュが1つあり、向きと磁器のような材質もOpenUSD形式で保存しています。246個の制御点と244枚の四角形から、Catmull-Clark法で滑らかな曲面を作ります。[render.py](render.py)がカメラ、照明、濃紺の背景を設定します。アプリに入るのはレンダリングしたPNGだけです。

## レンダリングと書き出し

Blender 5.2とImageMagick 7を用意し、`magick`にパスを通します。リポジトリのルートで次のコマンドを実行します。通常のビルドとCIでは、Gitに保存した画像をそのまま使えます。

```sh
make icon
make check
```

MakefileはmacOSの標準のアプリケーションフォルダかPATHからBlenderを探します。別の場所にある場合は`make icon BLENDER=/path/to/blender`で指定できます。USD原本をBlenderに直接読み込む場合は **Import Subdivision Scheme** を有効にしてください。

[AppIcon.png](../Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png)（1024 × 1024）と、アプリ内と日英のREADMEで使う[LinkMark.png](../Resources/Assets.xcassets/LinkMark.imageset/LinkMark.png)（256 × 256）を更新します。Git管理外の`build/icon/`にも次のファイルを作ります。

| ファイル | 使い方 |
| --- | --- |
| `Pointer.blend` | 形、モディファイア、カメラ、照明を編集できます。F12でレンダリングします。 |
| `Pointer.usdz` | モデル単体をクイックルックで確認できます。 |
| `Pointer.glb` | Webや別の3Dプロジェクトでモデルを使えます。 |
| `Render.png` | 縮小前の2048 × 2048の画像を確認できます。 |

## デザインを変更する

`make icon`を実行すると生成物が上書きされるため、Blenderのシーンを編集するときは先にコピーを保存してください。向きはUSD原本の`xformOp:rotateXYZ`、質感は`Porcelain`で変更できます。

Blenderで形を変えた場合は、細分化モディファイアを適用せずに残し、カーソルだけを選択します。**Selection Only**、細分化方式の **Best Match**、**USD Preview Surface Network** を選び、外部ファイルに依存しないテキスト形式のUSD（`.usda`）として書き出します。`Pointer.usda`を差し替え、上記のコマンドを再実行してください。照明と構図は`render.py`で調整します。

2枚のPNGをアイコンサイズで確認し、変更した原本やスクリプトと一緒にコミットします。
