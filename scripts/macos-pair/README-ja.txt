Sunshine / Moonlight Custom — Mac用セット

対応: Apple Silicon（M1以降）・macOS 26以降。Intel Mac・macOS 15以前では動作しません。
Qt、FFmpeg、OpenSSLなどをアプリ内に同梱しています。Homebrew、Python、Xcodeは不要です。

インストール
1. DMGを開き、Install Apps.commandを開きます。
   インストール先は自分のホーム内のApplications（アプリケーション）です。管理者権限は不要です。
   既存Sunshine/Moonlightがある場合は終了してから実行してください。
   アプリを1個だけ使う場合は、必要な.appだけをApplicationsフォルダーへコピーしても構いません。
2. 受信側のMacではMoonlight Custom.appを開きます。配信側ではSunshine Custom.appを使います。
   同じMacで両方を起動する必要はありません。

Sunshineを配信側で使う
1. ログイン時に自動起動したい場合は、Enable Sunshine Autostart.commandを開きます。
   ホーム内のApplicationsへインストールしたSunshine Custom.appを対象とします。
   旧版Sunshineの自動起動がある場合は、先に旧版の自動起動を解除してください。
2. システム設定 → プライバシーとセキュリティでSunshineを許可します。
   ・画面とシステムオーディオの収録: 映像・Macの音声の配信
   ・アクセシビリティ: キーボード・マウス操作
   ・ローカルネットワーク: ローカル通信・検出
   ・クリップボードへのアクセス: 同期を利用する場合、要求されたら許可
   マイクはカスタムAudio Sinkでマイク入力を使う場合のみ必要です。
   「終了して再度開く」と表示されたら選択します。
3. https://localhost:47990/ を開き、初回の管理ユーザー・パスワードを設定します。
   ローカルの自己署名証明書に関するブラウザーの警告が表示される場合があります。
4. Moonlightからホストを追加し、SunshineのWeb画面でPINを承認します。
   Tailscale経由では、MoonlightでホストのTailscale IPを手動追加します。
   Tailscale本体のインストールとログインはそれぞれのMacで行ってください。

テキストクリップボード
Sunshine: Configuration → Input → Text Clipboard Sharing → Both directions → 保存・再起動。
Moonlight: Settings → Sync text clipboardをオン。画像・ファイルは同期しません。
ゲームパッドは別途Virtual HID Brokerが必要です。キーボード・マウスには不要です。

自動ログイン
このセットはmacOSの自動ログインを変更しません。
必要なMacだけ、システム設定 → ユーザとグループ → 自動ログインから設定してください。
FileVaultが有効な場合は自動ログインを設定できません。ログイン前の画面配信は未対応です。
https://support.apple.com/ja-jp/102316

自動起動の解除・アンインストール
Disable Sunshine Autostart.commandで自動起動を無効化できます。
アプリを終了し、ホーム内のApplicationsから必要なアプリをゴミ箱へ移動します。
設定・ペアリング情報は ~/.config/sunshine に残ります。
更新で置き換えたアプリは ~/Library/Application Support/SunshineCustom/app-backup-* に保存されます。

初回にmacOSが実行を止めた場合
作成元を確認した上で、システム設定 → プライバシーとセキュリティの「このまま開く」を使います。
Gatekeeperの全体無効化や、ターミナルでの隔離属性の削除は不要です。
Apple公証の結果は同梱のrelease-info.jsonのnotarizedを確認してください。

このセットに元のMacのパスワード・設定・ペアリング・Tailscale認証は含まれていません。
新しいMacでの映像・音声・入力・クリップボード往復は、インストール後に確認してください。
LICENSESにプロジェクトと同梱ライブラリのライセンスを収録しています。
