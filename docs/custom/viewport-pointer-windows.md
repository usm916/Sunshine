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

参照コミット`760025f5`ではmacOS上のホスト回帰テスト、iOSビルド、区画をまたぐクライアント座標と映像ヘッダーの読み取りを確認した。以下は、その差分を既存Windows版へ取り込む際の記録。


## Windowsへの取り込み（2026-12-01）

参照元は`usm916/Sunshine`の`codex/macos-upstream-20261114`、`760025f5053709ffc74da7ba1a789c4c55519be0`。Windows側は`ee879e41`を基点とする現在の作業ツリーから`codex/windows-viewport-pointer-20261201`を作成し、作業前から残っていたQP診断・低帯域・フォーカス等のカスタマイズを維持した。macOSの表示・VideoToolbox・キャプチャ密度設定と、今回の修正に不要な入力専用セッションは取り込んでいない。

共通Cの固定コミット`ae67fe009386d536569fecc34ba156d581309b54`は変更していない。現行Windows用の入力ヘッダーと新しいワイヤー定義を`src/compat/`で結合し、上流のmacOS用C++互換ヘッダー全体への置き換えを避けた。設定項目、設定保存形式、ログイン・証明書・ペアリングの保存先は変更しない。

D3D11変換の成功時に、実際のクロップ枠とモニター内のホストカーソル位置を同じ状態へ記録する。FFmpegのPTSとNVENCのフレーム番号をキーとする上限128件のキューで、返却された映像フレーム自身へ情報を対応付ける。遅延・並び替え・対応情報のないフレームへ、処理時点の最新クロップを流用しない。ディスプレイを再作成すると座標世代を更新し、古い入力を拒否する。

拡張はクロップ有効・制御プロトコル13・認証付き暗号化v2・クライアントの明示的なバージョン1合意がそろった接続でのみ有効。従来クライアントと、有効なクロップ情報が不要なフレームには従来の8バイトヘッダーを送り、従来の絶対／相対／直接タッチ／クリック入力を維持する。新しい入力は16バイト厳密検査、モニター範囲・世代検査、マウス有効設定を通し、世代が異なる入力はバッチで合併しない。

### Windows回帰テスト

- 座標: 3840×2160から2560×1440への区画移動、モニター端と範囲外、DPIと仮想デスクトップ原点、古いディスプレイ世代。
- 入力: 不正長・旧世代混在・未初期化ポート・クロップなし・マウス無効と、既存の絶対／相対／直接タッチ経路。
- 映像: エンコーダーのPTS／フレーム番号の並び替え、表示変更後に返却されるフレーム、保持上限と不明な番号、実パケタイザーが生成する旧形式／拡張形式のバイトと末尾ペイロード長。
- D3D11: WARP上の本番変換器に3840×2160の合成画像を渡し、2560×1440の四隅の区画を往復して、読み戻した画素と同じフレームに付くクロップ情報を照合する。これは実配信・人の操作による確認とは区別する。

Windows x64のMSYS2 UCRT64（GCC 16.2.0、CMake 4.4.4、Ninja）でRelease本体・正式な`test_sunshine`・既存カスタムWeb UIをビルドした。対象44件／6スイート、既存機能を含む回帰402件／61スイートが成功し、失敗・スキップは0件。402件には対象44件を含む。新ワイヤー定義のC11コンパイル・往復検査、固定共通CのClipboardプロトコル検査も成功した。

カバレッジは過去のgcovカウンターを除去し、作業前の未コミット変更を含む元のソースとの差で集計した。変更実行行は151/176（85.8%）。ワイヤー定義、座標・保持キュー、入力、D3D11の変更実行行は全て実行した。RTSPハンドラー、暗号化入力の受信ループと実パケタイザー送信、実際のFFmpeg/NVENCエンコード経路には未実行行が残る。機能合意の条件と実ヘッダー生成は単体テストで確認したが、対応クライアントとの実ネットワーク接続の成功を意味しない。

### 実配信とクライアントの対応範囲

手元のWindows Moonlight Qt 6.2.0.0は`codex/host-folders`、基点`f4337f86b91ddac9d6fd2a83d5d47bfae74751d7`にローカル変更を加えた配布版。本体SHA-256は`cccb6d2a6d01f4000c12e573ba7f0b27204f9f9849eaf2d395ac893a6b72d384`。この版のアプリと共通Cには`viewportPointer`の機能合意・フレーム読み取り・`LiSendViewportPointerEvent()`がなく、今回の拡張の実配信検証には使用できない。従来の白いローカルカーソル表示があることは、この拡張への対応を意味しない。

このWindowsホストで現在列挙される実画面は`DISPLAY1`の3840×2560で、要求された3840×2160とは異なる。ユーザーの画面解像度や接続設定を変更して試験条件を作ることはしていない。対応するiOSクライアントの実機もこの作業環境からは利用していない。

残るクライアント作業は、機能合意、映像のデコード単位と描画順を保つクロップ情報の伝達、モニター全体でのトラックパッド座標保持・送信、初回／表示変更時のホスト位置による初期化、描画フレームの原点と黒帯からの白いカーソル再配置、範囲外でのカーソル非表示。物理マウス・直接タッチ・相対入力の経路を維持する必要がある。対応クライアントが用意できた段階で、実画面の上下左右往復と境界クリック、マルチモニターの旧世代拒否を実配信で確認する。


### 配布と設定の維持

成果物は`cmake-build-viewport-pointer-20261201/`へ置く。完全な配布ZIPは`Sunshine-viewport-pointer-windows-x64-20261201.zip`、既存配布先の更新用は`Sunshine-viewport-pointer-20261201-binary-update.zip`。更新用ZIPは本体・版情報・本書だけで、個人設定・ログイン情報・証明書・秘密鍵・ペアリングを含めない。既存のカスタム機能を含む本体をビルドしている。

既存の`SunshineCustomService`とインストール版`SunshineService`、AnyDesk、IPv6転送サービスの構成を変更せず、常用サービスの本体は自動差し替えしていない。配布先の更新時は既存サービスを通常停止し、現在使っている配布フォルダーの本体・版情報へ更新用ZIPを適用して同じサービスを再開する。設定ディレクトリを作り直したり、サービスを新規登録し直したり、再ペアリングしたりする必要はない。

共通設定は従来どおり`%LOCALAPPDATA%\SunshineCustom\config`。この作業では実保存先の設定・状態・証明書等5ファイルを作業前後のハッシュで照合し、元のファイルを維持する。完成物の`Start Sunshine.cmd`と既存の`start-sunshine.ps1`もこの共通設定方式を引き継ぐ。

検証記録: `validation.json`、`targeted-tests.log/xml`、`regression-tests.log/xml`、`changed-line-coverage.json`、`toolchain.txt`、`preservation.json`。個人情報を含む診断結果は公開用ZIPへ追加しない。今回の変更だけを分離したパッチは`viewport-pointer-windows-backport.patch`。

### この取り込みで変更したファイル

- 入力: `src/input.cpp`、`src/input.h`。
- ワイヤー定義: `src/compat/moonlight.h`、`src/compat/viewport_pointer.h`。
- 合意・配信: `src/rtsp.cpp`、`src/stream.cpp`、`src/stream.h`、`src/stream_viewport.h`。
- フレーム対応: `src/video.cpp`、`src/video.h`、`src/video_viewport.h`。
- Windows変換: `src/platform/windows/display_vram.cpp`、`src/platform/windows/viewport_crop.h`。
- テスト: `tests/unit/test_input.cpp`、`tests/unit/test_video_viewport.cpp`、`tests/unit/test_stream_viewport.cpp`、`tests/unit/platform/windows/test_cursor_focus_shader.cpp`。
- 引き継ぎ: `docs/custom/viewport-pointer-windows.md`（本書）。


## GitHub共有（2026-12-01）

現在の公開先と両側の対応境界は[Windowsカスタム版の共有状況](windows-custom-status-20261201.md)を参照する。確認時のWindows Moonlightのソースを`e606e0a809616cf8f12c98ab26f73e1ed9f9777f`として共有した。ローカル配布バイナリのSHA-256と公開前の基点は上記の検証記録を維持し、クロップ座標拡張はこのクライアントでも未対応である。[公開用の集計検証結果](windows-validation-20261201.json)には個人設定や生ログを含めない。
