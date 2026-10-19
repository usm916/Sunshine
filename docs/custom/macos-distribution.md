# 別のMacへのインストール用セット

対象はApple Silicon（M1以降）、macOS 26.0以降。このMacのHomebrew Qt 6.12.0が26.0以降を要求するため、Intelや古いmacOSにはこの成果物を使わない。

`scripts/package-macos-pair.py` で既存のSunshine・Moonlight Releaseビルドを配布用にまとめる。
ビルド元のアプリと、このMacにインストール済みのアプリは変更しない。

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
export PATH="$(brew --prefix qtbase)/bin:$PATH"
python3 scripts/package-macos-pair.py \
  --client ../moonlight-macos \
  --output ../mac-distribution/20261020-arm64 \
  --identity 'Developer ID Application: 名前 (TEAMID)'
```

出力先は既存でないディレクトリーを指定する。対応する共通ライブラリのコミットが同じかを最初に検査する。
SunshineはCMakeのRuntimeインストール、MoonlightはmacdeployqtとQMLインポート走査を使い、必要なQt・外部ライブラリを同梱する。
両アプリの未使用のPDF画像読み取り・Qt仮想キーボードプラグインは、依存先が欠けた状態で配布されないよう除外する。
macOSの通常の日本語入力・キーボード操作には影響しない。
各Mach-Oの依存先を同梱ファイルへの相対参照に直し、arm64・最低OS・依存先の存在とバンドル内への収まりを検査する。
同梱コードを内側からDeveloper IDで署名し、Hardened Runtimeと署名タイムスタンプを付ける。
共有フォルダーはアプリ・手順・ライセンス・ビルド情報のみから生成し、利用者の設定・ペアリング・資格情報をコピーしない。

既存のApple公証用キーチェーンプロファイルを利用できる場合は `--notary-profile プロファイル名` を追加する。
このオプションはDMGをAppleの公証サービスへ送信する。成功後にチケットをDMGへ添付する。
プロファイルなしの場合も署名済みDMGを生成するが、公証は行わない。
初回にmacOSが開くことを止めた場合は、作成元を確認した上でシステム設定の「このまま開く」を使う。
Gatekeeper全体の無効化や、インストーラーでの隔離属性削除は行わない。

## インストールするMacで

DMG内の `Install Apps.command` を実行する。両アプリを `~/Applications` へ配置する。
管理者権限やHomebrew・Python・Xcodeは不要。既存の対象アプリがある場合はバックアップしてから置き換える。
受信側だけならMoonlight Custom.appだけを手動でApplicationsへコピーしてもよい。

配信側では必要に応じて `Enable Sunshine Autostart.command` を実行する。
そのユーザーのログイン時にSunshineを起動するLaunchAgentを登録する。
旧版のSunshineが自動起動している場合は旧版の登録を先に解除する。
画面収録・アクセシビリティ・ローカルネットワークなどの権限、PIN登録はインストール先のMacで行う。
Tailscale経由ではホストのTailscale IPをMoonlightへ手動追加する。
自動ログイン・FileVault・Hammerspoonなど、このMacのシステム設定は配布先へ適用しない。

解除は `Disable Sunshine Autostart.command`。設定・ペアリングを削除せず、このセットの自動起動のみ無効化する。

## 検証

`release-info.json` に共通・ホスト・クライアントのコミット、公証の有無、バイナリ依存検査の結果を記録する。
`Install Apps.command --check` はCPU・OS・両アプリの署名を検査し、インストールや設定変更を行わない。
別のMacでの配信・入力・クリップボード往復の成功は、このMacでのビルドや依存検査だけでは保証しない。

2026-10-20のセットではSunshineの72個、Moonlightの204個のMach-Oを検査し、外部の非システムライブラリへの依存は0件。
両アプリの署名とDMGのチェックサム、読み取り専用DMG上での `--help` 起動（両方終了コード0）を確認した。
起動検査は一時HOMEとHomebrewを含まないPATHで行った。別Macでの実配信は未確認。Apple公証は未実施。
成果物は親ディレクトリーの `mac-distribution/20261020-arm64/Sunshine-Moonlight-Custom-arm64-macOS26.dmg`。
