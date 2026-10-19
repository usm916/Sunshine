#!/bin/zsh
set -euo pipefail
LABEL='local.usm916.sunshine-custom'
DOMAIN="gui/$(id -u)"
/bin/launchctl disable "$DOMAIN/$LABEL"
if /bin/launchctl print "$DOMAIN/$LABEL" >/dev/null 2>&1; then /bin/launchctl bootout "$DOMAIN/$LABEL"; fi
print 'このセットのSunshine自動起動を無効にしました。アプリ・設定・ペアリング情報は保持しています。'
