#!/bin/zsh
# Builds Desktop Keeper and starts it at every login. NO_START=1 installs the files without starting it.
set -e
cd "${0:A:h}"
DIR="$HOME/Library/Application Support/Desktop Keeper"
LABEL=com.desktopkeeper.agent
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"

xcrun --find clang >/dev/null 2>&1 || { echo "Install Apple's command line tools first: xcode-select --install"; exit 1; }
clang -O2 -fobjc-arc -framework Cocoa -F/System/Library/PrivateFrameworks -framework SkyLight -lbsm desktop-keeper.m -o desktop-keeper

[[ -n "$NO_START" ]] || launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
mkdir -p "$DIR" "$HOME/Library/LaunchAgents"
install -m 755 desktop-keeper "$DIR/desktop-keeper"
cat > "$PLIST" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array><string>$DIR/desktop-keeper</string><string>run</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>LimitLoadToSessionType</key><string>Aqua</string>
  <key>StandardOutPath</key><string>$DIR/log.txt</string>
  <key>StandardErrorPath</key><string>$DIR/log.txt</string>
</dict></plist>
PL
plutil -lint -s "$PLIST"
if [[ -z "$NO_START" ]]; then sleep 1; launchctl bootstrap "gui/$(id -u)" "$PLIST"; fi
echo "Installed. Log: $DIR/log.txt"
