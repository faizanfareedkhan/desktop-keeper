#!/bin/zsh
# Stops Desktop Keeper and removes its login item. The saved layout and log are kept.
LABEL=com.desktopkeeper.agent
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null
rm -f "$HOME/Library/LaunchAgents/$LABEL.plist"
echo "Removed. Saved data is still in: $HOME/Library/Application Support/Desktop Keeper"
