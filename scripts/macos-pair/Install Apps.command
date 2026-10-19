#!/bin/zsh
set -euo pipefail
ROOT="${0:A:h}"

fail() { print -u2 -- "$*"; exit 1; }
[[ "$(/usr/sbin/sysctl -n hw.optional.arm64)" == 1 ]] || fail 'Apple Silicon（M1以降）のMacが必要です。'
[[ "$(/usr/bin/sw_vers -productVersion | /usr/bin/cut -d. -f1)" -ge 26 ]] || fail 'macOS 26以降が必要です。'
for name in 'Sunshine Custom' 'Moonlight Custom'; do
    [[ -d "$ROOT/$name.app" ]] || fail "$name.appが見つかりません。DMG内から実行してください。"
    /usr/bin/codesign --verify --deep --strict "$ROOT/$name.app"
done
if [[ "${1:-}" == '--check' ]]; then
    print 'CPU・macOS・両アプリの署名を確認しました。インストールは行っていません。'
    exit 0
fi
[[ $# == 0 ]] || fail '引数は --check のみ使用できます。'
for name in Sunshine Moonlight; do
    if /usr/bin/pgrep -ix "$name" >/dev/null; then
        fail "$nameを終了してから、もう一度実行してください。"
    fi
done
DEST="$HOME/Applications"
BACKUP="$HOME/Library/Application Support/SunshineCustom/app-backup-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$DEST"
for name in 'Sunshine Custom' 'Moonlight Custom'; do
    if [[ -e "$DEST/$name.app" ]]; then
        mkdir -p -m 700 "$BACKUP"
        /usr/bin/ditto "$DEST/$name.app" "$BACKUP/$name.app"
    fi
    STAGE="$(/usr/bin/mktemp -d "$DEST/.moonlight-install.XXXXXX")"
    /usr/bin/ditto "$ROOT/$name.app" "$STAGE/$name.app"
    /usr/bin/codesign --verify --deep --strict "$STAGE/$name.app"
    if [[ -e "$DEST/$name.app" ]]; then /bin/rm -rf "$DEST/$name.app"; fi
    /bin/mv "$STAGE/$name.app" "$DEST/$name.app"
    /bin/rmdir "$STAGE"
done
print -- "インストール先: $DEST"
print '受信側: Moonlight Custom.appを開いてホストを登録してください。'
print '配信側: Enable Sunshine Autostart.commandでSunshineを自動起動に登録できます。'
print 'このインストーラーはパスワード・ペアリング情報・自動ログイン設定を変更しません。'
/usr/bin/open "$DEST"
