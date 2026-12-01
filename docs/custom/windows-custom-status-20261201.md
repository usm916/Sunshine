# Windowsカスタム版の共有状況

更新日: 2026-12-01 JST。

| 役割 | 今回の公開先 | 主な変更 |
| --- | --- | --- |
| Sunshineホスト | [usm916/Sunshine: codex/windows-viewport-pointer-20261201](https://github.com/usm916/Sunshine/tree/codex/windows-viewport-pointer-20261201) | 既存の低帯域・QP詳細領域・診断を維持し、Windowsのクロップ絶対座標拡張を取り込み |
| Moonlight Qtクライアント | [usm916/moonlight-qt: codex/host-folders](https://github.com/usm916/moonlight-qt/tree/codex/host-folders) | PCフォルダ、最終フォルダの復元、無彩色アイコン、表示修正、ローカルカーソル既定表示、別プロセス接続 |
| 共通C | [ae67fe009386d536569fecc34ba156d581309b54](https://github.com/usm916/moonlight-common-c/commit/ae67fe009386d536569fecc34ba156d581309b54) | 両側の固定コミットを維持 |

既定の`master`と統合用`custom/main`、macOS作業ブランチは今回の公開で変更しない。上表のWindows作業ブランチと各リポジトリの`README.custom.md`を参照する。ソース・テスト・資料・集計した検証結果を共有し、実設定、ログイン情報、証明書、秘密鍵、ペアリング、ログ、配布ZIP／実行ファイルはGitへ追加しない。

## Moonlightの操作と状態

PCフォルダの作成・名前変更・削除、PCの移動、開く／戻る、保存を実装した。PCのUUIDで所属を管理し、フォルダ削除はPCと子フォルダを親へ戻す。元のPC登録を削除しない。最後に開いたフォルダから再開する。

PC右クリックの`Open in New Window`は、そのPCのアプリ一覧を別プロセスで開く。アプリ右クリックの`Launch in New Window`／`Resume in New Window`は独立したウィンドウで配信を開始する。子は既存の設定・ペアリングの一時コピーを使い、変更を親へ書き戻さない。親終了後も子は継続し、通常終了時に一時設定を削除する。クラッシュ・強制終了時には一時ファイルが残る場合がある。

リモートデスクトップ向けマウス最適化がONなら、ローカルカーソルを初めから表示する。`Ctrl+Alt+Shift+C`で切り替えられる。これは次節の新しいクロップ座標プロトコルへの対応とは別である。

## クロップ座標拡張の対応境界

Sunshineは参照コミット`760025f5053709ffc74da7ba1a789c4c55519be0`から必要なWindows差分を取り込んだ。明示的な機能合意と認証付き制御チャネルを使い、モニター全体の座標と、対応する映像フレームのクロップ情報を扱う。未対応クライアントには従来の入力・映像ヘッダーを使う。

**このMoonlight Qt版は、その拡張には未対応。** 残る作業は、機能合意、デコード・描画順を保つフレーム情報の伝達、モニター全体のトラックパッド座標保持と送信、フレームの原点・黒帯に合わせた白いカーソルの再配置。既存の物理マウス・直接タッチ・相対入力を維持する必要がある。

複数接続でもホストのデスクトップ・カーソル・フォーカスは共有する。接続ごとの独立したモニター割り当て・操作権限・実効FPSを追加したという意味ではない。

## 検証済みの範囲

- Sunshine: 2026-12-01にMSYS2 UCRT64／GCC 16.2.0でRelease本体・Web UIをビルド。対象44件を含む回帰402件が成功し、失敗・スキップなし。D3D11 WARPの本番変換器で3840×2160→2560×1440の四区画を往復し、画素とフレーム情報の一致を検査した。偽入力バックエンドで9回の区画移動とクリック直前の位置を検査した。
- Sunshineの変更行カバレッジは151/176（85.8%）。実ネットワークのRTSP・暗号化入力受信ループ・実エンコーダー経路に未実行行が残る。対応クライアントを使う実配信は未実施。常用サービスの本体は自動差し替えしていない。
- Moonlight: Windows Releaseビルドは2026-11-08に成功。2026-12-01に既存のフォルダ/UI 20件、カーソル6件、別プロセス11件の計37件と、共通C Clipboard・Debugライフサイクル検査を再実行し、すべて成功した。この再検査では配布バイナリを作り直していない。
- 2026-11-08には同じPC・同じ既存ペアリングからリモートホストへ2接続し、双方の映像受信・デコードを確認した。30／60fps要求時の受信は約12.5fpsであり、独立した実効30／60fpsの証明ではない。これは新しいクロップ座標拡張を使った接続ではない。
- macOSの今回のWindows追加機能は、コンパイル・実機動作とも未確認。

## 詳細資料

- [SunshineのWindowsクロップ座標取り込みと検証](https://github.com/usm916/Sunshine/blob/codex/windows-viewport-pointer-20261201/docs/custom/viewport-pointer-windows.md)
- [SunshineのQP詳細領域・背景粗粒化](https://github.com/usm916/Sunshine/blob/codex/windows-viewport-pointer-20261201/docs/custom/qp-focus.md)
- [Sunshineの複数接続・モニター・入力・FPS](https://github.com/usm916/Sunshine/blob/codex/windows-viewport-pointer-20261201/docs/custom/multi-client-desktop-20261108.md)
- [MoonlightのPCフォルダ・別プロセス操作](https://github.com/usm916/moonlight-qt/blob/codex/host-folders/docs/custom/host-folders.md)

各リポジトリの`docs/custom/compatibility.json`と`windows-validation-20261201.json`に、固定依存と検証範囲を記録する。実際の設定・ペアリングを別PCへコピーして検証を再現しない。
