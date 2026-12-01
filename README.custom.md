# Sunshine Custom

Windowsホストを中心に、接続中の配信範囲変更、クリップボード同期、低帯域回線への対応を追加するための作業リポジトリです。

本流: [LizardByte/Sunshine](https://github.com/LizardByte/Sunshine)

## Windowsカスタム版の公開状況（2026-12-01）

最新のWindows追加機能はこの`codex/windows-viewport-pointer-20261201`にまとめた。[Sunshine／Moonlightの共有状況と検証範囲](docs/custom/windows-custom-status-20261201.md)を入口にする。クライアントは[Moonlight QtのPCフォルダ・別プロセス版](https://github.com/usm916/moonlight-qt/tree/codex/host-folders)。

既存の低帯域・QP回復・矩形詳細領域・診断を維持し、[Windowsクロップ絶対座標の取り込み](docs/custom/viewport-pointer-windows.md)を追加した。MSYS2 UCRT64でRelease本体・Web UIをビルドし、対象44件を含む回帰402件が成功。新しい`viewportPointer`拡張のホスト側は実装済みだが、手元のWindows Moonlight Qt側は未対応であり、対応クライアントによる実配信確認は残る。常用サービスの自動差し替えは行っていない。

`master`、`custom/main`、macOSブランチは今回の公開で変更しない。以下の日付付きの資料は各作業時点の履歴として参照する。

## Macで開発を始める（2026-10-19）

[Mac開発・PC間共有の引き継ぎ](docs/custom/mac-development.md)を入口にする。GitHubの `usm916/Sunshine` と `usm916/moonlight-qt` の `custom/main` が共有元。ホスト／クライアントで共通通信ライブラリの固定コミットを揃える。Mac版のコンパイル・実接続は未確認であり、最初はMac版MoonlightからTANのWindowsホストへ接続する。

## 移動回線の回復制御（2026-10-19）

[第2修正の内容・検証](docs/custom/mobile-link-recovery-v2-2026-10-19.md)。遅延の揺れと単発の復旧要求で最低予算に残ることを抑え、通常の映像を使って段階的に回復する。TANの配置状況は [適用記録](docs/custom/tan-update-2026-10-19.md)、PINを維持する更新手順は [部分更新](docs/custom/binary-update.md) を参照。

以下は過去の作業時点の記録。最新状況は上記の記録を優先する。

## セッション引き継ぎ（2026-10-15）

次回は [SESSION-HANDOFF.md](docs/custom/SESSION-HANDOFF.md) を最初に読んでください。
最新のクロップ重なり・帯域回復修正はビルドとテスト済みですが、常用版への反映は未完了です。
現在は旧配布版が稼働し、`cmake-build-custom/package` は部分コピーによる混在状態、登録タスクは旧v1方式です。
稼働版・ハッシュ・未反映の変更・安全な再開手順・検証ログを引き継ぎ文書へまとめています。

## 初期整備時の状態（以降は各作業時点の記録）

- 初期ベース: `bd0cdfd2eb7d638dfa6014ba4e90bfc88fc52371`（2026-10-10取得）。
- `upstream`: 本流のリモート。
- `master`: 本流追跡用。独自の変更を加えない。
- `custom/main`: 独自機能の統合ブランチ。
- `origin`: [usm916/Sunshine](https://github.com/usm916/Sunshine)。独自変更の保存先。
- フォークの旧`master`と過去の`codex/*`ブランチは保持し、今回の管理起点は`custom/main`とする。
- `feature/clipboard-text`にWindowsのテキスト同期を実装。実験機能として両側で既定OFF。
- ビルドに必要なサブモジュールを再帰的に初期化済み。共通通信ライブラリはクライアントと同じコミットへ固定。
- `C:\msys64`へMSYS2 UCRT64を整備済み。Windows x64のReleaseビルド、57件のgtest、Windows API連携、共通Cテスト、Web UIの14テストと配布版の起動確認が成功。別端末間の配信テストは未実施。

[機能設計・実装順序](docs/custom/design.md)に対象範囲と検証項目を記録しています。本流のREADME、AGENTS.md、ライセンスは引き続き適用します。

## ホスト・クライアント・共通ライブラリ

ホストとクライアントを別リポジトリに分け、共通通信ライブラリを同じ固定コミットで参照します。

| 役割 | リポジトリ | ローカルフォルダ |
| --- | --- | --- |
| Windowsホスト | [usm916/Sunshine](https://github.com/usm916/Sunshine/tree/custom/main) | `D:\data\code\sunshineCustom` |
| Qtクライアント | [usm916/moonlight-qt](https://github.com/usm916/moonlight-qt/tree/custom/main) | `D:\data\code\moonlightCustom` |
| 共通通信ライブラリ | [usm916/moonlight-common-c](https://github.com/usm916/moonlight-common-c/tree/custom/main) | `D:\data\code\moonlightCommonCustom` |

通信仕様の基準は共通ライブラリ内の[clipboard-v1.md](third-party/moonlight-common-c/docs/custom/clipboard-v1.md)です。これは実装した実験拡張の通信仕様です。ホストのOS操作・サーバー側の送受信はSunshine、クライアントの設定UI・OS操作はMoonlight Qtで実装します。

[compatibility.json](docs/custom/compatibility.json)は検査対象のクライアントと共通ライブラリの固定コミットを記録します。両側を更新した際は、この記録も更新します。

```powershell
& .\scripts\check-custom-pair.ps1
# 別の場所にクライアントを置いた場合
& .\scripts\check-custom-pair.ps1 -ClientRoot 'D:\path\to\moonlightCustom'
# ローカルの一時リポジトリで正常系・不一致の検出をテスト
& .\tests\custom\test-pair-check.ps1
```

検査はsubmoduleの取得元・固定コミット・チェックアウトと、記録したソースの基準を確認します。`foundation`段階ではネイティブのソース・ビルド設定が本流の基準から変わっていないことも検査します。通信機能を実装した段階では`phase`を更新し、機能用のテストを追加します。この検査だけでは実際の配信・コピー動作や各OSでの互換性を保証しません。

## 独自変更の管理

機能単位のブランチを`custom/main`から作り、動作確認後にmergeします。

```powershell
git switch custom/main
git switch -c feature/runtime-crop
# 実装・テスト・コミット
git switch custom/main
git merge --no-ff feature/runtime-crop
```

クリップボードは`feature/clipboard-text`、低帯域設定は`feature/low-bandwidth`のように分けます。機能の仕様、設定名、対応クライアント、テスト状況を設計文書へ追記します。公開済みの統合ブランチはrebaseせず、履歴を保持します。

独自変更は`origin`へ保存します。初回は`git push -u origin custom/main`、以後は`custom/main`から`git push`を実行します。本流へのpushは通常の運用に含めません。GitHubの既定ブランチは旧`master`のままなので、新しい作業は`custom/main`を明示して開始します。

## 既存フォークの引き継ぎ

2026-10-10時点の旧`origin/master`は`107f6afa5cfc63c9032d54a720dff2b50c28ce0c`（2025-09-16更新）。取得した本流に対して832コミット遅れ、独自履歴は2コミットありました。過去の`codex/*`ブランチは8本です。

旧`master`の独自修正`593b5210`はmacOSの修飾キーイベント処理を変更しています。現在の本流では対象のCoreGraphics入力処理がlibvirtualhidへ置き換わっており、旧実装への差分をそのまま適用できません。このため旧`master`の履歴をmergeで継承し、競合した`src/platform/macos/input.cpp`には現在の本流の実装を採用します。macOSでの挙動が同等かどうかは実機では未検証です。

旧`master`と既存の作業ブランチを上書き・削除せず、新しい`custom/main`へ履歴と設計文書をまとめます。旧作業ブランチにある未統合の修正は今回の統合対象に含めず、必要になった時点で現在の本流と比較して評価します。

## 本流更新の取り込み

開始前に`git status --short`で作業ツリーが空であることを確認します。未コミットの変更がある場合は先にコミットするか、退避します。以下は各コマンドの成功を確認しながら実行します。

```powershell
git fetch upstream --tags
git switch master
git merge --ff-only upstream/master
git switch custom/main
git switch -c integration/upstream-YYYYMMDD
git merge --no-ff upstream/master
git submodule sync --recursive
git submodule update --init --recursive
uv sync --locked
# ビルド、テスト、実機での接続を確認
git switch custom/main
git merge --ff-only integration/upstream-YYYYMMDD
```

`YYYYMMDD`は実施日に置き換え、同日に複数回取り込む場合は別名を使います。競合は取り込みブランチで解消します。解消を取りやめる場合は、merge中に`git merge --abort`を使います。

上流のsubmodule固定コミットを尊重し、`git submodule update --remote`で無条件に最新版へ変更しません。独自のsubmodule変更が必要な場合は、取得可能なリモートと固定コミットを機能ごとに記録します。

## Windowsでのビルド

本流の[ビルド手順](docs/building.md)に従ってMSYS2 UCRT64と依存関係を準備します。ビルドディレクトリ名はAGENTS.mdに従い`cmake-build-`で始めます。

初回はサブモジュールを初期化し、Python依存関係も同期します。

```powershell
git submodule update --init --recursive
uv sync --locked
& 'C:\msys64\msys2_shell.cmd' -defterm -here -no-start -ucrt64 -c 'cmake -S . -B cmake-build-custom -G Ninja -DBUILD_TESTS=ON'
& 'C:\msys64\msys2_shell.cmd' -defterm -here -no-start -ucrt64 -c 'cmake --build cmake-build-custom'
& 'C:\msys64\msys2_shell.cmd' -defterm -here -no-start -ucrt64 -c './cmake-build-custom/tests/test_sunshine.exe'
```

ネイティブコード変更後は`uv run --locked lb-update-clang-format`を実行し、無関係な差分がないか確認します。新規・変更メソッドには本流の規約に沿ってDoxygenとテストを追加します。

## テキスト同期を使う

Web UIのInputにある`Text Clipboard Sharing`で許可方向を選び、Sunshineを再起動します。Moonlight Custom側でも`Sync text clipboard`を有効にします。既定では両側OFFです。

- `Both directions`: 双方向。
- `Host to client`: ホストの内容をクライアントへ送る。
- `Client to host`: クライアントの内容をホストへ送る。
- `Disabled`: 無効。

テキストはUTF-8で32,755バイトまでです。上限超過は切り詰めず拒否し、空・画像・ファイルは同期しません。ホスト→クライアントを許可した場合、接続時のホストのテキストも送ります。最初の1セッションだけが共有でき、切断時に購読と保留を破棄します。

[別端末間の検証手順](docs/custom/clipboard-validation.md)を用意しています。マウス周辺の画質優先と、低帯域向けのビットレート・FPS制御は下記を参照してください。

## 再現用のスクリプト

MSYS2をインストール後、UCRT64ターミナルで`pacman -Syu`を実行します。コア更新でターミナル再起動を求められたら閉じて開き直し、更新がなくなるまで繰り返します。

```powershell
& 'C:\msys64\msys2_shell.cmd' -defterm -here -no-start -ucrt64 -c 'bash scripts/custom/provision-msys.sh'
& 'C:\msys64\msys2_shell.cmd' -defterm -here -no-start -ucrt64 -c 'bash scripts/custom/build-sunshine.sh'
```

ビルドスクリプトはRelease本体、対象gtest、共通Cテストを実行し、`cmake-build-custom/package`へ配布用ファイルを配置します。システムのサービスとしては登録しません。GUIトレイ用のQtも静的リンクします。

Moonlight用Qt MSVC SDKは`uv run --no-project --with py7zr python scripts/custom/install-qt.py`で公式配布元から取得できます。アーカイブのハッシュを公式HTTPSメタデータと照合して展開します。クライアントのビルドはMoonlight側の`scripts/build-custom.ps1`を使用します。

配布フォルダの`sunshine.exe`を起動するときは、同じポートを使用する既存ホストとの重複を避けます。2026-10-15の最終確認では`SunshineService`は停止、カスタム旧版が稼働中です。現在の配置状況と切り替え前の確認は引き継ぎ文書を参照してください。ビルドスクリプトは稼働中のサービスを変更しません。

現在の本流はWindowsの仮想入力にVirtual HID Broker（最小版`2026.914.1218.10`）を使用します。キーボード・マウス・仮想ゲームパッドの実機検証には本流のインストール手順に従って必要なBrokerを用意してください。クリップボードのWindows APIテストはBrokerを使わずに実行できます。

## マウス周辺の画質優先

WindowsのD3D11ハードウェア変換向けに、表示倍率を保ってマウス周辺だけ細部を残す実験機能を追加しています。Web UIのAudio/Videoで「Preserve Detail near the Cursor (Experimental)」を有効にし、鮮明部の半径と背景セルサイズを設定します。既定OFF、保存後に再起動が必要です。既存Moonlightで受信できます。

使い方、1Mbps回線の試験候補、比較表と検証の境界は[マウス周辺の画質優先](docs/custom/cursor-focus.md)を参照してください。配信範囲の切り出しとは別の機能です。

## ビルド間の設定共有

リポジトリ直下の `Start Sunshine Custom.cmd`、または配布フォルダの `Start Sunshine.cmd` から起動すると、管理ログイン・Moonlightのペアリング・Web UI設定をビルド外の共通フォルダで再利用します。初回は選択したビルドの既存設定を引き継ぎます。[起動方法と保存先](docs/custom/shared-config.md)を参照してください。

マウス優先の新しい設定では、矩形の幅×高さを指定でき、背景を小区画ずつ更新する一巡の時間または更新停止を選べます。更新停止でも、マウスが通った部分の最新内容を保持します。Web UIのAudio/Videoから変更し、保存・再起動後に適用します。

要求ビットレートによる自動モードもAudio/Videoから選べます。250kbps以下は背景1/6・5秒、251〜999は1/4・3秒、1000〜1999は1/3・1秒、2000〜2999は1/2・5変換フレーム、3000以上は通常画質です。背景加工中は音声送信を休止します。低帯域モードでは3000kbps以上へ回復し、音声の転送コストと映像用の余地を確保できれば音声を開始・再開します。再接続時も同じ判定で、サーバーの自動再起動は行いません。


## 低帯域の固定・自動ビットレートとFPS

Windows NVENC向けに、250kbps〜1Mbps付近を対象とする低帯域モードを追加しました。
Web UIのAudio/Video → Low bandwidth modeでFixedまたはAdaptiveを選び、映像経路の予算とFPS範囲を指定します。
Adaptiveは接続中の損失、RTT、制御通信の停滞、映像送出量を見て、ビットレート・FPS・背景更新をまとめて調整します。
接続中の自動調整でSunshineを再起動しません。低帯域モードの接続は音声を送信しません。

今回の検証済み配布先は`cmake-build-custom/package-low-bandwidth`です。
その中の`Start Sunshine.cmd`から起動すると、従来の共通設定・パスワード・ペアリングを利用できます。
既存ホストと同じポートで同時起動せず、切り替え時に起動してください。

[設定と制御の詳細](docs/custom/low-bandwidth.md)、[検証結果と未確認事項](docs/custom/low-bandwidth-validation.md)を参照してください。
目標値は厳密な瞬間転送量の上限ではありません。iPad・Macと実際の低速回線での確認は引き続き必要です。


## 文字入力位置とマウス位置の自動切替

Windows D3D11の画質優先領域は、文字入力時にキャレット中心、一定距離のマウス移動やクリック時にマウス中心へ切り替えられます。
Audio/VideoのFollow Text Input Locationが既定ONで、マウス移動のしきい値は既定6物理ピクセルです。
位置を取得できないアプリ・古い取得結果・配信モニター外ではマウス中心を使います。
[対応範囲と設定](docs/custom/caret-focus.md)を参照してください。

要求解像度に合わせた等倍クロップ配信と追従の遊び: [設定・対応範囲](docs/custom/viewport-crop.md)。

管理者起動用の[初回UACタスク登録](docs/custom/scheduled-task.md)はv2監視方式を実装・テスト済みです。このPCの旧v1登録からの移行は未完了で、引き継ぎ文書の手順から再開します。


クロップの初期マージンは上下左右20pxです。オプションの[マルチモニター切り替え](docs/custom/monitor-switch.md)では、モニター外端の中央で600ms静止すると隣の画面へ移ります。同じGPU・HDR状態の1配信に対応します。作業フォルダーの `Rollback Monitor Switch.cmd` で機能追加前の20px版へ戻せます（実復元を確認済み）。


2026-10-18、低FPS送信の山と移動後のRTT変化で画質回復が止まる問題を修正。[変更内容・診断ログ・適用手順](docs/custom/recovery-fix-2026-10-18.md)。


2026-10-18、回復修正の[部分更新ZIPとPINを引き継ぐ更新手順](docs/custom/binary-update.md)を追加。登録済みの配置先・共通設定を維持して本体を差し替える。2026-10-19にTANへ適用し、同じサービスを再起動した。[適用記録](docs/custom/tan-update-2026-10-19.md)。
