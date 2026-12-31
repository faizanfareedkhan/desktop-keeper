# Desktop Keeper

A small macOS background tool that remembers which desktop (Space) each app window is on. After a restart or a power cut, it reopens the apps and puts their windows back.

It needs no special permissions, and System Integrity Protection stays on.

## Install

Needs Apple's command line tools (`xcode-select --install`).

```bash
./install.sh
```

It starts right away and at every login. To remove it, run `./uninstall.sh`.

## How it works

1. Every 5 seconds it checks which windows are open and which desktop each one is on, and saves any change to disk.
2. At login it compares the current login session with the saved one. If they differ, it restores the layout.
3. It opens saved apps that aren't running, waits for their windows, and moves each one to its saved desktop.

After a power cut, Chromium browsers wait for a click on "Restore". For Brave, Chrome, Edge and Vivaldi, the tool clears that crash mark while the browser is closed, then opens each profile that was in use. Only Brave and Chrome have been tested.

## Commands

```bash
./desktop-keeper list                   # open windows and their desktops
./desktop-keeper move <windowID> <n>    # move a window to desktop n
```

The log and saved layout are in `~/Library/Application Support/Desktop Keeper/`.

## Limits

- It moves windows with private macOS functions, so a macOS update could break it. Tested on macOS 26.6 (Apple silicon).
- It can't read window titles, so same-sized windows of one app on different desktops may be swapped.
- Full-screen windows aren't saved.
- Tabs, files and chats inside an app depend on that app.
- An app pinned to a desktop in the Dock (Options > Assign To) opens there first, then gets moved.
- Quitting and reopening one app without a restart doesn't move it.
