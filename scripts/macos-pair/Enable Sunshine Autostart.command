#!/bin/zsh
set -euo pipefail
APP="$HOME/Applications/Sunshine Custom.app"
LABEL='local.usm916.sunshine-custom'
DOMAIN="gui/$(id -u)"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
[[ -d "$APP" ]] || { print -u2 '先にInstall Apps.commandを実行してください。'; exit 1; }
/usr/bin/codesign --verify --deep --strict "$APP"
if /usr/bin/pgrep -ix sunshine >/dev/null; then
    print -u2 '起動中のSunshineを終了してから、もう一度実行してください。'
    exit 1
fi
mkdir -p "$HOME/Library/LaunchAgents" "$HOME/Library/Logs/SunshineCustom"
if [[ -e "$PLIST" ]]; then /bin/cp -p "$PLIST" "$PLIST.backup-$(date +%Y%m%d-%H%M%S)"; fi
TMP="$(/usr/bin/mktemp)"
trap '/bin/rm -f "$TMP"' EXIT
/bin/cat > "$TMP" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>local.usm916.sunshine-custom</string>
<key>ProgramArguments</key><array><string></string><string></string></array>
<key>RunAtLoad</key><true/>
<key>LimitLoadToSessionType</key><string>Aqua</string>
<key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
<key>ThrottleInterval</key><integer>10</integer>
<key>StandardOutPath</key><string></string>
<key>StandardErrorPath</key><string></string>
</dict></plist>
PLIST
# Passing each string as a separate plutil argument also handles spaces and XML characters in HOME.
/usr/bin/plutil -replace ProgramArguments.0 -string "$APP/Contents/MacOS/Sunshine" "$TMP"
/usr/bin/plutil -replace ProgramArguments.1 -string "$HOME/.config/sunshine/sunshine.conf" "$TMP"
/usr/bin/plutil -replace StandardOutPath -string "$HOME/Library/Logs/SunshineCustom/launchd.stdout.log" "$TMP"
/usr/bin/plutil -replace StandardErrorPath -string "$HOME/Library/Logs/SunshineCustom/launchd.stderr.log" "$TMP"
/usr/bin/plutil -lint "$TMP"
if /bin/launchctl print "$DOMAIN/$LABEL" >/dev/null 2>&1; then /bin/launchctl bootout "$DOMAIN/$LABEL"; fi
/bin/cp "$TMP" "$PLIST"
/bin/chmod 644 "$PLIST"
/bin/launchctl enable "$DOMAIN/$LABEL"
/bin/launchctl bootstrap "$DOMAIN" "$PLIST"
print 'Sunshineを起動し、次回ログイン時の自動起動を登録しました。'
print '画面収録・アクセシビリティ・ローカルネットワークの許可を確認してください。'
/usr/bin/open 'x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture'
/usr/bin/open 'https://localhost:47990/'
