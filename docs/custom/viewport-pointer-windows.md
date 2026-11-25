# クロップ切り替え時の絶対座標ジャンプ

対象は、クロップした配信を見ながら、Moonlight側がタッチパッドの移動から白いローカルカーソルを描くモード。Windows版SunshineのD3D11経路とmacOS版のVideoToolbox経路は同じ座標プロトコルを使う。

## 原因と修正

従来の絶対マウス入力 `LiSendMousePositionEvent()` は、現在の映像を基準にした位置を送る。Sunshineは処理時点のクロップ原点を足してモニター上の位置へ変換する。その間に切り出し枠が動くと、クライアントが見ていた原点とホストが適用する原点が異なり、カーソルがジャンプする。クライアントでカーソルを映像の端に制限すると、その外まで動かして隣の区画を出す操作も難しくなる。

- Moonlightは選択中のモニター全体のキャプチャ座標でカーソル位置を保持する。移動量を加え、モニターの外周で制限した値を `LiSendViewportPointerEvent(displayId, x, y)` で送る。感度を保つため、正規化された移動量は映像の出力幅・高さでピクセルに戻す。
- Sunshineは新形式の座標をモニター上の位置として使い、入力バックエンド用の原点・DPI換算を行う。別のディスプレイに切り替わった後の古い `displayId` と範囲外の座標は捨てる。
- Sunshineはエンコードした映像フレームごとに、切り出し位置を添付する。Moonlightはそのフレームの描画に合わせて、保持しているモニター座標から切り出し原点を引き、中央の黒帯分を足して白いカーソルを配置する。カーソルが映像範囲外にいる間は白いカーソルだけを隠し、入力を送り続ける。初回とディスプレイ切り替え時は、フレームに含まれるホストカーソル位置を初期値として利用する。

たとえば、3840×2160から2560×1440を配信するとき、タッチパッドで `x=2580, y=500` へ進めると、右区画の原点は `x=1280` になる。ホスト上の位置は `x=2580, y=500` のままで、右区画の映像では白いカーソルを `x=1300, y=500` に描く。

## Windows版で追う箇所

| 処理 | Sunshineのソース |
| --- | --- |
| D3D11でのクロップ決定とマウス位置の取得 | [`src/platform/windows/display_vram.cpp`](../../src/platform/windows/display_vram.cpp) |
| キャプチャ座標、クロップ原点、ディスプレイ識別子の管理 | [`src/video_viewport.h`](../../src/video_viewport.h) |
| FFmpegのPTS、NVENCのフレーム番号とクロップ情報の対応付け | [`src/video.cpp`](../../src/video.cpp) |
| SDPの機能合意、映像ヘッダー、暗号化入力 | [`src/rtsp.cpp`](../../src/rtsp.cpp)、[`src/stream.cpp`](../../src/stream.cpp) |
| モニター座標の入力検証とDPI換算 | [`src/input.cpp`](../../src/input.cpp) |
| 共通のワイヤー定義 | [`src/compat/viewport_pointer.h`](../../src/compat/viewport_pointer.h) |

## Moonlight側の対応

- ホストが `DESCRIBE` で `a=x-ss-video.viewportPointer:1` を返した場合に、対応するクライアントが `ANNOUNCE` で `a=x-ml-video.viewportPointer:1` を送る。暗号化された制御チャネルを持つ映像セッションで有効。未対応クライアントとクロップ範囲が不要なフレームでは標準の映像ヘッダーが使われる。
- 拡張フレームのヘッダー先頭は `0x02`。従来の8バイトの後ろに20バイトを追加する。内容はリトルエンディアンの `uint32 displayId`、続いて8個の `uint16`（ソース幅・高さ、クロップの x・y・幅・高さ、ホストカーソルの x・y）。カーソル位置が不明なときは両方とも `0xffff`。映像をデパケット化する際に、情報を該当のデコード単位に格納し、映像と同じ順で描画側へ渡す。
- 新しい入力パケットは16バイト。通常の入力ヘッダー8バイト（ビッグエンディアンのサイズ値 `12` と、リトルエンディアンの `0x55000009`）の後ろに、ビッグエンディアンの `uint32 displayId`、`uint16 x`、`uint16 y` が続く。クリックと同じ信頼性付きマウスチャネルで送信する。ホストは対応を合意したセッションからのみ受け付ける。
- iOS版Moonlightでは共通Cの `SdpGenerator.c`、`RtspConnection.c`、`VideoDepacketizer.c`、`InputStream.c` と、アプリ側の `StreamView.m`、`VideoDecoderRenderer.m` に実装済み。WindowsのMoonlight Qtで同じ動作を使う場合も、機能合意・フレーム単位の描画・モニター座標の送信が必要。既存の直接タッチ・物理マウス・相対カーソルは、それぞれ従来の入力経路を使う。

## Windowsでの再現・回帰確認

1. WindowsのSunshineで `viewport_crop = enabled` にして再起動する。例えば3840×2160のモニターに対し、対応するMoonlightから2560×1440で接続し、ローカルカーソル付きのトラックパッドを有効にする。
2. 左右・上下の区画境界をゆっくり往復する。切り替え時にホストのポインターが飛ばず、新しい映像内の対応位置に白いカーソルが現れてそのまま移動できることを確認する。境界でクリックし、クリック位置も確認する。
3. マルチモニターの自動切り替えを有効にした場合は、旧ディスプレイの座標が次のディスプレイに適用されないことを確認する。未対応クライアントと直接タッチでも標準入力が使えることを確認する。
4. WindowsのMSYS2 UCRT64ビルドで共通の座標・入力テストとD3D11のクロップテストを実行する。作業ディレクトリはリポジトリのルート。既存ビルド先が異なる場合は下のパスを書き換える。

```powershell
& 'C:\msys64\msys2_shell.cmd' -defterm -here -no-start -ucrt64 -c './cmake-build-custom/tests/test_sunshine.exe --gtest_filter=ViewportCropTest.*:ViewportCropProductionConversionTest.*:InputGamepadSessionTest.ViewportPacketsMoveAcrossCropAndRejectAnOldDisplay:InputPacketValidationTest.ViewportPointerRequiresExactPacketSize'
```

この変更ではmacOS上のホスト回帰テスト、iOSビルド、区画をまたぐクライアント座標と映像ヘッダーの読み取りを確認した。Windows版ホストの今回のビルド・実配信と、Moonlight Qtのこの拡張を使った実接続は未検証。
